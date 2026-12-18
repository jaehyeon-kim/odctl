# MLflow Tracking and Model Serving

The `mlflow` profile runs two containers. `mlflow` is the tracking server and model registry, with runs on PostgreSQL and artifacts on SeaweedFS under `s3://mlflow`. `mlflow-serve` scores a registered model over HTTP. The end-to-end tests run the commands below on every release.

This guide builds on [Getting Started](../getting-started.md). Its last section reads features from [Feast with Iceberg](feast-iceberg.md#push-features).

Your code logs runs and models to the tracking server, and `mlflow-serve` loads a registered model from it:

![Your code logs runs and models to the mlflow server, which keeps them in PostgreSQL and SeaweedFS; mlflow-serve loads a model from it and answers /invocations](../assets/diagrams/path-mlflow.png)

Start the profile:

```bash title="docs/snippets/mlflow/commands.sh:up"
odctl up mlflow
```

| Endpoint | Address |
| --- | --- |
| Tracking UI and API from the host | `http://127.0.0.1:5004` |
| Tracking API inside the `odctl` network | `http://mlflow:5000` |
| Model server from the host | `http://127.0.0.1:5003/invocations` |
| Model server inside the `odctl` network | `http://mlflow-serve:5003/invocations` |

The server runs MLflow 3.18.0, so install the same client version on the host.

PostgreSQL keeps the `mlflow` database across `odctl recreate` ([Where Data Lives](../how-it-works.md#where-data-lives)), and a server refuses a database whose schema an older MLflow created. So the `mlflow` command in `.odctl/compose-mlops.yml` runs `mlflow db upgrade` before the server on every start. The upgrade creates the tables on an empty database, upgrades an older one and leaves a current one unchanged. It adds about a second to each start.

The server also runs MLflow's AI Gateway and automatic evaluation, whose judges run in the server's job workers. The `mlflow` service sets `MLFLOW_GATEWAY_URI=http://127.0.0.1:5000`, so a judge with a `gateway:/` model reaches the gateway at an address that `--allowed-hosts` accepts.

## Log a Run with an Artifact

This logs a run with a parameter, a metric and a small file as an artifact, then prints where the artifacts are stored and the run's artifact list:

```python title="docs/snippets/mlflow/steps.py:log-run"
import pathlib
import mlflow

mlflow.set_tracking_uri("http://127.0.0.1:5004")
mlflow.set_experiment("demo")

p = pathlib.Path("notes.txt")
p.write_text("hello")
with mlflow.start_run() as run:
    mlflow.log_param("k", "v")
    mlflow.log_metric("m", 1.0)
    mlflow.log_artifact(str(p))

print(mlflow.get_run(run.info.run_id).info.artifact_uri)
print([f.path for f in mlflow.MlflowClient().list_artifacts(run.info.run_id)])
```

The code prints the artifact URI and the list `['notes.txt']`. The artifact URI starts with `mlflow-artifacts:/`. The server proxies artifacts, so the client uploads through the tracking server and needs no S3 address or keys. Downloads go through the tracking server too, as [Load a Model from Your Machine](#load-a-model-from-your-machine) shows. The run and its artifact appear in the UI.

The runs are listed under the experiment in the Model training view:

![MLflow runs of the demo experiment](../images/mlflow.png){ .screenshot }

## Register a Model

This trains a small XGBoost classifier, registers it as `demo-model` and points the alias `champion` at the latest version:

```python title="docs/snippets/mlflow/steps.py:register-model"
import mlflow, numpy as np, xgboost as xgb
from mlflow import MlflowClient

mlflow.set_tracking_uri("http://127.0.0.1:5004")
mlflow.set_experiment("demo-model")

X, y = np.array([[0.0], [1.0], [2.0], [3.0]]), np.array([0, 0, 1, 1])
with mlflow.start_run():
    model = xgb.XGBClassifier(n_estimators=5, max_depth=2).fit(X, y)
    mlflow.xgboost.log_model(model, name="model", registered_model_name="demo-model")

client = MlflowClient()
version = max(int(mv.version) for mv in client.search_model_versions("name='demo-model'"))
client.set_registered_model_alias("demo-model", "champion", version)
```

The run prints `Created version '1' of model 'demo-model'`. This needs XGBoost on the host. The model server has XGBoost 3.2, so install the same minor version to log a model it can load.

The registry lists each version, with the `champion` alias on the latest:

![MLflow model registry with demo-model and its champion alias](../images/mlflow-model.png){ .screenshot }

## Serve the Model

`mlflow-serve` starts with the profile and waits idle while `MODEL_URI` is empty. Set `MODEL_URI` in the shell, as [How It Works](../how-it-works.md#with-and-without-odctl-init) shows for `TAG`, and replace the containers with `odctl recreate mlflow`, so `mlflow-serve` starts with the value. Then score two rows:

```bash title="docs/snippets/mlflow/commands.sh:serve"
MODEL_URI="models:/demo-model@champion" odctl recreate mlflow
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
```

The response is `{"predictions": [0, 0]}`, one prediction per input row. Check that the body holds `predictions`: a scoring failure answers 400 with the error in the body, and `curl` without `--fail` still exits 0. `http://127.0.0.1:5003/ping` answers once the model is loaded.

With or without a workspace, a `MODEL_URI` in the shell reaches `mlflow-serve`. A `MODEL_URI` line in `.odctl/.env` does the same, and a shell value overrides it. A container takes the value when it is created, so give it again to a later `odctl up mlflow` or `odctl recreate mlflow`, either of which can recreate `mlflow-serve`.

## Move the Alias to a New Version

`mlflow-serve` resolves `MODEL_URI` once, when its container starts. A new version registered behind an unchanged alias such as `champion` is not served until you run `odctl restart mlflow`. Nothing reports an error in the meantime, and the predictions stay those of the old version. To name the new version in the value, use a version URI such as `models:/demo-model/2` and run `odctl recreate mlflow` with it.

Run the code from [Register a Model](#register-a-model) again with `min_child_weight=0` added to `XGBClassifier`. The trees then split, so the new version predicts differently. It registers version 2 and moves `champion` to it. Then restart the containers and score again:

```bash title="docs/snippets/mlflow/commands.sh:new-version"
odctl restart mlflow
# The server answers nothing while the model loads: 16 seconds in one run.
until curl -fs http://127.0.0.1:5003/ping >/dev/null; do sleep 2; done
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
```

The predictions now come from version 2: `{"predictions": [0, 1]}` instead of `[0, 0]`.

## Load a Model from Your Machine

Downloads go through the tracking server, as uploads do, so `mlflow.artifacts.download_artifacts` and a `load_model` call such as `mlflow.sklearn.load_model` work from your machine with no setting:

```python title="docs/snippets/mlflow/steps.py:download"
import os

import mlflow

mlflow.set_tracking_uri("http://127.0.0.1:5004")
path = mlflow.artifacts.download_artifacts("models:/demo-model@champion")
print(sorted(os.listdir(path)))
```

The output is a listing of the model files that includes `MLmodel`.

## Serve a Model That Reads Online Features

The MLflow image has no Feast client. A model can still read online features from `feast-serve` over HTTP, with an `mlflow.pyfunc.PythonModel` whose `predict` method sends the request. This one reads `conv_rate` of the `driver_pushed` feature view and scores a driver 1 when it is above 0.5. Apply the push definitions as [Push Features](feast-iceberg.md#push-features) shows, then run [From Flink SQL](feast-iceberg.md#from-flink-sql), so the online store holds `conv_rate` 0.9 for driver 1001, then save the model class as `driver_score.py`:

```python title="docs/snippets/mlflow/driver_score.py"
import mlflow
import requests


class DriverScore(mlflow.pyfunc.PythonModel):
    """Scores a driver 1 when the online store holds a conversion rate above 0.5."""

    def predict(self, context, model_input, params=None):
        reply = requests.post(
            "http://feast-serve:6566/get-online-features",
            json={
                "features": ["driver_pushed:conv_rate"],
                "entities": {"driver_id": [int(i) for i in model_input["driver_id"]]},
            },
            timeout=10,
        ).json()
        names = reply["metadata"]["feature_names"]
        rates = reply["results"][names.index("conv_rate")]["values"]
        return [int(rate is not None and rate > 0.5) for rate in rates]


mlflow.models.set_model(DriverScore())
```

Then register it from a file, so that the server loads the class from the code and not from a copy pickled on your machine. Run this in the folder that holds `driver_score.py`. It gives the model a signature and no input example, because an example would make MLflow call `predict` on your machine, where `feast-serve` does not resolve:

```python title="docs/snippets/mlflow/steps.py:features-model"
import mlflow, pandas as pd
from mlflow import MlflowClient
from mlflow.models import infer_signature

mlflow.set_tracking_uri("http://127.0.0.1:5004")
mlflow.set_experiment("driver-score")
with mlflow.start_run():
    mlflow.pyfunc.log_model(
        name="model",
        python_model="driver_score.py",
        pip_requirements=["requests"],
        signature=infer_signature(pd.DataFrame({"driver_id": [1001]}), [1]),
        registered_model_name="driver-score",
    )

client = MlflowClient()
version = max(int(mv.version) for mv in client.search_model_versions("name='driver-score'"))
client.set_registered_model_alias("driver-score", "champion", version)
```

The run prints three warnings, about integer columns, type hints on `predict` and the missing input example, and then `Created version '1' of model 'driver-score'`. The warnings do not stop the registration.

Serve it as in [Serve the Model](#serve-the-model):

```bash title="docs/snippets/mlflow/commands.sh:features-serve"
MODEL_URI="models:/driver-score@champion" odctl recreate mlflow
```

Then score the driver:

```bash title="docs/snippets/mlflow/commands.sh:features-score"
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' \
  -d '{"dataframe_split": {"columns": ["driver_id"], "data": [[1001]]}}'
```

The reply is `{"predictions": [1]}`. Right after `apply`, `feast-serve` may not know the feature view yet (see [Over HTTP](feast-iceberg.md#over-http)), and the reply is an error. Run the command again after a minute. The model costs one HTTP request to `feast-serve` for each prediction request, and `mlflow-serve` keeps its 1,500 MB memory limit, which a model with large libraries can reach. The limit is set today by `mem_limit` in the `mlflow-serve` service of `.odctl/compose-mlops.yml`, where an edit can change it.

## Receive a Webhook

The model registry can send a webhook on six events: a registered model or a model version created, a model version tag set or deleted, and a model version alias created or deleted. The `mlflow` service sets `MLFLOW_WEBHOOK_ALLOWED_SCHEMES=http,https` and `MLFLOW_WEBHOOK_ALLOW_PRIVATE_IPS=true`, so a webhook can reach a receiver on the `odctl` network, where every address is private. It also sets `MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY`, the key that encrypts each webhook's secret in the `mlflow` database. Both of the server's workers read the same key, so either worker can sign a delivery. The key is fixed in `compose-mlops.yml`, like odctl's other local passwords, so the stored secrets stay readable across restarts. To use your own, set `MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY` in the shell or in `.odctl/.env` before `odctl up mlflow`. It must be a Fernet key, 32 bytes in URL-safe base64, and a secret stored with one key cannot be read with another.

Save this receiver as `webhook_receiver.py`. It checks each delivery's signature with the webhook's secret and prints the event:

```python title="docs/snippets/mlflow/webhook_receiver.py"
"""Receives MLflow webhooks on port 8000 and checks each signature.

MLflow signs "<delivery id>.<timestamp>.<body>" with HMAC-SHA256 and the
webhook's secret, and sends it as "v1,<base64>" in X-MLflow-Signature.
"""

import base64
import hashlib
import hmac
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

SECRET = os.environ["WEBHOOK_SECRET"].encode()


class Receiver(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        signed = (
            f"{self.headers.get('X-MLflow-Delivery-Id', '')}."
            f"{self.headers.get('X-MLflow-Timestamp', '')}.".encode()
            + body
        )
        digest = hmac.new(SECRET, signed, hashlib.sha256).digest()
        expected = "v1," + base64.b64encode(digest).decode()
        if not hmac.compare_digest(expected, self.headers.get("X-MLflow-Signature", "")):
            # Answer before reading the body, which an unsigned request may not hold as JSON.
            print("signature BAD")
            self.send_response(401)
            self.end_headers()
            return
        event = json.loads(body)
        print(f"{event['entity']}.{event['action']} signature ok")
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):
        pass


HTTPServer(("0.0.0.0", 8000), Receiver).serve_forever()
```

Run it on the `odctl` network, in the folder that holds the file:

```bash title="docs/snippets/mlflow/commands.sh:webhook-receiver"
docker run -d --name webhook-receiver --network odctl \
  -e WEBHOOK_SECRET=odctl-webhook-secret \
  -v "$PWD/webhook_receiver.py:/receiver.py:ro" \
  python:3.12-slim python -u /receiver.py
```

Then register a webhook for all six events and cause each of them once:

```python title="docs/snippets/mlflow/steps.py:webhook"
import mlflow, numpy as np, xgboost as xgb
from mlflow import MlflowClient

mlflow.set_tracking_uri("http://127.0.0.1:5004")
client = MlflowClient()
client.create_webhook(
    name="odctl-receiver",
    url="http://webhook-receiver:8000/",
    events=[
        "registered_model.created",
        "model_version.created",
        "model_version_tag.set",
        "model_version_tag.deleted",
        "model_version_alias.created",
        "model_version_alias.deleted",
    ],
    secret="odctl-webhook-secret",
)

mlflow.set_experiment("webhook-demo")
X, y = np.array([[0.0], [1.0], [2.0], [3.0]]), np.array([0, 0, 1, 1])
with mlflow.start_run():
    model = xgb.XGBClassifier(n_estimators=5, max_depth=2).fit(X, y)
    info = mlflow.xgboost.log_model(model, name="model", registered_model_name="webhook-demo")
version = str(info.registered_model_version)
client.set_model_version_tag("webhook-demo", version, "stage", "test")
client.delete_model_version_tag("webhook-demo", version, "stage")
client.set_registered_model_alias("webhook-demo", "champion", version)
client.delete_registered_model_alias("webhook-demo", "champion")
```

The receiver's log has one line per event, each with `signature ok`:

```bash title="docs/snippets/mlflow/commands.sh:webhook-logs"
docker logs webhook-receiver
```

MLflow sends each delivery from a background thread, so a line can appear a second after the call that caused it. Each server worker also keeps the list of webhooks for an event for 60 seconds (`MLFLOW_WEBHOOK_CACHE_TTL`), so a webhook created within a minute of an earlier event of the same kind can miss events until that list expires.

Delete the webhook, so that later registry events are not sent to a receiver that is gone, and the model `webhook-demo`, so that a second run causes `registered_model.created` again. A worker can keep the deleted webhook in its list for up to 60 seconds, so an event in that time can still be sent to the receiver. Then remove the receiver:

```python title="docs/snippets/mlflow/steps.py:webhook-delete"
from mlflow import MlflowClient

client = MlflowClient("http://127.0.0.1:5004")
# Every page is read before any delete, because a delete shifts later pages.
ids, page_token = [], None
while True:
    page = client.list_webhooks(page_token=page_token)
    ids += [w.webhook_id for w in page if w.name == "odctl-receiver"]
    page_token = page.token
    if not page_token:
        break
for webhook_id in ids:
    client.delete_webhook(webhook_id)
if client.search_registered_models("name='webhook-demo'"):
    client.delete_registered_model("webhook-demo")
```

```bash title="docs/snippets/mlflow/commands.sh:webhook-stop"
docker rm -f webhook-receiver
```

A webhook created before 1.12.0 has a secret encrypted with a key that no longer exists: delete it and create it again.

## Use the AI Gateway

The AI Gateway in the `mlflow` server sends requests to model providers through endpoints that you create.

### Share a Budget Across Workers

A budget policy sets an amount the gateway may spend in a time window. With the action `REJECT`, the gateway refuses calls once the spend passes it; with `ALERT`, which the example below uses, it only sends a webhook. The spend counts only the calls to endpoints with usage tracking on (`usage_tracking=True` when the endpoint is created), because MLflow computes each call's cost from its trace (`mlflow/gateway/budget.py` and `tracing_utils.py` at v3.18.0). The `mlflow` service keeps the spend in Valkey (`MLFLOW_GATEWAY_BUDGET_REDIS_URL`), so the server's two workers count against one budget, and `odctl up mlflow` starts `valkey` with it. Every gateway call reads the budget, so while Valkey is down every gateway call fails. Valkey also holds the list of policies and each policy, so a new policy applies in both workers at once. Each worker also keeps its own copy of the policies it has loaded, and reloads that copy every 600 seconds (`MLFLOW_GATEWAY_BUDGET_REFRESH_INTERVAL` in `mlflow/environment_variables.py`; `_policy_cache` in `mlflow/gateway/budget_tracker/redis.py`, both at v3.18.0). A changed policy, such as `ALERT` changed to `REJECT`, therefore applies at once in the worker that took the change, and can take up to ten minutes in the other.

This creates a policy of 10 USD a day and lists the current windows. MLflow 3.18.0 has no public client method for the gateway, so the code uses the tracking store, as MLflow's own assistant does:

```python title="docs/snippets/mlflow/steps.py:budget"
import mlflow, requests
from mlflow.entities.gateway_budget_policy import (
    BudgetAction,
    BudgetDuration,
    BudgetDurationUnit,
    BudgetTargetScope,
    BudgetUnit,
)
from mlflow.tracking._tracking_service.utils import _get_store

mlflow.set_tracking_uri("http://127.0.0.1:5004")
policy = _get_store().create_budget_policy(
    budget_unit=BudgetUnit.USD,
    budget_amount=10.0,
    duration=BudgetDuration(unit=BudgetDurationUnit.DAYS, value=1),
    target_scope=BudgetTargetScope.GLOBAL,
    budget_action=BudgetAction.ALERT,
)
print(policy.budget_policy_id)
# The policy list is in Valkey, so either worker lists the new policy at once.
windows = requests.get(
    "http://127.0.0.1:5004/api/3.0/mlflow/gateway/budgets/windows", timeout=10
).json()
print(windows)
```

It prints the policy ID, then a window for it whose `current_spend` is 0, or the cost of the tracked gateway calls already made in the window, which MLflow adds from their traces (`maybe_refresh_budget_policies` in `mlflow/gateway/budget.py`). The window lives in Valkey, under keys that start with `mlflow:budget:`:

```bash title="docs/snippets/mlflow/commands.sh:budget-keys"
docker exec valkey valkey-cli --no-auth-warning -u redis://user:password@localhost:6379 \
  --scan --pattern 'mlflow:budget:*'
```

### Call a Model on the Host

The gateway refuses a provider address on `http` or on a private address by default. The `mlflow` service sets `MLFLOW_GATEWAY_API_BASE_ALLOWED_SCHEMES=http,https` and `MLFLOW_GATEWAY_API_BASE_ALLOW_PRIVATE_IPS=true`, so an endpoint can call a model server on your machine at `LLM_BASE_URL`, such as Ollama at `http://host.docker.internal:11434/v1`. [Host Model Access](local-models.md) says how to make the server reachable from the containers on each platform.

This creates a secret, a model definition and an endpoint named `host-llm` for the model in `LLM_MODEL`, then sends one chat request through the endpoint. The script runs on your machine, which does not read `.odctl/.env`, so export `LLM_BASE_URL` and `LLM_MODEL` with the values you set there before you run it. `LLM_MODEL` has no default; an unset `LLM_BASE_URL` means Ollama on the host:

```python title="docs/snippets/mlflow/steps.py:gateway-host"
import os

import mlflow, requests
from mlflow.entities.gateway_endpoint import (
    GatewayEndpointModelConfig,
    GatewayModelLinkageType,
)
from mlflow.tracking._tracking_service.utils import _get_store

mlflow.set_tracking_uri("http://127.0.0.1:5004")
# The address the mlflow container calls, as LLM_BASE_URL in .odctl/.env sets it;
# empty means Ollama on the host.
api_base = os.environ.get("LLM_BASE_URL") or "http://host.docker.internal:11434/v1"
# The model, as LLM_MODEL in .odctl/.env sets it. It has no default.
model = os.environ["LLM_MODEL"]
store = _get_store()
secret = store.create_gateway_secret(
    secret_name="host-llm",
    secret_value={"api_key": "unused"},
    provider="openai",
    auth_config={"api_base": api_base},
)
definition = store.create_gateway_model_definition(
    name="host-llm",
    secret_id=secret.secret_id,
    provider="openai",
    model_name=model,
)
store.create_gateway_endpoint(
    name="host-llm",
    model_configs=[
        GatewayEndpointModelConfig(
            model_definition_id=definition.model_definition_id,
            linkage_type=GatewayModelLinkageType.PRIMARY,
        )
    ],
)
reply = requests.post(
    "http://127.0.0.1:5004/gateway/mlflow/v1/chat/completions",
    json={"model": "host-llm", "messages": [{"role": "user", "content": "Say hello."}]},
    timeout=120,
).json()
print(reply["choices"][0]["message"]["content"])
```

It prints the model's reply. The names are unique, so a second run fails at `create_gateway_secret`; delete the endpoint, the model definition and the secret in the UI's AI Gateway page first. For another model, change `model_name`. Ollama ignores the API key, so the secret holds a placeholder.

## From Another Container

Inside the [`odctl` network](../how-it-works.md#how-you-reach-a-service), set the tracking URI to `http://mlflow:5000` and score at `http://mlflow-serve:5003/invocations`. Airflow tasks use these addresses too. Extra Python packages for both MLflow containers go in `_MLOPS_PIP_DEPS` in `.odctl/.env`, followed by `odctl recreate mlflow`. [How It Works](../how-it-works.md#examples) says when those packages are installed again.

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace, in an environment with the MLflow and XGBoost versions named above installed. It logs a run, registers `demo-model`, serves it with `MODEL_URI` set in the shell and scores two rows:

```bash title="docs/snippets/mlflow/example.sh"
#!/usr/bin/env bash
# Starts mlflow, logs a run with an artifact, registers an XGBoost model with
# the alias champion, serves it with mlflow-serve and scores two rows. Run it
# in the folder that holds your .odctl workspace, in an environment with the
# MLflow and XGBoost versions that the guide names.
set -euo pipefail

odctl up mlflow

python - <<'PY'
import pathlib
import mlflow, numpy as np, xgboost as xgb
from mlflow import MlflowClient

mlflow.set_tracking_uri("http://127.0.0.1:5004")

mlflow.set_experiment("demo")
p = pathlib.Path("notes.txt")
p.write_text("hello")
with mlflow.start_run() as run:
    mlflow.log_param("k", "v")
    mlflow.log_metric("m", 1.0)
    mlflow.log_artifact(str(p))
print(mlflow.get_run(run.info.run_id).info.artifact_uri)

mlflow.set_experiment("demo-model")
X, y = np.array([[0.0], [1.0], [2.0], [3.0]]), np.array([0, 0, 1, 1])
with mlflow.start_run():
    model = xgb.XGBClassifier(n_estimators=5, max_depth=2).fit(X, y)
    mlflow.xgboost.log_model(model, name="model", registered_model_name="demo-model")
client = MlflowClient()
version = max(int(mv.version) for mv in client.search_model_versions("name='demo-model'"))
client.set_registered_model_alias("demo-model", "champion", version)
PY

# Serve the champion: set MODEL_URI in the shell and replace the containers.
MODEL_URI="models:/demo-model@champion" odctl recreate mlflow
curl -s -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
echo
```

It prints the artifact URI, `Created version` with the new version number, the recreate messages and `{"predictions": [0, 0]}`.

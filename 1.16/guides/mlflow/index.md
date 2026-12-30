# MLflow

The `mlflow` profile runs two containers. `mlflow` is the tracking server and model registry, with runs on PostgreSQL and artifacts on SeaweedFS under `s3://mlflow`. `mlflow-serve` scores a registered model over HTTP.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md). One section, [Serve a Model That Reads Online Features](#serve-a-model-that-reads-online-features), also needs [Feast Refresh](https://jaehyeon.me/odctl/latest/guides/feast-refresh/#push-features). [MLflow Webhooks](https://jaehyeon.me/odctl/latest/guides/mlflow-webhooks/index.md) and [MLflow AI Gateway](https://jaehyeon.me/odctl/latest/guides/mlflow-gateway/index.md) build on this guide.

The MLflow client logs runs and models to the tracking server, and `mlflow-serve` loads a registered model from it:

Start the profile:

```bash
odctl up mlflow
```

| Endpoint                                | Address                                |
| --------------------------------------- | -------------------------------------- |
| Tracking UI and API from the host       | `http://127.0.0.1:5004`                |
| Tracking API inside the `odctl` network | `http://mlflow:5000`                   |
| Model server from the host              | `http://127.0.0.1:5003/invocations`    |
| Model server inside the `odctl` network | `http://mlflow-serve:5003/invocations` |

Install the client in your Python environment. The server runs MLflow 3.18.0 and the model server has XGBoost 3.2, so the command pins the same versions:

```bash
pip install "mlflow==3.18.0" "xgboost~=3.2.0"
```

PostgreSQL keeps the `mlflow` database across `odctl recreate` ([Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives)), and a server refuses a database whose schema an older MLflow created. So the `mlflow` command in `.odctl/compose-mlops.yml` runs `mlflow db upgrade` before the server on every start. The upgrade creates the tables on an empty database, upgrades an older one and leaves a current one unchanged. It adds about a second to each start.

The server also runs MLflow's AI Gateway and automatic evaluation, whose judges run in the server's job workers. The `mlflow` service sets `MLFLOW_GATEWAY_URI=http://127.0.0.1:5000`, so a judge with a `gateway:/` model reaches the gateway at an address that `--allowed-hosts` accepts.

______________________________________________________________________

## Log a Run with an Artifact

This logs a run with a parameter, a metric and a small file as an artifact, then prints where the artifacts are stored and the run's artifact list:

```python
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

______________________________________________________________________

## Register a Model

This trains a small XGBoost classifier, registers it as `demo-model` and points the alias `champion` at the latest version:

```python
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

The run prints `Created version '1' of model 'demo-model'`.

The registry lists each version, with the `champion` alias on the latest:

______________________________________________________________________

## Serve the Model

`mlflow-serve` starts with the profile and waits idle while `MODEL_URI` is empty. Set `MODEL_URI` in the shell, as [How It Works](https://jaehyeon.me/odctl/latest/how-it-works/#with-and-without-odctl-init) shows for `TAG`, and replace the containers with `odctl recreate mlflow`, so `mlflow-serve` starts with the value. Then score two rows:

```bash
MODEL_URI="models:/demo-model@champion" odctl recreate mlflow
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
```

The response is `{"predictions": [0, 0]}`, one prediction per input row. The second row was trained as class 1, and the model still answers 0: with four training rows, XGBoost's default `min_child_weight` stops every split. [Move the Alias to a New Version](#move-the-alias-to-a-new-version) registers a version that splits. Check that the body holds `predictions`: a scoring failure answers 400 with the error in the body, and `curl` without `--fail` still exits 0. `http://127.0.0.1:5003/ping` answers once the model is loaded.

With or without a workspace, a `MODEL_URI` in the shell reaches `mlflow-serve`. A `MODEL_URI` line in `.odctl/.env` does the same, and a shell value overrides it. A container takes the value when it is created, so give it again to a later `odctl up mlflow` or `odctl recreate mlflow`, either of which can recreate `mlflow-serve`.

### Install a Package the Model Imports

`_MLOPS_PIP_DEPS` in `.odctl/.env` installs extra Python packages in the `mlflow` and `mlflow-serve` containers, for example a library that a served model needs to load:

```bash
sed -i.bak 's/^_MLOPS_PIP_DEPS=.*/_MLOPS_PIP_DEPS="tabulate==0.9.0"/' .odctl/.env
odctl recreate mlflow
docker exec mlflow-serve python -c "import tabulate; print(tabulate.__version__)"
```

The last command prints `0.9.0`. If you set `MODEL_URI` in the shell to serve a model, put it in front of this `odctl recreate mlflow` too. Without it, `mlflow-serve` waits idle again. [Install Extra Python Packages](https://jaehyeon.me/odctl/latest/guides/customise/#install-extra-python-packages) says when the packages are installed again.

### Move the Alias to a New Version

`mlflow-serve` resolves `MODEL_URI` once, when its container starts. A new version registered behind an unchanged alias such as `champion` is not served until you run `odctl restart mlflow`. Nothing reports an error in the meantime, and the predictions stay those of the old version. To name the new version in the value, use a version URI such as `models:/demo-model/2` and run `odctl recreate mlflow` with it.

Run the code from [Register a Model](#register-a-model) again with `min_child_weight=0` added to `XGBClassifier`. The trees then split, so the new version predicts differently. It registers version 2 and moves `champion` to it. Then restart the containers and score again:

```bash
odctl restart mlflow
# The server answers nothing while the model loads.
until curl -fs http://127.0.0.1:5003/ping >/dev/null; do sleep 2; done
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
```

The predictions now come from version 2: `{"predictions": [0, 1]}` instead of `[0, 0]`.

______________________________________________________________________

## Load a Model from Your Machine

Downloads go through the tracking server, as uploads do, so `mlflow.artifacts.download_artifacts` and a `load_model` call such as `mlflow.sklearn.load_model` work from your machine with no setting:

```python
import os

import mlflow

mlflow.set_tracking_uri("http://127.0.0.1:5004")
path = mlflow.artifacts.download_artifacts("models:/demo-model@champion")
print(sorted(os.listdir(path)))
```

The output is a listing of the model files that includes `MLmodel`.

______________________________________________________________________

## Serve a Model That Reads Online Features

The MLflow image has no Feast client. A model can still read online features from `feast-serve` over HTTP, with an `mlflow.pyfunc.PythonModel` whose `predict` method sends the request. This one reads `conv_rate` of the `driver_pushed` feature view and scores a driver 1 when it is above 0.5. Apply the push definitions as [Push Features](https://jaehyeon.me/odctl/latest/guides/feast-refresh/#push-features) shows, then run [From Flink SQL](https://jaehyeon.me/odctl/latest/guides/feast-refresh/#from-flink-sql), so the online store holds `conv_rate` 0.9 for driver 1001, then save the model class as `driver_score.py`:

```python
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

```python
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

```bash
MODEL_URI="models:/driver-score@champion" odctl recreate mlflow
```

Then score the driver:

```bash
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' \
  -d '{"dataframe_split": {"columns": ["driver_id"], "data": [[1001]]}}'
```

The reply is `{"predictions": [1]}`. Right after `apply`, `feast-serve` may not know the feature view yet (see [Over HTTP](https://jaehyeon.me/odctl/latest/guides/feast-refresh/#over-http)), and the reply is an error. Run the command again after a minute. The model costs one HTTP request to `feast-serve` for each prediction request, and `mlflow-serve` keeps its 1,500 MB memory limit, which a model with large libraries can reach. The limit is set today by `mem_limit` in the `mlflow-serve` service of `.odctl/compose-mlops.yml`, where an edit can change it.

______________________________________________________________________

## Connect an AI Assistant

MLflow has an MCP server that runs on your machine and connects to the tracking server. Its tools search and read experiments, runs and traces, and some change or delete them. MLflow marks it as experimental. This adds it to Claude Code, which starts it with [uv](https://docs.astral.sh/uv/) when it needs it:

```bash
claude mcp add mlflow -e MLFLOW_TRACKING_URI=http://127.0.0.1:5004 -- \
  uv run --no-project --python 3.12 --with "mlflow[mcp]==3.18.0" mlflow mcp run
```

The first start downloads MLflow, which can take longer than the assistant waits. Run the part from `uv` once in a terminal first, and stop it with Ctrl+C when it waits for input. [APIs, CLIs and MCP](https://jaehyeon.me/odctl/latest/ai/service-access/index.md) lists every service's.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), set the tracking URI to `http://mlflow:5000` and score at `http://mlflow-serve:5003/invocations`. Airflow tasks use these addresses too.

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace, in an environment with the MLflow and XGBoost versions named above installed. It logs a run, registers `demo-model`, serves it with `MODEL_URI` set in the shell and scores two rows:

```bash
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

______________________________________________________________________

## Clean Up

```bash
odctl down mlflow
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

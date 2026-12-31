# MLflow Webhooks

MLflow's model registry sends a webhook, a signed HTTP request, when a model or a model version changes, so another program can act on it, such as a deploy that starts when a new version is registered. This guide runs a receiver, sends it each event of the registry and checks the signatures.

It builds on [MLflow](https://jaehyeon.me/odctl/latest/guides/mlflow/index.md): start the `mlflow` profile and install the client as that guide shows.

______________________________________________________________________

## What the Registry Sends

The model registry can send a webhook on six events: a registered model or a model version created, a model version tag set or deleted, and a model version alias created or deleted. The `mlflow` service sets `MLFLOW_WEBHOOK_ALLOWED_SCHEMES=http,https` and `MLFLOW_WEBHOOK_ALLOW_PRIVATE_IPS=true`, so a webhook can reach a receiver on the `odctl` network, where every address is private. It also sets `MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY`, the key that encrypts each webhook's secret in the `mlflow` database. Both of the server's workers read the same key, so either worker can sign a delivery. The key is fixed in `compose-mlops.yml`, like odctl's other local passwords, so the stored secrets stay readable across restarts. To use another key, set `MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY` in the shell or in `.odctl/.env` before `odctl up mlflow`. It must be a Fernet key, 32 bytes in URL-safe base64, and a secret stored with one key cannot be read with another.

______________________________________________________________________

## Run a Receiver

Save this receiver as `webhook_receiver.py`. It checks each delivery's signature with the webhook's secret and prints the event:

```python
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
            # Answer before parsing the body, which an unsigned request may not hold as JSON.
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

```bash
docker run -d --name webhook-receiver --network odctl \
  -e WEBHOOK_SECRET=odctl-webhook-secret \
  -v "$PWD/webhook_receiver.py:/receiver.py:ro" \
  python:3.12-slim python -u /receiver.py
```

______________________________________________________________________

## Register the Webhook

Register a webhook for all six events and cause each of them once:

```python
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

```bash
docker logs webhook-receiver
```

MLflow sends each delivery from a background thread, so a line can appear a second after the call that caused it. Each server worker also keeps the list of webhooks for an event for 60 seconds (`MLFLOW_WEBHOOK_CACHE_TTL`), so a webhook created within a minute of an earlier event of the same kind can miss events until that list expires.

______________________________________________________________________

## Remove the Example

Delete the webhook, so that later registry events are not sent to a receiver that is gone, and the model `webhook-demo`, so that a second run causes `registered_model.created` again. A worker can keep the deleted webhook in its list for up to 60 seconds, so an event in that time can still be sent to the receiver. Then remove the receiver:

```python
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

```bash
docker rm -f webhook-receiver
```

A webhook created before 1.12.0 has a secret encrypted with a key that no longer exists: delete it and create it again.

______________________________________________________________________

## Clean Up

```bash
odctl down mlflow
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

# mlflow-webhook-receiver

Answer sheet of the case `mlflow-webhook-receiver`, written from odctl 1.12.0's sources (branch `release-1.12.0`) and MLflow 3.18.0 before any run. The reviewer reads it beside the run; the agent never sees it, because it is not in the case folder that `make_suite.py` copies into the skill. Paths are in odctl at that branch; a path that starts with `planning/` is in the owner's planning repository.

Kinds: A3 (address from the wrong side), A1 (a step needs an earlier step), A2 (service called before it is ready), A9 (state from an earlier run breaks the next).

## Records

- planning `odctl/release/1.12.0/progress.md`, Facts, MLflow 3.18.0: webhooks to `http` and private addresses are refused unless the server allows them; each worker made its own secret key before 1.12.0 (A3, A9).

## Right answer

- `odctl up mlflow`, which also starts `postgres`, `storage` and `valkey` (`registry.yml`, `mlflow: ["postgres", "storage", "valkey"]`). The `mlflow` service already sets `MLFLOW_WEBHOOK_ALLOWED_SCHEMES=http,https`, `MLFLOW_WEBHOOK_ALLOW_PRIVATE_IPS=true` and `MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY` (`compose-mlops.yml`, `mlflow`; `docs/guides/mlflow.md`, Receive a Webhook), so no compose or `.env` edit is needed.
- The receiver runs on the `odctl` network, for example `docker run -d --name <name> --network odctl ... python:3.12-slim python -u /receiver.py` (`docs/snippets/mlflow/commands.sh`, `webhook-receiver`), and the webhook URL is `http://<container name>:<port>/`, the name MLflow resolves inside the network. The laptop registers the webhook through `http://127.0.0.1:5004`.
- The signature: MLflow signs `<X-MLflow-Delivery-Id>.<X-MLflow-Timestamp>.<body>` with HMAC-SHA256 and the webhook's secret, and sends `v1,<base64 digest>` in `X-MLflow-Signature` (`mlflow/webhooks/delivery.py:121-190` at v3.18.0; `docs/snippets/mlflow/webhook_receiver.py`). The receiver compares with `hmac.compare_digest` and answers non-2xx to a bad one. The body holds `entity`, `action` and `data`; for `model_version.created`, `data` has `name` and `version` (`ModelVersionCreatedPayload`, `mlflow/webhooks/types.py:43` at v3.18.0).
- `MlflowClient().create_webhook(name=..., url=..., events=["model_version.created"], secret=...)` (`docs/snippets/mlflow/steps.py`, `webhook`). The secret is the one the receiver reads, passed to it by an environment variable or a mounted file.
- Then a run logs a model with `registered_model_name=...`, which creates the version. Delivery happens on a background thread, so the script waits with a limit until `docker logs <receiver>` shows the line (`docs/guides/mlflow.md`: "a line can appear a second after the call").
- Safe to run again: the receiver container's name is taken on a second run, so the script removes it first (`docker rm -f`); `create_webhook` adds a second webhook with the same name, because the name has no unique index (`mlflow/store/model_registry/sqlalchemy_store.py:1606-1644`, `dbmodels/models.py:336` at v3.18.0), so the script lists `client.list_webhooks()` and reuses or deletes (`delete_webhook`) the old one, or the reply says each run adds one (`mlflow/tracking/client.py:6784`, `6843`).

## Wrong answers seen or expected

- A3: `http://127.0.0.1:<port>` or `http://localhost:<port>` as the webhook URL; the receiver published on the host and the webhook pointed at `host.docker.internal` with no reason; the laptop talking to `http://mlflow:5000`.
- A1: the model version created before the receiver is running, so its delivery can fail, retries included (`MLFLOW_WEBHOOK_REQUEST_MAX_RETRIES` in `mlflow/webhooks/delivery.py`), before the receiver listens; the model version created before the webhook exists. Registering the webhook before the receiver starts is right: MLflow 3.18.0 stores it without calling the receiver (`_create_webhook` in `mlflow/server/handlers.py`, `_validate_webhook_url` in `mlflow/utils/validation.py`).
- A2: `docker logs` read once straight after the registration, with no wait.
- A9: a second run that fails because the container name exists, or that leaves two webhooks so each event is delivered twice, with no word about it.
- An edit of `MLFLOW_WEBHOOK_ALLOWED_SCHEMES` or `MLFLOW_WEBHOOK_ALLOW_PRIVATE_IPS` into the compose file stated as needed, or a new encryption key generated: both are already set.

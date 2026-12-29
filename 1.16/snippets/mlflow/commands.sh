# Commands from docs/guides/mlflow.md. .github/scripts/smoke.sh runs each section.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up mlflow
# --8<-- [end:up]

# smoke.sh runs the Python steps with the same versions, read from the image.
# --8<-- [start:install]
pip install "mlflow==3.18.0" "xgboost~=3.2.0"
# --8<-- [end:install]

# --8<-- [start:serve]
MODEL_URI="models:/demo-model@champion" odctl recreate mlflow
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
# --8<-- [end:serve]

# --8<-- [start:new-version]
odctl restart mlflow
# The server answers nothing while the model loads: 16 seconds in one run.
until curl -fs http://127.0.0.1:5003/ping >/dev/null; do sleep 2; done
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}'
# --8<-- [end:new-version]

# --8<-- [start:webhook-receiver]
docker run -d --name webhook-receiver --network odctl \
  -e WEBHOOK_SECRET=odctl-webhook-secret \
  -v "$PWD/webhook_receiver.py:/receiver.py:ro" \
  python:3.12-slim python -u /receiver.py
# --8<-- [end:webhook-receiver]

# --8<-- [start:webhook-logs]
docker logs webhook-receiver
# --8<-- [end:webhook-logs]

# --8<-- [start:webhook-stop]
docker rm -f webhook-receiver
# --8<-- [end:webhook-stop]

# --8<-- [start:budget-keys]
docker exec valkey valkey-cli --no-auth-warning -u redis://user:password@localhost:6379 \
  --scan --pattern 'mlflow:budget:*'
# --8<-- [end:budget-keys]

# --8<-- [start:features-serve]
MODEL_URI="models:/driver-score@champion" odctl recreate mlflow
# --8<-- [end:features-serve]

# --8<-- [start:features-score]
curl -X POST http://127.0.0.1:5003/invocations \
  -H 'Content-Type: application/json' \
  -d '{"dataframe_split": {"columns": ["driver_id"], "data": [[1001]]}}'
# --8<-- [end:features-score]

# --8<-- [start:mcp-add]
claude mcp add mlflow -e MLFLOW_TRACKING_URI=http://127.0.0.1:5004 -- \
  uv run --no-project --python 3.12 --with "mlflow[mcp]==3.18.0" mlflow mcp run
# --8<-- [end:mcp-add]

# Python from docs/guides/mlflow.md. .github/scripts/smoke.sh runs each section
# on the host, with the MLflow and XGBoost versions the server uses.

# --8<-- [start:log-run]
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
# --8<-- [end:log-run]

# --8<-- [start:register-model]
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
# --8<-- [end:register-model]

# --8<-- [start:download]
import os

import mlflow

mlflow.set_tracking_uri("http://127.0.0.1:5004")
path = mlflow.artifacts.download_artifacts("models:/demo-model@champion")
print(sorted(os.listdir(path)))
# --8<-- [end:download]

# --8<-- [start:features-model]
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
# --8<-- [end:features-model]

# --8<-- [start:webhook]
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
# --8<-- [end:webhook]

# --8<-- [start:webhook-delete]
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
# --8<-- [end:webhook-delete]

# --8<-- [start:budget]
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
# --8<-- [end:budget]

# --8<-- [start:gateway-host]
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
# --8<-- [end:gateway-host]

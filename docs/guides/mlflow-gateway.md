# MLflow's AI Gateway

The AI Gateway in the `mlflow` server sends requests to model providers through endpoints that you create, so an application needs neither the provider's address nor its key. This guide sets a budget for it and calls a model on your machine through it.

It builds on [MLflow Tracking and Model Serving](mlflow.md): start the `mlflow` profile and install the client as that guide shows.

## Share a Budget Across Workers

A budget policy sets an amount the gateway may spend in a time window. With the action `REJECT`, the gateway refuses calls once the spend passes it; with `ALERT`, which the example below uses, it only sends a webhook. The spend counts only the calls to endpoints with usage tracking on (`usage_tracking=True` when the endpoint is created), because MLflow computes each call's cost from its trace (`mlflow/gateway/budget.py` and `tracing_utils.py` at v3.18.0). A call to a model whose price MLflow does not know, such as most models on your machine, adds nothing to the spend, so a budget never stops it. The `mlflow` service keeps the spend in Valkey (`MLFLOW_GATEWAY_BUDGET_REDIS_URL`), so the server's two workers count against one budget, and `odctl up mlflow` starts `valkey` with it. Every gateway call reads the budget, so while Valkey is down every gateway call fails. Valkey also holds the list of policies and each policy, so a new policy applies in both workers at once. Each worker also keeps its own copy of the policies it has loaded, and reloads that copy every 600 seconds (`MLFLOW_GATEWAY_BUDGET_REFRESH_INTERVAL` in `mlflow/environment_variables.py`; `_policy_cache` in `mlflow/gateway/budget_tracker/redis.py`, both at v3.18.0). A changed policy, such as `ALERT` changed to `REJECT`, therefore applies at once in the worker that took the change, and can take up to ten minutes in the other.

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

## Call a Model on the Host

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

## Clean Up

```bash
odctl down mlflow
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

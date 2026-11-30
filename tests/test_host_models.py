"""Services that call a model server on the host get its address and the marker.

Each service that runs user code or calls a model gets `LLM_BASE_URL` and the
marker `x-odctl-host-gateway: true`, which makes odctl add
`host.docker.internal:host-gateway` to it when ODCTL_HOST_GATEWAY is true. No other
service carries the marker. Nothing here needs Docker.
"""

import yaml

from odctl.config import get_internal_resources_dir

RESOURCES = get_internal_resources_dir()
DEFAULT = "${LLM_BASE_URL:-http://host.docker.internal:11434/v1}"

# The services that call a model server on the host, by compose file.
CALLERS = {
    "compose-orch.yml": {"airflow"},
    "compose-spark.yml": {
        "spark-master",
        "spark-worker-1",
        "spark-worker-2",
        "spark-worker-3",
    },
    "compose-flink.yml": {
        "jobmanager",
        "taskmanager-a",
        "taskmanager-b",
        "taskmanager-c",
    },
    "compose-mlops.yml": {"mlflow", "mlflow-serve"},
    "compose-aieng.yml": {"langfuse-web", "langfuse-worker"},
    "compose-analytics.yml": {"trino", "metabase"},
}


def _services(compose_file):
    return yaml.safe_load((RESOURCES / compose_file).read_text())["services"]


def test_each_caller_gets_the_model_server_address_and_the_marker():
    for compose_file, names in CALLERS.items():
        services = _services(compose_file)
        for name in names:
            service = services[name]
            assert service.get("x-odctl-host-gateway") is True, name
            assert service["environment"]["LLM_BASE_URL"] == DEFAULT, name
            # Metabase picks its model in its own settings.
            if name != "metabase":
                assert (
                    service["environment"]["LLM_MODEL"] == "${LLM_MODEL:-llama3.2}"
                ), name


def test_no_other_service_carries_the_marker():
    for path in sorted(RESOURCES.glob("compose-*.yml")):
        services = yaml.safe_load(path.read_text()).get("services") or {}
        marked = {n for n, s in services.items() if "x-odctl-host-gateway" in s}
        assert marked == CALLERS.get(path.name, set()), path.name


def test_langfuse_accepts_a_connection_to_the_host():
    """Langfuse refuses an LLM connection whose base URL is a private address
    unless the host is listed (packages/shared/src/server/llm/baseUrlValidation.ts,
    v4.72.0)."""
    for name in ("langfuse-web", "langfuse-worker"):
        env = _services("compose-aieng.yml")[name]["environment"]
        assert (
            env["LANGFUSE_LLM_CONNECTION_WHITELISTED_HOST"]
            == "${LANGFUSE_LLM_CONNECTION_WHITELISTED_HOST:-host.docker.internal}"
        )


def test_trino_calls_the_server_through_its_ai_catalog():
    """Trino appends /v1/chat/completions to `ai.openai.endpoint`
    (OpenAiClient.java, tag 484), so the start-up strips /v1 from LLM_BASE_URL.
    Without a function rule, file-based access control runs only system.builtin."""
    catalog = (RESOURCES / "trino" / "catalog" / "ai.properties").read_text()
    lines = {line for line in catalog.splitlines() if not line.startswith("#")}
    assert "connector.name=ai" in lines
    assert "ai.provider=openai" in lines
    assert "ai.model=${ENV:LLM_MODEL}" in lines
    assert "ai.openai.endpoint=${ENV:LLM_ENDPOINT}" in lines
    command = _services("compose-analytics.yml")["trino"]["command"]
    assert command[:2] == ["sh", "-c"]
    assert 'export LLM_ENDPOINT="$${base%/v1}"' in command[2]
    assert command[2].endswith(
        "exec /usr/lib/trino/bin/launcher run --etc-dir /etc/trino"
    )
    rules = yaml.safe_load((RESOURCES / "trino" / "rules.json").read_text())
    rule = {"catalog": "ai", "schema": "ai", "privileges": ["EXECUTE"]}
    assert rule in rules["functions"]


def test_metabase_gets_a_vllm_connection_it_may_reach():
    """Metabase reaches an LLM only on public addresses unless
    MB_LLM_ALLOWED_NETWORKS says otherwise, and OrbStack's host address
    0.250.250.254 is neither public nor private in metabase.util.http (v0.64.3.5)."""
    env = _services("compose-analytics.yml")["metabase"]["environment"]
    assert env["MB_LLM_VLLM_API_BASE_URL"] == DEFAULT
    assert env["MB_LLM_ALLOWED_NETWORKS"] == "allow-all"


def test_the_e2e_tests_run_with_the_host_gateway_and_the_stub_port():
    """On the Linux runner, Docker Engine resolves host.docker.internal only with
    the flag on, and smoke.sh starts its stub at the port LLM_BASE_URL names."""
    repo = RESOURCES.parents[2]
    workflow = yaml.safe_load(
        (repo / ".github" / "workflows" / "e2e-test.yml").read_text()
    )
    env = workflow["jobs"]["e2e"]["env"]
    assert env["ODCTL_HOST_GATEWAY"] == "true"
    assert env["LLM_BASE_URL"] == "http://host.docker.internal:18434/v1"

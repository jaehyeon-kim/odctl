"""The Feast services sync their feature repository from s3://feast/repo.

With nothing there they use the repository bundled with odctl, so the profile
starts before any definitions exist. Nothing here needs Docker.
"""

import re

import yaml

from odctl.config import get_internal_resources_dir


def _compose(name):
    return yaml.safe_load((get_internal_resources_dir() / name).read_text())


FEAST_SERVICES = {
    "feast-ui": ("ui", "./feast"),
    "feast-serve": ("serve", "./feast"),
    "feast-vector": ("serve", "./feast-vector"),
    "feast-registry": ("serve_registry", "./feast"),
}


def test_feast_services_sync_the_repository_from_s3():
    services = _compose("compose-mlops.yml")["services"]
    for name, (verb, bundled) in FEAST_SERVICES.items():
        service = services[name]
        command = service["command"]
        assert command[:2] == ["python", "-c"]
        script = command[2]
        assert 'PREFIX = os.environ.get("FEAST_REPO_PREFIX", "repo/")' in script
        assert 'Bucket="feast", Prefix=PREFIX' in script
        assert 'shutil.copytree("/bundled_repo", REPO)' in script
        assert "time.sleep(15)" in script and "feast.terminate()" in script
        assert command[3] == verb, name
        assert service["volumes"] == [f"{bundled}:/bundled_repo:ro"], name
        assert (
            service["environment"]["AWS_ACCESS_KEY_ID"] == "${AWS_ACCESS_KEY_ID:-user}"
        )
    # Only feast-vector reads another prefix, s3://feast/vector-repo.
    prefixes = {
        name: services[name]["environment"].get("FEAST_REPO_PREFIX")
        for name in FEAST_SERVICES
    }
    assert prefixes == {
        "feast-ui": None,
        "feast-serve": None,
        "feast-vector": "vector-repo/",
        "feast-registry": None,
    }


def test_every_feast_service_runs_the_odctl_feast_image():
    services = _compose("compose-mlops.yml")["services"]
    for name in FEAST_SERVICES:
        assert services[name]["image"] == (
            "ghcr.io/jaehyeon-kim/odctl/feast:${TAG:-latest}"
        ), name


def test_the_feast_image_adds_the_iceberg_mlflow_and_trino_extras():
    docker = get_internal_resources_dir() / "docker"
    dockerfile = (docker / "feast" / "Dockerfile").read_text()
    assert dockerfile.startswith("FROM quay.io/feastdev/feature-server:")
    # The extras are installed at the Feast version the base image has.
    assert '"feast[iceberg,mlflow,trino]==${FEAST_V}"' in dockerfile
    assert 'm.version("feast")' in dockerfile
    for extra in ("rag", "nlp", "pytorch", "docling"):
        assert extra not in dockerfile, extra
    # The MLflow client matches the stack's MLflow server.
    mlflow = re.search(
        r"mlflow/mlflow:v([\d.]+)", (docker / "mlflow" / "Dockerfile").read_text()
    )
    assert f"ARG MLFLOW_V={mlflow.group(1)}" in dockerfile
    assert '"mlflow==${MLFLOW_V}"' in dockerfile


def test_feast_vector_serves_its_own_repository_on_6568():
    service = _compose("compose-mlops.yml")["services"]["feast-vector"]
    assert service["ports"] == ["127.0.0.1:6568:6566"]
    assert service["mem_limit"] == "1g"
    # Each Feast process creates the registry tables at start; together, one exits.
    assert service["depends_on"] == {"feast-serve": {"condition": "service_healthy"}}
    repo = get_internal_resources_dir() / "feast-vector"
    assert [p.name for p in repo.iterdir()] == ["feature_store.yaml"]
    config = yaml.safe_load((repo / "feature_store.yaml").read_text())
    assert config["project"] == "odctl_vector"
    assert config["registry"]["path"].endswith("@postgres:5432/feast")
    online = config["online_store"]
    assert online["type"] == "postgres" and online["host"] == "postgres"
    assert online["database"] == "vector" and online["vector_enabled"] is True
    # Feast's default sslmode is require, which the stack's postgres refuses.
    assert online["sslmode"] == "disable"
    assert config["feature_server"] == {
        "type": "mcp",
        "mcp_enabled": True,
        "mcp_transport": "http",
    }


def test_feast_registry_serves_grpc_on_6571():
    service = _compose("compose-mlops.yml")["services"]["feast-registry"]
    assert service["ports"] == ["127.0.0.1:6571:6570"]
    assert service["mem_limit"] == "512m"
    assert service["command"][3:] == ["serve_registry", "--port", "6570"]
    assert service["depends_on"] == {"feast-serve": {"condition": "service_healthy"}}
    # gRPC only, so the check opens a TCP connection.
    assert "create_connection(('localhost', 6570)" in service["healthcheck"]["test"][-1]


def test_storage_creates_the_feast_bucket():
    init = next(
        s
        for s in _compose("compose-infra.yml")["services"].values()
        if "BUCKETS=" in str(s.get("entrypoint", ""))
    )
    buckets = re.search(r"BUCKETS='([^']*)'", init["entrypoint"]).group(1).split()
    assert "feast" in buckets


def test_airflow_knows_the_feast_registry():
    env = _compose("compose-orch.yml")["services"]["airflow"]["environment"]
    assert env["FEAST_REGISTRY"].endswith("@postgres:5432/feast")


def test_one_profile_starts_every_feast_service():
    services = _compose("compose-mlops.yml")["services"]
    for name in FEAST_SERVICES:
        assert services[name]["profiles"] == ["feast"], name


def test_one_profile_starts_mlflow_and_its_model_server():
    services = _compose("compose-mlops.yml")["services"]
    serve = services["mlflow-serve"]
    assert services["mlflow"]["profiles"] == ["mlflow"]
    assert serve["profiles"] == ["mlflow"]
    script = serve["command"][-1]
    assert 'if [ -z "$${MODEL_URI}" ]' in script and "exec sleep infinity" in script
    assert serve["healthcheck"]["test"][1].startswith('[ -z "$${MODEL_URI}" ] ||')


def test_mlflow_upgrades_its_database_before_the_server_starts():
    # A server refuses a database from an older MLflow, and the database stays
    # across odctl recreate, so every start upgrades it first.
    import shlex

    service = _compose("compose-mlops.yml")["services"]["mlflow"]
    assert service["environment"]["MLFLOW_DB_URL"] == (
        "postgresql+psycopg2://${POSTGRES_USER:-user}:${POSTGRES_PASSWORD:-password}"
        "@postgres/mlflow"
    )
    command = service["command"]
    assert command[:2] == ["sh", "-c"]
    upgrade, server = command[2].split(" && ")
    # Compose turns $$ into $, so the shell reads the URL from the variable.
    url = "$$MLFLOW_DB_URL"
    assert shlex.split(upgrade) == ["mlflow", "db", "upgrade", url]
    assert shlex.split(server)[:5] == [
        "exec",
        "mlflow",
        "server",
        "--backend-store-uri",
        url,
    ]


def test_feast_ui_waits_for_a_healthy_feast_serve():
    # Both create the registry tables at start; together, the loser exits.
    services = _compose("compose-mlops.yml")["services"]
    assert services["feast-ui"]["depends_on"] == {
        "feast-serve": {"condition": "service_healthy"}
    }


def test_the_bundled_repository_serves_mcp_and_defines_no_features():
    repo = get_internal_resources_dir() / "feast"
    config = yaml.safe_load((repo / "feature_store.yaml").read_text())
    assert config["feature_server"] == {
        "type": "mcp",
        "mcp_enabled": True,
        "mcp_transport": "http",
    }
    assert "openlineage" not in config, (
        "Feast sends no lineage until a user adds the block"
    )
    # The UI's MLflow page reads the runs from the stack's MLflow and links
    # them to the address a browser on the host opens.
    assert config["mlflow"] == {
        "enabled": True,
        "tracking_uri": "http://mlflow:5000",
        "ui_url": "http://127.0.0.1:5004",
    }
    assert [p.name for p in repo.iterdir()] == ["feature_store.yaml"]

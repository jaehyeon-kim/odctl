"""The mlflow service's settings that its own job workers depend on.

Nothing here needs Docker.
"""

import shutil

import pytest
import yaml

from odctl.config import get_internal_resources_dir

RESOURCES = get_internal_resources_dir()


def _mlflow():
    return yaml.safe_load((RESOURCES / "compose-mlops.yml").read_text())["services"][
        "mlflow"
    ]


def test_job_workers_call_the_gateway_at_an_allowed_host():
    # Automatic evaluation runs gateway:/ judges in the server's job workers,
    # which call MLFLOW_GATEWAY_URI. The server's own default is
    # http://0.0.0.0:5000, which --allowed-hosts refuses.
    gateway = _mlflow()["environment"]["MLFLOW_GATEWAY_URI"]
    command = " ".join(_mlflow()["command"])
    allowed = command.split("--allowed-hosts", 1)[1].split()[0].split(",")
    assert gateway == "http://127.0.0.1:5000"
    assert gateway.removeprefix("http://") in allowed


def test_webhooks_reach_the_odctl_network_with_one_key_for_both_workers():
    # Every container on the odctl network has a private address, which MLflow
    # refuses by default, and each of the two workers would make its own key
    # without a fixed one, so a secret saved by one fails in the other. The key is
    # the compose fallback; the .env template does not write it.
    from odctl.workspace import ENV_FILE

    env = _mlflow()["environment"]
    assert env["MLFLOW_WEBHOOK_ALLOWED_SCHEMES"] == "http,https"
    assert env["MLFLOW_WEBHOOK_ALLOW_PRIVATE_IPS"] == "true"
    written = {key for group in ENV_FILE for _, key, _ in group}
    assert "MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY" not in written
    value = env["MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY"]
    prefix = "${MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY:-"
    assert value.startswith(prefix) and value.endswith("}")
    key = value.removeprefix(prefix).removesuffix("}")
    assert key == "wZgbKtJxL3XIo5tLTQ6XJhSehg27c2vW7pJ7-c_fBxo="
    # A Fernet key is 32 bytes in URL-safe base64.
    import base64

    assert len(base64.urlsafe_b64decode(key)) == 32


def test_gateway_budget_is_kept_in_valkey_which_the_profile_starts():
    # Every gateway call reads the budget store, so with the URL set the
    # profile must bring valkey, and the image must carry the redis client.
    env = _mlflow()["environment"]
    assert (
        env["MLFLOW_GATEWAY_BUDGET_REDIS_URL"] == "redis://user:password@valkey:6379/0"
    )
    registry = yaml.safe_load((RESOURCES / "registry.yml").read_text())
    assert "valkey" in registry["stacks"]["mlops"]["depends_on"]["mlflow"]
    dockerfile = (RESOURCES / "docker" / "mlflow" / "Dockerfile").read_text()
    assert "'redis~=" in dockerfile


def test_gateway_endpoints_reach_a_model_server_on_the_host():
    # LLM_BASE_URL is http on a private address, and the gateway refuses both by
    # default, so an endpoint on a model server on the host needs both settings.
    env = _mlflow()["environment"]
    assert env["MLFLOW_GATEWAY_API_BASE_ALLOWED_SCHEMES"] == "http,https"
    assert env["MLFLOW_GATEWAY_API_BASE_ALLOW_PRIVATE_IPS"] == "true"


@pytest.mark.parametrize("workspace", [False, True], ids=["no workspace", "workspace"])
def test_model_uri_from_the_shell_reaches_mlflow_serve(
    tmp_path, monkeypatch, workspace
):
    """MODEL_URI set in the shell overrides a .env line, with or without a
    workspace, and mlflow-serve takes it from the compose file."""
    from odctl.docker import interpolation_env

    serve = yaml.safe_load((RESOURCES / "compose-mlops.yml").read_text())["services"][
        "mlflow-serve"
    ]
    assert serve["environment"]["MODEL_URI"] == "${MODEL_URI:-}"
    monkeypatch.chdir(tmp_path)
    if workspace:
        (tmp_path / ".odctl").mkdir()
        shutil.copy(RESOURCES / "compose-mlops.yml", tmp_path / ".odctl")
        (tmp_path / ".odctl" / ".env").write_text('MODEL_URI="models:/old@champion"\n')
    monkeypatch.setenv("MODEL_URI", "models:/demo-model@champion")
    assert (
        interpolation_env("compose-mlops.yml")["MODEL_URI"]
        == "models:/demo-model@champion"
    )

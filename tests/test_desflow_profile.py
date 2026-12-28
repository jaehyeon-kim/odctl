"""The desflow profiles run the published server image at a version odctl looks up.

DESFLOW_VERSION fixes the version. Without it PyPI gives the newest release, and
without PyPI the newest image on the machine is used. Nothing here needs Docker or the
network.
"""

import io
import json
import os
import re
import urllib.error
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import pytest
import yaml
from python_on_whales.exceptions import DockerException
from typer.testing import CliRunner

from odctl import docker
from odctl.config import get_internal_resources_dir
from odctl.image_versions import DESFLOW, VersionLookupError
from odctl.main import app
from odctl.workspace import init_workspace

RESOURCES = get_internal_resources_dir()
REPO = Path(__file__).resolve().parents[1]
SERVERS = {"desflow-lite": "desflow", "desflow-full": "desflow-full"}
WORKERS = ["desflow-worker-a", "desflow-worker-b"]
OFFLINE = urllib.error.URLError("no route to host")
runner = CliRunner()


def _services():
    return yaml.safe_load((RESOURCES / "compose-orch.yml").read_text())["services"]


def _pypi_says(monkeypatch, version):
    body = json.dumps({"info": {"version": version}}).encode()
    monkeypatch.setattr("urllib.request.urlopen", lambda *a, **k: io.BytesIO(body))


def _pypi_fails(monkeypatch, error):
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))


def _set_version(value):
    """Write DESFLOW_VERSION in the `.env` of a new workspace."""
    init_workspace()
    env = Path(".odctl/.env")
    before = env.read_text()
    env.write_text(before.replace('\nDESFLOW_VERSION=""', f"\nDESFLOW_VERSION={value}"))
    assert env.read_text() != before


@pytest.fixture
def seen(monkeypatch):
    """Replace Docker, and record DESFLOW_VERSION as each Compose call sees it."""
    calls = []

    def record(target, *args, **kwargs):
        file = target if isinstance(target, str) else next(iter(target))
        calls.append((file, os.environ.get("DESFLOW_VERSION")))

    monkeypatch.setattr("odctl.main.is_docker_running", lambda: True)
    monkeypatch.setattr("odctl.main.find_unpublished_images", lambda plan: [])
    monkeypatch.setattr("odctl.main.launch_stack", record)
    monkeypatch.setattr("odctl.main.pull_stack_images", record)
    monkeypatch.setattr("odctl.main.recreate_managed_containers", record)
    monkeypatch.setattr("odctl.image_versions.local_image_tags", lambda repository: [])
    return calls


# The compose file and the registry


@pytest.mark.parametrize("profile", SERVERS)
def test_both_profiles_serve_desflow_on_host_port_8090(profile):
    service = _services()[SERVERS[profile]]
    # The same address inside Docker in both, http://desflow:8090.
    assert service["container_name"] == "desflow"
    assert service["profiles"] == [profile]
    assert service["ports"] == ["127.0.0.1:8090:8090"]
    assert "/api/v1/health" in service["healthcheck"]["test"][-1]


def test_lite_runs_simulations_in_the_server_and_full_in_two_workers():
    services = _services()
    assert services["desflow"]["environment"]["DESFLOW_EXECUTOR"] == "local"
    assert services["desflow-full"]["environment"]["DESFLOW_EXECUTOR"] == "postgres"
    for name in WORKERS:
        assert services[name]["container_name"] == name
        assert services[name]["profiles"] == ["desflow-full"]
        assert services[name]["command"] == ["desflow", "worker"]
        assert services[name]["environment"]["DESFLOW_EXECUTOR"] == "postgres"
        assert "ports" not in services[name]


def test_every_desflow_service_shares_the_image_the_state_and_the_stop_time():
    services = _services()
    server = services["desflow"]
    for name in [*SERVERS.values(), *WORKERS]:
        service = services[name]
        assert service["image"] == server["image"]
        # Active runs get up to 60 seconds to end.
        assert service["stop_grace_period"] == "90s"
        for key in ("DESFLOW_DATABASE_URL", "DESFLOW_STORAGE_URI"):
            assert service["environment"][key] == server["environment"][key]
    assert server["environment"]["DESFLOW_DATABASE_URL"].endswith(
        "@postgres:5432/desflow"
    )
    assert server["environment"]["DESFLOW_STORAGE_URI"].startswith("s3://desflow?")


def test_the_image_has_no_fixed_tag_and_never_latest():
    image = _services()["desflow"]["image"]
    assert image == DESFLOW.image + ":${DESFLOW_VERSION:-newest-release}"


def test_postgres_and_storage_hold_the_state_of_both_profiles():
    orch = yaml.safe_load((RESOURCES / "registry.yml").read_text())["stacks"]["orch"]
    for profile in SERVERS:
        assert orch["depends_on"][profile] == ["postgres", "storage"]
    infra = yaml.safe_load((RESOURCES / "compose-infra.yml").read_text())["services"]
    buckets = re.search(r"BUCKETS='([^']*)'", infra["seaweed-init"]["entrypoint"])
    assert "desflow" in buckets.group(1).split()
    script = (RESOURCES / "postgres" / "01-init-databases.sh").read_text()
    assert 'CREATE DATABASE desflow OWNER "$POSTGRES_USER";' in script
    loop = next(line for line in script.splitlines() if line.startswith("for db in"))
    assert "desflow" in loop.removesuffix("; do").split()


def test_the_storage_keys_are_those_of_seaweedfs():
    identity = json.loads((RESOURCES / "seaweed" / "s3.json").read_text())
    [keys] = identity["identities"][0]["credentials"]
    env = _services()["desflow"]["environment"]
    for name in ("DESFLOW_STORAGE_ACCESS_KEY_ID", "S3_ACCESS_KEY"):
        assert env[name] == keys["accessKey"]
    for name in ("DESFLOW_STORAGE_SECRET_ACCESS_KEY", "S3_SECRET_KEY"):
        assert env[name] == keys["secretKey"]


def test_both_profiles_have_a_smoke_case():
    smoke = (REPO / ".github" / "scripts" / "smoke.sh").read_text()
    for profile in SERVERS:
        assert re.search(rf"^  {profile}\)\s+smoke_desflow\b", smoke, re.M)


# The version, from .env, the shell or PyPI


def test_up_uses_the_newest_release_and_restores_the_environment(seen):
    result = runner.invoke(app, ["up", "desflow-lite"])
    assert result.exit_code == 0, result.stdout
    assert seen[-1] == ("compose-orch.yml", "1.7.0")
    assert "desflow 1.7.0 is the newest release on PyPI" in result.stdout
    assert "DESFLOW_VERSION" not in os.environ


@pytest.mark.parametrize("command", ["pull", "recreate"])
def test_pull_and_recreate_use_the_newest_release_too(seen, command):
    result = runner.invoke(app, [command, "desflow-full"])
    assert result.exit_code == 0, result.stdout
    assert seen[-1] == ("compose-orch.yml", "1.7.0")


def test_env_file_fixes_the_version_and_the_shell_overrides_it(seen, monkeypatch):
    _set_version("1.6.0")
    _pypi_fails(monkeypatch, AssertionError("no lookup when a version is set"))

    assert runner.invoke(app, ["up", "desflow-lite"]).exit_code == 0
    assert seen[-1] == ("compose-orch.yml", "1.6.0")

    monkeypatch.setenv("DESFLOW_VERSION", "1.8.0")
    assert runner.invoke(app, ["up", "desflow-lite"]).exit_code == 0
    assert seen[-1] == ("compose-orch.yml", "1.8.0")
    assert os.environ["DESFLOW_VERSION"] == "1.8.0"


def test_the_empty_value_init_writes_is_looked_up_at_each_up(seen, monkeypatch):
    init_workspace()
    for version in ("1.7.0", "1.8.0"):
        _pypi_says(monkeypatch, version)
        assert runner.invoke(app, ["up", "desflow-lite"]).exit_code == 0
        assert seen[-1] == ("compose-orch.yml", version)


def test_init_asks_pypi_nothing(monkeypatch):
    _pypi_fails(monkeypatch, AssertionError("no lookup expected"))
    init_workspace()


@pytest.mark.parametrize(
    "args", [["up", "airflow"], ["up", "desflow-lite", "--dry-run"]]
)
def test_other_profiles_and_a_dry_run_ask_pypi_nothing(seen, monkeypatch, args):
    _pypi_fails(monkeypatch, AssertionError("no lookup expected"))
    result = runner.invoke(app, args)
    assert result.exit_code == 0, result.stdout


def test_explain_shows_the_version_that_is_set(monkeypatch):
    _pypi_fails(monkeypatch, AssertionError("no lookup expected"))

    def report():
        result = runner.invoke(app, ["explain", "desflow-lite", "--json"])
        assert result.exit_code == 0, result.output
        return result.stdout

    assert f"{DESFLOW.image}:newest-release" in report()
    monkeypatch.setenv("DESFLOW_VERSION", "1.6.0")
    assert f"{DESFLOW.image}:1.6.0" in report()


# Without an answer from PyPI


@pytest.mark.parametrize("command", ["up", "recreate"])
def test_without_pypi_the_newest_local_image_runs_with_a_warning(
    seen, monkeypatch, command
):
    _pypi_fails(monkeypatch, OFFLINE)
    tags = ["1.6.0", "1.10.0", "1.9.3", "1.5.0", "latest", "2.0.0-local", "1.10.0rc1"]
    monkeypatch.setattr(
        "odctl.image_versions.local_image_tags", lambda repository: tags
    )
    result = runner.invoke(app, [command, "desflow-lite"])
    assert result.exit_code == 0, result.stdout
    assert seen[-1] == ("compose-orch.yml", "1.10.0")
    text = " ".join(result.stdout.split())
    assert "no route to host. Using desflow 1.10.0, the newest image" in text


def test_local_images_are_ordered_by_their_full_version(monkeypatch):
    ordered = ["1.6.0", "1.6.0.post1", "1.7.0.dev1", "1.7.0a1", "1.7.0b1"]
    ordered += ["1.7.0rc2.dev1", "1.7.0rc2", "1.7.0rc10", "1.7.0", "1.7.0.post1"]
    for count in range(1, len(ordered) + 1):
        tags = ordered[:count][::-1]
        monkeypatch.setattr(
            "odctl.image_versions.local_image_tags", lambda _, tags=tags: tags
        )
        assert DESFLOW.newest_local_version() == ordered[count - 1]


@pytest.mark.parametrize("error", [OFFLINE, TimeoutError("timed out")])
def test_without_pypi_or_a_local_image_up_names_the_key_and_starts_nothing(
    seen, monkeypatch, error
):
    _pypi_fails(monkeypatch, error)
    result = runner.invoke(app, ["up", "desflow-lite"])
    assert result.exit_code == 1
    assert "DESFLOW_VERSION" in result.stdout
    assert str(getattr(error, "reason", error)) in result.stdout
    assert seen == []


@pytest.mark.parametrize(
    "args", [["pull"], ["up", "--pull"], ["recreate", "--pull"]], ids=" ".join
)
def test_without_pypi_a_pull_fails_though_an_image_is_local(seen, monkeypatch, args):
    _pypi_fails(monkeypatch, OFFLINE)
    monkeypatch.setattr(
        "odctl.image_versions.local_image_tags", lambda repository: ["1.6.0"]
    )
    result = runner.invoke(app, [*args, "desflow-lite"])
    assert result.exit_code == 1
    assert "DESFLOW_VERSION" in result.stdout
    assert seen == []


@pytest.mark.parametrize("body", [b"<html>", b"[]", b'{"info": {}}'])
def test_an_answer_without_a_version_counts_as_no_answer(monkeypatch, body):
    monkeypatch.setattr("urllib.request.urlopen", lambda *a, **k: io.BytesIO(body))
    with pytest.raises(VersionLookupError, match="DESFLOW_VERSION"):
        DESFLOW.newest_version()


def test_local_image_tags_reads_the_tags_of_one_repository(monkeypatch):
    images = [
        SimpleNamespace(repo_tags=[f"{DESFLOW.image}:1.6.0", "other:1.9.0"]),
        SimpleNamespace(repo_tags=None),
    ]
    client = mock.Mock()
    client.image.list.return_value = images
    monkeypatch.setattr("odctl.docker.client", client)
    assert docker.local_image_tags(DESFLOW.image) == ["1.6.0"]
    client.image.list.side_effect = DockerException(["docker"], 1)
    assert docker.local_image_tags(DESFLOW.image) == []


# Versions with no server image


def test_a_newest_release_without_an_image_stops_up(seen, monkeypatch):
    _pypi_says(monkeypatch, "1.5.0")
    result = runner.invoke(app, ["up", "desflow-lite"])
    assert result.exit_code == 1
    assert "1.5.0" in result.stdout and "1.6.0" in result.stdout
    assert seen == []


@pytest.mark.parametrize("version", ["1.5.0", "0.20.0", "latest", "v1.6.0", "1.6"])
def test_a_version_that_names_no_image_stops_up(seen, monkeypatch, version):
    monkeypatch.setenv("DESFLOW_VERSION", version)
    result = runner.invoke(app, ["up", "desflow-lite"])
    assert result.exit_code == 1
    assert f"DESFLOW_VERSION={version}" in result.stdout
    assert seen == []


@pytest.mark.parametrize("version", ["1.6.0", "1.10.2", "2.0.0", "1.7.0rc1"])
def test_versions_from_1_6_0_are_accepted(version):
    DESFLOW.check_version(version)

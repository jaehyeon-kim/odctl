"""The ag-ui-kit profile runs a gallery of agent apps from a published image.

The version rules are those of desflow (tests/test_desflow_profile.py), so only what is
the package's own is tested here. Nothing here needs Docker or the network.
"""

import os
import re
import urllib.error
from pathlib import Path
from unittest import mock

import pytest
import yaml
from typer.testing import CliRunner

from odctl.config import get_internal_resources_dir
from odctl.image_versions import AG_UI_KIT, ImageVersionError
from odctl.main import app
from odctl.workspace import init_workspace

RESOURCES = get_internal_resources_dir()
REPO = Path(__file__).resolve().parents[1]
KEYS = ("AG_UI_KIT_VERSION", "DESFLOW_VERSION")
PROVIDER_KEYS = ("OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GOOGLE_API_KEY")
runner = CliRunner()


def _compose():
    return yaml.safe_load((RESOURCES / "compose-aieng.yml").read_text())


def _gallery():
    return _compose()["services"]["ag-ui-kit"]


@pytest.fixture
def seen(monkeypatch):
    """Replace Docker, and record the version keys as each Compose call sees them."""
    calls = {}

    def record(target, *args, **kwargs):
        file = target if isinstance(target, str) else next(iter(target))
        calls[file] = {key: os.environ[key] for key in KEYS if key in os.environ}

    monkeypatch.setattr("odctl.main.is_docker_running", lambda: True)
    monkeypatch.setattr("odctl.main.find_unpublished_images", lambda plan: [])
    monkeypatch.setattr("odctl.main.launch_stack", record)
    monkeypatch.setattr("odctl.main.pull_stack_images", record)
    monkeypatch.setattr("odctl.image_versions.local_image_tags", lambda repository: [])
    return calls


def test_the_gallery_is_on_host_port_8091():
    gallery = _gallery()
    assert gallery["image"] == AG_UI_KIT.image + ":${AG_UI_KIT_VERSION:-newest-release}"
    assert gallery["ports"] == ["127.0.0.1:8091:8080"]
    assert ":8080/health" in gallery["healthcheck"]["test"][-1]


def test_the_gallery_takes_its_settings_from_the_file_of_odctl():
    """A login in a variable as well would stop the gallery."""
    gallery = _gallery()
    source, target, mode = gallery["volumes"][0].split(":")
    assert gallery["command"] == ["ag-ui-kit", "gallery", "--config", target]
    assert mode == "ro"
    settings = yaml.safe_load((RESOURCES / source).read_text())
    assert settings == {
        "title": "Gallery",
        "idle_minutes": 15,
        "users": {"user": "password"},
    }
    login = {"AG_UI_KIT_USER", "AG_UI_KIT_PASSWORD", "AG_UI_KIT_USERS"}
    assert not login & set(gallery["environment"])


def test_init_copies_the_settings_and_the_example_app():
    init_workspace()
    for name in (
        "gallery.yaml",
        "databases/app.yaml",
        "databases/agent.py",
        "databases/web.py",
        "databases/requirements.txt",
    ):
        copy = Path(".odctl/ag-ui-kit") / name
        assert copy.read_bytes() == (RESOURCES / "ag-ui-kit" / name).read_bytes()


def test_the_example_app_has_its_settings_in_one_file():
    folder = RESOURCES / "ag-ui-kit" / "databases"
    spec = yaml.safe_load((folder / "app.yaml").read_text())
    assert spec["env"] == {
        "llm_model": "<provider>:<model>",
        "llm_api_key": None,
        "database_url": "postgresql://user:password@postgres:5432/odctl",
    }
    settings = yaml.safe_load((RESOURCES / "ag-ui-kit" / "gallery.yaml").read_text())
    login = spec["gallery"]
    assert login["url"] == "http://127.0.0.1:8091"
    assert settings["users"][login["user"]] == login["password"]
    agent = (folder / "agent.py").read_text()
    for name in spec["env"]:
        assert name.upper() in agent


def test_the_profile_has_one_container():
    services = _compose()["services"].items()
    assert [n for n, s in services if "ag-ui-kit" in s["profiles"]] == ["ag-ui-kit"]


def test_no_setting_of_odctl_names_the_model_of_an_app():
    """Each app names its own in app.yaml."""
    assert not [key for key in _gallery()["environment"] if "MODEL" in key]


def test_the_model_server_on_the_host_is_reached_without_a_setting():
    gallery = _gallery()
    assert gallery["extra_hosts"] == ["host.docker.internal:host-gateway"]
    default = "${LLM_BASE_URL:-http://host.docker.internal:11434/v1}"
    assert gallery["environment"]["LLM_BASE_URL"] == default


def test_no_service_gets_the_key_of_a_provider():
    """The key of a model is in the app.yaml of its app."""
    for path in RESOURCES.glob("compose-*.yml"):
        for name, service in (yaml.safe_load(path.read_text())["services"]).items():
            found = set(PROVIDER_KEYS) & set(service.get("environment") or {})
            assert not found, (name, found)


def test_the_address_of_one_more_agent_still_reaches_the_gallery():
    """1.17.0 wrote the key to `.env`, and What Stays Stable in 1.x keeps it."""
    assert _gallery()["environment"]["AG_UI_KIT_AGENT"] == "${AG_UI_KIT_AGENT:-}"


def test_the_examples_know_their_services():
    variables = _gallery()["environment"]
    orch = yaml.safe_load((RESOURCES / "compose-orch.yml").read_text())["services"]
    server = orch["desflow"]
    assert variables["DESFLOW_URL"] == f"http://{server['container_name']}:8090"
    for key in ("DESFLOW_USER", "DESFLOW_PASSWORD"):
        assert variables[key] == server["environment"][key]
    for key in ("SUPPORT_DESK_DB", "WAREHOUSE_DB", "DISPATCH_DB"):
        assert variables[key] == server["environment"]["POSTGRES_DSN"]


def test_apps_and_conversations_are_in_a_named_volume():
    assert "ag-ui-kit-data:/data" in _gallery()["volumes"]
    assert _compose()["volumes"]["ag-ui-kit-data"] == {"name": "ag-ui-kit-data"}


@pytest.mark.parametrize("arguments", [[], ["--json"]])
def test_explain_prints_no_key_of_an_app(arguments):
    init_workspace()
    file = Path(".odctl/ag-ui-kit/databases/app.yaml")
    secret = "a-secret-of-the-owner"
    file.write_text(file.read_text().replace("llm_api_key:", f"llm_api_key: {secret}"))
    assert secret in file.read_text()
    result = runner.invoke(app, ["explain", "ag-ui-kit", *arguments])
    assert result.exit_code == 0, result.stdout
    assert secret not in result.output


def test_the_profile_starts_only_the_one_that_makes_the_network():
    stacks = yaml.safe_load((RESOURCES / "registry.yml").read_text())["stacks"]
    assert "ag-ui-kit" in stacks["aieng"]["profiles"]
    assert stacks["aieng"]["depends_on"]["ag-ui-kit"] == ["deps"]


def test_the_profile_has_a_smoke_case():
    smoke = (REPO / ".github" / "scripts" / "smoke.sh").read_text()
    assert re.search(r"^  ag-ui-kit\)\s+smoke_ag_ui_kit\b", smoke, re.M)


def test_up_uses_the_newest_release(seen):
    result = runner.invoke(app, ["up", "ag-ui-kit"])
    assert result.exit_code == 0, result.stdout
    assert seen["compose-aieng.yml"] == {"AG_UI_KIT_VERSION": "0.7.1"}
    assert "ag-ui-kit 0.7.1 is the newest release on PyPI" in result.stdout
    assert "AG_UI_KIT_VERSION" not in os.environ


def test_one_command_sets_the_versions_of_both_packages(seen, monkeypatch):
    monkeypatch.setenv("DESFLOW_VERSION", "1.6.0")
    result = runner.invoke(app, ["up", "ag-ui-kit", "desflow-lite"])
    assert result.exit_code == 0, result.stdout
    both = {"AG_UI_KIT_VERSION": "0.7.1", "DESFLOW_VERSION": "1.6.0"}
    assert seen["compose-aieng.yml"] == seen["compose-orch.yml"] == both
    assert os.environ["DESFLOW_VERSION"] == "1.6.0"


def test_langfuse_in_the_same_file_asks_pypi_nothing(seen, monkeypatch):
    error = AssertionError("no lookup expected")
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))
    result = runner.invoke(app, ["up", "langfuse"])
    assert result.exit_code == 0, result.stdout


def test_the_env_file_fixes_the_version(seen, monkeypatch):
    init_workspace()
    env = Path(".odctl/.env")
    text = env.read_text()
    env.write_text(text.replace('\nAG_UI_KIT_VERSION=""', "\nAG_UI_KIT_VERSION=0.7.0"))
    assert env.read_text() != text
    error = AssertionError("no lookup when a version is set")
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))
    assert runner.invoke(app, ["pull", "ag-ui-kit"]).exit_code == 0
    assert seen["compose-aieng.yml"] == {"AG_UI_KIT_VERSION": "0.7.0"}


def test_without_pypi_or_a_local_image_up_names_the_key(seen, monkeypatch):
    error = urllib.error.URLError("no route to host")
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))
    result = runner.invoke(app, ["up", "ag-ui-kit"])
    assert result.exit_code == 1
    text = " ".join(result.stdout.split())
    assert "newest ag-ui-kit version: no route to host" in text
    assert "AG_UI_KIT_VERSION=0.7.0" in text
    assert seen == {}


@pytest.mark.parametrize(
    ("version", "message"),
    [
        (
            "0.6.9",
            "has no gallery settings file. The ag-ui-kit profile needs 0.7.0 or later",
        ),
        ("latest", "is not an ag-ui-kit version such as 0.7.0"),
    ],
)
def test_a_version_that_ignores_the_settings_file_is_refused(version, message):
    with pytest.raises(
        ImageVersionError, match=f"AG_UI_KIT_VERSION={version} {message}"
    ):
        AG_UI_KIT.check_version(version)

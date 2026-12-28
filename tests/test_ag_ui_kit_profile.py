"""The ag-ui-kit profile runs a web chat and an example agent from one published image.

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
runner = CliRunner()


def _compose():
    return yaml.safe_load((RESOURCES / "compose-aieng.yml").read_text())


def _chat():
    return _compose()["services"]["ag-ui-kit"]


def _agent():
    return _compose()["services"]["shop-assistant"]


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


def test_the_chat_is_on_host_port_8091_with_the_usual_login():
    chat = _chat()
    assert chat["ports"] == ["127.0.0.1:8091:8080"]
    assert chat["environment"]["AG_UI_KIT_USER"] == "user"
    assert chat["environment"]["AG_UI_KIT_PASSWORD"] == "password"
    assert ":8080/health" in chat["healthcheck"]["test"][-1]


def test_the_example_agent_runs_the_same_image_with_no_host_port():
    chat, agent = _chat(), _agent()
    assert agent["image"] == chat["image"]
    assert agent["image"] == AG_UI_KIT.image + ":${AG_UI_KIT_VERSION:-newest-release}"
    assert agent["command"] == ["shop-assistant"]
    assert not agent["ports"] and not agent["volumes"]
    assert ":8000/health" in agent["healthcheck"]["test"][-1]


def test_the_chat_talks_to_the_example_agent_until_another_is_set():
    default = "${AG_UI_KIT_AGENT:-http://shop-assistant:8000/}"
    assert _chat()["environment"]["AG_UI_KIT_AGENT"] == default


def test_conversations_are_in_a_named_volume():
    assert _chat()["volumes"] == ["ag-ui-kit-data:/data"]
    assert _compose()["volumes"]["ag-ui-kit-data"] == {"name": "ag-ui-kit-data"}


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
    assert seen["compose-aieng.yml"] == {"AG_UI_KIT_VERSION": "0.5.0"}
    assert "ag-ui-kit 0.5.0 is the newest release on PyPI" in result.stdout
    assert "AG_UI_KIT_VERSION" not in os.environ


def test_one_command_sets_the_versions_of_both_packages(seen, monkeypatch):
    monkeypatch.setenv("DESFLOW_VERSION", "1.6.0")
    result = runner.invoke(app, ["up", "ag-ui-kit", "desflow-lite"])
    assert result.exit_code == 0, result.stdout
    both = {"AG_UI_KIT_VERSION": "0.5.0", "DESFLOW_VERSION": "1.6.0"}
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
    env.write_text(text.replace('\nAG_UI_KIT_VERSION=""', "\nAG_UI_KIT_VERSION=0.4.0"))
    assert env.read_text() != text
    error = AssertionError("no lookup when a version is set")
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))
    assert runner.invoke(app, ["pull", "ag-ui-kit"]).exit_code == 0
    assert seen["compose-aieng.yml"] == {"AG_UI_KIT_VERSION": "0.4.0"}


def test_without_pypi_or_a_local_image_up_names_the_key(seen, monkeypatch):
    error = urllib.error.URLError("no route to host")
    monkeypatch.setattr("urllib.request.urlopen", mock.Mock(side_effect=error))
    result = runner.invoke(app, ["up", "ag-ui-kit"])
    assert result.exit_code == 1
    text = " ".join(result.stdout.split())
    assert "newest ag-ui-kit version: no route to host" in text
    assert "AG_UI_KIT_VERSION=0.4.0" in text
    assert seen == {}


@pytest.mark.parametrize(
    ("version", "message"),
    [
        ("0.3.0", "has no image. The ag-ui-kit profile needs 0.4.0 or later"),
        ("latest", "is not an ag-ui-kit version such as 0.4.0"),
    ],
)
def test_a_version_that_names_no_image_is_refused(version, message):
    with pytest.raises(
        ImageVersionError, match=f"AG_UI_KIT_VERSION={version} {message}"
    ):
        AG_UI_KIT.check_version(version)

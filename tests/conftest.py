import io
import json

import pytest

from odctl.registry import Registry, StackConfig


@pytest.fixture
def mock_registry_data():
    """Provides a valid, minimal Registry structure for testing."""
    return Registry(
        stacks={
            "infra": StackConfig(
                file="compose-infra.yml",
                description="Core infrastructure",
                profiles=["storage", "kafka"],
                depends_on={"storage": [], "kafka": []},
            ),
            "spark": StackConfig(
                file="compose-spark.yml",
                description="Spark compute layer",
                profiles=["spark-master", "spark-worker"],
                depends_on={"spark-master": ["storage"], "spark-worker": ["storage"]},
            ),
        },
    )


@pytest.fixture
def mock_workspace(tmp_path, monkeypatch):
    """Mocks workspace directories to use an isolated temporary path."""
    monkeypatch.setattr("odctl.config.get_workspace_dir", lambda: tmp_path / ".odctl")

    # Create the fake directories
    (tmp_path / ".odctl").mkdir(parents=True, exist_ok=True)
    (tmp_path / "resources").mkdir(parents=True, exist_ok=True)
    return tmp_path


@pytest.fixture(autouse=True)
def _run_in_an_empty_folder(tmp_path, monkeypatch):
    """odctl reads `./.odctl` when no `--workspace` is given, so a test run from a
    folder that holds a workspace would read it. Each test runs in its own empty
    folder; a test that wants a workspace writes one there with `write_workspace`."""
    monkeypatch.chdir(tmp_path)


@pytest.fixture(autouse=True)
def _no_tag_in_environment(monkeypatch):
    """CLI commands set TAG in the process when there is no workspace (#127).
    Each test starts without it, and monkeypatch restores the original after."""
    monkeypatch.delenv("TAG", raising=False)


@pytest.fixture(autouse=True)
def _no_version_lookup(monkeypatch):
    """A command that starts a desflow or ag-ui-kit profile asks PyPI for the newest
    release. No test needs the network: the lookup answers 1.7.0 and 0.5.0, and a test
    that needs another answer replaces `urllib.request.urlopen` itself."""
    monkeypatch.delenv("DESFLOW_VERSION", raising=False)
    monkeypatch.delenv("AG_UI_KIT_VERSION", raising=False)
    newest = {
        "https://pypi.org/pypi/desflow/json": "1.7.0",
        "https://pypi.org/pypi/ag-ui-kit/json": "0.6.1",
    }

    def answer(request, timeout):
        body = {"info": {"version": newest[request.full_url]}}
        return io.BytesIO(json.dumps(body).encode())

    monkeypatch.setattr("urllib.request.urlopen", answer)

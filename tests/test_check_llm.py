"""`odctl check llm` requests `<LLM_BASE_URL>/models` from a container.

Docker is mocked: each test gives the container's output or BusyBox `wget`'s error,
as BusyBox 1.37.0 (alpine:3.24) prints it, and checks the cause odctl reports.
"""

import json
from unittest.mock import MagicMock

import pytest
from python_on_whales.exceptions import DockerException
from typer.testing import CliRunner

from odctl import docker, llm
from odctl.main import app

runner = CliRunner()
MODELS = json.dumps(
    {"object": "list", "data": [{"id": "qwen3:4b"}, {"id": "llama3.2"}]}
)


@pytest.fixture
def fake_docker(tmp_path, monkeypatch):
    """A Docker client whose `run` gives a set output or raises a set error."""
    client = MagicMock()
    # MagicMock's network.inspect returns, so the odctl network exists.
    monkeypatch.setattr(docker, "client", client)
    monkeypatch.setattr(docker, "get_active_dir", lambda: tmp_path)
    monkeypatch.setattr("odctl.main.is_docker_running", lambda: True)
    monkeypatch.delenv("LLM_BASE_URL", raising=False)
    monkeypatch.delenv("ODCTL_HOST_GATEWAY", raising=False)
    return client


def _wget_prints(client, stdout):
    """`run(..., stream=True)` yields (source, bytes) pairs, and ends when the
    container exits 0."""
    client.run.side_effect = None
    client.run.return_value = iter([("stdout", stdout.encode())])


def _wget_fails(client, stderr, code=1):
    """The stream yields stderr, then raises once the container exits non-zero."""

    def stream(*args, **kwargs):
        yield "stderr", stderr.encode()
        raise DockerException(["docker", "run"], code, stderr=stderr.encode())

    client.run.side_effect = stream


def test_a_model_list_is_printed_as_json(fake_docker):
    _wget_prints(fake_docker, MODELS)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 0, result.output
    assert json.loads(result.stdout) == {
        "url": "http://host.docker.internal:11434/v1",
        "ok": True,
        "cause": None,
        "models": ["qwen3:4b", "llama3.2"],
    }


def test_the_container_runs_as_the_stack_services_do(fake_docker, monkeypatch):
    monkeypatch.setenv("LLM_BASE_URL", "http://host.docker.internal:1234/v1/")
    monkeypatch.setenv("ODCTL_HOST_GATEWAY", "true")
    _wget_prints(fake_docker, MODELS)

    runner.invoke(app, ["check", "llm"])

    args, kwargs = fake_docker.run.call_args
    assert args == (
        "alpine:3.24",
        [
            "timeout",
            "30",
            "wget",
            "-q",
            "-T",
            "5",
            "-O",
            "-",
            "http://host.docker.internal:1234/v1/models",
        ],
    )
    assert kwargs["remove"] is True
    assert kwargs["networks"] == ["odctl"]
    assert kwargs["add_hosts"] == [("host.docker.internal", "host-gateway")]
    assert kwargs["pull"] == "never"
    # Streamed, so that wget's stderr is captured to name the cause.
    assert kwargs["stream"] is True


def test_a_missing_image_is_pulled_without_output_on_stdout(fake_docker):
    fake_docker.image.inspect.side_effect = DockerException(
        ["docker", "image", "inspect"], 1, stdout=b"", stderr=b"No such image"
    )
    _wget_prints(fake_docker, MODELS)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 0, result.output
    fake_docker.image.pull.assert_called_once_with("alpine:3.24", quiet=True)
    assert json.loads(result.stdout)["models"] == ["qwen3:4b", "llama3.2"]


def test_an_image_docker_cannot_pull_is_an_error(fake_docker):
    fake_docker.image.inspect.side_effect = DockerException(
        ["docker", "image", "inspect"], 1, stdout=b"", stderr=b"No such image"
    )
    fake_docker.image.pull.side_effect = DockerException(
        ["docker", "image", "pull"], 1, stdout=b"", stderr=b"connection refused"
    )

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    assert result.stdout == ""
    assert (
        "Docker could not pull the check image or start its container" in result.stderr
    )
    fake_docker.run.assert_not_called()


def test_without_the_odctl_network_the_default_bridge_is_used(fake_docker):
    fake_docker.network.inspect.side_effect = DockerException(
        ["docker", "network", "inspect"], 1, stderr=b"Error: No such network: odctl"
    )
    _wget_prints(fake_docker, MODELS)

    runner.invoke(app, ["check", "llm"])

    kwargs = fake_docker.run.call_args.kwargs
    assert kwargs["networks"] == []
    assert kwargs["add_hosts"] == []


def test_the_address_is_read_from_the_env_file(fake_docker, tmp_path):
    (tmp_path / ".env").write_text('LLM_BASE_URL="http://192.168.1.5:8080/v1"\n')
    _wget_prints(fake_docker, MODELS)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert json.loads(result.stdout)["url"] == "http://192.168.1.5:8080/v1"


def test_an_empty_address_in_the_env_file_reaches_ollama(fake_docker, tmp_path):
    # The .env template writes LLM_BASE_URL="", which means Ollama on the host.
    (tmp_path / ".env").write_text('LLM_BASE_URL=""\n')
    _wget_prints(fake_docker, MODELS)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert json.loads(result.stdout)["url"] == "http://host.docker.internal:11434/v1"


@pytest.mark.parametrize(
    "stderr, expected",
    [
        ("wget: bad address 'host.docker.internal:11434'\n", "ODCTL_HOST_GATEWAY=true"),
        (
            "wget: can't connect to remote host (172.17.0.1): Connection refused\n",
            "listen on 0.0.0.0",
        ),
        (
            "wget: can't connect to remote host (172.17.0.1): Host is unreachable\n",
            "(Host is unreachable)",
        ),
        ("wget: download timed out\n", "No reply within 5 seconds"),
        # `timeout` stops a reply that never finishes, and wget prints nothing.
        ("", "No complete reply within 30 seconds"),
        (
            "wget: server returned error: HTTP/1.1 404 Not Found\n",
            "answered HTTP/1.1 404 Not Found",
        ),
    ],
)
def test_each_failure_names_its_cause(fake_docker, stderr, expected):
    _wget_fails(fake_docker, stderr)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    report = json.loads(result.stdout)
    assert report["ok"] is False
    assert report["models"] == []
    assert expected in report["cause"]


@pytest.mark.parametrize(
    "url",
    ["http://localhost:11434/v1", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"],
)
def test_a_loopback_url_is_named_as_the_cause(fake_docker, monkeypatch, url):
    """In a container, localhost is the container, so the listener advice would not
    help: the URL is what to change."""
    monkeypatch.setenv("LLM_BASE_URL", url)
    _wget_fails(
        fake_docker,
        "wget: can't connect to remote host (127.0.0.1): Connection refused\n",
    )

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    assert "Use host.docker.internal" in json.loads(result.stdout)["cause"]


def test_another_host_name_that_does_not_resolve_is_named(fake_docker, monkeypatch):
    """ODCTL_HOST_GATEWAY adds only host.docker.internal, so for another name the
    advice is to correct the URL."""
    monkeypatch.setenv("LLM_BASE_URL", "http://ollama.internal:11434/v1")
    _wget_fails(fake_docker, "wget: bad address 'ollama.internal:11434'\n")

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    cause = json.loads(result.stdout)["cause"]
    assert "ollama.internal does not resolve" in cause
    assert "ODCTL_HOST_GATEWAY" not in cause


def test_a_reply_that_is_not_a_model_list_fails(fake_docker):
    _wget_prints(fake_docker, "<html>Ollama is running</html>")

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    assert "not with an OpenAI model list" in json.loads(result.stdout)["cause"]


def test_a_container_docker_cannot_start_is_an_error(fake_docker):
    _wget_fails(fake_docker, "Unable to find image 'alpine:3.24' locally", code=125)

    result = runner.invoke(app, ["check", "llm", "--json"])

    assert result.exit_code == 1
    assert result.stdout == ""
    assert (
        "Docker could not pull the check image or start its container" in result.stderr
    )


def test_the_text_output_names_the_models_and_the_cause(fake_docker):
    _wget_prints(fake_docker, MODELS)
    ok = runner.invoke(app, ["check", "llm"])
    assert ok.exit_code == 0
    assert "qwen3:4b, llama3.2" in " ".join(ok.stdout.split())

    _wget_fails(fake_docker, "wget: download timed out\n")
    failed = runner.invoke(app, ["check", "llm"])
    assert failed.exit_code == 1
    assert "No reply within 5 seconds" in " ".join(failed.stdout.split())


def test_parse_models_refuses_a_list_with_an_entry_without_an_id():
    assert llm.parse_models('{"data": [{"id": "a"}, {"id": "b"}]}') == ["a", "b"]
    assert llm.parse_models('{"data": []}') == []
    assert llm.parse_models('{"data": [{"id": "a"}, {"name": "b"}]}') is None
    assert llm.parse_models('{"data": [{"id": "a"}, "c"]}') is None
    assert llm.parse_models('{"models": []}') is None
    assert llm.parse_models("[]") is None

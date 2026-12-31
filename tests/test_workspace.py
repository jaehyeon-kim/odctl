import pytest

from odctl.workspace import init_workspace


def test_init_workspace(tmp_path, monkeypatch):
    # Mock get_workspace_dir to return our tmp_path
    monkeypatch.setattr(
        "odctl.workspace.get_workspace_dir", lambda: tmp_path / ".odctl"
    )

    # Mock INTERNAL_RESOURCES_DIR to point to a temporary internal dir
    internal_dir = tmp_path / "internal"
    internal_dir.mkdir()
    (internal_dir / "test_file.txt").write_text("hello")
    # Every workspace holds registry.yml, which is how `init --force` knows one.
    (internal_dir / "registry.yml").write_text("stacks: {}\n")
    internal_subdir = internal_dir / "subdir"
    internal_subdir.mkdir()
    (internal_subdir / "subfile.txt").write_text("world")

    monkeypatch.setattr("odctl.workspace.INTERNAL_RESOURCES_DIR", internal_dir)

    # Run init_workspace
    init_workspace(force=False)

    # Verify .odctl was created and files were copied
    workspace = tmp_path / ".odctl"
    assert workspace.exists()
    assert (workspace / "test_file.txt").read_text() == "hello"
    assert (workspace / "subdir" / "subfile.txt").read_text() == "world"
    assert (workspace / ".env").exists()
    env = (workspace / ".env").read_text()
    for key in (
        "_AIRFLOW_PIP_DEPS",
        "_MLOPS_PIP_DEPS",
        "AIRFLOW_OPENLINEAGE_TRANSPORT",
        "_METADATA_PIP_DEPS",
    ):
        assert f'\n{key}=""\n' in env
    assert '\nMETADATA_AUTOPILOT="false"\n' in env

    # Run with force=True
    (workspace / "test_file.txt").write_text("modified")
    init_workspace(force=True)
    assert (workspace / "test_file.txt").read_text() == "hello"


@pytest.mark.parametrize("force", [False, True], ids=["init", "init --force"])
def test_an_interrupted_init_can_be_run_again(tmp_path, monkeypatch, force):
    """`init` refuses a folder with files and no registry.yml, so a copy that failed
    after the first file and before registry.yml left a folder that neither `init`
    nor `init --force` would repair."""
    import shutil
    from pathlib import Path

    from odctl import workspace as ws

    workspace = tmp_path / ".odctl"
    monkeypatch.setattr(ws, "get_workspace_dir", lambda: workspace)
    internal = tmp_path / "internal"
    internal.mkdir()
    for name in ("a.yml", "b.yml", "registry.yml"):
        (internal / name).write_text("x: 1\n")
    monkeypatch.setattr(ws, "INTERNAL_RESOURCES_DIR", internal)
    # A file system that lists the folder in name order.
    listing = Path.iterdir
    monkeypatch.setattr(Path, "iterdir", lambda self: iter(sorted(listing(self))))
    copy = shutil.copy2

    def disk_full(src, dst, **kwargs):
        if Path(src).name == "b.yml":
            raise OSError(28, "No space left on device")
        return copy(src, dst, **kwargs)

    monkeypatch.setattr(ws.shutil, "copy2", disk_full)
    with pytest.raises(OSError):
        init_workspace()
    monkeypatch.setattr(ws.shutil, "copy2", copy)

    init_workspace(force=force)

    assert sorted(p.name for p in workspace.iterdir()) == [
        ".env",
        "a.yml",
        "b.yml",
        "registry.yml",
    ]


def _workspace_with_tag(tmp_path, monkeypatch, tag):
    workspace = tmp_path / ".odctl"
    workspace.mkdir()
    (workspace / ".env").write_text(f"# generated\nTAG={tag}\n")
    monkeypatch.setattr("odctl.workspace.get_workspace_dir", lambda: workspace)
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "0.8.0")
    monkeypatch.delenv("TAG", raising=False)


def test_stale_workspace_tag_is_reported(tmp_path, monkeypatch):
    from odctl.workspace import stale_workspace_tag

    _workspace_with_tag(tmp_path, monkeypatch, "0.7.0")
    assert stale_workspace_tag() == "0.7.0"


def test_matching_workspace_tag_is_not_reported(tmp_path, monkeypatch):
    from odctl.workspace import stale_workspace_tag

    _workspace_with_tag(tmp_path, monkeypatch, "0.8.0")
    assert stale_workspace_tag() is None


def test_shell_tag_is_an_explicit_choice(tmp_path, monkeypatch):
    from odctl.workspace import stale_workspace_tag

    _workspace_with_tag(tmp_path, monkeypatch, "0.7.0")
    monkeypatch.setenv("TAG", "0.7.0")
    assert stale_workspace_tag() is None


# The TAG lines hunt4's env_probe.py tried with CLI 1.10.0, each with the warning
# that matches the TAG Compose runs: the last TAG line, with `export` and the spaces
# around `=` dropped and an inline comment removed.
TAG_LINES = [
    ("export TAG=1.9.0\n", "1.9.0"),
    ("TAG = 1.9.0\n", "1.9.0"),
    ("TAG=1.10.0 # pinned\n", None),
    ("TAG=1.9.0\nTAG=1.10.0\n", None),
    ("TAG=1.10.0\nTAG=1.9.0\n", "1.9.0"),
]


@pytest.mark.parametrize("text, stale", TAG_LINES, ids=[t for t, _ in TAG_LINES])
def test_the_stale_check_reads_the_tag_compose_runs(tmp_path, monkeypatch, text, stale):
    """The check read the first TAG line and kept `export`, while the tag odctl shows
    and Compose runs comes from the last one."""
    from odctl.workspace import stale_workspace_tag

    workspace = tmp_path / ".odctl"
    workspace.mkdir()
    (workspace / ".env").write_text(text)
    monkeypatch.setattr("odctl.workspace.get_workspace_dir", lambda: workspace)
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "1.10.0")

    assert stale_workspace_tag() == stale


@pytest.mark.parametrize(
    "env", ["TAG=\n", "TZ=UTC\n", None], ids=["empty", "no TAG", "no .env"]
)
def test_a_workspace_without_a_tag_runs_the_cli_version(tmp_path, monkeypatch, env):
    """Compose's `${TAG:-latest}` ran `latest` for a workspace that sets no TAG, the
    case #127 fixed for a machine with no workspace."""
    from odctl import config
    from odctl.docker import resolve_image_tag
    from odctl.workspace import default_tag_to_cli_version

    workspace = tmp_path / ".odctl"
    workspace.mkdir()
    if env is not None:
        (workspace / ".env").write_text(env)
    monkeypatch.setattr(config, "get_workspace_dir", lambda: workspace)
    monkeypatch.setattr("odctl.workspace.get_workspace_dir", lambda: workspace)
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "1.10.0")

    default_tag_to_cli_version()

    assert resolve_image_tag() == "1.10.0"


def test_no_workspace_is_not_reported(tmp_path, monkeypatch):
    from odctl.workspace import stale_workspace_tag

    monkeypatch.setattr(
        "odctl.workspace.get_workspace_dir", lambda: tmp_path / ".odctl"
    )
    monkeypatch.delenv("TAG", raising=False)
    assert stale_workspace_tag() is None


def test_stale_workspace_warns_on_every_command_but_init(tmp_path, monkeypatch):
    """An old workspace changes what list shows, not only what up starts."""
    from typer.testing import CliRunner

    from odctl.main import app

    _workspace_with_tag(tmp_path, monkeypatch, "0.7.0")
    runner = CliRunner()

    listed = runner.invoke(app, ["list"])
    assert "TAG=0.7.0" in listed.stdout

    init_help = runner.invoke(app, ["init", "--help"])
    assert "TAG=0.7.0" not in init_help.stdout


def test_tag_defaults_to_the_cli_version_without_a_workspace(tmp_path, monkeypatch):
    """Without a workspace the images used to run as `latest`, and a cached older
    `latest` kept running after an upgrade (#127)."""
    import os

    from odctl.workspace import default_tag_to_cli_version

    monkeypatch.setattr(
        "odctl.workspace.get_workspace_dir", lambda: tmp_path / ".odctl"
    )
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "1.0.1")
    default_tag_to_cli_version()
    assert os.environ["TAG"] == "1.0.1"


def test_tag_is_left_alone_with_a_workspace_or_a_shell_tag(tmp_path, monkeypatch):
    import os

    from odctl.workspace import default_tag_to_cli_version

    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "1.0.1")

    workspace = tmp_path / ".odctl"
    workspace.mkdir()
    (workspace / ".env").write_text("TAG=0.9.0\n")
    monkeypatch.setattr("odctl.workspace.get_workspace_dir", lambda: workspace)
    default_tag_to_cli_version()
    assert "TAG" not in os.environ, "the workspace's .env decides the tag"

    monkeypatch.setattr("odctl.workspace.get_workspace_dir", lambda: tmp_path / "none")
    monkeypatch.setenv("TAG", "0.10.0")
    default_tag_to_cli_version()
    assert os.environ["TAG"] == "0.10.0"


def test_cli_commands_resolve_the_cli_version_without_a_workspace(
    tmp_path, monkeypatch
):
    """The tag odctl checks before starting is the one compose will use."""
    from typer.testing import CliRunner

    from odctl.docker import resolve_image_tag
    from odctl.main import app

    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "1.0.1")
    CliRunner().invoke(app, ["list"])
    assert resolve_image_tag() == "1.0.1"


def test_init_writes_the_env_file_byte_for_byte(tmp_path, monkeypatch):
    """Pins the `.env` that `odctl init` writes, which `gen_pages.env_keys` reads."""
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr("odctl.workspace.get_cli_version", lambda: "9.9.9")
    internal_dir = tmp_path / "internal"
    internal_dir.mkdir()
    monkeypatch.setattr("odctl.workspace.INTERNAL_RESOURCES_DIR", internal_dir)

    init_workspace(force=False)

    assert (tmp_path / ".odctl" / ".env").read_text() == (
        "# Auto-generated by Open Data Stack CLI v9.9.9\n"
        "TAG=9.9.9\n"
        "TZ=UTC\n"
        "\n"
        "# desflow server version. A value fixes it, 1.6.0 or later. Empty means\n"
        "# the newest release at each `odctl up` of a desflow profile.\n"
        '# DESFLOW_VERSION="1.7.0"\n'
        'DESFLOW_VERSION=""\n'
        "\n"
        "# ag-ui-kit version. A value fixes it, 0.6.0 or later. Empty means\n"
        "# the newest release at each `odctl up` of the ag-ui-kit profile.\n"
        '# AG_UI_KIT_VERSION="0.6.0"\n'
        'AG_UI_KIT_VERSION=""\n'
        "# One more agent for the gallery of ag-ui-kit, which already runs: the\n"
        "# address of its AG-UI endpoint, as a container reaches it.\n"
        '# AG_UI_KIT_AGENT="http://host.docker.internal:8000/"\n'
        'AG_UI_KIT_AGENT=""\n'
        "# API keys for the apps of the gallery that name a model in the cloud.\n"
        "# An app with a model of Ollama needs none.\n"
        'OPENAI_API_KEY=""\n'
        'ANTHROPIC_API_KEY=""\n'
        'GOOGLE_API_KEY=""\n'
        "\n"
        "# Airflow Additional Dependencies\n"
        '# _AIRFLOW_PIP_DEPS="scikit-learn"\n'
        '_AIRFLOW_PIP_DEPS=""\n'
        "\n"
        "# MLOps Additional Dependencies\n"
        '# _MLOPS_PIP_DEPS="pyod river"\n'
        '_MLOPS_PIP_DEPS=""\n'
        "\n"
        "# Airflow lineage: where Airflow sends OpenLineage events. Empty\n"
        "# means Airflow sends none. Marquez is the lineage profile.\n"
        "# AIRFLOW_OPENLINEAGE_TRANSPORT='"
        '{"type": "http", "url": "http://marquez-api:5000"}\'\n'
        'AIRFLOW_OPENLINEAGE_TRANSPORT=""\n'
        "\n"
        "# OpenMetadata Ingestion Additional Dependencies\n"
        '# _METADATA_PIP_DEPS="faker"\n'
        '_METADATA_PIP_DEPS=""\n'
        "\n"
        "# OpenMetadata AutoPilot\n"
        "# When a service is added in the OpenMetadata UI, AutoPilot creates\n"
        "# and runs default agents for it. It is off unless this is true.\n"
        '# METADATA_AUTOPILOT="true"\n'
        'METADATA_AUTOPILOT="false"\n'
        "\n"
        "# MLflow Model Server target: models:/<name>@<alias>,\n"
        "# runs:/<run-id>/<artifact-path>, or an s3:// path\n"
        '# MODEL_URI="models:/my-model@champion"\n'
        'MODEL_URI=""\n'
        "\n"
        "# Model server on the host, such as Ollama, LM Studio or llama.cpp's\n"
        "# server, as the containers reach it: an OpenAI-compatible base URL.\n"
        "# Empty means Ollama at http://host.docker.internal:11434/v1.\n"
        '# LLM_BASE_URL="http://host.docker.internal:1234/v1"\n'
        'LLM_BASE_URL=""\n'
        "# The model the services call by default, such as Trino's ai\n"
        "# catalog. `odctl check llm` lists the models the server has.\n"
        "# Empty means none: Trino then starts without its ai catalog.\n"
        '# LLM_MODEL="qwen3:4b"\n'
        'LLM_MODEL=""\n'
        "# true on Docker Engine on Linux and inside WSL2, so that containers\n"
        "# resolve host.docker.internal to the host. Docker Desktop and\n"
        "# OrbStack resolve it with no setting.\n"
        '# ODCTL_HOST_GATEWAY="true"\n'
        'ODCTL_HOST_GATEWAY=""\n'
    )


def test_init_without_force_keeps_an_edited_env(tmp_path, monkeypatch):
    """A workspace made earlier keeps its own LLM_MODEL line: `init` without
    --force writes .env only when it is missing."""
    monkeypatch.chdir(tmp_path)
    internal_dir = tmp_path / "internal"
    internal_dir.mkdir()
    (internal_dir / "registry.yml").write_text("stacks: {}\n")
    monkeypatch.setattr("odctl.workspace.INTERNAL_RESOURCES_DIR", internal_dir)
    init_workspace(force=False)
    env = tmp_path / ".odctl" / ".env"
    env.write_text('LLM_MODEL="llama3.2"\n')
    init_workspace(force=False)
    assert env.read_text() == 'LLM_MODEL="llama3.2"\n'

# Contributing to odctl

This file is for people who change odctl itself: the CLI, its compose files and images, its tests and its documentation. To use odctl, start with the [documentation](https://jaehyeon.me/odctl/). For a change larger than a fix, such as a new profile, open an issue first, so the design is agreed before the work starts. [How It Works](https://jaehyeon.me/odctl/latest/how-it-works/) shows how the parts fit together.

## Set Up

odctl uses [uv](https://docs.astral.sh/uv/) and needs Docker. Clone the repository, install the dependencies and the project in development mode, and install the pre-commit hooks, which run the formatting and type checks on each commit. The `mcp` extra holds the dependencies of the MCP server, which the tests need:

```bash
git clone https://github.com/jaehyeon-kim/odctl.git
cd odctl
uv sync --extra mcp
uvx pre-commit install
```

Exporting the diagrams also needs draw.io, Chrome and ffmpeg.

## Code Map

| Path | Contents |
|---|---|
| `src/odctl/main.py` | the Typer CLI (`list`, `explain`, `ps`, `info`, `init`, `pull`, `up`, `down`, `logs`, `restart`, `recreate`, `mcp`, and the `check` group with `check llm`, whose check is in `llm.py`) |
| `src/odctl/mcp_server.py` | the MCP server of `odctl mcp`: each tool calls the command of the same name in `main.py` |
| `src/odctl/models.py`, `reports.py` | the models of the `--json` output of `list`, `explain`, `ps`, `info` and `check llm`, and the functions that build them; `ui.py` renders the same models as tables and panels |
| `src/odctl/registry.py`, `resources/registry.yml` | profiles, the services in each, dependencies, ports and usage text |
| `src/odctl/planner.py`, `docker.py`, `projects.py`, `logs.py`, `workspace.py`, `config.py`, `ui.py` | startup order, Docker Compose calls with the host gateway override, `restart` and `recreate`, and `logs`, each with one Compose project per file as `up` runs them, the `.odctl` workspace, settings, terminal output |
| `src/odctl/image_versions.py` | the versions of the desflow and ag-ui-kit images for `up`, `pull` and `recreate`: `DESFLOW_VERSION` and `AG_UI_KIT_VERSION`, or the newest release on PyPI, or the newest image on the machine |
| `src/odctl/resources/compose-*.yml` | one compose file per area (kafka, flink, spark, store, analytics, mlops, orch, obsv, metadata, aieng, infra, deps) |
| `src/odctl/resources/docker/` | odctl's own images (postgres, mlflow, airflow, spark, flink, feast), published to `ghcr.io/jaehyeon-kim/odctl/<name>:<version>` |
| `src/odctl/resources/deps/` | the `deps` image: connector and engine jars built or downloaded into the `odctl-shared-deps` volume; versions in `versions.env` |
| `scripts/gen_pages.py` | builds a page per technology, the CLI reference and the JSON Output page at docs build time, from `registry.yml`, the compose files, `--help` and the models in `src/odctl/models.py`; run directly, it writes the folder `skills/odctl/` and the plugin's manifests and MCP files, which tests keep in step |
| `scripts/local_links.py`, `scripts/llmstxt_sections.py`, `scripts/release_links.py` | MkDocs hooks: clickable local addresses, the `llms.txt` sections from the nav, and links to files on `main` pointed at the release tag `v<version>` |
| `scripts/diagrams.py`, `docs/assets/diagrams/*.drawio` | exports each draw.io diagram to the PNG, or GIF for steps, that the docs use, and writes a still PNG of each GIF's last frame beside it; `_legend.drawio` holds the shared shapes; `tests/test_diagrams.py` checks the exports and the stills |
| `docs/images/` | screenshots of the services' web UIs and the terminal |
| `image/` | the README's diagram and recording, with the recording's still; they stay here because the PyPI page of every released version links them on `main` |
| `.github/scripts/smoke.sh` | the e2e assertions per profile group, which run the guide snippets and each guide's Runnable Example; `select-profiles.py` chooses the groups |
| `.github/scripts/mcp_check.py` | takes the place of `claude` when `smoke.sh` runs a guide's `claude mcp add` line: it connects to the server and calls one of its tools |
| `docs/snippets/` | the code each guide, Getting Started, Everyday Commands and the AI Assistants pages show, one folder per topic: guides that continue one another share a folder |
| `scripts/skill/` | the hand-written sources of the skill: `SKILL.md` with its rules and `references/testing.md`; `scripts/skill/evals/` holds the evaluation of the skill, which is not shipped |
| `skills/odctl/` | the odctl skill for AI assistants, a folder generated and copied by `scripts/gen_pages.py` from `scripts/skill/`, the registry, the compose files and the CLI: `SKILL.md` and `references/` |
| `.claude-plugin/`, `.codex-plugin/`, `.antigravity-plugin/`, `.agents/plugins/` | the plugin's manifest for each tool and the marketplace files of Claude Code and Codex, written by `scripts/gen_pages.py` with the version of `pyproject.toml`; edit them there, not by hand |
| `mcp_config.json` | the MCP server entry that Antigravity reads at the plugin root, written by `scripts/gen_pages.py`; Claude Code and Codex read the same entry from their `plugin.json`, because a root `.mcp.json` would also be this repository's own project MCP file |
| `docs/` | MkDocs Material site, versioned with mike, one version per minor release, which `scripts/deploy_docs.sh` deploys from `main`; `docs/about/` holds the Changelog |
| `scripts/release_notes.py` | prints one version's Changelog section, the text of its GitHub release |

## Tests

```bash
uv run --extra mcp pytest tests/ -q
uvx pre-commit run --all-files                    # ruff, ruff format, mypy, ShellCheck, whitespace, YAML, TOML
DISABLE_MKDOCS_2_WARNING=true uv run mkdocs build --strict
uv run mkdocs serve -a 127.0.0.1:8000             # docs at http://127.0.0.1:8000/odctl/
uv run python scripts/gen_pages.py                # regenerate skills/odctl/ and the plugin files
uv run python scripts/diagrams.py [name ...]      # export diagrams; needs draw.io, Chrome and ffmpeg
```

Each layer checks one thing:

- `tests/` checks the CLI, the registry, the compose files, the docs and the generated pages, with no container running.
- The strict docs build fails on a broken link or anchor.
- The e2e tests start each profile group and run `.github/scripts/smoke.sh` on it. A running container is not enough: the script checks that the profile does its job, such as a Kafka consumer reading a message or a Flink job committing to Iceberg. It also runs each guide's snippets and Runnable Example.

Run the unit suite in full once before a push or a pull request, not before each commit. While fixing, run only the failed tests (`pytest --lf`) and the tests of the files you changed. Run the strict build when `docs/`, `mkdocs.yml` or an input of `scripts/gen_pages.py` changed: `registry.yml`, a compose file, a command's `--help` text, or `src/odctl/models.py`.

A pull request runs these checks:

- pre-commit;
- the unit tests on each supported Python version, and at the lowest dependency versions `pyproject.toml` allows, once without the `mcp` extra and once with it;
- the plugin job, which runs `claude plugin validate --strict` on the Claude Code manifest and marketplace and `agy plugin validate --strict` on the Antigravity plugin;
- the strict docs build;
- the image builds, when an image input changed.

e2e runs only on a tag and on a manual run. odctl runs images tagged with its own version, and the images of an unreleased version do not exist yet.

To check a profile on your machine, do what the e2e job does:

1. Install the CLI with `uv tool install ".[mcp]"`. `smoke.sh` ends by starting `odctl mcp`, which needs the extra.
2. Run `odctl init`.
3. Export `LLM_BASE_URL=http://host.docker.internal:18434/v1`, the port of the model server stub that `smoke.sh` starts, and on Docker Engine on Linux also `ODCTL_HOST_GATEWAY=true`, as the e2e job sets them. The host model checks need both before the profile starts.
4. Start the profile with `odctl up <profile>`. Run one `odctl up` at a time.
5. Run `.github/scripts/smoke.sh <profile>`.

For a group name with a colon, such as `metadata:examples`, the e2e job starts the profile before the colon (`odctl up metadata`) and passes the whole name to `smoke.sh` (`smoke.sh metadata:examples`). When no image definition changed since the last release, you can give the last release's images the new version's tag for the test, and remove those tags afterwards.

## Rules

- **Images follow the CLI version.** odctl runs its own images at its own version (`TAG`), never `latest`: Docker does not pull a tag it already has, so a cached `latest` keeps running old code. Third-party images are pinned to a version and updated by Renovate. The desflow and ag-ui-kit images are the exception: `DESFLOW_VERSION` and `AG_UI_KIT_VERSION`, or the newest release on PyPI, set their versions (`src/odctl/image_versions.py`).
- **Bind to 127.0.0.1.** Every published port binds to `127.0.0.1`, not all interfaces.
- **One profile per tool**, with `-lite` and `-full` variants where a tool has a small and a clustered form (`kafka-lite`, `kafka-full`).
- **Fixed container names.** Every service has a `container_name`, so `odctl up` cannot scale a service; several copies are separate named services (Flink's `taskmanager-a` and `taskmanager-b`).
- **A feature merges only with its docs.** Each command, option, profile and `.env` key needs a tested example on a guide, Getting Started or How It Works, a reference entry (the CLI reference, a profile page or How It Works), and a place in the skill. `test_every_feature_has_its_docs` checks this, and its short list of exceptions gives a reason for each.
- **What stays stable in 1.x.** [What Stays Stable in 1.x](https://jaehyeon.me/odctl/latest/how-it-works/#what-stays-stable-in-1x) lists what every 1.x release keeps. Removing or renaming a profile, an `.env` key that odctl reads, a named volume, a workspace file, a JSON key, an MCP tool or an MCP tool's parameter, changing a published port's number, or changing the type of a JSON value, waits for 2.0. Adding a profile, a port, an `.env` key, a JSON key, an MCP tool or an optional MCP parameter breaks nothing. Any other change of behaviour gets an Upgrading line in the Changelog.
- **Renovate** opens its pull requests on Mondays, with image updates grouped by compose file. Agree a change to its configuration (`.github/renovate.json`) with the maintainer first.

## Add a Profile

1. Add the services to the compose file of their area in `src/odctl/resources/`, following the Rules: a pinned image, a `container_name`, and ports bound to `127.0.0.1`. A new area needs its entry in `TECH_GROUPS` in `scripts/gen_pages.py`. Give each new image a role in `CONTAINER_ROLES` in `src/odctl/ui.py`, which `odctl explain` prints for its service; `tests/test_ui.py` fails until you do.
2. Add the profile to `src/odctl/resources/registry.yml`: its compose file, description, profiles, dependencies, role and usage text. `scripts/gen_pages.py` builds its page from this entry and the compose file.
3. Add its checks to `.github/scripts/smoke.sh`, and its group to `GROUPS` in `.github/scripts/select-profiles.py`.
4. Add the technology to the README diagram, `image/diagram.drawio`, then export it. `test_readme_diagram_names_every_technology` fails until you do.
5. Give it a tested example on a guide, Getting Started or How It Works, then run `scripts/gen_pages.py` to update the skill.

## Add a Command or Option

Add it to `src/odctl/main.py` with its `--help` text, which the CLI reference is built from. Give it a tested example on a guide, Getting Started or How It Works. Then run `scripts/gen_pages.py` to update the skill.

## Write the Docs

- **Generated pages.** The profile pages, the CLI reference and the JSON Output page are generated by `scripts/gen_pages.py` during the build, from `registry.yml`, the compose files, the commands and the models in `src/odctl/models.py`. Change those, not the pages, and do not copy versions or ports into hand-written guides.
- **Code blocks are copies.** Guide code lives in `docs/snippets/<guide>/`, one section per step (`# --8<-- [start:name]`), and Getting Started, How It Works and the AI Assistants pages follow the same rule (`docs/snippets/ai/commands.sh`, which `smoke.sh` does not run, because its commands install tools into your home folder). A block labelled `title="path:section"` or `title="path"` is a copy of that section or file, checked by `tests/test_docs.py`. Pages use copies, not `--8<--` includes, so the Markdown reads correctly on GitHub. The example app of the Agent Chat guide is in `src/odctl/resources/ag-ui-kit/` instead, because `odctl init` copies it too. A topic has a Runnable Example, `example.sh` or `example.py` in its folder. `smoke.sh` runs the same sections and examples, and `select-profiles.py` maps each snippet folder to the e2e groups that run it.
- **Guides.** Each guide says which pages it builds on, the output of every step, and where a value it quotes is set. A page has at most 10 `##` headings and 15 in all.
- **Writing.** Plain English for readers whose first language is not English. Headings use title case, keeping product names such as `odctl` as they are, and do not start with "The". No em or en dashes. Each Markdown paragraph is one line, never hard-wrapped.
- **Diagrams.** Copy shapes from `docs/assets/diagrams/_legend.drawio`, and export with `scripts/diagrams.py`.

## Pull Requests

Work on a branch from `main` and open a pull request against `main`. Before you push, run pre-commit, the unit tests, and the strict build when the docs changed. Describe each change to ports, profiles, `.env` keys, volumes or workspace files in the pull request, so that the release can add an Upgrading line to the Changelog (`docs/about/changelog.md`).

## Releases

The maintainer releases. These steps are written down so that each release is the same:

1. Bump `version` in `pyproject.toml`, run `uv lock`, run `uv run python scripts/gen_pages.py`, which writes the new version into the plugin manifests (`tests/test_plugin.py` fails while one differs), and add the release to `docs/about/changelog.md`, with an Upgrading line for any change to ports, profiles, `.env` keys, volumes or workspace files. When it reaches `main`, the docs deploy as its minor version, such as 1.9, with `latest` on it, and replace that minor's earlier docs; no patch version is listed on the site.
2. Once the `main` pipeline for that commit is green, push tag `vX.Y.Z` on it. A tag on a commit whose checks fail builds no images and cannot be released until it is moved. The tag pipeline builds and pushes the `X.Y.Z` images, then runs e2e for every profile group (about 25 minutes).
3. Publish the GitHub release with that version's Changelog section as its text, so the two never differ: `python scripts/release_notes.py X.Y.Z > /tmp/notes.md`, then `gh release create vX.Y.Z --title vX.Y.Z --notes-file /tmp/notes.md`. `publish.yml` waits for the tag pipeline and uploads to PyPI only when every unit test job and every e2e job in it passed and every `X.Y.Z` image is in ghcr; neither check can be skipped.

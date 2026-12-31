# Open Data Stack (odctl)

![CI Status](https://img.shields.io/github/actions/workflow/status/jaehyeon-kim/odctl/pipeline.yml?branch=main&label=CI) ![PyPI Version](https://img.shields.io/pypi/v/odctl) ![Python Versions](https://img.shields.io/pypi/pyversions/odctl) ![License](https://img.shields.io/github/license/jaehyeon-kim/odctl)

**Run an open data stack on your machine, with its services already connected, from one command.**

![odctl architecture](https://raw.githubusercontent.com/jaehyeon-kim/odctl/refs/heads/main/image/diagram.png)

odctl is a command-line tool that runs an open data stack on your machine with Docker Compose: Kafka, Flink, Spark, Iceberg, Trino, ClickHouse, MLflow, Feast, Airflow and more. You name the profiles you want, such as `kafka-lite` or `airflow`, and odctl starts them together with the services they depend on.

To see why it exists and how it differs from plain Docker Compose, read [Why odctl](https://jaehyeon.me/odctl/latest/about/why-odctl/).

Documentation: [jaehyeon.me/odctl](https://jaehyeon.me/odctl/). It covers every profile with its ports, images and memory limits, the CLI reference, guides and troubleshooting.

## Quick Start

These commands install odctl, create a workspace, list the profiles, start three of them and stop everything:

```bash
uv tool install odctl         # needs Docker running and Python 3.10 or later
odctl init                    # copy the compose files and settings into ./.odctl
odctl list                    # show the profiles
odctl up kafka-lite flink-lite spark-lite
odctl down --all
```

`odctl up` starts the profiles each one depends on first, here PostgreSQL, SeaweedFS (S3) and the Iceberg REST catalog. See [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/) for more.

![Installing odctl, previewing what flink-lite starts, starting kafka-lite, listing the containers and stopping them](https://raw.githubusercontent.com/jaehyeon-kim/odctl/refs/heads/main/image/demo.gif)

The [CLI Reference](https://jaehyeon.me/odctl/latest/cli/) lists every command with its options, and [Everyday Commands](https://jaehyeon.me/odctl/latest/everyday-commands/) runs most of them on one profile.

## Installation

odctl needs Docker running and Python 3.10 or later. [Requirements](https://jaehyeon.me/odctl/latest/getting-started/#requirements) says how much memory to give Docker. Install odctl into its own environment:

```bash
uv tool install odctl
# or
pipx install odctl
```

## Settings

`odctl init` copies the Compose files and the settings into `.odctl`. Edit a file there, then run `odctl recreate <profile>` to apply the change. [Stack Settings](https://jaehyeon.me/odctl/latest/guides/customise/) changes a memory limit, a port and the extra Python packages.

## JSON for Scripts

`odctl list`, `odctl explain`, `odctl ps`, `odctl info` and `odctl check llm` print one JSON document with `--json`. [JSON Output](https://jaehyeon.me/odctl/latest/json-output/) lists the keys.

## AI Assistants

odctl has a plugin for Claude Code, Codex and Antigravity. It installs an agent skill, which tells an assistant which profile to start and how to reach each service, and the `odctl mcp` server, which gives it odctl's commands as tools and starts read-only. The plugin does not install odctl, so install it with the `mcp` extra first:

```bash
uv tool install 'odctl[mcp]'
# or, if you installed odctl with pipx
pipx install --force 'odctl[mcp]'
```

Then install the plugin with the line of your tool:

```bash
claude plugin marketplace add jaehyeon-kim/odctl && claude plugin install odctl@odctl   # Claude Code
codex plugin marketplace add jaehyeon-kim/odctl && codex plugin add odctl@odctl         # Codex
agy plugin install https://github.com/jaehyeon-kim/odctl                                # Antigravity
```

[AI Assistants](https://jaehyeon.me/odctl/latest/ai/) covers the plugin, the skill, the MCP server and `llms.txt`.

## Versions

odctl follows semantic versioning from 1.0, so a later 1.x release does not break a project that pins `odctl>=1.0,<2`; [What Stays Stable in 1.x](https://jaehyeon.me/odctl/latest/how-it-works/#what-stays-stable-in-1x) lists what that covers. The [Changelog](https://jaehyeon.me/odctl/latest/about/changelog/) shows what each release changed.

## Related Reading

Blog posts about odctl and the projects built on it are tagged [odctl](https://jaehyeon.me/tags/odctl/) on jaehyeon.me.

Projects that use odctl:

- [benchtop](https://github.com/jaehyeon-kim/benchtop): hands-on data engineering and machine learning demos that run locally, each on the odctl stack.
- [desflow](https://github.com/jaehyeon-kim/desflow) ([docs](https://jaehyeon.me/desflow/)): a SimPy library for simulations that stream to Kafka, PostgreSQL, Redis and Iceberg; its examples and integration tests run their infrastructure with odctl.
- [ag-ui-kit](https://github.com/jaehyeon-kim/ag-ui-kit) ([docs](https://jaehyeon.me/ag-ui-kit/)): chat interfaces for AI agents, on the web and in the terminal; the `ag-ui-kit` profile runs its gallery of agent apps.
- [agentic-analytics-system](https://github.com/jaehyeon-kim/agentic-analytics-system): conversational analytics over an Iceberg lakehouse, with Trino, Iceberg and object storage started by odctl.

## Contributing

Pull requests are welcome. [CONTRIBUTING.md](https://github.com/jaehyeon-kim/odctl/blob/main/CONTRIBUTING.md) explains how to set up the repository, run the tests, add a profile or a command, and write the docs.

## License

This project is licensed under the Apache License 2.0. See the [LICENSE](LICENSE) file for details.

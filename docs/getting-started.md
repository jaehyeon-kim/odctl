# Getting Started

This page installs odctl, starts a first profile, shows its state and stops it. The recording shows the main steps: install odctl, preview a profile, start it, list the containers and stop them.

![Installing odctl, previewing what flink-lite starts, starting kafka-lite, listing the containers and stopping them](assets/demo.gif)

## Requirements

- Docker Engine or Docker Desktop, running. Give Docker 8 to 16 GB of memory.
- Python 3.10 or later.

## Install

odctl is a command-line tool, so install it into its own environment with uv or pipx:

=== "uv"

    ```bash title="docs/snippets/getting-started/commands.sh:install-uv"
    uv tool install odctl
    ```

=== "pipx"

    ```bash title="docs/snippets/getting-started/commands.sh:install-pipx"
    pipx install odctl
    ```

`pip install odctl` also works. `odctl --help` then lists the commands.

## Create a Workspace

Run this in the folder of your project:

```bash title="docs/snippets/getting-started/commands.sh:init"
odctl init
```

It prints `Workspace initialized!` with the path of the new folder. The command copies the compose files and their settings into `.odctl` in the current directory, and writes `.odctl/.env` with `TAG` set to the CLI version. odctl reads from `.odctl` whenever it exists, so you can edit any file there. [Workspace](how-it-works.md#workspace) explains what changes with and without it, and how to customise it.

## Start a Profile

A [profile](how-it-works.md#profiles) is a named group of services that start together. This lists every profile:

```bash title="docs/snippets/getting-started/commands.sh:list"
odctl list
```

`kafka-lite` is a small one: a Kafka broker, a schema registry, Kafka Connect and a web UI. Start it:

```bash title="docs/snippets/getting-started/commands.sh:up"
odctl up kafka-lite
```

odctl starts what `kafka-lite` depends on first, then Kafka. The first start downloads the images. It waits until the services are running, and healthy where they define a health check, then prints `All requested profiles successfully started!`.

Open Kafka UI at `http://127.0.0.1:8086`. It shows the cluster with its one broker. This prints the address of each service of the profile:

```bash title="docs/snippets/getting-started/commands.sh:explain"
odctl explain kafka-lite
```

## List the Containers { #see-what-is-running }

This lists the containers of the profile, with their state, health and ports:

```bash title="docs/snippets/getting-started/commands.sh:ps"
odctl ps kafka-lite
```

```text
🌟 Active Profiles: kafka-lite

┏━━━━━━━━━━━┳━━━━━━━━━━┳━━━━━━━━━┳━━━━━━━━━┳━━━━━━━━━━━━━━━━━┓
┃ Container ┃ Service  ┃ State   ┃ Health  ┃ Ports           ┃
┡━━━━━━━━━━━╇━━━━━━━━━━╇━━━━━━━━━╇━━━━━━━━━╇━━━━━━━━━━━━━━━━━┩
│ connect   │ connect  │ running │ -       │ 8083 → 8083/tcp │
│ kafka     │ kafka    │ running │ -       │ 9092 → 9092/tcp │
│ kafka-ui  │ kafka-ui │ running │ -       │ 8086 → 8080/tcp │
│ karapace  │ karapace │ running │ healthy │ 8081 → 8081/tcp │
└───────────┴──────────┴─────────┴─────────┴─────────────────┘
```

A dash under Health means the service has no health check. The [Kafka guide](guides/kafka.md) creates a topic on this broker and writes to it.

## Stop a Profile

This stops the profile and removes its containers:

```bash title="docs/snippets/getting-started/commands.sh:down"
odctl down kafka-lite
```

It prints `Teardown complete.` The data inside the containers goes with them, as [Where Data Lives](how-it-works.md#where-data-lives) explains. [Manage a Profile](manage-a-profile.md) shows the rest: previewing a start or a stop, logs, a restart, and JSON for scripts.

## Code in the Guides

Every command and file on these pages is in the repository under [`docs/snippets`](https://github.com/jaehyeon-kim/odctl/tree/main/docs/snippets), one folder per topic. A code block whose title names a file is a copy of that file, or of the section after the colon. The links on the published site point at the release that the docs describe.

## Use It with an AI Assistant

An AI coding assistant can run odctl. The [AI Assistants](ai/index.md) section explains the odctl [plugin](ai/plugin.md), which installs the [agent skill](ai/agent-skill.md) and the [MCP server](ai/mcp-server.md) in Claude Code, Codex and Antigravity. The skill tells an assistant which profile to start and how to reach each service, and the server gives it odctl's commands as tools. The site also publishes [`llms.txt`](https://jaehyeon.me/odctl/llms.txt), an index of these pages for assistants.

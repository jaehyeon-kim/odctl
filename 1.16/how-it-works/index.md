# How It Works

This page explains how odctl chooses, starts and reaches its services, where their data lives and how to change them. It builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md).

## Profiles

A profile is a named group of services that start together, such as `kafka-lite` or `airflow`. odctl uses Docker Compose profiles: each service in a compose file lists the profiles it belongs to. `registry.yml` lists every profile, the compose file it lives in and the profiles it depends on. A tool with a small and a clustered form has two profiles, `-lite` and `-full`, such as `kafka-lite` with one broker and `kafka-full` with three. `odctl list` prints every profile, and [Profiles](https://jaehyeon.me/odctl/latest/profiles/index.md) has a page for each one.

## What `odctl up` Does

Take `odctl up flink-lite` as an example. Flink keeps its tables in Iceberg, so it needs the Iceberg REST catalog. The catalog keeps its metadata in PostgreSQL and its files in SeaweedFS, an object store with an S3 API. All of them need the shared jars in `deps`.

odctl reads these links from `registry.yml` and starts the profiles from left to right:

1. `deps` copies connectors and jars into a shared Docker volume, creates the `odctl` network, and exits.
1. `postgres` and `storage` start, and odctl waits until they are healthy.
1. `catalog` starts once both are healthy.
1. `flink-lite` starts last.

This command prints the plan without starting anything:

```bash
odctl up flink-lite --dry-run
```

It lists each compose file with its profiles, from `compose-deps.yml` with `deps` to `compose-flink.yml` with `flink-lite`. Each [profile page](https://jaehyeon.me/odctl/latest/profiles/index.md) lists what its profile also starts.

### Dependencies and the Start Order

Each profile lists the profiles it needs under `depends_on` in `registry.yml`. odctl follows those lists from the profiles you name, one level at a time, until no new profile appears. It then sorts the result: `deps` first, `postgres` and `storage` next, `catalog` and `valkey` after them, and every other profile last, in alphabetical order.

The profiles are then grouped by compose file, in that order, except that a file starts after the files that hold its profiles' dependencies. When the dependencies of two files point at each other, that order cannot hold, and the order above decides. Each file is started with one `docker compose up --wait`. That call returns once every service it started is running, and healthy where it has a health check, so a file starts only after the files before it are ready. `deps` is the exception: it starts attached, because its init container copies the jars and exits, and `--wait` treats an exiting container as a failure.

### Before Anything Starts

`odctl up` checks four things before it starts a container. The diagram shows them in order, and the list below explains each one:

1. **Docker is reachable.** If not, it stops.
1. **Every profile you name is in `registry.yml`.** An unknown name stops it, with the name in the error.
1. **Every service can be started.** A service that declares a profile owned by another compose file would never start, so odctl warns about it and carries on.
1. **odctl's own images exist for the tag.** It resolves `TAG` as compose does and asks the registry for each odctl image that is not already on your machine. If the registry says one is missing, odctl stops and names the tag, rather than leaving Docker to fail on one service. If the registry cannot be reached, it starts anyway, so a machine with no network can run images it pulled before.

### Which Containers a Command Touches

`down`, `ps`, `logs`, `restart` and `recreate` act only on the profiles you name, not on their dependencies. `odctl down flink-lite` stops Flink and leaves PostgreSQL, SeaweedFS and the catalog running for other profiles. odctl finds the containers by their compose labels: the project is the one the compose file names in its top-level `name:`, such as `odctl-flink`, and the service belongs to one of the named profiles. odctl runs each file as that project, so a `COMPOSE_PROJECT_NAME` set in the shell or in `.env` does not change it.

There is one exception. When a profile depends on another profile in the same compose file, both are included, because compose refuses a command on a service whose dependency is left out. `odctl down --volumes` removes the shared `deps` volume and the `odctl` network only when no other profile has a container left.

## How You Reach a Service

Every service publishes its ports on the host at `127.0.0.1` only, so a browser or client on your machine uses `http://127.0.0.1:<port>`, and other machines on your network cannot reach them. This works the same on macOS, Linux and WSL2: Docker Desktop forwards the port to the host's `127.0.0.1`, and WSL2 forwards it to Windows' `localhost`. To open a port to your network, remove `127.0.0.1:` from its line in `.odctl/compose-*.yml` and run `odctl recreate <profile>`. Each profile page lists the ports.

Inside Docker, services reach each other by name on the `odctl` network, for example `http://catalog:8181` or `broker-1:19092` for Kafka. A container of your own reaches them the same way when it joins that network:

```bash
docker run --rm --network odctl curlimages/curl:8.17.0 -s http://catalog:8181/v1/config
```

With the `catalog` profile running, it prints the catalog's configuration as JSON, which starts with `{"defaults":`.

A service that calls a model server on the host, such as Ollama or LM Studio, reaches the host at `host.docker.internal`, and finds the server's address in `LLM_BASE_URL`. Docker Desktop and OrbStack resolve that name by themselves; Docker Engine on Linux and inside WSL2 needs `ODCTL_HOST_GATEWAY=true` in `.env`. [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/index.md) covers each platform.

## Where Data Lives

Most services keep their data inside their containers. PostgreSQL, SeaweedFS, ClickHouse with its Keeper, and Fluss's ZooKeeper are the exception: their images declare data volumes, so Docker gives each of these containers unnamed volumes, which a recreate passes on to the new container. The Kafka image declares three volumes too, so `kafka`, `kafka-1` to `kafka-3` and `connect` get unnamed volumes. Kafka keeps its topics in `/tmp/kafka-logs` inside the container, not in those volumes, so a recreate loses a topic's data. Label Studio keeps its uploaded files in the named volume `label-studio-data`, and ag-ui-kit its conversations in `ag-ui-kit-data`.

| Command                | Containers                                                                                                                                                                                                                   | Your data                                                                                                                                                                                                  |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `odctl restart`        | kept                                                                                                                                                                                                                         | kept                                                                                                                                                                                                       |
| `odctl recreate`       | replaced                                                                                                                                                                                                                     | lost, except in PostgreSQL, SeaweedFS, ClickHouse with its Keeper, and Fluss's ZooKeeper, which keep their volumes, Label Studio's files in `label-studio-data`, and the conversations in `ag-ui-kit-data` |
| `odctl down`           | removed                                                                                                                                                                                                                      | lost, except Label Studio's files in `label-studio-data` and the conversations in `ag-ui-kit-data`; the unnamed volumes stay on disk, unused                                                               |
| `odctl down --volumes` | removed, with the unnamed volumes and the profile's named volumes such as `spark-events-data`, `label-studio-data` and `ag-ui-kit-data`. The `odctl-shared-deps` volume is removed too once no other profile has a container | lost                                                                                                                                                                                                       |

A database, a bucket, a topic or an Iceberg table therefore lasts until its profile stops, and every `odctl up` is a clean start, except for Label Studio's files in `label-studio-data` and the conversations in `ag-ui-kit-data`. `odctl down --volumes` in place of `odctl down` also frees the disk the unnamed volumes hold. It removes only the volumes of the containers it stops, so a later `odctl down --volumes` does not remove the unnamed volumes a plain `odctl down` left; `docker volume prune` removes them, with every other unused unnamed volume on the machine. The `odctl-shared-deps` volume holds only jars, so keeping it makes the next start faster.

The Spark containers (`spark-master`, the workers and `spark-history`) share the `spark-events-data` volume for Spark's event logs. Docker keeps that volume in memory, so it holds nothing once the stack is down.

Three profiles read their code from a SeaweedFS bucket, so uploading a file deploys it, and the upload lasts as long as the bucket does. The `storage` profile creates the buckets.

| Profile    | Prefix                                                             | What it holds            | How a change is picked up                                                                                                                                                                                                                                                    |
| ---------- | ------------------------------------------------------------------ | ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `airflow`  | `s3://airflow/dags`                                                | DAG files                | Airflow's S3 DAG bundle checks the prefix every 15 seconds (`refresh_interval` in `compose-orch.yml`), and the next parse of the file picks the change up                                                                                                                    |
| `feast`    | `s3://feast/repo`, and `s3://feast/vector-repo` for `feast-vector` | the feature repositories | `feast-ui`, `feast-serve` and `feast-registry` list `repo`, and `feast-vector` lists `vector-repo`, every 15 seconds (`x-feast-repo-sync` in `compose-mlops.yml`), copy it again when it changed, and restart Feast. An empty prefix gives the repository bundled with odctl |
| `metadata` | `s3://openmetadata/connectors`                                     | connector modules        | `openmetadata-ingestion` lists the prefix every 15 seconds (`openmetadata/connector_sync.py`) and copies it again when it changed, with no restart, because each agent run imports the modules from disk                                                                     |

## Which Images Run

Most services run their project's official image, pinned to an exact version; [desflow](https://jaehyeon.me/odctl/latest/guides/desflow/index.md) and [ag-ui-kit](https://jaehyeon.me/odctl/latest/guides/ag-ui-kit/index.md) are the exceptions below. odctl builds seven images of its own and publishes them to `ghcr.io/jaehyeon-kim/odctl/`:

| Image      | Contents                                                                                                                                                  |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `deps`     | Connectors, jars and the Prometheus JMX agent, including the Iceberg REST catalog and the Kafka Connect Iceberg sink                                      |
| `postgres` | PostgreSQL 19 with pgvector, pg_textsearch and PostGIS                                                                                                    |
| `airflow`  | Airflow with the MLflow and Feast clients, the model runtimes, the Apache Kafka provider, and Evidently, Optuna, SHAP, desflow, PydanticAI and dateparser |
| `feast`    | Feast's feature server image with the Iceberg, MLflow and Trino extras, for the feature servers, the registry server and the UI                           |
| `flink`    | Flink with Python 3.12 and PyFlink, for [functions written in Python](https://jaehyeon.me/odctl/latest/guides/flink-python/index.md)                      |
| `mlflow`   | The MLflow server and model server with the model runtimes                                                                                                |
| `spark`    | Spark with the Python clients jobs use                                                                                                                    |

These seven are tagged with the CLI version through `TAG`. [Workspace](#workspace) explains how `TAG` is set with and without `odctl init`.

`odctl up` downloads the images it does not have. To download them first, for example before you go offline, pull a profile and the profiles it depends on:

```bash
odctl pull catalog
```

It prints `Fetching images for` each compose file, a `Pulled` line for each image and `All images pulled successfully!`. `odctl pull --all` pulls the images of every profile, which is many GB. To fetch newer images of the same tags as you start a profile, add `--pull`:

```bash
odctl up catalog --pull
```

The desflow and ag-ui-kit images are the two with no version in the compose files. `DESFLOW_VERSION` and `AG_UI_KIT_VERSION` in `.env` or in the shell fix their versions. While one is empty, `odctl up` of its profile runs the newest release, whose number it reads from PyPI. It never runs a `latest` tag, because Docker does not pull a tag it already has. [Choose the Version](https://jaehyeon.me/odctl/latest/guides/desflow/#choose-the-version) says what happens without a network, and why an older version of desflow needs a new database.

## Workspace

odctl runs from one of two places: the files bundled with the CLI, or a workspace that `odctl init` copies them into.

### With and Without `odctl init`

|                                 | Without a workspace                                               | With a workspace                                                                     |
| ------------------------------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| Files odctl reads               | the compose files and `registry.yml` inside the installed package | the copies in `.odctl` in the current directory                                      |
| Image tag of odctl's own images | the CLI version                                                   | the CLI version, written to `.odctl/.env` as `TAG`                                   |
| Your changes                    | none; the package is replaced on every upgrade                    | any file in `.odctl`                                                                 |
| After a CLI upgrade             | new files and images at once                                      | the old files and images, with a warning on every command until `odctl init --force` |

A `TAG` set in the shell overrides both. This shows the image the `postgres` profile would run with another tag, without changing the workspace:

```bash
TAG=1.1.0 odctl explain postgres | grep odctl/postgres
```

It prints the panel's line for the `postgres` container, with the image `ghcr.io/jaehyeon-kim/odctl/postgres:1.1.0`.

`MODEL_URI`, the model `mlflow-serve` serves, is set the same way, in the shell for `odctl up mlflow` or `odctl recreate mlflow`, with or without a workspace. [MLflow Tracking and Model Serving](https://jaehyeon.me/odctl/latest/guides/mlflow/#serve-the-model) shows the command.

odctl looks for `.odctl` in the current directory. `--workspace PATH` uses the workspace folder at `PATH` instead, such as `../shared/.odctl`, so one workspace can serve several projects. It goes before the command:

```bash
odctl --workspace ./.odctl ps catalog
```

### Customise It

`odctl init` copies everything odctl runs into `.odctl`. It copies each top-level file or folder that is missing. A folder that exists gets no new files, and `.env` is written only when it is missing or with `--force`. Running it again therefore keeps your edits.

| File                                | What to change                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ----------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `compose-*.yml`                     | Host ports, memory limits and environment variables of each service                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `registry.yml`                      | The profiles, their compose files and their dependencies                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `.env`                              | `TAG`, the time zone of the services that read it (`TZ`, `UTC` by default), the version of the desflow image (`DESFLOW_VERSION`, empty for the newest release) and of the ag-ui-kit image (`AG_UI_KIT_VERSION`, the same), the agent of ag-ui-kit's web chat (`AG_UI_KIT_AGENT`, empty for the example agent; [Connect Your Own Agent](https://jaehyeon.me/odctl/latest/guides/ag-ui-kit/#connect-your-own-agent)), extra Python packages for Airflow (`_AIRFLOW_PIP_DEPS`), the MLflow services (`_MLOPS_PIP_DEPS`), the OpenMetadata ingestion container (`_METADATA_PIP_DEPS`), where Airflow sends its OpenLineage events (`AIRFLOW_OPENLINEAGE_TRANSPORT`, empty by default, so Airflow sends none; [Lineage from Airflow](https://jaehyeon.me/odctl/latest/guides/lineage/#lineage-from-airflow) sets it), whether OpenMetadata's AutoPilot creates default agents for a service added in its UI (`METADATA_AUTOPILOT`, off by default), the model the MLflow model server serves (`MODEL_URI`), the address of a model server on the host as the containers reach it (`LLM_BASE_URL`, empty for Ollama on the host), the model the services call on it by default (`LLM_MODEL`, empty by default, so Trino starts without its `ai` catalog), and whether odctl maps `host.docker.internal` to the host (`ODCTL_HOST_GATEWAY`, off by default; [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/index.md)) |
| `grafana/dashboards/`               | The Grafana dashboard for each service                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `grafana/alerting/`                 | Grafana alert rules, contact points and notification policies, loaded at start                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `trino/rules.json`                  | Trino's file-based access control                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `trino/config.properties`           | Trino's server settings, such as `query.max-length`, the longest SQL text it accepts                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `evidently/config.yaml`             | The Evidently server's settings                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `openmetadata/connector_sync.py`    | How the ingestion container copies custom connectors from S3                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `openmetadata/openmetadata_init.py` | How the `openmetadata-init` service sets AutoPilot from `METADATA_AUTOPILOT` and gives the steward and viewer logins their roles                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |

### Apply a Change

A restart keeps the container, so it does not apply an edited compose file or `.env`. Run `odctl recreate <profile>` to replace the profile's containers from their current definition. Add `--pull` to fetch the images again first:

```bash
odctl recreate catalog --pull
```

Recreating discards the data inside those containers, with the exceptions that [Where Data Lives](#where-data-lives) lists. `odctl restart <profile>` is enough for files a service reads when it starts, such as `trino/rules.json`, the Grafana dashboards and the Grafana alert rules. Removing an alerting file needs `odctl down telemetry` and then `odctl up telemetry`, as [Alert Rules in Grafana](https://jaehyeon.me/odctl/latest/guides/alert-rules/#get-a-notification) explains. [Change the Stack's Settings](https://jaehyeon.me/odctl/latest/guides/customise/index.md) has a tested example of each kind of edit.

### Start Again

`odctl init --force` deletes `.odctl` and copies the bundled files again, with `TAG` set to the current CLI version. Your edits are lost, so it asks for confirmation first. In a script, `--yes` answers the prompt:

```bash
odctl init --force --yes
```

## What Stays Stable in 1.x

A project that pins `odctl>=1.0,<2` keeps working, because every 1.x release keeps what a script or a project reads from odctl. These seven things stay the same:

- The profile names, such as `kafka-lite` ([Profiles](#profiles)).
- The host ports that the services publish ([How You Reach a Service](#how-you-reach-a-service)).
- The `.env` keys that odctl reads from the shell or `.odctl/.env` ([Customise It](#customise-it)).
- The names of the named volumes, `odctl-shared-deps`, `spark-events-data`, `label-studio-data` and `ag-ui-kit-data`, and which services keep their data in a volume ([Where Data Lives](#where-data-lives)).
- The files `odctl init` copies into `.odctl` ([Workspace](#workspace)).
- The keys of the `--json` output of `list`, `explain`, `ps`, `info` and `check llm` ([JSON Output](https://jaehyeon.me/odctl/latest/json-output/index.md)).
- The names of the MCP tools and of their parameters ([MCP Server](https://jaehyeon.me/odctl/latest/guides/mcp-server/index.md)).

Removing or renaming a profile, an `.env` key that odctl reads, a named volume, a workspace file, a JSON key, an MCP tool or an MCP tool's parameter, changing a published port's number, or changing the type of a JSON value, waits for 2.0. Adding a profile, a port, an `.env` key, a JSON key, an MCP tool or an optional MCP parameter breaks nothing. Any other change of behaviour gets a line under Upgrading in the [Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md).

# Roadmap

Now is the work being built, and Planned lists the rest in no order. Neither has dates or version numbers: an item gets its version when it ships. An item gets its GitHub issue when work on it starts.

## Now

Nothing is being built now. The next item comes from Planned.

## Planned

- **Kafka Connect transforms**

  ______________________________________________________________________

  Transforms built into the Connect image: make a record schema required, replace personal fields with a hash, and send lineage events to Marquez for any connector.

- **desflow server**

  ______________________________________________________________________

  When the desflow server ships: a profile that runs the [desflow](https://jaehyeon.me/desflow/) simulation server, so a project can start simulations that write to Kafka, PostgreSQL or Iceberg.

## Released

Newest first.

1.14.0: Feast through Trino and the benchtop libraries in Airflow

The Airflow image holds the libraries the DAGs of the [benchtop](https://jaehyeon.me/odctl/latest/labs/index.md) projects import, and Feast can read large Iceberg tables through Trino instead of copying them into memory ([Through Trino for Large Tables](https://jaehyeon.me/odctl/latest/guides/feast-iceberg/#through-trino-for-large-tables)). No model is set by default, and the stack moves to Feast 0.69.0 and PostgreSQL 19 with pgvector 1.0.0, which needs `odctl down --volumes` once ([Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md)). [#218](https://github.com/jaehyeon-kim/odctl/issues/218), [#217](https://github.com/jaehyeon-kim/odctl/issues/217)

1.13.0: OpenMetadata 2.1.1

OpenMetadata is 2.1.1, its Domains filter lists each domain once, and its four logins have the password `Passw0rd!` ([Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md)). SeaweedFS is 4.56, `pg_textsearch` is 1.6.1 and `otel-lgtm` is 0.42.0, and How It Works shows how to raise a running container's memory limit with `docker update`. [#210](https://github.com/jaehyeon-kim/odctl/issues/210), [#205](https://github.com/jaehyeon-kim/odctl/issues/205)

1.12.0: MLOps services and host model access

MLflow delivers webhooks and keeps its gateway budget in Valkey; the Feast services run odctl's own image, with a vector feature server and a registry server; Label Studio keeps its data in a named volume; and Airflow sends its lineage to OpenMetadata ([Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md)). The services that run your code reach a model server on your machine, such as Ollama, and `odctl check llm` checks the connection ([Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/index.md)). [#203](https://github.com/jaehyeon-kim/odctl/issues/203), [#109](https://github.com/jaehyeon-kim/odctl/issues/109)

1.11.0: OpenMetadata steward and viewer logins

OpenMetadata has a steward login that edits metadata and a viewer login that can only read, beside the two admins ([Sign In as the Viewer](https://jaehyeon.me/odctl/latest/guides/openmetadata/#sign-in-as-the-viewer)). Airflow is 3.4.0, kafka-ui is 1.5.1 and SeaweedFS is 4.55. [#199](https://github.com/jaehyeon-kim/odctl/pull/199)

1.10.0: Agent skill and plugin

The odctl agent skill is rewritten around the container lifecycle, with a checklist, rules that each show a wrong and a right example, and reference pages, and a plugin installs it with the read-only MCP server in Claude Code, Codex and Antigravity ([AI Assistants](https://jaehyeon.me/odctl/latest/ai/index.md)). [#177](https://github.com/jaehyeon-kim/odctl/issues/177)

A workspace compose file that cannot be read stops each command with an error that says why, `odctl explain` names the role of the Langfuse server and worker, Feast's feature server and Label Studio, and the Trino notes give a `docker exec` command that works without a terminal.

1.9.0: Label Studio

The `label-studio` profile runs Label Studio on odctl's PostgreSQL, and its guide loads the exported labels into a label table in PostgreSQL, which the MLOps guides then use ([Label Studio](https://jaehyeon.me/odctl/latest/guides/label-studio/index.md)). MLflow is 3.18.0 and Feast is 0.68.0. [#169](https://github.com/jaehyeon-kim/odctl/issues/169), [#184](https://github.com/jaehyeon-kim/odctl/issues/184)

1.8.0: Lineage and alerts

Airflow, Spark and Feast send their lineage to Marquez ([OpenLineage and Marquez](https://jaehyeon.me/odctl/latest/guides/lineage/index.md)), and the Airflow image has Feast's `openlineage` extra. The `telemetry` profile loads Grafana alert rules from the workspace and ships one for a failed DAG run, and the Telemetry guide adds sample rules for data drift and a token budget ([Add an Alert Rule](https://jaehyeon.me/odctl/latest/guides/telemetry/#add-an-alert-rule)). [#149](https://github.com/jaehyeon-kim/odctl/issues/149)

1.7.0: Langfuse

The `langfuse` profile traces LLM and agent applications in Langfuse, on odctl's PostgreSQL, ClickHouse, Valkey and SeaweedFS ([Langfuse](https://jaehyeon.me/odctl/latest/guides/langfuse/index.md)). On a new database, `admin@odctl.io` logs in to OpenMetadata with the password `password` ([OpenMetadata](https://jaehyeon.me/odctl/latest/guides/openmetadata/index.md)). [#120](https://github.com/jaehyeon-kim/odctl/issues/120), [#181](https://github.com/jaehyeon-kim/odctl/issues/181)

1.6.0: MCP server

`odctl mcp` gives an AI agent `list`, `explain`, `ps`, `info` and `logs` as MCP tools, and `up` and `down` with `--allow-changes` ([MCP Server](https://jaehyeon.me/odctl/latest/guides/mcp-server/index.md)). The dry run of `odctl down --volumes` names the volumes it would remove. [#141](https://github.com/jaehyeon-kim/odctl/issues/141), [#170](https://github.com/jaehyeon-kim/odctl/issues/170)

1.5.0: JSON output and what stays stable in 1.x

`odctl list`, `explain`, `ps` and `info` print JSON with `--json`, and [What Stays Stable in 1.x](https://jaehyeon.me/odctl/latest/how-it-works/#what-stays-stable-in-1x) lists what every 1.x release keeps. [#140](https://github.com/jaehyeon-kim/odctl/issues/140)

1.4.0: Feast

Feast's feature server serves an MCP endpoint for agents, the Feast guide pushes features over HTTP and from Flink SQL and materialises from an Airflow DAG, and a new guide retrieves the nearest documents from PostgreSQL with pgvector. The `metadata` e2e group is split into three that run in parallel. [#150](https://github.com/jaehyeon-kim/odctl/issues/150), [#168](https://github.com/jaehyeon-kim/odctl/issues/168)

1.3.0: OpenMetadata connectors

Custom OpenMetadata connectors uploaded to S3 are picked up by the ingestion container with no restart, AutoPilot is off by default, extra packages can be installed in the ingestion container, and OpenMetadata runs 2.0.7.

1.2.2: newer images

Trino, Metabase, `otel-lgtm` and the PostgreSQL JDBC driver in the deps image are updated, and the Grafana dashboard descriptions no longer name the exact version of the component they show.

1.2.1: recreate on several files

`odctl recreate`, `odctl restart` and `odctl logs` work on profiles from more than one compose file, `odctl init` and `odctl down` can skip their prompt, and the docs show every command with a runnable example.

1.2.0: Streaming

Flink writes to HTTP APIs such as Feast's push endpoint, Spark reads Kafka without downloading packages, and new guides cover Kafka retention and several rolling windows in Flink SQL. The release also fixes the MLflow and storage guides and sets `GOMEMLIMIT`, a soft limit for the Go runtime, on `seaweed`, so large model uploads do not hit its container memory limit.

1.1.0: localhost-only services

Every service is reachable from your machine only, Kafka no longer publishes the minikube listener ports, an odctl skill and `llms.txt` help AI assistants, and the docs have this Roadmap and a [Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md).

1.0.2: Python 3.15

odctl is tested on Python 3.15, ZooKeeper and Metabase are updated, and Renovate groups image updates by compose file.

1.0.1: upgrade fixes

Old jars no longer stay in the shared deps volume after an upgrade, and without a workspace odctl's images run with odctl's own version instead of a cached `latest`.

1.0.0: documentation site and compatibility promise

A documentation site with guides, profile pages and the CLI reference. Semantic versioning with a compatibility promise for 1.x. `odctl up` works straight after `odctl recreate`.

What each release changed is in the [Changelog](https://jaehyeon.me/odctl/latest/about/changelog/index.md) and on [GitHub Releases](https://github.com/jaehyeon-kim/odctl/releases).

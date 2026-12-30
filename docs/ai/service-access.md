# APIs, CLIs and MCP

This page lists the ways to use each service from code, a terminal or an AI assistant, and none of them has to be switched on. A service's guide has the steps, and its [Profiles](../profiles/index.md) page has every port, login and address inside the `odctl` network. odctl's own MCP server, which starts and inspects profiles, is a separate one: [MCP Server](mcp-server.md).

An MCP server offers a service to an AI assistant as tools. Some services have one built in. For others the maintainers publish one that runs on your machine and connects to the service. The table lists only these two kinds, so "none" means that the project publishes none, or none that is ready to use.

| Service | API on your machine | Command line | MCP server |
|---|---|---|---|
| Kafka | `127.0.0.1:9092`; Kafka Connect at `http://127.0.0.1:8083`, Karapace at `http://127.0.0.1:8081` | `kafka-*.sh` in the broker container | [through Kafka UI](../guides/kafka.md#connect-an-ai-assistant) |
| Apache Flink | `http://127.0.0.1:8082`; SQL Gateway at `http://127.0.0.1:8084` | `flink` and `sql-client.sh` in `flink-jobmanager` | none |
| Apache Spark | History Server at `http://127.0.0.1:18080/api/v1` | `spark-submit` and `spark-sql` in `spark-master` | none |
| ClickHouse | `http://127.0.0.1:8123` | `clickhouse-client` in `ch-11` | [on your machine](../guides/clickhouse.md#connect-an-ai-assistant) |
| Trino | `http://127.0.0.1:8080` | `trino` in `trino` | none |
| Metabase | `http://127.0.0.1:3000/api` | [`mb`](../guides/trino-metabase.md#metabase-from-code), on your machine | [built in](../guides/trino-metabase.md#metabase-from-code) |
| Apache Airflow | `http://127.0.0.1:8085/api/v2`, with a token from `/auth/token` | `airflow` in `airflow` | none |
| Temporal | gRPC at `127.0.0.1:7233` | `temporal` in `temporal` | none: Temporal's own is a pre-release |
| desflow | `http://127.0.0.1:8090/api/v1` | none for a running server | built in from desflow 1.8, at `http://127.0.0.1:8090/mcp` with the server's login |
| MLflow | `http://127.0.0.1:5004` | `mlflow`, on your machine | [on your machine](../guides/mlflow.md#connect-an-ai-assistant) |
| Feast | `http://127.0.0.1:6566` | `feast`, on your machine | [built in](../guides/feast-iceberg.md#connect-an-mcp-client) |
| Evidently | `http://127.0.0.1:8089/api` | none for a running server | none |
| Label Studio | `http://127.0.0.1:8088/api` | `label-studio` in `label-studio` | none: Label Studio's own has had no update since May 2025 |
| OpenMetadata | `http://127.0.0.1:8585/api` | `metadata` in `openmetadata-ingestion` | [built in](../guides/openmetadata.md#features-that-need-no-setting) |
| Marquez | `http://127.0.0.1:5002/api/v1` | none | none |
| Telemetry (Grafana) | `http://127.0.0.1:3004/api`; Prometheus at `http://127.0.0.1:19090/api/v1` | [`gcx`](../guides/telemetry.md#query-from-the-terminal), on your machine | [built in, for traces](../guides/telemetry.md#connect-an-ai-assistant) |
| PostgreSQL | `127.0.0.1:5432` | `psql` in `postgres` | none |
| SeaweedFS | S3 at `http://127.0.0.1:8333` | `weed shell` in `seaweed`, or any S3 client | none |
| Iceberg REST Catalog | `http://127.0.0.1:8181/v1` | `pyiceberg`, on your machine | none |
| Valkey | `127.0.0.1:6379` | `valkey-cli` in `valkey` | none |
| Apache Fluss | `127.0.0.1:9123`, for its Java client and Flink | none: use [Flink SQL](../guides/fluss.md) | none |
| Langfuse | `http://127.0.0.1:3005/api/public` | none in the containers | [built in](../guides/langfuse.md#connect-an-ai-assistant) |
| ag-ui-kit | `http://127.0.0.1:8091/api/apps`, for the apps of the gallery | `ag-ui-kit` in `ag-ui-kit` | [on your machine](https://github.com/jaehyeon-kim/ag-ui-kit), to build an interface |

An assistant that is connected to a service can change it as you can. Kafka UI's tools delete topics and Langfuse's delete datasets, so set the assistant to ask before it calls a tool that changes something. ClickHouse's server only reads unless you allow more.

A service with no MCP server is still open to an assistant that can run commands: it uses the API or the command line in the table, and the [agent skill](agent-skill.md) tells it the addresses.

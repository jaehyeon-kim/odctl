# Profiles

A profile is what `odctl up` starts. Each page lists the profiles of one area with their services, images, host ports and memory limits.

______________________________________________________________________

## [Messaging](https://jaehyeon.me/odctl/latest/profiles/messaging/index.md)

| Profile                                                                         | Technology | Description                                                                               |
| ------------------------------------------------------------------------------- | ---------- | ----------------------------------------------------------------------------------------- |
| [`kafka-lite`](https://jaehyeon.me/odctl/latest/profiles/messaging/#kafka-lite) | Kafka      | Distributed event streaming and schema registry. Lite uses 1 Broker; Full uses 3 Brokers. |
| [`kafka-full`](https://jaehyeon.me/odctl/latest/profiles/messaging/#kafka-full) | Kafka      | Distributed event streaming and schema registry. Lite uses 1 Broker; Full uses 3 Brokers. |

______________________________________________________________________

## [Stream and Batch Processing](https://jaehyeon.me/odctl/latest/profiles/stream-and-batch-processing/index.md)

| Profile                                                                                           | Technology   | Description                                                                                      |
| ------------------------------------------------------------------------------------------------- | ------------ | ------------------------------------------------------------------------------------------------ |
| [`flink-lite`](https://jaehyeon.me/odctl/latest/profiles/stream-and-batch-processing/#flink-lite) | Apache Flink | Stateful, real-time stream processing engine. Lite uses 1 TaskManager; Full uses 3 TaskManagers. |
| [`flink-full`](https://jaehyeon.me/odctl/latest/profiles/stream-and-batch-processing/#flink-full) | Apache Flink | Stateful, real-time stream processing engine. Lite uses 1 TaskManager; Full uses 3 TaskManagers. |
| [`spark-lite`](https://jaehyeon.me/odctl/latest/profiles/stream-and-batch-processing/#spark-lite) | Apache Spark | Distributed batch and micro-batch data processing. Lite uses 1 Worker; Full uses 3 Workers.      |
| [`spark-full`](https://jaehyeon.me/odctl/latest/profiles/stream-and-batch-processing/#spark-full) | Apache Spark | Distributed batch and micro-batch data processing. Lite uses 1 Worker; Full uses 3 Workers.      |

______________________________________________________________________

## [Analytics](https://jaehyeon.me/odctl/latest/profiles/analytics/index.md)

| Profile                                                                     | Technology | Description                                                                                       |
| --------------------------------------------------------------------------- | ---------- | ------------------------------------------------------------------------------------------------- |
| [`ch-lite`](https://jaehyeon.me/odctl/latest/profiles/analytics/#ch-lite)   | ClickHouse | Real-time OLAP database (ClickHouse), Federated SQL engine (Trino), and BI dashboards (Metabase). |
| [`ch-full`](https://jaehyeon.me/odctl/latest/profiles/analytics/#ch-full)   | ClickHouse | Real-time OLAP database (ClickHouse), Federated SQL engine (Trino), and BI dashboards (Metabase). |
| [`trino`](https://jaehyeon.me/odctl/latest/profiles/analytics/#trino)       | Trino      | Real-time OLAP database (ClickHouse), Federated SQL engine (Trino), and BI dashboards (Metabase). |
| [`metabase`](https://jaehyeon.me/odctl/latest/profiles/analytics/#metabase) | Metabase   | Real-time OLAP database (ClickHouse), Federated SQL engine (Trino), and BI dashboards (Metabase). |

______________________________________________________________________

## [Workflows and Simulation](https://jaehyeon.me/odctl/latest/profiles/workflows-and-simulation/index.md)

| Profile                                                                                            | Technology     | Description                                                                                                                                          |
| -------------------------------------------------------------------------------------------------- | -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`airflow`](https://jaehyeon.me/odctl/latest/profiles/workflows-and-simulation/#airflow)           | Apache Airflow | Workflow orchestration and pipeline scheduling (Airflow), durable workflows written in code (Temporal), and simulations that produce data (desflow). |
| [`temporal`](https://jaehyeon.me/odctl/latest/profiles/workflows-and-simulation/#temporal)         | Temporal       | Workflow orchestration and pipeline scheduling (Airflow), durable workflows written in code (Temporal), and simulations that produce data (desflow). |
| [`desflow-lite`](https://jaehyeon.me/odctl/latest/profiles/workflows-and-simulation/#desflow-lite) | desflow        | Workflow orchestration and pipeline scheduling (Airflow), durable workflows written in code (Temporal), and simulations that produce data (desflow). |
| [`desflow-full`](https://jaehyeon.me/odctl/latest/profiles/workflows-and-simulation/#desflow-full) | desflow        | Workflow orchestration and pipeline scheduling (Airflow), durable workflows written in code (Temporal), and simulations that produce data (desflow). |

______________________________________________________________________

## [MLOps](https://jaehyeon.me/odctl/latest/profiles/mlops/index.md)

| Profile                                                                         | Technology   | Description                                                                                                                                              |
| ------------------------------------------------------------------------------- | ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`mlflow`](https://jaehyeon.me/odctl/latest/profiles/mlops/#mlflow)             | MLflow       | Experiment tracking, model registry and model serving (MLflow), the feature store (Feast), ML monitoring (Evidently), and data labelling (Label Studio). |
| [`feast`](https://jaehyeon.me/odctl/latest/profiles/mlops/#feast)               | Feast        | Experiment tracking, model registry and model serving (MLflow), the feature store (Feast), ML monitoring (Evidently), and data labelling (Label Studio). |
| [`evidently`](https://jaehyeon.me/odctl/latest/profiles/mlops/#evidently)       | Evidently    | Experiment tracking, model registry and model serving (MLflow), the feature store (Feast), ML monitoring (Evidently), and data labelling (Label Studio). |
| [`label-studio`](https://jaehyeon.me/odctl/latest/profiles/mlops/#label-studio) | Label Studio | Experiment tracking, model registry and model serving (MLflow), the feature store (Feast), ML monitoring (Evidently), and data labelling (Label Studio). |

______________________________________________________________________

## [Metadata and Lineage](https://jaehyeon.me/odctl/latest/profiles/metadata-and-lineage/index.md)

| Profile                                                                                | Technology   | Description                                       |
| -------------------------------------------------------------------------------------- | ------------ | ------------------------------------------------- |
| [`metadata`](https://jaehyeon.me/odctl/latest/profiles/metadata-and-lineage/#metadata) | OpenMetadata | Data catalog, discovery, and governance platform. |
| [`lineage`](https://jaehyeon.me/odctl/latest/profiles/metadata-and-lineage/#lineage)   | Marquez      | System telemetry, monitoring, and data lineage.   |

______________________________________________________________________

## [Observability](https://jaehyeon.me/odctl/latest/profiles/observability/index.md)

| Profile                                                                           | Technology                    | Description                                     |
| --------------------------------------------------------------------------------- | ----------------------------- | ----------------------------------------------- |
| [`telemetry`](https://jaehyeon.me/odctl/latest/profiles/observability/#telemetry) | Telemetry (grafana/otel-lgtm) | System telemetry, monitoring, and data lineage. |

______________________________________________________________________

## [Storage and Catalog](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/index.md)

| Profile                                                                               | Technology           | Description                                                                                                                              |
| ------------------------------------------------------------------------------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| [`postgres`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#postgres) | PostgreSQL           | PostgreSQL metadata backend.                                                                                                             |
| [`storage`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#storage)   | SeaweedFS            | SeaweedFS S3-compatible object storage.                                                                                                  |
| [`catalog`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#catalog)   | Iceberg REST Catalog | Iceberg REST Catalog.                                                                                                                    |
| [`valkey`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#valkey)     | Valkey               | Stream storage (Fluss) and multi-model data store (Valkey Bundle). Valkey includes advanced JSON, Bloom, and Vector Search capabilities. |
| [`fluss`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#fluss)       | Apache Fluss         | Stream storage (Fluss) and multi-model data store (Valkey Bundle). Valkey includes advanced JSON, Bloom, and Vector Search capabilities. |
| [`deps`](https://jaehyeon.me/odctl/latest/profiles/storage-and-catalog/#deps)         | Shared Dependencies  | Shared dependencies, JARs, connectors, and Docker network                                                                                |

______________________________________________________________________

## [AI Engineering](https://jaehyeon.me/odctl/latest/profiles/ai-engineering/index.md)

| Profile                                                                            | Technology | Description                                                                                               |
| ---------------------------------------------------------------------------------- | ---------- | --------------------------------------------------------------------------------------------------------- |
| [`langfuse`](https://jaehyeon.me/odctl/latest/profiles/ai-engineering/#langfuse)   | Langfuse   | Tracing and evaluation of LLM and agent applications (Langfuse), and a web chat for an agent (ag-ui-kit). |
| [`ag-ui-kit`](https://jaehyeon.me/odctl/latest/profiles/ai-engineering/#ag-ui-kit) | ag-ui-kit  | Tracing and evaluation of LLM and agent applications (Langfuse), and a web chat for an agent (ag-ui-kit). |

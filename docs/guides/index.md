# Guides

Each guide starts the profiles one task needs, then shows how to use their services from the host and from a container. The guides are in groups by area, in the same order as the sidebar. A guide that needs the result of another one links to it in its first paragraphs.

---

<div class="same-columns" markdown>

## Stack Settings

| Guide | What it shows |
|---|---|
| [Stack Settings](customise.md) | memory limits, ports, extra Python packages, the time zone and buckets |

---

## Streaming

| Guide | What it shows |
|---|---|
| [Kafka](kafka.md) | the Kafka broker, the schema registry and Kafka UI of `kafka-lite` |
| [Kafka Connect](kafka-connect.md) | the Kafka Connect worker and the connectors it comes with |
| [Flink SQL](flink-sql.md) | a Flink SQL job, sent through the SQL Gateway, that reads a Kafka topic and writes totals to PostgreSQL |
| [Rolling Windows](rolling-windows.md) | sums over the last 10 minutes and the last hour, with `OVER` windows |
| [Patterns in Flink SQL](flink-patterns.md) | three small card payments followed by a large one, found with `MATCH_RECOGNIZE` |
| [Python in Flink SQL](flink-python.md) | an aggregate function written in Python, with a package of its own, in a streaming query |
| [Fluss](fluss.md) | Fluss tables that Flink writes and reads with low latency |

---

## Lakehouse and Batch

| Guide | What it shows |
|---|---|
| [Ingest into Iceberg](iceberg-ingestion.md) | Kafka Connect and Flink writing Iceberg tables through one REST catalog |
| [Spark](spark.md) | Spark jobs on the `iceberg` catalog, and the Spark History Server |

---

## Analytics

| Guide | What it shows |
|---|---|
| [ClickHouse](clickhouse.md) | a ClickHouse cluster with shards, replicas and ClickHouse Keeper |
| [Trino and Metabase](trino-metabase.md) | one SQL interface over PostgreSQL, Iceberg, ClickHouse, Kafka and Valkey, and charts in Metabase |

---

## Workflows and Simulation

| Guide | What it shows |
|---|---|
| [Airflow DAGs from S3](airflow-dags.md) | Airflow reading DAG files that you upload to SeaweedFS |
| [Temporal Workers](temporal-workers.md) | a worker that runs workflows and activities, and a workflow that waits for an approval |
| [desflow Simulations](desflow.md) | a simulation uploaded to the desflow server, its run and statistics, and the rows it writes to PostgreSQL |

---

## ML and AI

| Guide | What it shows |
|---|---|
| [Feast with Iceberg](feast-iceberg.md) | a feature store with its offline store on Iceberg and its online store on Valkey |
| [Feast Refresh](feast-refresh.md) | a DAG that materialises on a schedule, and pushes over HTTP and from Flink SQL |
| [Feast Vector Retrieval](feast-vector-retrieval.md) | the stored rows whose embeddings are nearest to a query embedding, served by `feast-vector` over HTTP and MCP |
| [MLflow](mlflow.md) | runs and models in the tracking server, and a registered model scored over HTTP |
| [MLflow Webhooks](mlflow-webhooks.md) | a receiver that gets each event of the model registry and checks its signature |
| [MLflow AI Gateway](mlflow-gateway.md) | a budget for model calls, and an endpoint for a model on your machine |
| [Evidently Reports](evidently-reports.md) | data drift and data quality reports pushed to the Evidently UI |
| [Label Studio](label-studio.md) | a labelling project, its tasks and labels, and the labels loaded into PostgreSQL |
| [Hybrid Search](hybrid-search.md) | vector search and BM25 keyword ranking in PostgreSQL, and their rankings combined |
| [Valkey](valkey.md) | the Valkey Bundle, with its modules for JSON documents, Bloom filters and vector search |
| [Langfuse](langfuse.md) | traces and evaluations of an application built on an LLM |
| [Agent Chat](ag-ui-kit.md) | a gallery with three example apps, uploaded apps, and any agent that speaks AG-UI |
| [Host Model Access](local-models.md) | Airflow, Spark, Flink, MLflow, Langfuse, ag-ui-kit, Trino and Metabase calling a model server on your machine, such as Ollama |

---

## Metadata and Operations

| Guide | What it shows |
|---|---|
| [OpenLineage and Marquez](lineage.md) | OpenLineage events from jobs, and the lineage graph Marquez draws |
| [OpenMetadata](openmetadata.md) | a data catalogue of the stack's databases, tables and columns |
| [OpenMetadata Connectors](openmetadata-connectors.md) | a custom connector, uploaded to S3 and run as an agent |
| [Telemetry](telemetry.md) | metrics, traces and logs sent with OpenTelemetry and read in Grafana |
| [Alert Rules](alert-rules.md) | an alert when an Airflow DAG fails, and a rule for a token budget |

</div>

The MCP server, which gives an AI assistant odctl's commands as tools, is in [AI Assistants](../ai/index.md).

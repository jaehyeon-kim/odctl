FROM apache/airflow:3.4.0

# Metadata Bindings for GHCR
LABEL org.opencontainers.image.source="https://github.com/jaehyeon-kim/odctl"
LABEL org.opencontainers.image.description="Custom Apache Airflow orchestrator image for the Open Data Stack. Fully loaded with pipeline execution providers for PostgreSQL, Trino, ClickHouse, Amazon S3, Flink, Kafka, PySpark, and PyIceberg, the MLflow and Feast clients, Evidently, Optuna, SHAP, desflow, PydanticAI and dateparser, and the XGBoost, LightGBM and PyTorch runtimes."

# Install Lean Open Data SDKs and Providers
# Pinned to the same Spark minor the spark image runs, because Iceberg
# publishes iceberg-spark-runtime per minor. Move it with that image, not on its
# own. See the renovate ceiling on apache/spark.
# The Apache Kafka provider brings confluent-kafka, for DAGs and sensors that
# read or write a topic.
RUN --mount=type=cache,target=/home/airflow/.cache/pip \
    pip install \
    apache-airflow-providers-apache-flink==1.8.5 \
    apache-airflow-providers-apache-kafka==3.1.0 \
    apache-airflow-providers-amazon==9.31.0 \
    apache-airflow-providers-postgres==6.8.0 \
    apache-airflow-providers-trino==6.6.0 \
    clickhouse-connect==1.6.0 \
    'pyiceberg[s3]==0.12.0' \
    psycopg2-binary==2.9.12 \
    pyspark~=4.1.0 \
    'uvicorn>=0.31.0' \
    valkey==6.1.1

# Clients for the stack's own MLflow and Feast services, matched to their servers:
# the mlflow image runs 3.18 and the feast profile runs feature-server 0.69.0.
# Feast's offline half runs in the task's process, so it needs the DuckDB,
# Iceberg, Postgres registry and Valkey extras here rather than in a server. The
# OpenLineage extra lets `feast apply` report lineage from here when the
# feature_store.yaml has an openlineage block. The Trino extra runs the
# point-in-time join in Trino; the DuckDB store copies a whole Iceberg table into
# the task's memory on every read.
RUN --mount=type=cache,target=/home/airflow/.cache/pip \
    pip install \
    'mlflow~=3.18.0' \
    'feast[duckdb,iceberg,openlineage,postgres,redis,trino]==0.69.0'

# Model runtimes, pinned to the same minors as the mlflow image, because a model
# trained here is loaded there. A model saved by a newer runtime is not
# guaranteed to load in an older one. Raise both images together. XGBoost is held
# at 3.2 by the mlflow image, whose Python 3.11 cannot install 3.3 or later.
# scikit-learn is pinned the same way, because a pipeline pickled here is
# unpickled there. pandas stays on the 2.x minor that Feast's pandas<3 allows,
# and the mlflow image pins the same minor.
RUN --mount=type=cache,target=/home/airflow/.cache/pip \
    pip install \
    'xgboost~=3.2.0' \
    'lightgbm~=4.7.0' \
    'scikit-learn~=1.9.0' \
    'pandas~=2.3.0'

# Libraries that DAGs of the benchtop projects import. Evidently computes its
# reports in the client, so it is pinned to the version of the
# evidently/evidently-service image in compose-mlops.yml: raise the two together.
# MLflow's evaluator logs its SHAP plots only when shap imports.
# PydanticAI's openai extra needs openai 3, and the litellm in the Airflow base
# image (1.85.7) needs openai below 3, so litellm moves to the first release that
# allows openai 3. Drop that pin when the base image's litellm allows it.
RUN --mount=type=cache,target=/home/airflow/.cache/pip \
    pip install \
    litellm==1.108.0 \
    evidently==0.7.23 \
    optuna==5.1.0 \
    shap==0.54.1 \
    'desflow[iceberg]==1.3.0' \
    'pydantic-ai-slim[openai]==2.79.0' \
    dateparser==1.5.1

# CPU torch from PyTorch's own index, since PyPI ships the CUDA build.
RUN --mount=type=cache,target=/home/airflow/.cache/pip \
    pip install 'torch~=2.14.0' --index-url https://download.pytorch.org/whl/cpu

# Note: DAGs and Plugins are intentionally NOT copied here.
# They are managed at runtime via the SeaweedFS S3-sync sidecar.

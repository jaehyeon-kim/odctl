# Keep Feast Features Fresh

A model reads old values when nothing refreshes the online store. This guide refreshes it in two ways: an Airflow DAG that materialises on a schedule, and a push that writes a value the moment it is known, over HTTP or from Flink SQL.

It builds on [Feast with Iceberg](feast-iceberg.md) and uses its table, its feature view and its feature server, so run that guide up to [Serve from the Stack](feast-iceberg.md#serve-from-the-stack) first. Its [Runnable Example](feast-iceberg.md#runnable-example) also runs the pushes below. The DAG needs [Airflow DAGs from S3](airflow-dags.md), which uploads and runs one, and the push from Flink needs [Flink SQL](flink-sql.md), whose SQL client it uses.

## Materialise on a Schedule

Materialising by hand copies only the values that exist at that moment. An Airflow DAG can run `materialize_incremental` on a schedule. That method is the one behind `feast materialize-incremental`. It copies the rows whose `event_timestamp` falls between the end of the previous materialisation and `end_date`. A row written later with an older timestamp is therefore not copied.

The `airflow` image already has the Feast client, so the DAG installs nothing. It builds the feature store in code from three settings:

- the registry address in `FEAST_REGISTRY`, which the Airflow container sets;
- the DuckDB offline store;
- the Valkey online store at the container address `valkey:6379`.

Save it as `feast_materialize.py`:

```python title="docs/snippets/feast-iceberg/feast_materialize.py"
from datetime import datetime, timezone

from airflow.sdk import dag, task


@dag(
    dag_id="feast_materialize",
    start_date=datetime(2026, 1, 1, tzinfo=timezone.utc),
    schedule="@hourly",
    catchup=False,
)
def feast_materialize():
    """Copy the latest feature values to Valkey every hour."""

    @task
    def materialize():
        """Materialise the feature views up to now."""
        # Imported here so that parsing the file does not load Feast.
        import os

        from feast import FeatureStore, RepoConfig

        store = FeatureStore(config=RepoConfig(
            project="demo",
            provider="local",
            registry={"registry_type": "sql", "path": os.environ["FEAST_REGISTRY"]},
            offline_store={"type": "duckdb"},
            online_store={
                "type": "redis",
                "connection_string": "valkey:6379,username=user,password=password",
            },
            entity_key_serialization_version=3,
        ))
        store.materialize_incremental(end_date=datetime.now(timezone.utc))

    materialize()


feast_materialize()
```

`schedule="@hourly"` runs the DAG at the start of each hour. `catchup=False` skips the hours missed while Airflow was stopped, because one incremental run covers them. Start Airflow beside Feast:

```bash title="docs/snippets/feast-iceberg/commands.sh:up-airflow"
odctl up airflow
```

Copy the DAG into the Airflow container and upload it to `s3://airflow/dags`, as [Airflow DAGs from S3](airflow-dags.md#upload-a-dag) does:

```bash title="docs/snippets/feast-iceberg/commands.sh:dag-upload"
docker cp feast_materialize.py airflow:/tmp/feast_materialize.py
docker exec airflow python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").upload_file(
    "/tmp/feast_materialize.py", "airflow", "dags/feast_materialize.py")'
```

Airflow reads the bucket every 15 seconds, so the DAG appears in its list a short time after the upload. To give the next run a value to copy, save this code as `append.py` and run it with `python append.py` in the shell where you set the catalog variables. It appends the value 0.6 for driver 1001, with the current time, to the Iceberg table:

```python title="docs/snippets/feast-iceberg/steps.py:append"
import datetime, pyarrow as pa
from pyiceberg.catalog import load_catalog

t = load_catalog("odctl").load_table("demo.driver_stats")
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
t.append(pa.Table.from_pydict({
    "driver_id": [1001],
    "event_timestamp": [now],
    "conv_rate": [0.6],
}, schema=t.schema().as_arrow()))
```

Then unpause the DAG and trigger a run. Repeat the first command until it prints the DAG's line. Before that, `unpause` prints `No paused DAGs were found` and changes nothing, and `trigger` and `list-runs` fail. Unpausing also starts one scheduled run, for the latest hour that has ended, so the last command can list two runs:

```bash title="docs/snippets/feast-iceberg/commands.sh:dag-run"
docker exec airflow airflow dags list | grep feast_materialize
docker exec airflow airflow dags unpause feast_materialize
docker exec airflow airflow dags trigger feast_materialize
docker exec airflow airflow dags list-runs feast_materialize
```

Run the last command again until each run shows `success`. Run the read from [Read the Features](feast-iceberg.md#read-the-features) again. After the DAG run it prints `{'driver_id': [1001, 1002], 'conv_rate': [0.6000000238418579, 0.75]}`, because the DAG copied 0.6, which is a 32-bit float, into Valkey.

![Airflow showing the feast_materialize DAG and its two successful runs](../images/feast-materialise.png){ .screenshot }

## Push Features

A push source lets a client write a feature value straight to the online store through the feature server's `/push` endpoint, instead of materialising it. A client can be `curl`, a Flink SQL job, or a small Python process that reads Kafka and calls `FeatureStore.push` with `PushMode.ONLINE`. That mode writes to the online store only, as `"to": "online"` does over HTTP. [Keep Messages Longer](kafka.md#keep-messages-longer) says how long Kafka keeps a stream for such a process to replay.

The slower route writes the stream to Iceberg with Flink and runs `feast materialize-incremental` on a schedule, as [Materialise on a Schedule](#materialise-on-a-schedule) shows. A value then reaches the online store only after the next run.

Feast needs a push source before it accepts a push. The feature server serves the project that its own `feature_store.yaml` names, `odctl`. You therefore apply the definitions from inside the `feast-serve` container. Save these definitions as `push_definitions.py`. They declare the push source `driver_push` and the feature view `driver_pushed`:

```python title="docs/snippets/feast-iceberg/push_definitions.py"
from datetime import timedelta
from feast import Entity, FeatureView, Field, FileSource, PushSource
from feast.types import Float32, Int64
from feast.value_type import ValueType

driver = Entity(name="driver", join_keys=["driver_id"], value_type=ValueType.INT64)
# Nothing reads this file. A push source needs a batch source behind it.
batch = FileSource(path="/tmp/driver_stats.parquet", timestamp_field="event_timestamp")
push = PushSource(name="driver_push", batch_source=batch)
driver_pushed = FeatureView(
    name="driver_pushed",
    entities=[driver],
    ttl=timedelta(days=1),
    schema=[Field(name="driver_id", dtype=Int64), Field(name="conv_rate", dtype=Float32)],
    source=push,
    online=True,
)
```

Copy the definitions into the Feast container and apply them. `--skip-source-validation` stops Feast from looking for the file behind the batch source:

```bash title="docs/snippets/feast-iceberg/commands.sh:push-apply"
docker cp push_definitions.py feast-serve:/tmp/feature_repo/push_definitions.py
docker exec feast-serve feast -c /tmp/feature_repo apply --skip-source-validation
```

`apply` prints `Applying changes for project odctl` and `Deploying infrastructure for driver_pushed`.

`apply` makes the project match the folder, so it removes any feature view whose file is not in `/tmp/feature_repo`. A restart of `feast-serve` loads the folder again from `s3://feast/repo` or the bundled repository, and the copied files are gone. Copy both `definitions.py` and `push_definitions.py` back before you run `apply` again, or upload them to `s3://feast/repo` as [Serve from the Stack](feast-iceberg.md#serve-from-the-stack) describes.

### Over HTTP

This sends the value 0.7 for driver 1001 to `/push`. The body names the push source and holds `df`, a table of columns in which each field is an array, and `"to": "online"` writes to the online store only:

```bash title="docs/snippets/feast-iceberg/commands.sh:push-http"
# Push 0.7 for driver 1001, stamped with the current time.
curl -s -w '%{http_code}\n' -X POST http://127.0.0.1:6566/push \
  -H 'Content-Type: application/json' -d @- <<JSON
{"push_source_name": "driver_push", "allow_registry_cache": false, "to": "online",
 "df": {"driver_id": [1001], "conv_rate": [0.7], "event_timestamp": ["$(date -u +%Y-%m-%dT%H:%M:%S)"]}}
JSON
```

It prints `200`. Feast caches its registry for up to a minute after `apply`, and `allow_registry_cache` set to `false` makes the push read the registry again, so it works at once. The timestamp must be new: a push with the same `event_timestamp` as the stored value does not replace it. Read the value back from the feature server:

```bash title="docs/snippets/feast-iceberg/commands.sh:push-read"
curl -s -X POST http://127.0.0.1:6566/get-online-features \
  -H 'Content-Type: application/json' \
  -d '{"features": ["driver_pushed:conv_rate"], "entities": {"driver_id": [1001]}}'
```

The answer holds `0.699999988079071` for `conv_rate`, which is 0.7 as a 32-bit float. The read also uses the cached registry, so right after `apply` it can answer that the feature view does not exist. Run it again after a minute.

### From Flink SQL

Flink's HTTP connector sends rows to a URL, so a Flink SQL job can push each value it computes. Start Flink beside Feast:

```bash title="docs/snippets/feast-iceberg/commands.sh:up"
odctl up flink-lite
```

Open the SQL client:

```bash title="docs/snippets/feast-iceberg/commands.sh:sql-client"
docker exec -it flink-jobmanager /opt/flink/bin/sql-client.sh
```

Then run these statements, which push the value 0.9 for driver 1001:

```sql title="docs/snippets/feast-iceberg/steps.sql:feast-push"
SET 'execution.runtime-mode' = 'batch';
SET 'table.dml-sync' = 'true';
CREATE TABLE feast_push (
  push_source_name STRING,
  df ROW<driver_id ARRAY<BIGINT>, conv_rate ARRAY<DOUBLE>, event_timestamp ARRAY<TIMESTAMP_LTZ(3)>>,
  allow_registry_cache BOOLEAN
) WITH (
  'connector' = 'http-async-sink',
  'url' = 'http://feast-serve:6566/push',
  'format' = 'json',
  'http.sink.writer.request.mode' = 'single',
  'http.sink.header.Content-Type' = 'application/json'
);
INSERT INTO feast_push SELECT 'driver_push', ROW(ARRAY[CAST(1001 AS BIGINT)], ARRAY[CAST(0.9 AS DOUBLE)], ARRAY[CURRENT_TIMESTAMP]), FALSE;
```

The connector is `http-async-sink`. Each setting of the table has a reason:

- `http.sink.writer.request.mode` is `single`, one request for each row, because Feast's `/push` takes one JSON object and the connector's default sends a batch as one array.
- `http.sink.header.Content-Type` sets the header, because the sink sends none and Feast answers 422 without it.
- The column names are the field names of the request body, and each field of `df` holds an array, as under Over HTTP.
- `allow_registry_cache` is `FALSE` so that the push reads the registry again, as under Over HTTP.
- The statement uses `CURRENT_TIMESTAMP` so that the timestamp is newer than the one the HTTP push stored.

The Flink job finishes and prints `Complete execution of the SQL update statement.` whether or not Feast accepts the request. A rejected request shows only in the TaskManager log, as `Http Sink failed to write`. Run the read from Over HTTP again to check the push. The answer now holds `0.8999999761581421` for `conv_rate`, which is 0.9 as a 32-bit float.

## Clean Up

```bash
odctl down feast airflow flink-lite
```

This removes the containers of the profiles and the data in them. The profiles that they depend on keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

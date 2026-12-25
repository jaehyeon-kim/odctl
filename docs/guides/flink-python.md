# Python in Flink SQL

Flink SQL has no function for some calculations, such as a percentile that keeps up to date as rows arrive. You can write that function in Python and call it from SQL like a built-in one. This guide writes an aggregate function for the 95th percentile of request times, with a package of its own, and uses it in a streaming query. The end-to-end tests run the steps below on every release.

odctl's Flink image holds Python 3.12 and PyFlink, Flink's Python API, at the version of Flink itself. pandas, NumPy, PyArrow and Requests come with it.

This guide builds on [Flink SQL](flink-sql.md), which explains the SQL client, lists the endpoints and writes to PostgreSQL. It needs only `flink-lite`:

```bash title="docs/snippets/flink-python/commands.sh:up"
odctl up flink-lite
```

## Write the Function

Save the function as `functions.py`. Flink keeps one accumulator for each group, here a sketch, which is a small summary of the values seen so far. `accumulate` adds a value to it, and `get_value` reads the percentile from it:

```python title="docs/snippets/flink-python/functions.py"
"""A Python aggregate function for Flink SQL: the approximate 95th percentile.

It keeps a sketch of the values it has seen, a few kilobytes however many there are.
"""

from pyflink.common import Row
from pyflink.table import AggregateFunction, DataTypes
from pyflink.table.udf import udaf


def sketches():
    # Imported here and not at the top: the SQL client reads this file too, and
    # Flink installs requirements.txt only where the function runs
    from datasketches import kll_doubles_sketch

    return kll_doubles_sketch


class Percentile95(AggregateFunction):
    def create_accumulator(self):
        return Row(sketches()().serialize())

    def accumulate(self, accumulator, value):
        if value is not None:
            sketch = sketches().deserialize(accumulator[0])
            sketch.update(value)
            accumulator[0] = sketch.serialize()

    def get_value(self, accumulator):
        sketch = sketches().deserialize(accumulator[0])
        return None if sketch.is_empty() else sketch.get_quantile(0.95)


percentile_95 = udaf(
    Percentile95(),
    result_type=DataTypes.DOUBLE(),
    accumulator_type=DataTypes.ROW([DataTypes.FIELD("sketch", DataTypes.BYTES())]),
)
```

The sketch comes from the package `datasketches`, which the image does not hold. Name it in `requirements.txt`:

```text title="docs/snippets/flink-python/requirements.txt"
datasketches==5.2.0
```

Import such a package inside a function, as `sketches` does, not at the top of the file. The SQL client reads `functions.py` too, and it does not install the packages, so an import at the top stops the query with `ModuleNotFoundError`.

Copy both files into the JobManager container, where the SQL client runs:

```bash title="docs/snippets/flink-python/commands.sh:copy"
docker cp functions.py flink-jobmanager:/tmp/functions.py
docker cp requirements.txt flink-jobmanager:/tmp/requirements.txt
```

## Run the Query

This creates the PostgreSQL table for the result:

```bash title="docs/snippets/flink-python/commands.sh:create-table"
docker exec postgres psql -U user -d odctl -c "
  CREATE TABLE service_latency (service TEXT PRIMARY KEY, requests BIGINT, p95_ms DOUBLE PRECISION);"
```

Open the SQL client:

```bash title="docs/snippets/flink-python/commands.sh:sql-client"
docker exec -it flink-jobmanager /opt/flink/bin/sql-client.sh
```

These statements name the two files and register the function for the session:

```sql title="docs/snippets/flink-python/steps.sql:function"
SET 'python.files' = '/tmp/functions.py';
SET 'python.requirements' = '/tmp/requirements.txt';
CREATE TEMPORARY FUNCTION percentile_95 AS 'functions.percentile_95' LANGUAGE PYTHON;
```

Flink sends both files to the TaskManager with each job, and installs the packages there from PyPI when the job starts. The TaskManager therefore needs internet access.

Then run the query. It generates 200 requests of two services, which take from 1 to 200 milliseconds:

```sql title="docs/snippets/flink-python/steps.sql:query"
SET 'execution.runtime-mode' = 'streaming';
SET 'table.dml-sync' = 'true';
CREATE TABLE requests (
  seq BIGINT,
  service AS IF(MOD(seq, 2) = 0, 'orders', 'payments'),
  latency_ms AS CAST(seq AS DOUBLE)
) WITH ('connector'='datagen','fields.seq.kind'='sequence','fields.seq.start'='1','fields.seq.end'='200');
CREATE TABLE latency (service STRING, requests BIGINT, p95_ms DOUBLE, PRIMARY KEY (service) NOT ENFORCED) WITH ('connector'='jdbc','url'='jdbc:postgresql://postgres:5432/odctl','table-name'='service_latency','username'='user','password'='password');
INSERT INTO latency SELECT service, COUNT(*), percentile_95(latency_ms) FROM requests GROUP BY service;
```

The `INSERT` prints `[INFO] Complete execution of the SQL update statement.` once its job ends. Type `QUIT;` to leave the client, then read the result:

```bash title="docs/snippets/flink-python/commands.sh:check"
docker exec postgres psql -U user -d odctl -c "SELECT * FROM service_latency ORDER BY service"
```

Each service has 100 requests, and 95 of them took less time than its `p95_ms`:

```text
 service  | requests | p95_ms
----------+----------+--------
 orders   |      100 |    192
 payments |      100 |    191
(2 rows)
```

With more values than the sketch keeps, the percentile is a close estimate, not the exact value.

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It writes both files into the container itself, and uses a table of its own for each run, so it can run again:

```bash title="docs/snippets/flink-python/example.sh"
#!/usr/bin/env bash
# Starts flink-lite and computes the 95th percentile of 200 generated request
# times with an aggregate function written in Python. Each run uses its own table.
set -euo pipefail

odctl up flink-lite

docker exec -i flink-jobmanager sh -c 'mkdir -p /tmp/example && cat > /tmp/example/functions.py' <<'PY'
"""A Python aggregate function for Flink SQL: the approximate 95th percentile.

It keeps a sketch of the values it has seen, a few kilobytes however many there are.
"""

from pyflink.common import Row
from pyflink.table import AggregateFunction, DataTypes
from pyflink.table.udf import udaf


def sketches():
    # Imported here and not at the top: the SQL client reads this file too, and
    # Flink installs requirements.txt only where the function runs
    from datasketches import kll_doubles_sketch

    return kll_doubles_sketch


class Percentile95(AggregateFunction):
    def create_accumulator(self):
        return Row(sketches()().serialize())

    def accumulate(self, accumulator, value):
        if value is not None:
            sketch = sketches().deserialize(accumulator[0])
            sketch.update(value)
            accumulator[0] = sketch.serialize()

    def get_value(self, accumulator):
        sketch = sketches().deserialize(accumulator[0])
        return None if sketch.is_empty() else sketch.get_quantile(0.95)


percentile_95 = udaf(
    Percentile95(),
    result_type=DataTypes.DOUBLE(),
    accumulator_type=DataTypes.ROW([DataTypes.FIELD("sketch", DataTypes.BYTES())]),
)
PY
docker exec -i flink-jobmanager sh -c 'cat > /tmp/example/requirements.txt' <<'TXT'
datasketches==5.2.0
TXT

run=$(date +%s)
docker exec postgres psql -U user -d odctl -c "
  CREATE TABLE service_latency_$run (service TEXT PRIMARY KEY, requests BIGINT, p95_ms DOUBLE PRECISION);"

docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh <<SQL | grep -E 'ERROR|Exception' || true
SET 'python.files' = '/tmp/example/functions.py';
SET 'python.requirements' = '/tmp/example/requirements.txt';
CREATE TEMPORARY FUNCTION percentile_95 AS 'functions.percentile_95' LANGUAGE PYTHON;
SET 'execution.runtime-mode' = 'streaming';
SET 'table.dml-sync' = 'true';
CREATE TABLE requests (
  seq BIGINT,
  service AS IF(MOD(seq, 2) = 0, 'orders', 'payments'),
  latency_ms AS CAST(seq AS DOUBLE)
) WITH ('connector'='datagen','fields.seq.kind'='sequence','fields.seq.start'='1','fields.seq.end'='200');
CREATE TABLE latency (service STRING, requests BIGINT, p95_ms DOUBLE, PRIMARY KEY (service) NOT ENFORCED) WITH ('connector'='jdbc','url'='jdbc:postgresql://postgres:5432/odctl','table-name'='service_latency_$run','username'='user','password'='password');
INSERT INTO latency SELECT service, COUNT(*), percentile_95(latency_ms) FROM requests GROUP BY service;
SQL

docker exec postgres psql -U user -d odctl -c "SELECT * FROM service_latency_$run ORDER BY service"
```

It prints the same table with both services.

## Clean Up

```bash
odctl down flink-lite
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

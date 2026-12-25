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

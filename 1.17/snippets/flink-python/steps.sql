-- Flink SQL from docs/guides/flink-python.md, run by .github/scripts/smoke.sh
-- through the SQL client.

-- --8<-- [start:function]
SET 'python.files' = '/tmp/functions.py';
SET 'python.requirements' = '/tmp/requirements.txt';
CREATE TEMPORARY FUNCTION percentile_95 AS 'functions.percentile_95' LANGUAGE PYTHON;
-- --8<-- [end:function]

-- --8<-- [start:query]
SET 'execution.runtime-mode' = 'streaming';
SET 'table.dml-sync' = 'true';
CREATE TABLE requests (
  seq BIGINT,
  service AS IF(MOD(seq, 2) = 0, 'orders', 'payments'),
  latency_ms AS CAST(seq AS DOUBLE)
) WITH ('connector'='datagen','fields.seq.kind'='sequence','fields.seq.start'='1','fields.seq.end'='200');
CREATE TABLE latency (service STRING, requests BIGINT, p95_ms DOUBLE, PRIMARY KEY (service) NOT ENFORCED) WITH ('connector'='jdbc','url'='jdbc:postgresql://postgres:5432/odctl','table-name'='service_latency','username'='user','password'='password');
INSERT INTO latency SELECT service, COUNT(*), percentile_95(latency_ms) FROM requests GROUP BY service;
-- --8<-- [end:query]

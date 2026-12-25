# Commands from docs/guides/flink-python.md. .github/scripts/smoke.sh runs each
# section; the SQL client reads steps.sql there instead of a terminal.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up flink-lite
# --8<-- [end:up]

# --8<-- [start:copy]
docker cp functions.py flink-jobmanager:/tmp/functions.py
docker cp requirements.txt flink-jobmanager:/tmp/requirements.txt
# --8<-- [end:copy]

# --8<-- [start:create-table]
docker exec postgres psql -U user -d odctl -c "
  CREATE TABLE service_latency (service TEXT PRIMARY KEY, requests BIGINT, p95_ms DOUBLE PRECISION);"
# --8<-- [end:create-table]

# --8<-- [start:sql-client]
docker exec -it flink-jobmanager /opt/flink/bin/sql-client.sh
# --8<-- [end:sql-client]

# --8<-- [start:check]
docker exec postgres psql -U user -d odctl -c "SELECT * FROM service_latency ORDER BY service"
# --8<-- [end:check]

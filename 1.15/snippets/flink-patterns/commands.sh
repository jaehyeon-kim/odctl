# Commands from docs/guides/flink-patterns.md. .github/scripts/smoke.sh runs the
# statements of steps.sql through the SQL client instead of a terminal.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up flink-lite
# --8<-- [end:up]

# --8<-- [start:sql-client]
docker exec -it flink-jobmanager /opt/flink/bin/sql-client.sh
# --8<-- [end:sql-client]

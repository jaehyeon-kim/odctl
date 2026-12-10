# Commands from docs/guides/openmetadata.md. Each step uses the variables the
# steps before it set, so .github/scripts/smoke.sh runs a section with those
# variables set.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up metadata
# --8<-- [end:up]

# --8<-- [start:login]
PASSWORD=$(printf '%s' 'Passw0rd!' | base64)
TOKEN=$(curl -s -H 'Content-Type: application/json' \
  -d "{\"email\":\"admin@odctl.io\",\"password\":\"$PASSWORD\"}" \
  http://127.0.0.1:8585/api/v1/users/login \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])')
AUTH="Authorization: Bearer $TOKEN"
# --8<-- [end:login]

# --8<-- [start:service]
SVC=$(curl -s -X PUT -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"name":"demo_pg","serviceType":"Postgres","connection":{"config":{"type":"Postgres","scheme":"postgresql+psycopg2","username":"user","authType":{"password":"password"},"hostPort":"postgres:5432","database":"omt"}}}' \
  http://127.0.0.1:8585/api/v1/services/databaseServices \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
# --8<-- [end:service]

# --8<-- [start:autopilot]
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/apps/name/AutoPilotApplication?fields=appConfiguration" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["appConfiguration"]["active"])'
# --8<-- [end:autopilot]

# --8<-- [start:pipeline]
PIPE=$(curl -s -X POST -H "$AUTH" -H 'Content-Type: application/json' \
  -d "{\"name\":\"demo_pg_metadata\",\"pipelineType\":\"metadata\",\"service\":{\"id\":\"$SVC\",\"type\":\"databaseService\"},\"sourceConfig\":{\"config\":{\"type\":\"DatabaseMetadata\"}},\"airflowConfig\":{\"startDate\":\"2026-01-01T00:00:00.000Z\"}}" \
  http://127.0.0.1:8585/api/v1/services/ingestionPipelines \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')

curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/deploy/"$PIPE"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/"$PIPE"
# --8<-- [end:pipeline]

# --8<-- [start:status]
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/services/ingestionPipelines/name/demo_pg.demo_pg_metadata?fields=pipelineStatuses"
# --8<-- [end:status]

# --8<-- [start:search]
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/apps/trigger/SearchIndexingApplication
curl -s -H "$AUTH" "http://127.0.0.1:8585/api/v1/search/query?q=*&index=table_search_index&size=1"
# --8<-- [end:search]

# --8<-- [start:viewer]
PASSWORD=$(printf '%s' 'Passw0rd!' | base64)
VIEWER=$(curl -s -H 'Content-Type: application/json' \
  -d "{\"email\":\"viewer@odctl.io\",\"password\":\"$PASSWORD\"}" \
  http://127.0.0.1:8585/api/v1/users/login \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])')
TABLE=$(curl -s -H "Authorization: Bearer $VIEWER" \
  "http://127.0.0.1:8585/api/v1/tables?database=demo_pg.omt&limit=1" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
curl -s -o /dev/null -w '%{http_code}\n' -X PATCH -H "Authorization: Bearer $VIEWER" \
  -H 'Content-Type: application/json-patch+json' \
  -d '[{"op":"add","path":"/description","value":"Edited by the viewer"}]' \
  "http://127.0.0.1:8585/api/v1/tables/$TABLE"
# --8<-- [end:viewer]

# --8<-- [start:remove]
for service in demo_pg demo_connector; do
  curl -s -X DELETE -H "$AUTH" \
    "http://127.0.0.1:8585/api/v1/services/databaseServices/name/$service?hardDelete=true&recursive=true"
done
docker exec openmetadata-ingestion python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="openmetadata", Key="connectors/demo_connector.py")
'
# --8<-- [end:remove]

# --8<-- [start:lineage-tables]
# The DAG's two tables, made empty so that the catalogue lists them. The DAG
# replaces them, and OpenMetadata matches the new ones by name.
docker exec postgres psql -U user -d odctl -c "
CREATE SCHEMA IF NOT EXISTS dev;
CREATE TABLE IF NOT EXISTS dev.raw_orders (supplier text, price numeric);
CREATE TABLE IF NOT EXISTS dev.daily_orders (supplier text, total numeric);"
# --8<-- [end:lineage-tables]

# --8<-- [start:lineage-service]
SVC=$(curl -s -X PUT -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"name":"odctl_pg","serviceType":"Postgres","connection":{"config":{"type":"Postgres","scheme":"postgresql+psycopg2","username":"user","authType":{"password":"password"},"hostPort":"postgres:5432","database":"odctl"}}}' \
  http://127.0.0.1:8585/api/v1/services/databaseServices \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
PIPE=$(curl -s -X POST -H "$AUTH" -H 'Content-Type: application/json' \
  -d "{\"name\":\"odctl_pg_metadata\",\"pipelineType\":\"metadata\",\"service\":{\"id\":\"$SVC\",\"type\":\"databaseService\"},\"sourceConfig\":{\"config\":{\"type\":\"DatabaseMetadata\"}},\"airflowConfig\":{\"startDate\":\"2026-01-01T00:00:00.000Z\"}}" \
  http://127.0.0.1:8585/api/v1/services/ingestionPipelines \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/deploy/"$PIPE"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/"$PIPE"
# --8<-- [end:lineage-service]

# --8<-- [start:lineage-token]
BOT=$(curl -s -H "$AUTH" http://127.0.0.1:8585/api/v1/users/name/ingestion-bot \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
BOT_TOKEN=$(curl -s -H "$AUTH" "http://127.0.0.1:8585/api/v1/users/auth-mechanism/$BOT" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["config"]["JWTToken"])')
# --8<-- [end:lineage-token]

# smoke.sh does not run lineage-transport: it sets AIRFLOW_OPENLINEAGE_TRANSPORT in
# its shell rather than editing .env.
# --8<-- [start:lineage-transport]
sed -i.bak "s|^AIRFLOW_OPENLINEAGE_TRANSPORT=.*|AIRFLOW_OPENLINEAGE_TRANSPORT='{\"type\": \"transform\", \"transformer_class\": \"odctl_openlineage.UtcEventTime\", \"transport\": {\"type\": \"http\", \"url\": \"http://openmetadata-server:8585\", \"endpoint\": \"api/v1/openlineage/lineage\", \"auth\": {\"type\": \"api_key\", \"apiKey\": \"$BOT_TOKEN\"}}}'|" .odctl/.env
odctl up airflow
# --8<-- [end:lineage-transport]

# --8<-- [start:lineage-read]
# The tables directly upstream of daily_orders.
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/lineage/table/name/odctl_pg.odctl.dev.daily_orders?upstreamDepth=1&downstreamDepth=0" \
  | python3 -c '
import json, sys
lineage = json.load(sys.stdin)
names = {n["id"]: n["fullyQualifiedName"] for n in lineage.get("nodes", [])}
print([names.get(e["fromEntity"]) for e in lineage.get("upstreamEdges", [])])'
# --8<-- [end:lineage-read]

# --8<-- [start:mcp-tools]
# The server answers each MCP request on its own, so tools/list needs no session.
# A reply can come as JSON or as one server-sent event; both are read.
curl -s -X POST http://127.0.0.1:8585/mcp -H "$AUTH" \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc": "2.0", "id": 1, "method": "tools/list"}' \
  | python3 -c '
import json, sys
body = sys.stdin.read()
body = next((line[5:] for line in body.splitlines() if line.startswith("data:")), body)
for tool in json.loads(body)["result"]["tools"]:
    print(tool["name"])'
# --8<-- [end:mcp-tools]

# Commands from docs/guides/trino-metabase.md. .github/scripts/smoke.sh runs each section.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:up]
odctl up trino metabase
# --8<-- [end:up]

# --8<-- [start:catalogs]
docker exec trino trino --execute "SHOW CATALOGS"
# --8<-- [end:catalogs]

# --8<-- [start:query]
docker exec trino trino --execute "SELECT 1"
# --8<-- [end:query]

# --8<-- [start:metabase-health]
curl http://127.0.0.1:3000/api/health
# --8<-- [end:metabase-health]

# --8<-- [start:mb-install]
npm install -g @metabase/cli@0.10.3
# --8<-- [end:mb-install]

# --8<-- [start:mb-login]
python3 metabase_key.py | mb auth login --url http://127.0.0.1:3000 --profile odctl
# --8<-- [end:mb-login]

# --8<-- [start:mb-build]
export MB_PROFILE=odctl
field() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }

DATABASE_ID=$(mb db list --json | field 'next(x["id"] for x in d["data"] if x["name"] == "odctl")')
CARD_ID=$(sed "s/\"DATABASE_ID\"/$DATABASE_ID/" card.json | mb card create --json | field 'd["id"]')
DASHBOARD_ID=$(sed "s/\"CARD_ID\"/$CARD_ID/" dashboard.json | mb dashboard create --json | field 'd["id"]')

mb card query "$CARD_ID" --export-format csv
echo "http://127.0.0.1:3000/dashboard/$DASHBOARD_ID"
# --8<-- [end:mb-build]

# --8<-- [start:mcp-add]
claude mcp add --transport http metabase http://127.0.0.1:3000/api/metabase-mcp
# --8<-- [end:mcp-add]

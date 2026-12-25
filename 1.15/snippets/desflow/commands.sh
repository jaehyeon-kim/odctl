# Commands of the desflow guide, docs/guides/desflow.md. The end-to-end tests run them
# in smoke_desflow, .github/scripts/smoke.sh.

# --8<-- [start:up]
odctl up desflow-lite
# --8<-- [end:up]

# --8<-- [start:version]
DESFLOW_VERSION=1.6.0 odctl explain desflow-lite | grep jaehyeon-kim/desflow
# --8<-- [end:version]

# --8<-- [start:upload]
# Uploads main.yaml as the simulation shop, then waits until the server has read it.
API=http://127.0.0.1:8090/api/v1
curl -fsS -u user:password -X PUT -F "files=@main.yaml" "$API/sims/shop"
echo
for _ in $(seq 30); do
  STATE=$(curl -fsS -u user:password "$API/sims/shop" \
    | python3 -c "import json, sys; print(json.load(sys.stdin)['parse_status'])")
  [ "$STATE" = ok ] && break
  sleep 1
done
echo "$STATE"
# --8<-- [end:upload]

# --8<-- [start:run]
# Starts one hour of the shop as fast as it can run, and keeps the run's ID.
RUN_ID=$(curl -fsS -u user:password -X POST "$API/runs" -H "Content-Type: application/json" \
  -d '{"simulation": "shop", "until": 3600, "factor": 0, "seed": 7}' \
  | python3 -c "import json, sys; print(json.load(sys.stdin)['run_id'])")
for _ in $(seq 60); do
  STATUS=$(curl -fsS -u user:password "$API/runs/$RUN_ID" \
    | python3 -c "import json, sys; print(json.load(sys.stdin)['status'])")
  case "$STATUS" in finished | failed | stopped | cancelled | lost) break ;; esac
  sleep 1
done
echo "$STATUS"
# --8<-- [end:run]

# --8<-- [start:telemetry]
# The last reading of two statistics: how long an order waited on average, in seconds,
# and how busy the packers were, in percent.
curl -fsS -u user:password "$API/runs/$RUN_ID/telemetry" | python3 -c "
import json, sys
series = json.load(sys.stdin)['series']
for name in ('tasks.pack.wait_mean', 'resources.packers.utilization_avg'):
    print(name, round(series['Shop.stats.' + name]['points'][-1][1], 2))"
# --8<-- [end:telemetry]

# --8<-- [start:table]
docker exec postgres psql -U user -d odctl -c "SELECT status, count(*) FROM dev.shop_orders GROUP BY status"
# --8<-- [end:table]

# --8<-- [start:container]
# Inside the odctl network, the server is desflow:8090. The health check needs no login.
docker run --rm --network odctl curlimages/curl:8.17.0 -fsS http://desflow:8090/api/v1/health
# --8<-- [end:container]

# --8<-- [start:full]
odctl down desflow-lite
odctl up desflow-full
# --8<-- [end:full]

# --8<-- [start:workers]
# With the login, the health check also counts the workers and the runs they can hold.
curl -fsS -u user:password http://127.0.0.1:8090/api/v1/health \
  | python3 -c "import json, sys; health = json.load(sys.stdin); print(health['workers'], health['max_runs'])"
# --8<-- [end:workers]

# --8<-- [start:new-database]
odctl down desflow-lite desflow-full
docker exec postgres psql -U user -d postgres -c "DROP DATABASE desflow"
# --8<-- [end:new-database]

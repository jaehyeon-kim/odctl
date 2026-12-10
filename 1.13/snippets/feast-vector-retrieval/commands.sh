# Commands from docs/guides/feast-vector-retrieval.md. .github/scripts/smoke.sh
# installs the same client into its own environment, then runs the other sections
# from a folder holding a copy of vector_repo/.

# smoke.sh does not run the up sections, because the e2e workflow starts
# each profile itself; they are the commands as the page shows them.
# --8<-- [start:install]
odctl up postgres
pip install "feast[duckdb,postgres]==0.68.0"
# --8<-- [end:install]

# --8<-- [start:apply]
feast -c vector_repo apply --skip-source-validation
# --8<-- [end:apply]

# --8<-- [start:serve-apply]
docker cp vector_repo/definitions.py feast-vector:/tmp/feature_repo/definitions.py
docker exec feast-vector feast -c /tmp/feature_repo apply --skip-source-validation
# --8<-- [end:serve-apply]

# --8<-- [start:serve-write]
now=$(date -u +%Y-%m-%dT%H:%M:%S)
curl -s -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:6568/write-to-online-store \
  -H 'Content-Type: application/json' -d @- <<JSON
{"feature_view_name": "docs", "allow_registry_cache": false,
 "df": {"doc_id": [1, 2, 3], "title": ["Feast", "Flink", "Iceberg"],
        "embedding": [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.9, 0.1, 0.0]],
        "event_timestamp": ["$now", "$now", "$now"]}}
JSON
# --8<-- [end:serve-write]

# --8<-- [start:serve-search]
curl -s -X POST http://127.0.0.1:6568/search \
  -H 'Content-Type: application/json' \
  -d '{"features": ["docs:embedding", "docs:title"], "query": [1.0, 0.0, 0.0],
       "top_k": 2, "api_version": 2, "distance_metric": "L2"}'
# --8<-- [end:serve-search]

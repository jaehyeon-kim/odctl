# Trino and Metabase

The `trino` profile runs Trino, which queries PostgreSQL, Iceberg, ClickHouse, Kafka and Valkey through one SQL interface. The `metabase` profile runs Metabase, which draws charts and dashboards over those databases. Metabase keeps its own settings and dashboards in PostgreSQL, so both profiles start `postgres`.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md). The catalogs read the services of earlier guides, such as [Kafka](https://jaehyeon.me/odctl/latest/guides/kafka/index.md), [Ingest into Iceberg](https://jaehyeon.me/odctl/latest/guides/iceberg-ingestion/index.md) and [ClickHouse](https://jaehyeon.me/odctl/latest/guides/clickhouse/index.md), when their profiles are running. Start both profiles:

```bash
odctl up trino metabase
```

| Endpoint                            | Address                                  |
| ----------------------------------- | ---------------------------------------- |
| Trino UI and JDBC from the host     | `http://127.0.0.1:8080`                  |
| Metabase from the host              | `http://127.0.0.1:3000`                  |
| Metabase's MCP server from the host | `http://127.0.0.1:3000/api/metabase-mcp` |

______________________________________________________________________

## Trino Catalogs

A Trino catalog is a configured connection to one data source. This lists them:

```bash
docker exec trino trino --execute "SHOW CATALOGS"
```

The command prints `"clickhouse"`, `"iceberg"`, `"kafka"`, `"postgres"`, `"system"` and `"valkey"`, and also `"ai"` when `LLM_MODEL` is set, one per line, with a `Picked up JAVA_TOOL_OPTIONS` line before them:

| Catalog      | Reads                                                                                                                                                                                                                                                     | Needs                          |
| ------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------ |
| `postgres`   | the `odctl` database                                                                                                                                                                                                                                      | nothing more                   |
| `iceberg`    | tables in the REST catalog, with files on SeaweedFS                                                                                                                                                                                                       | `catalog`                      |
| `clickhouse` | the `feature_store` database on `ch-11`                                                                                                                                                                                                                   | `ch-lite` or `ch-full`         |
| `kafka`      | topics, with fields from the Karapace schema registry                                                                                                                                                                                                     | `kafka-lite` or `kafka-full`   |
| `valkey`     | keys in Valkey                                                                                                                                                                                                                                            | `valkey`                       |
| `ai`         | no data: it gives AI functions such as `ai.ai.ai_gen`, which call a model server on your machine, as [Use the Model in Trino](https://jaehyeon.me/odctl/latest/guides/local-models/#use-the-model-in-trino) shows. It exists only when `LLM_MODEL` is set | a model server on your machine |

Every catalog loads when Trino starts, even when its service is not running. A query against such a catalog fails until you start that profile. Catalogs finish loading after Trino's health endpoint starts answering, so `SHOW CATALOGS` can take a minute to list them all.

This runs a query with no table:

```bash
docker exec trino trino --execute "SELECT 1"
```

It prints `"1"`. Trino has no password authentication, so it accepts any user name. `docker exec trino trino --execute '<query>'` runs as `trino`. Pass `--user user` to use the name the rest of the stack uses. The shipped `.odctl/trino/rules.json` grants every identity full table privileges and denies `analyst` schema ownership. Add your own table rules there for row filtering and column masking, then run `odctl restart trino`.

The Trino UI at `http://127.0.0.1:8080` asks only for a user name. It shows the cluster and the queries that ran in the last few minutes.

______________________________________________________________________

## Metabase

Metabase takes a while to start. It is ready when this request answers `{"status":"ok"}`:

```bash
curl http://127.0.0.1:3000/api/health
```

Then open `http://127.0.0.1:3000` and create the first admin account. Add each database under Admin settings, Databases, with these settings. The ClickHouse row needs `odctl up ch-lite` first:

| Database type         | Host       | Port   | Other settings                                                  |
| --------------------- | ---------- | ------ | --------------------------------------------------------------- |
| PostgreSQL            | `postgres` | `5432` | database `odctl`, user `user`, password `password`              |
| ClickHouse            | `ch-11`    | `8123` | database `default`, user `default`, password `password`, no SSL |
| Starburst (for Trino) | `trino`    | `8080` | catalog `postgres`, schema `public`, user `admin`, no SSL       |

Metabase runs inside the `odctl` network, so it reaches each database by container name. Use the Starburst driver for Trino, because it is the Trino driver Metabase ships. It needs a catalog, and any catalog in the table above works.

Metabase lists a connection to a model server on your machine under its AI settings, which Metabot can use, as [Use the Model in Metabase](https://jaehyeon.me/odctl/latest/guides/local-models/#use-the-model-in-metabase) shows.

To draw a first chart, choose New, SQL query, pick the PostgreSQL connection and run `SELECT datname AS database, pg_database_size(datname) / 1048576 AS size_mb FROM pg_database WHERE NOT datistemplate ORDER BY 2 DESC`. Then choose Visualization and the bar chart:

______________________________________________________________________

## Metabase from Code

A dashboard can also be built from files, with Metabase's command line client `mb`. It needs Node.js 20.6 or later:

```bash
npm install -g @metabase/cli@0.10.3
```

`mb` logs in with an API key. Save this script as `metabase_key.py`. On a new Metabase it creates the admin account `user@example.com` with the password `odctl-password-1`, which you can also use in the browser. It then connects Metabase to the `odctl` database of PostgreSQL and prints a new key:

```python
"""Print an API key for Metabase, and connect Metabase to PostgreSQL.

On a new Metabase it first creates the admin account below. On one that has an
account already, set MB_EMAIL and MB_PASSWORD to an admin's.
"""

import json
import os
import time
import urllib.request

URL = "http://127.0.0.1:3000"
EMAIL = os.environ.get("MB_EMAIL", "user@example.com")
PASSWORD = os.environ.get("MB_PASSWORD", "odctl-password-1")
ADMINISTRATORS = 2  # the id of the built-in group Administrators


def call(path, body=None, session=None):
    headers = {"Content-Type": "application/json"}
    if session:
        headers["X-Metabase-Session"] = session
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(URL + path, data=data, headers=headers)
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


properties = call("/api/session/properties")
if not properties["has-user-setup"]:
    call(
        "/api/setup",
        {
            "token": properties["setup-token"],
            "user": {"first_name": "odctl", "last_name": "user", "email": EMAIL, "password": PASSWORD},
            "prefs": {"site_name": "odctl", "allow_tracking": False},
        },
    )
session = call("/api/session", {"username": EMAIL, "password": PASSWORD})["id"]

if "odctl" not in [database["name"] for database in call("/api/database", session=session)["data"]]:
    details = {"host": "postgres", "port": 5432, "dbname": "odctl", "user": "user", "password": "password"}
    call("/api/database", {"name": "odctl", "engine": "postgres", "details": details}, session)

name = f"mb {time.strftime('%Y-%m-%d %H:%M:%S')}"  # a key's name must be unique
key = call("/api/api-key", {"name": name, "group_id": ADMINISTRATORS}, session)
print(key["unmasked_key"])
```

If you have created an admin account already, set `MB_EMAIL` and `MB_PASSWORD` to it first. Log in once, and `mb` keeps the key in your system's keychain under the profile `odctl`:

```bash
python3 metabase_key.py | mb auth login --url http://127.0.0.1:3000 --profile odctl
```

The key does not expire. Metabase keeps it in PostgreSQL with the dashboards, so `odctl recreate` keeps both and `odctl down postgres` loses both ([Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives)). After that, log in again and build the dashboards from their files.

A card is one query and its chart. Save this one as `card.json`:

```json
{
  "name": "Database sizes",
  "display": "bar",
  "dataset_query": {
    "type": "native",
    "database": "DATABASE_ID",
    "native": {
      "query": "SELECT datname AS database, pg_database_size(datname) / 1048576 AS size_mb FROM pg_database WHERE NOT datistemplate ORDER BY 2 DESC"
    }
  },
  "visualization_settings": {
    "graph.dimensions": ["database"],
    "graph.metrics": ["size_mb"]
  }
}
```

A dashboard places cards on a grid 24 columns wide. Save this one as `dashboard.json`:

```json
{
  "name": "PostgreSQL",
  "dashcards": [
    { "id": -1, "card_id": "CARD_ID", "row": 0, "col": 0, "size_x": 24, "size_y": 8 }
  ]
}
```

Metabase numbers its databases and cards, so the commands put the real numbers into the files as they create the card and the dashboard:

```bash
export MB_PROFILE=odctl
field() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }

DATABASE_ID=$(mb db list --json | field 'next(x["id"] for x in d["data"] if x["name"] == "odctl")')
CARD_ID=$(sed "s/\"DATABASE_ID\"/$DATABASE_ID/" card.json | mb card create --json | field 'd["id"]')
DASHBOARD_ID=$(sed "s/\"CARD_ID\"/$CARD_ID/" dashboard.json | mb dashboard create --json | field 'd["id"]')

mb card query "$CARD_ID" --export-format csv
echo "http://127.0.0.1:3000/dashboard/$DASHBOARD_ID"
```

They print the size of each database, then the address of the dashboard. Each run creates a new card and dashboard. To change one that exists, use `mb card update <id>` or `mb dashboard update <id>`.

An AI assistant can do the same through Metabase's MCP server, which is on by default. This adds it to Claude Code:

```bash
claude mcp add --transport http metabase http://127.0.0.1:3000/api/metabase-mcp
```

Then run `/mcp` in Claude Code, choose `metabase` and log in to Metabase in the browser. The login goes to the address in `MB_SITE_URL`, which odctl sets to `http://127.0.0.1:3000` in `.odctl/compose-analytics.yml`. Change it there if you change the port.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), Trino is at `http://trino:8080` and Metabase at `http://metabase:3000`.

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It waits for the catalogs and for Metabase before it runs the commands above:

```bash
#!/usr/bin/env bash
# Starts trino and metabase, waits until every Trino catalog has loaded and
# Metabase answers, then lists the catalogs and runs a query.
set -euo pipefail

odctl up trino metabase

# Catalogs finish loading after Trino's health endpoint answers.
until docker exec trino trino --execute "SHOW CATALOGS" 2>/dev/null | grep '"valkey"' >/dev/null; do sleep 5; done
docker exec trino trino --execute "SHOW CATALOGS"
docker exec trino trino --execute "SELECT 1"

until curl -fs http://127.0.0.1:3000/api/health; do sleep 5; done
echo
```

It prints the six catalogs, or seven when `LLM_MODEL` is set, then `"1"` and `{"status":"ok"}`.

______________________________________________________________________

## Clean Up

```bash
odctl down metabase trino ch-lite
```

This removes the containers of the profiles and the data in them. The profiles that they depend on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

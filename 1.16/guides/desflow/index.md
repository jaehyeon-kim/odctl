# desflow Simulations

The `desflow-lite` and `desflow-full` profiles run the server of [desflow](https://jaehyeon.me/desflow/), which keeps uploaded simulations, runs them and shows each run in a web UI. desflow runs discrete-event simulations, such as a shop, a factory or a queue of calls, and writes what happens in them to Kafka, PostgreSQL, Iceberg and other systems. That gives a pipeline realistic data before the real source exists.

Start one of the two profiles, not both:

| Profile        | Containers                                        | Who runs the simulations           |
| -------------- | ------------------------------------------------- | ---------------------------------- |
| `desflow-lite` | `desflow`                                         | the server, up to 4 runs at once   |
| `desflow-full` | `desflow`, `desflow-worker-a`, `desflow-worker-b` | the two workers, up to 4 runs each |

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md). Start the profile:

```bash
odctl up desflow-lite
```

| Endpoint                                                        | Address                 |
| --------------------------------------------------------------- | ----------------------- |
| Web UI and API from the host (user `user`, password `password`) | `http://127.0.0.1:8090` |
| Web UI and API inside the `odctl` network                       | `http://desflow:8090`   |

`odctl up desflow-lite` starts PostgreSQL and SeaweedFS first. The server keeps its runs and schedules in the `desflow` database, and the simulations and each run's files in the bucket `s3://desflow`. The API takes the login as HTTP Basic, which is `-u user:password` in curl.

______________________________________________________________________

## Upload a Simulation

A simulation is a YAML blueprint or a Python file. Save this blueprint as `main.yaml`. It is a shop where orders arrive and packers pack them, and it writes each packed order to the table `dev.shop_orders` in the `odctl` database:

```yaml
# A shop that packs orders. An order comes every 2 seconds on average, and two packers
# take 3 seconds on average to pack one. Each packed order is a row in PostgreSQL.
simulation: {sim_id: Shop}

resources:
  packers: {current_cap: 2, max_cap: 5}

services:
  packing: {dist: normal, mean: 3 s, std: 0.5 s}

arrivals:
  orders: {dist: exponential, rate: 0.5, spawn: pack}

tasks:
  pack:
    service: packing
    resource: packers
    payload: {status: packed}
    id_field: order_id

egress:
  - type: Postgres
    # Only the packed orders, not each step of an order
    envelope: false
    config:
      # odctl sets POSTGRES_DSN for every simulation
      connection_dsn: ${POSTGRES_DSN}
      # Each run starts with an empty table
      table_policy: drop_and_create
      tables:
        dev.shop_orders:
          columns: {order_id: INT, status: TEXT}
          primary_key: order_id
```

Run the commands of this guide in the folder that holds `main.yaml`, and in one terminal, because later steps use the variables that earlier ones set. The upload answers before the server has read the file, and a run started in between is refused with status 409. The command therefore waits until the server has read it:

```bash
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
```

```text
{"name":"shop","version":"159a30fcc9ab2bca","version_number":1,"known":false}
ok
```

Uploading a changed file under the same name makes a new version. The web UI has the same upload.

______________________________________________________________________

## Run a Simulation

A run takes its length in simulated seconds as `until`. A `factor` of 0 runs it as fast as the machine can, and 1 runs it in real time. The same `seed` gives the same orders each time:

```bash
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
```

It prints `finished`. The server records statistics of every run, which the web UI draws. Read two of them:

```bash
# The last reading of two statistics: how long an order waited on average, in seconds,
# and how busy the packers were, in percent.
curl -fsS -u user:password "$API/runs/$RUN_ID/telemetry" | python3 -c "
import json, sys
series = json.load(sys.stdin)['series']
for name in ('tasks.pack.wait_mean', 'resources.packers.utilization_avg'):
    print(name, round(series['Shop.stats.' + name]['points'][-1][1], 2))"
```

```text
tasks.pack.wait_mean 1.79
resources.packers.utilization_avg 74.11
```

The packed orders are in PostgreSQL:

```bash
docker exec postgres psql -U user -d odctl -c "SELECT status, count(*) FROM dev.shop_orders GROUP BY status"
```

```text
 status | count
--------+-------
 packed |  1773
(1 row)
```

Another version of desflow can give other numbers for the same seed. In the web UI, open Runs and then the run to see its model and charts:

______________________________________________________________________

## Write to Other Services

A run is a process in a container, so `127.0.0.1` in a blueprint is that container. odctl gives each simulation the addresses inside the `odctl` network as environment variables, which a blueprint reads as `${NAME}`. The variables are always set, and the service answers only while its profile runs:

| Variable                                                     | Value                                                  | Profile                      |
| ------------------------------------------------------------ | ------------------------------------------------------ | ---------------------------- |
| `POSTGRES_DSN`                                               | `postgresql://user:password@postgres:5432/odctl`       | `postgres`, always started   |
| `KAFKA_BOOTSTRAP_SERVERS`                                    | `broker-1:19092`                                       | `kafka-lite` or `kafka-full` |
| `SCHEMA_REGISTRY_URL`                                        | `http://karapace:8081`                                 | `kafka-lite` or `kafka-full` |
| `REDIS_URL`                                                  | `redis://user:password@valkey:6379/0`                  | `valkey`                     |
| `ICEBERG_URI`, `ICEBERG_WAREHOUSE`                           | `http://catalog:8181`, `s3://warehouse/`               | `catalog`                    |
| `S3_ENDPOINT`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_REGION` | `http://seaweed:8333`, `user`, `password`, `us-east-1` | `storage`, always started    |

Change or add variables under `x-desflow-common` in `.odctl/compose-orch.yml`, then run `odctl recreate desflow-lite`.

Another container, such as an Airflow task that starts a run, reaches the server by name. This checks that it answers there:

```bash
# Inside the odctl network, the server is desflow:8090. The health check needs no login.
docker run --rm --network odctl curlimages/curl:8.17.0 -fsS http://desflow:8090/api/v1/health
```

It prints `{"status":"ok"}`.

______________________________________________________________________

## Run on Workers

With `desflow-full` the server runs no simulation. It puts each run in a queue in PostgreSQL, and the workers take them. PostgreSQL and SeaweedFS keep running when you change from one profile to the other, so the simulations and runs are still there:

```bash
odctl down desflow-lite
odctl up desflow-full
```

Every command above works the same. With the login, the health check also counts the workers and the runs they can hold together:

```bash
# With the login, the health check also counts the workers and the runs they can hold.
curl -fsS -u user:password http://127.0.0.1:8090/api/v1/health \
  | python3 -c "import json, sys; health = json.load(sys.stdin); print(health['workers'], health['max_runs'])"
```

It prints `2 8`. `DESFLOW_MAX_RUNS` in `.odctl/compose-orch.yml` sets how many runs one container takes, and `mem_limit` its memory. Raise both together, because each run is a process of its own.

A stop gives the active runs up to 60 seconds to write their last records, so `odctl down` can take that long.

______________________________________________________________________

## Choose the Version

odctl does not ship with a fixed desflow version. `DESFLOW_VERSION` decides which image runs:

- **Empty,** as `odctl init` writes it in `.odctl/.env`, or with no workspace: `odctl up`, `odctl pull` and `odctl recreate` ask PyPI for the newest release and use its image. When PyPI does not answer, `odctl up` and `odctl recreate` use the newest desflow image on your machine and print a warning that names it. With no such image, and always for `odctl pull` and `--pull`, the command stops.
- **A version,** such as `DESFLOW_VERSION="1.7.0"` in `.odctl/.env`: that version runs until you change the line. The first version with an image is 1.6.0.
- **In the shell,** the variable overrides `.env`. This shows the image that one version would run, without starting it:

```bash
DESFLOW_VERSION=1.6.0 odctl explain desflow-lite | grep jaehyeon-kim/desflow
```

It prints the panel's line for the `desflow` container, with the image `ghcr.io/jaehyeon-kim/desflow:1.6.0`. With no version set, `odctl explain` and `odctl list --json` show `newest-release` in its place, because they do not ask PyPI.

A newer desflow brings the `desflow` database up to date when it starts, and an older one then refuses to open it. A version lower than the last one you used therefore needs a new database. This removes the old one, with its runs and schedules, and the server makes a new one at the next `odctl up`. The simulations stay, because they are in the bucket:

```bash
odctl down desflow-lite desflow-full
docker exec postgres psql -U user -d postgres -c "DROP DATABASE desflow"
```

______________________________________________________________________

## Runnable Example

Save this file as `example.py`. It uploads a shop, runs it with two and with three packers, and prints how long an order waited in each run. Start either profile first, then run it with `python3 example.py`:

```python
"""Uploads a shop to desflow, runs it with two and with three packers, and prints how
long an order waited in each run.

Start the server with `odctl up desflow-lite` or `odctl up desflow-full` first, then run
`python3 example.py`. It uses only the Python standard library.
"""

import base64
import json
import sys
import time
import urllib.request

API = "http://127.0.0.1:8090/api/v1"
LOGIN = base64.b64encode(b"user:password").decode()
ENDED = ("finished", "failed", "stopped", "cancelled", "lost")
BLUEPRINT = """
simulation: {sim_id: Shop}
resources:
  packers: {current_cap: 2, max_cap: 5}
services:
  packing: {dist: normal, mean: 3 s, std: 0.5 s}
arrivals:
  orders: {dist: exponential, rate: 0.5, spawn: pack}
tasks:
  pack: {service: packing, resource: packers, payload: {status: packed}}
"""


def call(method, path, body=None, content_type="application/json"):
    """Send one request to the desflow API and return its JSON answer."""
    request = urllib.request.Request(
        API + path,
        method=method,
        data=body,
        headers={"Authorization": f"Basic {LOGIN}", "Content-Type": content_type},
    )
    with urllib.request.urlopen(request) as response:
        return json.load(response)


def wait(path, key, ended):
    """Read a path every half second, for a minute at most, until its key has ended."""
    for _ in range(120):
        answer = call("GET", path)
        if answer[key] in ended:
            return answer
        time.sleep(0.5)
    sys.exit(f"{path} still has the {key} {answer[key]}")


# A simulation is one or more files, sent as a form
form = (
    '--file\r\nContent-Disposition: form-data; name="files"; filename="main.yaml"\r\n\r\n'
    f"{BLUEPRINT}\r\n--file--\r\n"
)
call("PUT", "/sims/example", form.encode(), "multipart/form-data; boundary=file")
simulation = wait("/sims/example", "parse_status", ("ok", "error"))
if simulation["parse_status"] != "ok":
    sys.exit(simulation["parse_error"])

for packers in (2, 3):
    request = {
        "simulation": "example",
        "params": {"Shop.resources.packers.current_cap": packers},
        "until": 3600,
        "factor": 0,
        "seed": 7,
    }
    run_id = call("POST", "/runs", json.dumps(request).encode())["run_id"]
    run = wait(f"/runs/{run_id}", "status", ENDED)
    if run["status"] != "finished":
        sys.exit(f"the run {run['status']}: {run['error']}")
    series = call("GET", f"/runs/{run_id}/telemetry")["series"]
    # The last point of a series is the reading at the end of the run
    waited = series["Shop.stats.tasks.pack.wait_mean"]["points"][-1][1]
    print(f"{packers} packers: an order waited {waited:.2f} seconds on average")
```

```text
2 packers: an order waited 1.79 seconds on average
3 packers: an order waited 0.26 seconds on average
```

______________________________________________________________________

## Clean Up

```bash
odctl down desflow-lite
```

If you started `desflow-full`, name it instead. This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

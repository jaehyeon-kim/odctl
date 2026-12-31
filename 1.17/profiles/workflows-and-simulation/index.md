# Workflows and Simulation

______________________________________________________________________

## Apache Airflow

Profiles: `airflow`. Stack `orch`, defined in `compose-orch.yml`.

### airflow

Depends on: `postgres`, `storage`. `odctl up airflow` also starts: `deps`, `postgres`, `storage`.

```text
• Airflow Web UI (Credentials: user / password):
  * External (host): http://127.0.0.1:8085
  * Internal (Docker): http://airflow:8080
• DAGs: read from s3://airflow/dags every 15 seconds.
• Plugins: copied from s3://airflow/plugins at start. Airflow loads
  plugins only once, so run `odctl restart airflow` after changing one.
```

| Service   | Image                                              | Host:container ports | Memory limit |
| --------- | -------------------------------------------------- | -------------------- | ------------ |
| `airflow` | `ghcr.io/jaehyeon-kim/odctl/airflow:<CLI version>` | `8085:8080`          | `3g`         |

______________________________________________________________________

## Temporal

Profiles: `temporal`. Stack `orch`, defined in `compose-orch.yml`.

### temporal

Depends on: `deps`. `odctl up temporal` also starts: `deps`.

```text
• Temporal Web UI:
  * External (host): http://127.0.0.1:8233
  * Internal (Docker): http://temporal:8233
• gRPC endpoint for SDK clients and workers (namespace "default"):
  * External (host): 127.0.0.1:7233
  * Internal (Docker): temporal:7233
• Your environment needs: temporalio. odctl runs only the server, so
  your own process runs the worker that executes workflows and
  activities.
• Development server: the server, the UI and a SQLite database in one
  process. History survives `odctl restart` and is lost on
  `odctl down`, like every odctl service's data.
• Prometheus metrics: http://temporal:9090/metrics, inside the network.
```

| Service    | Image                       | Host:container ports     | Memory limit |
| ---------- | --------------------------- | ------------------------ | ------------ |
| `temporal` | `temporalio/temporal:1.9.1` | `7233:7233`, `8233:8233` | `1g`         |

______________________________________________________________________

## desflow

Profiles: `desflow-lite`, `desflow-full`. Stack `orch`, defined in `compose-orch.yml`.

### desflow-lite

Depends on: `postgres`, `storage`. `odctl up desflow-lite` also starts: `deps`, `postgres`, `storage`.

```text
• desflow Web UI and API (Credentials: user / password, HTTP Basic on
  the API):
  * External (host): http://127.0.0.1:8090
  * Internal (Docker): http://desflow:8090
• Upload a simulation with `PUT /api/v1/sims/<name>` or in the UI. It is
  kept at s3://desflow/sims/<name>/, and each run's files at
  s3://desflow/runs/.
• Up to 4 runs at once, inside the server's container.
• A simulation reads its addresses from the environment:
  KAFKA_BOOTSTRAP_SERVERS, SCHEMA_REGISTRY_URL, REDIS_URL,
  POSTGRES_DSN, ICEBERG_URI, ICEBERG_WAREHOUSE and S3_ENDPOINT, with
  S3_ACCESS_KEY, S3_SECRET_KEY and S3_REGION. Start the profiles those
  services belong to.
• DESFLOW_VERSION in .env fixes the version, 1.6.0 or later. Empty means
  the newest release at each `odctl up`.
```

| Service   | Image                                            | Host:container ports | Memory limit |
| --------- | ------------------------------------------------ | -------------------- | ------------ |
| `desflow` | `ghcr.io/jaehyeon-kim/desflow:<desflow version>` | `8090:8090`          | `2g`         |

### desflow-full

Depends on: `postgres`, `storage`. `odctl up desflow-full` also starts: `deps`, `postgres`, `storage`.

```text
• desflow Web UI and API (Credentials: user / password, HTTP Basic on
  the API):
  * External (host): http://127.0.0.1:8090
  * Internal (Docker): http://desflow:8090
• The server queues each run in PostgreSQL, and desflow-worker-a and
  desflow-worker-b run up to 4 each.
• Uploads, files, the variables a simulation reads and DESFLOW_VERSION
  are the same as in desflow-lite. Start one of the two, not both: they
  share one container name, port, database and bucket.
```

| Service            | Image                                            | Host:container ports | Memory limit |
| ------------------ | ------------------------------------------------ | -------------------- | ------------ |
| `desflow-full`     | `ghcr.io/jaehyeon-kim/desflow:<desflow version>` | `8090:8090`          | `1g`         |
| `desflow-worker-a` | `ghcr.io/jaehyeon-kim/desflow:<desflow version>` | none                 | `2g`         |
| `desflow-worker-b` | `ghcr.io/jaehyeon-kim/desflow:<desflow version>` | none                 | `2g`         |

# MLOps

______________________________________________________________________

## MLflow

Profiles: `mlflow`. Stack `mlops`, defined in `compose-mlops.yml`.

### mlflow

Depends on: `postgres`, `storage`, `valkey`. `odctl up mlflow` also starts: `deps`, `postgres`, `storage`, `valkey`.

```text
• MLflow Tracking UI & Artifact Registry Server:
  * External (host): http://127.0.0.1:5004
  * Internal (Docker): http://mlflow:5000
• MLflow Model Scoring Server, idle until MODEL_URI names a model;
  run `MODEL_URI=models:/<name>@<alias> odctl recreate mlflow`. It loads the model once,
  when it starts, so a new version behind the same alias needs
  `odctl restart mlflow`, and the server answers nothing for about 16 seconds:
  * External (host): http://127.0.0.1:5003/invocations
  * Internal (Docker): http://mlflow-serve:5003/invocations
• Liveness: http://127.0.0.1:5003/ping and http://127.0.0.1:5003/health
• Webhooks reach http and private addresses, such as a receiver container
  on the odctl network; secrets are encrypted with a fixed
  MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY, which the shell or .env can override.
• AI Gateway budgets are counted in Valkey, shared by both server workers,
  under keys that start with mlflow:budget:.
```

| Service        | Image                                             | Host:container ports | Memory limit |
| -------------- | ------------------------------------------------- | -------------------- | ------------ |
| `mlflow`       | `ghcr.io/jaehyeon-kim/odctl/mlflow:<CLI version>` | `5004:5000`          | `2500m`      |
| `mlflow-serve` | `ghcr.io/jaehyeon-kim/odctl/mlflow:<CLI version>` | `5003:5003`          | `1500m`      |

______________________________________________________________________

## Feast

Profiles: `feast`. Stack `mlops`, defined in `compose-mlops.yml`.

### feast

Depends on: `catalog`, `valkey`. `odctl up feast` also starts: `catalog`, `deps`, `postgres`, `storage`, `valkey`.

```text
• Feast UI (registry browser, not data):
  * External (host): http://127.0.0.1:8890
  * Internal (Docker): http://feast-ui:8888
• Upload your feature repository to s3://feast/repo. The services check
  it every 15 seconds and restart Feast when it changes. Run
  `feast apply` from your own environment. odctl ships no definitions.
• Your environment needs: feast[duckdb,iceberg,redis,postgres]
• On an IcebergSource against catalog, pass warehouse="" and
  catalog_name="odctl". The REST client puts warehouse in the URL path,
  and Iceberg's REST fixture server serves the spec with no prefix.
• Online feature server for get_online_features:
  * External (host): http://127.0.0.1:6566
  * Internal (Docker): http://feast-serve:6566
• MCP endpoint, for agents that list Feast's tools and read features:
  http://127.0.0.1:6566/mcp
• Liveness: http://127.0.0.1:6566/health
• Vector feature server, online store in PostgreSQL with pgvector:
  * External (host): http://127.0.0.1:6568
  * Internal (Docker): http://feast-vector:6566
  Upload its repository to s3://feast/vector-repo. POST /search takes
  a query vector your client computes; MCP is at /mcp.
• An upload restarts Feast only when a file changes: the same files
  again cause no restart. The feature servers cache the registry for
  up to 60 seconds, so retry a read or search sent right after
  `feast apply`, with a limit.
• Registry server (gRPC), for a client with registry_type: remote and
  no database login:
  * External (host): 127.0.0.1:6571
  * Internal (Docker): feast-registry:6570
```

| Service          | Image                                            | Host:container ports | Memory limit |
| ---------------- | ------------------------------------------------ | -------------------- | ------------ |
| `feast-ui`       | `ghcr.io/jaehyeon-kim/odctl/feast:<CLI version>` | `8890:8888`          | `1g`         |
| `feast-serve`    | `ghcr.io/jaehyeon-kim/odctl/feast:<CLI version>` | `6566:6566`          | `1g`         |
| `feast-vector`   | `ghcr.io/jaehyeon-kim/odctl/feast:<CLI version>` | `6568:6566`          | `1g`         |
| `feast-registry` | `ghcr.io/jaehyeon-kim/odctl/feast:<CLI version>` | `6571:6570`          | `512m`       |

______________________________________________________________________

## Evidently

Profiles: `evidently`. Stack `mlops`, defined in `compose-mlops.yml`.

### evidently

Depends on: `postgres`. `odctl up evidently` also starts: `deps`, `postgres`.

```text
• Evidently UI & API (no login, and writes are open):
  * External (host): http://127.0.0.1:8089
  * Internal (Docker): http://evidently:8000
• Push reports with RemoteWorkspace("http://127.0.0.1:8089") from the
  host, or RemoteWorkspace("http://evidently:8000") from a container.
  Reports are computed by the client, so it needs evidently==0.7.23 and pandas<3.1.
  The Airflow image has both.
• Projects, reports, dashboards and datasets: the evidently database
  on Postgres.
• Settings: evidently/config.yaml in the workspace.
```

| Service     | Image                                | Host:container ports | Memory limit |
| ----------- | ------------------------------------ | -------------------- | ------------ |
| `evidently` | `evidently/evidently-service:0.7.23` | `8089:8000`          | `1g`         |

______________________________________________________________________

## Label Studio

Profiles: `label-studio`. Stack `mlops`, defined in `compose-mlops.yml`.

### label-studio

Depends on: `postgres`. `odctl up label-studio` also starts: `deps`, `postgres`.

```text
• Label Studio UI & API (user user@odctl.io, password password):
  * External (host): http://127.0.0.1:8088
  * Internal (Docker): http://label-studio:8080
• API token: odctl-label-studio-token, sent as the header
  Authorization: Token odctl-label-studio-token
• Projects, tasks and annotations: the labelstudio database on Postgres.
• Uploads, exports and the key behind personal access tokens: the
  label-studio-data volume, which `odctl down label-studio` keeps and
  `odctl down label-studio --volumes` removes.
• S3 storage: the label-studio bucket on SeaweedFS (start storage),
  with the endpoint field left empty and pre-signed URLs off.
```

| Service        | Image                             | Host:container ports | Memory limit |
| -------------- | --------------------------------- | -------------------- | ------------ |
| `label-studio` | `heartexlabs/label-studio:1.23.2` | `8088:8080`          | `768m`       |

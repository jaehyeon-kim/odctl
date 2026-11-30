# Catalogue a Database with OpenMetadata

A data catalogue lists the databases, tables and columns of an organisation, so people can search them and see who owns each one. The `metadata` profile runs OpenMetadata, a data catalogue: the server with its UI and REST API, Elasticsearch for search, and an ingestion container. The ingestion container is an Airflow that runs the ingestion pipelines the server deploys, which the OpenMetadata UI calls agents (API path `ingestionPipelines`). Its own tables are in the `omt` database on PostgreSQL. The end-to-end tests run the commands below on every release.

This guide builds on [Getting Started](../getting-started.md). It uses the PostgreSQL that the profile starts as the database to catalogue. The profile also starts `storage`, SeaweedFS, whose `openmetadata` bucket holds [custom connectors](#add-a-custom-connector).

Start the profile:

```bash title="docs/snippets/openmetadata/commands.sh:up"
odctl up metadata
```

| Endpoint | Address |
| --- | --- |
| UI and REST API from the host | `http://127.0.0.1:8585` |
| UI and REST API inside the `odctl` network | `http://openmetadata-server:8585` |
| Ingestion Airflow from the host | `http://127.0.0.1:8087` |
| MCP endpoint from the host | `http://127.0.0.1:8585/mcp` |

The server reads its settings only from the keys in the `environment` list of `openmetadata-server` in `.odctl/compose-metadata.yml`. A key that you add to `.odctl/.env` and that the list does not name never reaches the container, so add such a setting to that list and run `odctl recreate metadata`.

Four users can log in, each with the password `password`:

| Login | What it may do |
| --- | --- |
| `admin@odctl.io`, `user@odctl.io` | Everything, as admins |
| `steward@odctl.io` | View everything; edit descriptions, display names, owners, tags, tier, lineage, glossary terms and certification; and trigger agents (OpenMetadata's DataSteward role) |
| `viewer@odctl.io` | View everything and change nothing (a Viewer role that odctl creates) |

A user's password is set when the database creates the user, so a database from an earlier release keeps its own logins. A database from before 1.11.0 gets `steward@odctl.io` and `viewer@odctl.io` at its next start with the 1.11.0 compose files. From 1.3.0 to 1.6.0, `admin@odctl.io` has the password `admin`. Before 1.3.0, the users are `admin@open-data.local` and `user@open-data.local`, both with the password `admin`. A wrong domain fails with an invalid username or password error. The ingestion Airflow takes `user` and `password`.

## Get a Token

The login API takes the password base64-encoded and returns a JWT, a signed token that later requests send in the `Authorization` header. This sets `TOKEN` and `AUTH` for the next steps, and prints nothing:

```bash title="docs/snippets/openmetadata/commands.sh:login"
TOKEN=$(curl -s -H 'Content-Type: application/json' \
  -d "{\"email\":\"admin@odctl.io\",\"password\":\"$(printf password | base64)\"}" \
  http://127.0.0.1:8585/api/v1/users/login \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])')
AUTH="Authorization: Bearer $TOKEN"
```

On a database from 1.3.0 to 1.6.0, encode `admin` instead of `password`. On a database from before 1.3.0, also use `admin@open-data.local` instead of `admin@odctl.io`.

## Register PostgreSQL as a Database Service

PostgreSQL is already running, so it serves as the source. The server reaches it by its container name. This sets `SVC` to the id of the new service:

```bash title="docs/snippets/openmetadata/commands.sh:service"
SVC=$(curl -s -X PUT -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"name":"demo_pg","serviceType":"Postgres","connection":{"config":{"type":"Postgres","scheme":"postgresql+psycopg2","username":"user","authType":{"password":"password"},"hostPort":"postgres:5432","database":"omt"}}}' \
  http://127.0.0.1:8585/api/v1/services/databaseServices \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
```

OpenMetadata has an app called AutoPilot. When a service is added in the UI, AutoPilot creates and runs default agents for it. A service created through the API never starts AutoPilot. odctl turns AutoPilot off, so a service added in the UI also gets only the agents you create. The `METADATA_AUTOPILOT` key in `.odctl/.env` sets it, `false` by default, and the `openmetadata-init` service applies it to AutoPilot's `active` value each time the profile starts. This shows the current value:

```bash title="docs/snippets/openmetadata/commands.sh:autopilot"
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/apps/name/AutoPilotApplication?fields=appConfiguration" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["appConfiguration"]["active"])'
```

It prints `False`. To turn AutoPilot on, set `METADATA_AUTOPILOT="true"` in `.odctl/.env` and run `odctl recreate metadata`. The command then prints `True`.

`openmetadata-init` also gives `steward@odctl.io` and `viewer@odctl.io` their roles, as [Sign In as the Viewer](#sign-in-as-the-viewer) shows. It tries the admin login of a new database first, then the admin logins of earlier releases. When all of them fail, `docker logs openmetadata-init` shows `AutoPilot could not be set` and `The users' roles could not be set`.

## Run a Metadata Ingestion

Create an agent, deploy it as a DAG into the ingestion Airflow, and trigger it:

```bash title="docs/snippets/openmetadata/commands.sh:pipeline"
PIPE=$(curl -s -X POST -H "$AUTH" -H 'Content-Type: application/json' \
  -d "{\"name\":\"demo_pg_metadata\",\"pipelineType\":\"metadata\",\"service\":{\"id\":\"$SVC\",\"type\":\"databaseService\"},\"sourceConfig\":{\"config\":{\"type\":\"DatabaseMetadata\"}},\"airflowConfig\":{\"startDate\":\"2026-01-01T00:00:00.000Z\"}}" \
  http://127.0.0.1:8585/api/v1/services/ingestionPipelines \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')

curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/deploy/"$PIPE"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/"$PIPE"
```

The deploy answers that the agent's workflow has been created. It works once `odctl up metadata` has returned, because the profile waits until the ingestion Airflow answers. Airflow has to parse the new DAG file before the trigger works, so repeat the trigger every few seconds until it answers that the workflow has been triggered. Then read the run's state:

```bash title="docs/snippets/openmetadata/commands.sh:status"
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/services/ingestionPipelines/name/demo_pg.demo_pg_metadata?fields=pipelineStatuses"
```

The reply is the agent as JSON. The `pipelineState` of the first entry of `pipelineStatuses` reaches `success` when the tables are catalogued. They then appear in the UI under the `demo_pg` service.

![OpenMetadata showing the demo_pg service and its omt database](../images/openmetadata.png){ .screenshot }

## Search the Catalogue

Rebuild the search index, then query it:

```bash title="docs/snippets/openmetadata/commands.sh:search"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/apps/trigger/SearchIndexingApplication
curl -s -H "$AUTH" "http://127.0.0.1:8585/api/v1/search/query?q=*&index=table_search_index&size=1"
```

The search reply is JSON, and `hits.total.value` counts the searchable tables. The index fills over a few minutes after the rebuild, and then holds more than 100 tables: OpenMetadata's own tables in the `omt` database.

## Sign In as the Viewer

`viewer@odctl.io` can read every table but change none. This signs in as the viewer, reads one table of the `omt` database, and tries to change its description:

```bash title="docs/snippets/openmetadata/commands.sh:viewer"
VIEWER=$(curl -s -H 'Content-Type: application/json' \
  -d "{\"email\":\"viewer@odctl.io\",\"password\":\"$(printf password | base64)\"}" \
  http://127.0.0.1:8585/api/v1/users/login \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])')
TABLE=$(curl -s -H "Authorization: Bearer $VIEWER" \
  "http://127.0.0.1:8585/api/v1/tables?database=demo_pg.omt&limit=1" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
curl -s -o /dev/null -w '%{http_code}\n' -X PATCH -H "Authorization: Bearer $VIEWER" \
  -H 'Content-Type: application/json-patch+json' \
  -d '[{"op":"add","path":"/description","value":"Edited by the viewer"}]' \
  "http://127.0.0.1:8585/api/v1/tables/$TABLE"
```

It prints `403`: the server refuses the change. The same change with a token of `steward@odctl.io` is accepted. `openmetadata-init` sets the two users' roles again at every start, so a role given to them in the UI is replaced at the next start. OpenMetadata lets the reviewer of an entity, such as a glossary term, change it before any role is checked, so `viewer@odctl.io` stays read only as long as nobody names it as a reviewer.

The server creates both users at start-up, and `openmetadata-init` gives them their roles once the server answers. On a database where `openmetadata-init` has not yet set the roles, `viewer@odctl.io` has the rights every user has, which include editing descriptions and tags. This lasts until `openmetadata-init` finishes on the first start. When `openmetadata-init` cannot log in as an admin, it lasts until a start where it can, and `docker logs openmetadata-init` shows `The users' roles could not be set`.

## Add a Custom Connector

A custom connector is a Python class that reports databases, schemas and tables from a system OpenMetadata has no connector for. The ingestion container copies every file under `s3://openmetadata/connectors` into `/opt/airflow/connectors`, which is on its `PYTHONPATH`, so an agent can import a module or a package from there. [How It Works](../how-it-works.md#where-data-lives) compares the three profiles that read code from a bucket. A connector module must not have the name of an installed package such as `metadata` or `airflow`, because the connectors folder comes before the installed packages on the Python path.

This connector reports one database, one schema and one table, written in the code. Save it as `demo_connector.py`:

```python title="docs/snippets/openmetadata/connector/demo_connector.py"
"""A custom database connector that reports one database, one schema and one table."""

from typing import Iterable, Optional

from metadata.generated.schema.api.data.createDatabase import CreateDatabaseRequest
from metadata.generated.schema.api.data.createDatabaseSchema import (
    CreateDatabaseSchemaRequest,
)
from metadata.generated.schema.api.data.createTable import CreateTableRequest
from metadata.generated.schema.entity.data.table import Column, DataType
from metadata.generated.schema.metadataIngestion.workflow import (
    Source as WorkflowSource,
)
from metadata.ingestion.api.models import Either
from metadata.ingestion.api.steps import Source
from metadata.ingestion.ometa.ometa_api import OpenMetadata


class DemoSource(Source):
    """Reads no external system: the table it reports is written in the code."""

    def __init__(self, config: WorkflowSource, metadata: OpenMetadata):
        super().__init__()
        self.config = config
        self.metadata = metadata
        self.service = config.serviceName

    @classmethod
    def create(
        cls,
        config_dict: dict,
        metadata: OpenMetadata,
        pipeline_name: Optional[str] = None,
    ) -> "DemoSource":
        return cls(WorkflowSource.model_validate(config_dict), metadata)

    def prepare(self) -> None:
        pass

    def test_connection(self) -> None:
        pass

    def _iter(self, *_, **__) -> Iterable[Either]:
        yield Either(right=CreateDatabaseRequest(name="demo_db", service=self.service))
        yield Either(
            right=CreateDatabaseSchemaRequest(
                name="public", database=f"{self.service}.demo_db"
            )
        )
        yield Either(
            right=CreateTableRequest(
                name="orders",
                databaseSchema=f"{self.service}.demo_db.public",
                columns=[
                    Column(name="id", dataType=DataType.INT),
                    Column(name="amount", dataType=DataType.DOUBLE),
                ],
            )
        )

    def close(self) -> None:
        pass
```

Upload it from the folder that holds the file. The command runs boto3 inside the ingestion container, which has the S3 settings, and reaches SeaweedFS at `http://seaweed:8333`, its S3 address inside the `odctl` network. It prints nothing:

```bash title="docs/snippets/openmetadata/connector/commands.sh:upload"
docker exec -i openmetadata-ingestion python -c '
import boto3, sys
boto3.client("s3", endpoint_url="http://seaweed:8333").put_object(
    Bucket="openmetadata", Key="connectors/demo_connector.py", Body=sys.stdin.buffer.read())
' < demo_connector.py
```

The container checks S3 every 15 seconds and copies the file within about 15 seconds of the upload. The interval is set today by `INTERVAL_SECONDS` in `.odctl/openmetadata/connector_sync.py`, where an edit can change it. List the connectors folder until `demo_connector.py` is there:

```bash title="docs/snippets/openmetadata/connector/commands.sh:copied"
docker exec openmetadata-ingestion ls /opt/airflow/connectors
```

Create the service and its agent through the API, as in the PostgreSQL steps above, with the same `AUTH`. The service is of type `CustomDatabase`, and `sourcePythonClass` names the module and the class. This sets `SVC` to the id of the new service:

```bash title="docs/snippets/openmetadata/connector/commands.sh:service"
SVC=$(curl -s -X PUT -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"name":"demo_connector","serviceType":"CustomDatabase","connection":{"config":{"type":"CustomDatabase","sourcePythonClass":"demo_connector.DemoSource"}}}' \
  http://127.0.0.1:8585/api/v1/services/databaseServices \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
```

Create the agent, deploy it as a DAG into the ingestion Airflow, and trigger it. As in the PostgreSQL steps, repeat the trigger every few seconds until it answers that the workflow has been triggered:

```bash title="docs/snippets/openmetadata/connector/commands.sh:agent"
PIPE=$(curl -s -X POST -H "$AUTH" -H 'Content-Type: application/json' \
  -d "{\"name\":\"demo_connector_metadata\",\"pipelineType\":\"metadata\",\"service\":{\"id\":\"$SVC\",\"type\":\"databaseService\"},\"sourceConfig\":{\"config\":{\"type\":\"DatabaseMetadata\"}},\"airflowConfig\":{\"startDate\":\"2026-01-01T00:00:00.000Z\"}}" \
  http://127.0.0.1:8585/api/v1/services/ingestionPipelines \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')

curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/deploy/"$PIPE"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/"$PIPE"
```

Read the run's state until the `pipelineState` of the first entry of `pipelineStatuses` reaches `success`:

```bash title="docs/snippets/openmetadata/connector/commands.sh:status"
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/services/ingestionPipelines/name/demo_connector.demo_connector_metadata?fields=pipelineStatuses"
```

The table is then in the catalogue:

```bash title="docs/snippets/openmetadata/connector/commands.sh:table"
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/tables/name/demo_connector.demo_db.public.orders?fields=columns"
```

The reply is the table `orders` with its columns `id` and `amount`. The UI shows the same table under the service `demo_connector`, with its columns and the agent run that created it:

![OpenMetadata showing the orders table of the demo_connector service](../images/openmetadata-custom.png){ .screenshot }

A change to the connector needs no restart. Rename the table in the file:

```bash title="docs/snippets/openmetadata/connector/commands.sh:change"
sed -i.bak 's/name="orders"/name="orders_v2"/' demo_connector.py
```

Upload it again with the upload command above. The container has copied it when this prints `1`:

```bash title="docs/snippets/openmetadata/connector/commands.sh:copied-change"
docker exec openmetadata-ingestion grep -c orders_v2 /opt/airflow/connectors/demo_connector.py
```

Trigger the agent again:

```bash title="docs/snippets/openmetadata/connector/commands.sh:retrigger"
curl -s -X POST -H "$AUTH" http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/"$PIPE"
```

A run that starts after the copy reports `orders_v2`. Read the run's state as above, then the changed table:

```bash title="docs/snippets/openmetadata/connector/commands.sh:changed-table"
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/tables/name/demo_connector.demo_db.public.orders_v2"
```

## Lineage from Airflow

OpenMetadata receives OpenLineage events at `/api/v1/openlineage/lineage`, so the `airflow` profile can report the tables each task reads and writes, as [Lineage from Airflow](lineage.md#lineage-from-airflow) does for Marquez. The event names a table as `database.schema.table`, and OpenMetadata finds the catalogued table whose name ends that way. It adds no table from an event, so an event that names a table the catalogue lacks makes no lineage. Create the DAG's two tables first, empty, in the `odctl` database:

```bash title="docs/snippets/openmetadata/commands.sh:lineage-tables"
# The DAG's two tables, made empty so that the catalogue lists them. The DAG
# replaces them, and OpenMetadata matches the new ones by name.
docker exec postgres psql -U user -d odctl -c "
CREATE SCHEMA IF NOT EXISTS dev;
CREATE TABLE IF NOT EXISTS dev.raw_orders (supplier text, price numeric);
CREATE TABLE IF NOT EXISTS dev.daily_orders (supplier text, total numeric);"
```

Then catalogue the `odctl` database, as the service `odctl_pg`, with the token from [Get a Token](#get-a-token):

```bash title="docs/snippets/openmetadata/commands.sh:lineage-service"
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
```

Repeat the trigger until it answers that the workflow has been triggered, as in [Run a Metadata Ingestion](#run-a-metadata-ingestion), and wait until the agent `odctl_pg.odctl_pg_metadata` reaches `success`. The catalogue then has `dev.raw_orders` and `dev.daily_orders`.

Airflow sends the events with a token that does not expire: the ingestion bot's. This reads it into `BOT_TOKEN` and prints nothing:

```bash title="docs/snippets/openmetadata/commands.sh:lineage-token"
BOT=$(curl -s -H "$AUTH" http://127.0.0.1:8585/api/v1/users/name/ingestion-bot \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
BOT_TOKEN=$(curl -s -H "$AUTH" "http://127.0.0.1:8585/api/v1/users/auth-mechanism/$BOT" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["config"]["JWTToken"])')
```

Set Airflow's transport to the server, with that token, and start Airflow. `endpoint` names OpenMetadata's route, and `auth` sends the token as `Authorization: Bearer <token>`. OpenMetadata 2.0.8 refuses an event whose time ends in an offset such as `+00:00`, which is how Airflow writes it, with 400 `Invalid request format`. The `transform` transport therefore passes each event through `UtcEventTime` in `odctl_openlineage.py`, which rewrites the time to end in `Z`; `.odctl/compose-orch.yml` mounts that file from `.odctl/airflow/` into `/opt/airflow/config`, which is on Airflow's Python path. Use `odctl recreate airflow` instead if Airflow is running:

```bash title="docs/snippets/openmetadata/commands.sh:lineage-transport"
sed -i.bak "s|^AIRFLOW_OPENLINEAGE_TRANSPORT=.*|AIRFLOW_OPENLINEAGE_TRANSPORT='{\"type\": \"transform\", \"transformer_class\": \"odctl_openlineage.UtcEventTime\", \"transport\": {\"type\": \"http\", \"url\": \"http://openmetadata-server:8585\", \"endpoint\": \"api/v1/openlineage/lineage\", \"auth\": {\"type\": \"api_key\", \"apiKey\": \"$BOT_TOKEN\"}}}'|" .odctl/.env
odctl up airflow
```

Then follow [Lineage from Airflow](lineage.md#lineage-from-airflow) from the point after its `odctl up airflow`: save the DAG as `lineage_orders.py`, add the connection, upload the DAG and run it. Once the run succeeds, read the tables upstream of `daily_orders`:

```bash title="docs/snippets/openmetadata/commands.sh:lineage-read"
# The tables directly upstream of daily_orders.
curl -s -H "$AUTH" \
  "http://127.0.0.1:8585/api/v1/lineage/table/name/odctl_pg.odctl.dev.daily_orders?upstreamDepth=1&downstreamDepth=0" \
  | python3 -c '
import json, sys
lineage = json.load(sys.stdin)
names = {n["id"]: n["fullyQualifiedName"] for n in lineage.get("nodes", [])}
print([names.get(e["fromEntity"]) for e in lineage.get("upstreamEdges", [])])'
```

It prints `['odctl_pg.odctl.dev.raw_orders']`. To remove the example, delete the service `odctl_pg` as [Remove the Example](#remove-the-example) deletes `demo_pg`, put `.odctl/.env.bak` back as `.odctl/.env`, and run `odctl recreate airflow` so that Airflow stops sending to OpenMetadata. The Airflow steps also leave the DAG file, the connection `odctl_postgres` and the tables `dev.raw_orders` and `dev.daily_orders`. Delete the DAG with `docker exec airflow python -c 'import boto3; boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(Bucket="airflow", Key="dags/lineage_orders.py")'`, then run `docker exec airflow airflow connections delete odctl_postgres` and `docker exec postgres psql -U user -d odctl -c 'DROP TABLE dev.raw_orders, dev.daily_orders'`.

## Features That Need No Setting

Inside the [`odctl` network](../how-it-works.md#how-you-reach-a-service), the API is `http://openmetadata-server:8585`. These features of OpenMetadata 2.0 work on this profile with no change to its compose file.

The MCP server is on by default, at `http://127.0.0.1:8585/mcp`, and takes the same token as the API ([MCP Server](https://docs.open-metadata.org/v2.0.x/how-to-guides/mcp.md)). This lists its tools:

```bash title="docs/snippets/openmetadata/commands.sh:mcp-tools"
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
```

The other features, each with its documentation page:

- Auto-classification, which tags columns that hold personal data ([Auto-Classification](https://docs.open-metadata.org/v2.0.x/how-to-guides/data-governance/classification/auto-classification.md)).
- The Trino connector's metadata, lineage, profiler and data quality agents, for the `trino` profile ([Trino](https://docs.open-metadata.org/v2.0.x/connectors/database/trino.md)).
- Data Insights, which reports how much of the catalogue has descriptions, owners and tiers ([Data Insights](https://docs.open-metadata.org/v2.0.x/how-to-guides/data-insights.md)).
- The approval workflow for glossary terms ([Glossary Approval Workflow](https://docs.open-metadata.org/v2.0.x/how-to-guides/data-governance/glossary/approval.md)).
- Alerts to chat services, Microsoft Teams and Google Chat among them, and to webhooks ([Alerts & Notifications](https://docs.open-metadata.org/v2.0.x/how-to-guides/data-quality-observability/alerts-notifications.md)).
- Server metrics in Prometheus format at `http://127.0.0.1:8586/prometheus`, on the admin port ([Prometheus Metrics](https://docs.open-metadata.org/v2.0.x/deployment/metrics.md)).
- OpenLineage events from other tools, such as Flink, at `/api/v1/openlineage/lineage`, as in [Lineage from Airflow](#lineage-from-airflow).

## Remove the Example

This deletes the services with their agents and the tables they catalogued, and the uploaded connector. The container removes the file from `/opt/airflow/connectors` within about 15 seconds:

```bash title="docs/snippets/openmetadata/commands.sh:remove"
for service in demo_pg demo_connector; do
  curl -s -X DELETE -H "$AUTH" \
    "http://127.0.0.1:8585/api/v1/services/databaseServices/name/$service?hardDelete=true&recursive=true"
done
docker exec openmetadata-ingestion python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="openmetadata", Key="connectors/demo_connector.py")
'
```

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace and `demo_connector.py`. It runs every step above except signing in as the viewer and changing the connector, waits where a step needs time, and removes both services and the uploaded connector at the end. It prints `autopilot active: False`, the state of each ingestion, `custom table: orders`, the number of searchable tables, and `removed demo_pg and demo_connector`:

```bash title="docs/snippets/openmetadata/example.sh"
#!/usr/bin/env bash
# Starts metadata, shows AutoPilot's state, registers PostgreSQL as a database
# service and runs a metadata ingestion of the omt database. Then it uploads a
# custom connector, runs its agent, reads its table, counts the searchable
# tables and removes both services and the connector again. Run it in the folder
# that holds .odctl and demo_connector.py, the file of the Add a Custom
# Connector section.
set -euo pipefail

odctl up metadata
om=http://127.0.0.1:8585/api/v1
json() { python3 -c "import json, sys; print($1)"; }

TOKEN=$(curl -s -H 'Content-Type: application/json' \
  -d "{\"email\":\"admin@odctl.io\",\"password\":\"$(printf password | base64)\"}" \
  "$om/users/login" | json 'json.load(sys.stdin)["accessToken"]')
AUTH="Authorization: Bearer $TOKEN"

echo "autopilot active: $(curl -s -H "$AUTH" "$om/apps/name/AutoPilotApplication?fields=appConfiguration" \
  | json 'json.load(sys.stdin)["appConfiguration"]["active"]')"

# Registers a database service, creates its agent, deploys and triggers it, and
# waits for the run. Usage: ingest <service name> <service JSON>
ingest() {
  local svc pipe state=""
  svc=$(curl -s -X PUT -H "$AUTH" -H 'Content-Type: application/json' -d "$2" \
    "$om/services/databaseServices" | json 'json.load(sys.stdin)["id"]')
  pipe=$(curl -s -X POST -H "$AUTH" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$1_metadata\",\"pipelineType\":\"metadata\",\"service\":{\"id\":\"$svc\",\"type\":\"databaseService\"},\"sourceConfig\":{\"config\":{\"type\":\"DatabaseMetadata\"}},\"airflowConfig\":{\"startDate\":\"2026-01-01T00:00:00.000Z\"}}" \
    "$om/services/ingestionPipelines" | json 'json.load(sys.stdin)["id"]')
  until curl -s -X POST -H "$AUTH" "$om/services/ingestionPipelines/deploy/$pipe" \
    | grep 'has been created' >/dev/null; do sleep 5; done
  # Airflow parses a new DAG file before the trigger works, so the trigger is repeated.
  until curl -s -X POST -H "$AUTH" "$om/services/ingestionPipelines/trigger/$pipe" \
    | grep 'has been triggered' >/dev/null; do sleep 5; done
  until [ "$state" = success ] || [ "$state" = failed ]; do
    sleep 10
    state=$(curl -s -H "$AUTH" \
      "$om/services/ingestionPipelines/name/$1.$1_metadata?fields=pipelineStatuses" \
      | json '(json.load(sys.stdin).get("pipelineStatuses") or [{}])[0].get("pipelineState", "")')
  done
  echo "$1 ingestion: $state"
}

ingest demo_pg '{"name":"demo_pg","serviceType":"Postgres","connection":{"config":{"type":"Postgres","scheme":"postgresql+psycopg2","username":"user","authType":{"password":"password"},"hostPort":"postgres:5432","database":"omt"}}}'

# The container copies the connector from SeaweedFS within about 15 seconds.
docker exec -i openmetadata-ingestion python -c '
import boto3, sys
boto3.client("s3", endpoint_url="http://seaweed:8333").put_object(
    Bucket="openmetadata", Key="connectors/demo_connector.py", Body=sys.stdin.buffer.read())
' < demo_connector.py
until docker exec openmetadata-ingestion test -f /opt/airflow/connectors/demo_connector.py; do sleep 5; done
ingest demo_connector '{"name":"demo_connector","serviceType":"CustomDatabase","connection":{"config":{"type":"CustomDatabase","sourcePythonClass":"demo_connector.DemoSource"}}}'
echo "custom table: $(curl -s -H "$AUTH" "$om/tables/name/demo_connector.demo_db.public.orders" \
  | json 'json.load(sys.stdin)["name"]')"

# The search index fills over a few minutes after it is rebuilt.
curl -s -X POST -H "$AUTH" "$om/apps/trigger/SearchIndexingApplication" >/dev/null
hits=0
until [ "$hits" -gt 100 ]; do
  sleep 5
  hits=$(curl -s -H "$AUTH" "$om/search/query?q=*&index=table_search_index&size=1" \
    | json 'json.load(sys.stdin)["hits"]["total"]["value"]')
done
echo "searchable tables: $hits"

for service in demo_pg demo_connector; do
  curl -s -X DELETE -H "$AUTH" \
    "$om/services/databaseServices/name/$service?hardDelete=true&recursive=true" >/dev/null
done
docker exec openmetadata-ingestion python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="openmetadata", Key="connectors/demo_connector.py")
'
echo "removed demo_pg and demo_connector"
```

The searchable tables number more than 100, and the whole run takes several minutes.

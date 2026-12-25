# Add a Connector to OpenMetadata

This guide adds a system that OpenMetadata has no connector for to its catalogue, with one Python file.

It builds on [Catalogue a Database with OpenMetadata](openmetadata.md): start the `metadata` profile and set `AUTH` there, as [Get a Token](openmetadata.md#get-a-token) shows. The [Runnable Example](openmetadata.md#runnable-example) of that guide also runs the steps of this one.

A custom connector is a Python class that reports databases, schemas and tables from a system OpenMetadata has no connector for. The ingestion container copies every file under `s3://openmetadata/connectors` into `/opt/airflow/connectors`, which is on its `PYTHONPATH`, so an agent can import a module or a package from there. [How It Works](../how-it-works.md#where-data-lives) compares the three profiles that read code from a bucket. A connector module must not have the name of an installed package such as `metadata` or `airflow`, because the connectors folder comes before the installed packages on the Python path.

## Write the Connector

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

## Upload It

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

## Run Its Agent

Create the service and its agent through the API, as [Register PostgreSQL as a Database Service](openmetadata.md#register-postgresql-as-a-database-service) does, with the same `AUTH`. The service is of type `CustomDatabase`, and `sourcePythonClass` names the module and the class. This sets `SVC` to the id of the new service:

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

## Change It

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

## Install a Package It Imports

`_METADATA_PIP_DEPS` in `.odctl/.env` installs extra Python packages in the `openmetadata-ingestion` container, for a connector that imports them:

```bash title="docs/snippets/how-it-works/commands.sh:metadata-deps"
sed -i.bak 's/^_METADATA_PIP_DEPS=.*/_METADATA_PIP_DEPS="dateparser==1.4.3"/' .odctl/.env
odctl recreate metadata
docker exec openmetadata-ingestion python -c "import dateparser; print(dateparser.__version__)"
```

The last command prints `1.4.3`. [Install Extra Python Packages](customise.md#install-extra-python-packages) says when the packages are installed again.

## Clean Up

```bash
odctl down metadata
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

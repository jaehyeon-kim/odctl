# Stack Settings

The files in `.odctl` hold the settings of every service. This guide changes a memory limit, a port, the extra Python packages, the time zone and the buckets.

It needs a workspace, which [`odctl init`](https://jaehyeon.me/odctl/latest/getting-started/#create-a-workspace) makes, and [Apply a Change](https://jaehyeon.me/odctl/latest/how-it-works/#apply-a-change) explains why an edit needs `odctl recreate`. A recreate loses the data of most services, as [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) lists, so change the settings before you load any.

Each example edits the workspace, then applies the change. `sed -i.bak` works with both GNU and macOS `sed`, and keeps the original as a `.bak` file.

______________________________________________________________________

## Give a Service More Memory

Give SeaweedFS 2 GB instead of 1 GB, for example when several projects share it. SeaweedFS is a Go program, and `GOMEMLIMIT` is a soft memory limit: as the memory the Go runtime manages nears it, the garbage collector runs more often and returns memory to the system sooner. It is three quarters of `mem_limit`, so change both:

```bash
sed -i.bak -e '/^  seaweed:/,/^  [a-z]/ s/mem_limit: 1024m/mem_limit: 2g/' \
  -e '/^  seaweed:/,/^  [a-z]/ s/GOMEMLIMIT: 768MiB/GOMEMLIMIT: 1536MiB/' .odctl/compose-infra.yml
odctl recreate storage
docker inspect seaweed --format '{{.HostConfig.Memory}}'
```

The last command prints `2147483648`, which is 2 GB in bytes.

### Without a Recreate

Raise the memory limit of a running container with `docker update`, for example when a large ingestion runs out of memory in `openmetadata-ingestion` at its `mem_limit` of `1500m`:

```bash
docker update --memory 3g --memory-swap 6g openmetadata-ingestion
docker inspect openmetadata-ingestion --format '{{.HostConfig.Memory}}'
```

The last command prints `3221225472`, which is 3 GB in bytes. `docker update` works differently from the edits above:

- It sets `HostConfig.Memory`, the same field that `mem_limit` sets.
- It applies at once, with no recreate, so the container keeps its data.
- The new limit stays after `docker restart`.
- It lasts until the container is recreated: `odctl recreate`, or `odctl down` and then `odctl up`, makes a new container with the limit of the compose file.
- It changes only resource limits, such as memory, swap and CPU, and the restart policy. It does not change environment variables or ports, so it does not fit SeaweedFS, whose `GOMEMLIMIT` must change with `mem_limit`.
- The compose file sets no swap limit, so Docker gives the container a limit on memory and swap together of twice `mem_limit`. Docker refuses a memory limit above that, so `--memory-swap` raises it at the same time.

______________________________________________________________________

## Change a Port

Publish Trino on port 8180 instead of 8080, when another program already uses 8080:

```bash
sed -i.bak 's/"127.0.0.1:8080:8080" # Trino/"127.0.0.1:8180:8080" # Trino/' .odctl/compose-analytics.yml
odctl recreate trino
docker port trino
```

The last command prints `8080/tcp -> 127.0.0.1:8180`.

______________________________________________________________________

## Install Extra Python Packages

Three keys in `.odctl/.env` name Python packages to install when a container is created. The guide of each service has the command:

- `_AIRFLOW_PIP_DEPS`: the Airflow containers ([Airflow DAGs from S3](https://jaehyeon.me/odctl/latest/guides/airflow-dags/#plugins-and-packages)).
- `_MLOPS_PIP_DEPS`: the `mlflow` and `mlflow-serve` containers, for example a library a served model needs to load ([MLflow](https://jaehyeon.me/odctl/latest/guides/mlflow/#install-a-package-the-model-imports)).
- `_METADATA_PIP_DEPS`: the `openmetadata-ingestion` container, for example a library a custom connector imports ([OpenMetadata Connectors](https://jaehyeon.me/odctl/latest/guides/openmetadata-connectors/#install-extra-python-packages)).

All three install their packages from PyPI again in every new container: at the first `odctl up`, after `odctl recreate`, and after `odctl down` and `odctl up`. `odctl restart` keeps the container, so the packages stay. Each new container needs PyPI, and pinned versions (`transformers==5.20.2`) keep the installed packages the same.

______________________________________________________________________

## Set the Time Zone

Set the time zone of the services that read `TZ`, here the MLflow containers:

```bash
sed -i.bak 's/^TZ=.*/TZ=Australia\/Sydney/' .odctl/.env
odctl recreate mlflow
docker exec mlflow date +%Z
```

The last command prints `AEDT` from October to April and `AEST` for the rest of the year. PostgreSQL reads `TZ` only when it creates its data folder, and a recreate keeps that folder, so its time zone changes after `odctl down postgres` and `odctl up postgres`.

______________________________________________________________________

## Create a Bucket

Create a bucket, for example for a project's files. `seaweed-init` creates a fixed list of buckets, and `.odctl/seaweed/s3.json` gives the login `user` the `Admin` action, which creating a bucket needs. This runs boto3 in a container on the `odctl` network, where `seaweed:8333` resolves, and prints the buckets, which now include `my-project`:

```bash
docker run --rm -i --network odctl python:3.12-slim \
  sh -c 'pip install -q --root-user-action=ignore boto3==1.43.118 && python -' <<'PY'
import boto3
s3 = boto3.client("s3", endpoint_url="http://seaweed:8333", region_name="us-east-1",
                  aws_access_key_id="user", aws_secret_access_key="password")
s3.create_bucket(Bucket="my-project")
print(sorted(b["Name"] for b in s3.list_buckets()["Buckets"]))
PY
```

Two other ways exist. `weed shell` inside the `seaweed` container runs `s3.bucket.create -name my-project`, the command `seaweed-init` runs. Adding the name to `BUCKETS` in `.odctl/compose-infra.yml` creates it at every start of the `storage` profile. An upgrade needs `odctl init --force`, which removes that edit.

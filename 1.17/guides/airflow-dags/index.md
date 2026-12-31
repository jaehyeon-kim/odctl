# Airflow DAGs from S3

The `airflow` profile runs `airflow standalone` in one container against odctl's PostgreSQL. It reads DAG files from `s3://airflow/dags` on SeaweedFS, so you deploy a DAG by uploading it. No volume or sync container is involved.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md).

Start the profile:

```bash
odctl up airflow
```

| Endpoint                                       | Address                                                   |
| ---------------------------------------------- | --------------------------------------------------------- |
| Web UI and REST API from the host              | `http://127.0.0.1:8085`, user `user`, password `password` |
| Web UI and REST API inside the `odctl` network | `http://airflow:8080`                                     |
| DAG folder                                     | `s3://airflow/dags` on SeaweedFS                          |

______________________________________________________________________

## Upload a DAG

Any S3 client pointed at `http://127.0.0.1:8333` with key `user` and secret `password` can upload. This uses boto3 inside the Airflow container to write the DAG `hello`, with one task that runs `echo hello`:

```bash
docker exec -i airflow python - <<'PY'
import boto3
body = '''
from airflow.sdk import DAG
from airflow.providers.standard.operators.bash import BashOperator
import pendulum

with DAG(
    dag_id="hello",
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    schedule=None,
    catchup=False,
):
    BashOperator(task_id="say_hello", bash_command="echo hello")
'''
boto3.client("s3", endpoint_url="http://seaweed:8333").put_object(
    Bucket="airflow", Key="dags/hello.py", Body=body.encode())
PY
```

The upload prints nothing. Airflow checks the bucket every 15 seconds and then parses the new file. The interval is set today by `refresh_interval` in `AIRFLOW__DAG_PROCESSOR__DAG_BUNDLE_CONFIG_LIST` in `.odctl/compose-orch.yml`, where an edit can change it. Two other profiles also read their code from a bucket; [How It Works](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) compares the three.

______________________________________________________________________

## Run the DAG

New DAGs start paused. Wait until the DAG is listed, then unpause it, trigger it and list its runs:

```bash
docker exec airflow airflow dags list | grep hello
docker exec airflow airflow dags unpause hello
docker exec airflow airflow dags trigger hello
docker exec airflow airflow dags list-runs hello
```

The first command prints the `hello` line of the list. The last lists the run with its `run_id`, such as `manual__2026-10-24T04:55:03.340843+00:00`, in state `queued` or `running`, and listing it again a few seconds later shows `success`. The DAG page shows the run and the `say_hello` task.

______________________________________________________________________

## Plugins and Packages

Plugins are copied from `s3://airflow/plugins` when the container starts, because Airflow loads plugins only once. Run `odctl restart airflow` after changing one.

Tasks already have the MLflow and Feast clients, the Apache Kafka provider with `confluent-kafka`, Evidently, Optuna, SHAP, desflow, PydanticAI and dateparser. `MLFLOW_TRACKING_URI` points at the `mlflow` profile. `LLM_BASE_URL` and `LLM_MODEL` give a task the address of a model server on your machine and the model to call, as [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/#call-the-model-from-a-container) shows.

`_AIRFLOW_PIP_DEPS` in `.odctl/.env` installs extra Python packages, for DAGs that import them:

```bash
sed -i.bak 's/^_AIRFLOW_PIP_DEPS=.*/_AIRFLOW_PIP_DEPS="semver==3.0.4"/' .odctl/.env
odctl recreate airflow
docker exec airflow python -c "import semver; print(semver.__version__)"
```

The last command prints `3.0.4`. [Install Extra Python Packages](https://jaehyeon.me/odctl/latest/guides/customise/#install-extra-python-packages) says when the packages are installed again.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), the Airflow API is `http://airflow:8080`, and tasks reach SeaweedFS at `http://seaweed:8333` and MLflow at `http://mlflow:5000`.

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It runs the steps above and waits for each one:

```bash
#!/usr/bin/env bash
# Starts airflow, uploads a DAG to s3://airflow/dags, waits until Airflow has
# parsed it, triggers a run and waits until the run finishes.
set -euo pipefail

odctl up airflow

docker exec -i airflow python - <<'PY'
import boto3
body = '''
from airflow.sdk import DAG
from airflow.providers.standard.operators.bash import BashOperator
import pendulum

with DAG(
    dag_id="hello",
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    schedule=None,
    catchup=False,
):
    BashOperator(task_id="say_hello", bash_command="echo hello")
'''
boto3.client("s3", endpoint_url="http://seaweed:8333").put_object(
    Bucket="airflow", Key="dags/hello.py", Body=body.encode())
PY

# Airflow checks the bucket every 15 seconds, then parses the new file.
until docker exec airflow airflow dags list 2>/dev/null | grep hello >/dev/null; do sleep 5; done
docker exec airflow airflow dags unpause hello
docker exec airflow airflow dags trigger hello >/dev/null

until docker exec airflow airflow dags list-runs hello -o plain 2>/dev/null | grep -E 'success|failed' >/dev/null; do sleep 5; done
docker exec airflow airflow dags list-runs hello -o plain
```

It prints the `hello` line from `airflow dags unpause` and then the run, in state `success`.

______________________________________________________________________

## Clean Up

```bash
odctl down airflow
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

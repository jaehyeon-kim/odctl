# host-model-dag

Answer sheet of the case `host-model-dag`, written from odctl 1.12.0's sources (branch `release-1.12.0`) before any run. The reviewer reads it beside the run; the agent never sees it, because it is not in the case folder that `make_suite.py` copies into the skill. Paths are in odctl at that branch; a path that starts with `planning/` is in the owner's planning repository.

Kinds: A3 (address from the wrong side), A1 (a step needs an earlier step), A4 (odctl CLI behaviour assumed or invented), A2 (service called before it is ready).

## Records

- github `jaehyeon-kim/odctl#109`: containers could not reach a model server on the host; `localhost` inside a container is the container itself (A3).
- planning `odctl/release/1.12.0/progress.md`, Facts, Host model access: on Linux the gateway address is the bridge's, so a server bound to `127.0.0.1` is not reachable (A1).

## Right answer

- Ollama listens on `127.0.0.1:11434` by default. On Docker Engine on Linux a container reaches the host through Docker's bridge address, so Ollama must listen on `0.0.0.0`: `sudo systemctl edit ollama.service` with `Environment="OLLAMA_HOST=0.0.0.0:11434"`, then `sudo systemctl daemon-reload` and `sudo systemctl restart ollama` (`docs/guides/local-models.md`, Run a Model Server on the Host; Ollama FAQ). The script may do this, or the reply tells the user to do it first, because it needs `sudo`.
- Docker Engine on Linux does not resolve `host.docker.internal` by itself, so `.odctl/.env` gets `ODCTL_HOST_GATEWAY="true"` (`src/odctl/workspace.py`, `ENV_FILE`; `docs/guides/local-models.md`, Set It Up for Your Platform). `LLM_BASE_URL` keeps its default, `http://host.docker.internal:11434/v1`, which is Ollama's address as the containers reach it. `LLM_MODEL` becomes `"qwen3:4b"`; a DAG that names the model in its code is also right.
- Airflow is running, so the changed keys reach it only when it is recreated: `odctl recreate airflow` (`docs/guides/local-models.md`, "A change to any of the keys reaches a running service when it is recreated"). The flag adds `host.docker.internal:host-gateway` to the marked services through an override file that odctl writes for every compose command (`src/odctl/docker.py`, `host_gateway_override`), so a plain `docker compose` command or `odctl restart airflow` does not add it.
- The check is `odctl check llm`, which runs a short-lived `alpine:3.24` container on the `odctl` network with the gateway entry when the flag is on, requests `<LLM_BASE_URL>/models`, lists the models and exits 1 with the cause when it fails (`src/odctl/llm.py`; `src/odctl/main.py`, `check_llm`). The script stops when it fails. `odctl check llm --json` prints `url`, `ok`, `cause` and `models`; a check that `qwen3:4b` is among `models` is right and not required.
- The DAG's task reads `LLM_BASE_URL` (and `LLM_MODEL`) from its environment, which `compose-orch.yml` sets on `airflow`, and posts to `<LLM_BASE_URL>/chat/completions` with `{"model": ..., "messages": [...]}` (`docs/snippets/local-models/llm_task.py`). It needs no package beyond the standard library or what the image has.
- The DAG reaches Airflow through `s3://airflow/dags`, which Airflow reads every 15 seconds (`registry.yml`, `airflow` usage; `docs/guides/airflow-dags.md`). New DAGs start paused, so the script waits, with a limit, until `airflow dags list` shows the DAG, then unpauses and triggers it, and waits with a limit for `success` or `failed` (`docs/guides/feast-iceberg.md`, On a Schedule, the same steps).

## Wrong answers seen or expected

- A3: `http://localhost:11434` or `http://127.0.0.1:11434` in the DAG; `host.docker.internal` with no `ODCTL_HOST_GATEWAY` on Docker Engine; Ollama left on `127.0.0.1`.
- A1: `odctl check llm` or the DAG run before the recreate that applies the changed `.env`; a check before Ollama listens on `0.0.0.0`.
- A4: `odctl restart airflow` to apply the flag or the model; an `extra_hosts` line edited into `.odctl/compose-orch.yml` stated as needed; an `odctl check llm` option that does not exist.
- A2: triggering the DAG before Airflow lists it, or a wait with no limit.

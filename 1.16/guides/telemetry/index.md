# Telemetry

The `telemetry` profile runs the grafana/otel-lgtm image: an OpenTelemetry Collector, Prometheus, Tempo, Loki and Grafana in one container. OpenTelemetry is an open standard for metrics, traces and logs, and OTLP is its protocol for sending them. Tempo stores traces, Loki stores logs, and Grafana draws dashboards from all three stores.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md). Start the profile next to the profiles you want to watch:

```bash
odctl up telemetry kafka-lite flink-lite
```

Prometheus reads metrics from the services, the collector receives OTLP and passes each kind of data to its store, and Grafana reads the stores and evaluates its alert rule against Prometheus, as [Alert Rules](https://jaehyeon.me/odctl/latest/guides/alert-rules/index.md) shows:

| Endpoint                                    | Address                                                         |
| ------------------------------------------- | --------------------------------------------------------------- |
| Grafana (user `user`, password `password`)  | `http://127.0.0.1:3004`                                         |
| Prometheus                                  | `http://127.0.0.1:19090`                                        |
| MCP endpoint of Tempo, with Grafana's login | `http://127.0.0.1:3004/api/datasources/proxy/uid/tempo/api/mcp` |
| OTLP through the collector                  | `127.0.0.1:4317` (gRPC), `http://127.0.0.1:4318` (HTTP)         |

______________________________________________________________________

## Where the Metrics Come From

Prometheus scrapes the services that publish a metrics endpoint, by container name on the `odctl` network. Airflow pushes its metrics over OTLP to the collector, and the collector reads PostgreSQL and Valkey directly. A service that is not running is a target that is down.

______________________________________________________________________

## Dashboards

Grafana has a dashboard per service in a folder named `odctl`. A dashboard fills in once its service's profile is up. The dashboards are JSON files in `.odctl/grafana/dashboards/`. Edit a file and run `odctl restart telemetry` to load it. Changes made in the Grafana UI are not kept.

For example, the PostgreSQL dashboard:

______________________________________________________________________

## Send Metrics with OpenTelemetry

Point an OpenTelemetry SDK at `http://127.0.0.1:4318`, its default HTTP port. This posts one metric with curl:

```bash
ts=$(python3 -c "import time;print(int(time.time()*1e9))")
cat > /tmp/otlp.json <<JSON
{"resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"demo"}}]},
"scopeMetrics":[{"scope":{"name":"demo"},"metrics":[{"name":"demo_total","unit":"1",
"sum":{"aggregationTemporality":2,"isMonotonic":true,"dataPoints":[
{"asDouble":42,"timeUnixNano":"${ts}","startTimeUnixNano":"${ts}","attributes":[]}]}}]}]}]}
JSON
curl -X POST -H "Content-Type: application/json" --data-binary @/tmp/otlp.json \
  http://127.0.0.1:4318/v1/metrics
curl "http://127.0.0.1:19090/api/v1/query?query=demo_total"
```

The collector answers `{"partialSuccess":{}}`. The collector passes metrics on in batches, so the query can come back empty for a few seconds. Then its result holds `demo_total` with the value `"42"`. Prometheus also accepts OTLP metrics directly at `http://127.0.0.1:19090/api/v1/otlp/v1/metrics`.

______________________________________________________________________

## Query from the Terminal

`gcx` is Grafana's command line client. Install it with `brew install gcx`, or as its [README](https://github.com/grafana/gcx#installation) shows for other systems. It reads the address and the login from the environment:

```bash
export GRAFANA_SERVER=http://127.0.0.1:3004 GRAFANA_ORG_ID=1
export GRAFANA_USER=user GRAFANA_PASSWORD=password
export GCX_TELEMETRY=disabled

gcx datasources list
gcx metrics query 'count(up)' --datasource prometheus
gcx resources get dashboards
```

The first command lists the four data sources, `loki`, `prometheus`, `pyroscope` and `tempo`. The second runs a PromQL query and prints the number of scrape targets, and the third lists the dashboards. `gcx traces query` and `gcx logs query` read Tempo and Loki in the same way. `GCX_TELEMETRY=disabled` stops `gcx` from sending usage data to Grafana Labs.

______________________________________________________________________

## Connect an AI Assistant

Tempo serves an MCP endpoint, with tools that search traces with TraceQL and read one trace. It is reached through Grafana, with Grafana's login. This adds it to Claude Code:

```bash
claude mcp add --transport http tempo \
  http://127.0.0.1:3004/api/datasources/proxy/uid/tempo/api/mcp \
  --header "Authorization: Basic $(printf 'user:password' | base64)"
```

Another assistant needs the same address and header with the Streamable HTTP transport. The tools read traces only: for metrics, logs and dashboards, let the assistant run `gcx`. [APIs, CLIs and MCP](https://jaehyeon.me/odctl/latest/ai/service-access/index.md) lists every service's.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), send OTLP to the collector at `otel-lgtm:4317` (gRPC) or `http://otel-lgtm:4318` (HTTP), as Airflow does. Prometheus is `http://otel-lgtm:9090` and Grafana is `http://otel-lgtm:3000`.

This command sends an empty batch to the collector from a container on the network:

```bash
# An empty batch is enough to check the address. The collector answers 200.
docker run --rm --network odctl curlimages/curl:8.17.0 -s -o /dev/null -w "%{http_code}\n" \
  -H "Content-Type: application/json" -d '{}' http://otel-lgtm:4318/v1/traces
```

```text
200
```

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It waits until Prometheus returns the metric:

```bash
#!/usr/bin/env bash
# Starts telemetry, sends one OTLP metric to the collector and waits until
# Prometheus returns it.
set -euo pipefail

odctl up telemetry

ts=$(python3 -c "import time;print(int(time.time()*1e9))")
curl -s -X POST -H "Content-Type: application/json" http://127.0.0.1:4318/v1/metrics -d @- <<JSON
{"resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"demo"}}]},
"scopeMetrics":[{"scope":{"name":"demo"},"metrics":[{"name":"demo_total","unit":"1",
"sum":{"aggregationTemporality":2,"isMonotonic":true,"dataPoints":[
{"asDouble":42,"timeUnixNano":"${ts}","startTimeUnixNano":"${ts}","attributes":[]}]}}]}]}]}
JSON
echo

# The collector passes metrics on in batches, so the first queries can be empty.
until curl -s "http://127.0.0.1:19090/api/v1/query?query=demo_total" | grep '"42"' >/dev/null; do
  sleep 2
done
curl -s "http://127.0.0.1:19090/api/v1/query?query=demo_total"
echo
```

It prints the collector's answer and then the query result, with `demo_total` and the value `"42"`.

______________________________________________________________________

## Clean Up

```bash
odctl down telemetry kafka-lite flink-lite
```

This removes the containers of the profiles and the data in them. The profiles that they depend on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

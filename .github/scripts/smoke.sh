#!/usr/bin/env bash
# Functional smoke test for one odctl profile.
#
# Liveness is not enough: every bug fixed in 0.2.x and 0.3.0 left its containers
# running and healthy while the profile was unusable. Kafka consumer groups hung
# forever, Spark could not start a SparkContext, Flink could not find a connector
# factory, ClickHouse could not consume from the broker, the Trino ClickHouse
# catalog pointed at a hostname that did not exist, and the Flink Iceberg sink
# committed nothing while its checkpoints succeeded. Each assertion below exists
# because something shipped broken past a liveness check.
#
# Usage: smoke.sh <profile or group name, such as metadata:examples>
set -uo pipefail

PROFILE="${1:?usage: smoke.sh <profile or group name, such as metadata:examples>}"
MB_USER="smoke@example.com"
MB_PASS="Smoke-test-1234"

fail() { echo "❌ $PROFILE: $*"; exit 1; }
pass() { echo "✅ $PROFILE: $*"; }

# Retry a command until it succeeds or the budget runs out.
retry() {
  local tries="$1" delay="$2"; shift 2
  for ((i = 1; i <= tries; i++)); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep "$delay"
  done
  return 1
}

http_ok() { curl -fsS -o /dev/null --max-time 10 "$1"; }
# retry() throws stdout away, which a value-returning probe needs to keep.
retry_out() {
  local tries="$1" delay="$2"; shift 2
  local out
  for ((i = 1; i <= tries; i++)); do
    if out=$("$@" 2>/dev/null) && [ -n "$out" ]; then printf '%s' "$out"; return 0; fi
    sleep "$delay"
  done
  return 1
}


# Some endpoints answer 403 or 404 to an unauthenticated probe, which still
# proves the service is listening.
http_reachable() {
  local code
  code=$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "$1")
  [ -n "$code" ] && [ "$code" != "000" ]
}

ch() { docker exec "$1" clickhouse-client --password password -q "$2" 2>&1; }

# Guide commands live in docs/snippets/<guide>/, one section per step, and each
# guide page shows a copy of its sections, which tests/test_docs.py compares.
# Running the same sections here proves the commands on the page work.
SNIPPETS="$(cd "$(dirname "$0")/../.." && pwd)/docs/snippets"

# Print one section of a snippet file: snippet kafka/commands.sh create-topic
snippet() {
  awk -v s="$2" 'index($0, "--8<-- [start:" s "]") {on = 1; next}
    index($0, "--8<-- [end:" s "]") {on = 0} on' "$SNIPPETS/$1"
}

# Run a bash section from the current directory, where the reader's .odctl
# workspace is, so an `odctl up` in a step reads the workspace's .env.
run_snippet() {
  local file="$1" section="$2" code
  code=$(snippet "$file" "$section")
  [ -n "$code" ] || fail "no section $section in docs/snippets/$file"
  bash -o pipefail -c "$code"
}

# Run a section and check its output: snippet_says kafka/commands.sh list -F 'orders'.
# The whole output is read before grep looks at it. A grep -q at the end of a pipe
# stops at the first match, the command then fails writing its next line, and
# pipefail reports the check as failed.
snippet_says() {
  local file="$1" section="$2" out
  shift 2
  out=$(run_snippet "$file" "$section" 2>/dev/null) || return 1
  grep -q "$@" <<<"$out"
}

# Run a guide's Runnable Example from the current directory, where the .odctl
# workspace is, and check that its output matches an extended regular
# expression: run_example kafka '"n":5'. The optional third argument is the
# command that runs the file, such as a Python with the client installed.
run_example() {
  local guide="$1" want="$2" runner="${3:-bash}" file out
  file=$(find "$SNIPPETS/$guide" -maxdepth 1 -name 'example.*' 2>/dev/null | sort | head -1)
  [ -n "$file" ] || fail "no runnable example in docs/snippets/$guide"
  out=$($runner "$file" 2>&1) || { echo "$out" | tail -20; fail "the $guide example failed"; }
  grep -qE -- "$want" <<<"$out" || { echo "$out" | tail -20; fail "the $guide example printed no '$want'"; }
  pass "the $guide guide's runnable example printed '$want'"
}

# Run a guide's mcp-add section with mcp_check.py in the place of claude, so the
# line on the page connects to the running server and one of its tools is called:
# mcp_add kafka getTopics '{"clusterName":"odctl-cluster"}' prints the answer.
mcp_add() {
  local bin
  bin=$(mktemp -d)
  cat >"$bin/claude" <<SH
#!/usr/bin/env bash
exec uv run --no-project --quiet --python 3.12 --with "mcp>=1.24,<2" \\
  python "$SNIPPETS/../../.github/scripts/mcp_check.py" "\$@"
SH
  chmod +x "$bin/claude"
  PATH="$bin:$PATH" MCP_TOOL="$2" MCP_ARGUMENTS="$3" run_snippet "$1/commands.sh" mcp-add 2>&1
}

# mcp_says <guide> <tool> <arguments> <extended regular expression in the answer>
mcp_says() {
  local out
  out=$(mcp_add "$1" "$2" "$3") || { echo "$out" | tail -20; return 1; }
  grep -qE -- "$4" <<<"$out" || { echo "$out" | tail -20; return 1; }
}

# The commands that run the MLflow and Evidently examples: a Python 3.12 with
# the client versions the images pin, as the guides tell the reader to install.
mlflow_runner() {
  local dockerfile="$SNIPPETS/../../src/odctl/resources/docker/mlflow/Dockerfile" mlflow xgboost
  mlflow=$(grep -oE 'mlflow/mlflow:v[0-9.]+' "$dockerfile" | head -1 | cut -dv -f2)
  xgboost=$(grep -oE "xgboost~=[0-9.]+" "$dockerfile" | head -1 | cut -d= -f2)
  echo "uv run --no-project --quiet --python 3.12 --with mlflow==$mlflow --with xgboost~=$xgboost"
}
evidently_runner() {
  local version
  version=$(grep -oE 'evidently/evidently-service:[0-9.]+' \
    "$SNIPPETS/../../src/odctl/resources/compose-mlops.yml" | head -1 | cut -d: -f2)
  echo "uv run --no-project --quiet --python 3.12 --with evidently==$version --with pandas<3.1 python"
}
# The Feast client version the feature server image runs: the base of odctl's
# Feast image.
feast_version() {
  grep -oE 'feastdev/feature-server:[0-9.]+' \
    "$SNIPPETS/../../src/odctl/resources/docker/feast/Dockerfile" | head -1 | cut -d: -f2
}

# How It Works edits a workspace file and applies it with odctl recreate. Each
# check runs the guide's section, puts the file back and recreates again, so
# later profiles in the same job see the shipped settings, and matches the
# output against an extended regular expression.
how_it_works_edit() {
  local section="$1" file="$2" profile="$3" want="$4" out
  out=$(run_snippet how-it-works/commands.sh "$section" 2>&1) || { echo "$out" | tail -20; fail "the $section example failed"; }
  mv "$file.bak" "$file" || fail "the $section example left no $file.bak"
  odctl recreate "$profile" >/dev/null 2>&1 || fail "could not recreate $profile after the $section example"
  grep -qE -- "$want" <<<"$out" || { echo "$out" | tail -20; fail "the $section example printed no '$want'"; }
  pass "How It Works' $section example printed '$want'"
}
how_it_works_trino() {
  how_it_works_edit trino-port .odctl/compose-analytics.yml trino '8080/tcp -> 127\.0\.0\.1:8180'
  retry 30 5 http_ok "http://127.0.0.1:8080/v1/info" || fail "Trino did not answer on 8080 after the port was put back"
  # /v1/info answers while Trino is still initializing, and a query then fails
  # with "Trino server is still initializing".
  retry 24 5 catalogs_loaded || fail "Trino did not load its catalogs after the port was put back"
}
how_it_works_airflow() {
  how_it_works_edit airflow-deps .odctl/.env airflow '^3\.0\.4$'
}

# Metrics: nothing else here reads a metrics endpoint, so a change that breaks
# one goes unseen. In 0.8.0 the JMX agent in KAFKA_OPTS broke every Kafka CLI
# run, and only an unrelated topic check caught it. So each profile reads its
# scrape targets the way Prometheus does, by name on the odctl network, from a
# throwaway alpine container, since most targets publish no port and some images
# have no HTTP client. Any wget options go before the URL.
metrics_ok() {
  local out
  out=$(docker run --rm --network odctl alpine wget -qO- -T 10 "$@" 2>/dev/null) || return 1
  # A sample line, not a # TYPE line: Spark's servlet writes samples only.
  grep -qE '^[a-zA-Z_:][a-zA-Z0-9_:]*(\{.*\})? [-+0-9.eEInfNa]+' <<<"$out"
}

# Retried, because a metrics reporter can start after the port a profile waits on.
assert_metrics() {
  local url
  for url in "$@"; do
    retry 12 5 metrics_ok "$url" || fail "no Prometheus samples at $url"
  done
  pass "Prometheus samples at$(printf ' %s' "$@")"
}

# Push and collector sources have no endpoint to read. When the telemetry
# profile is up, their series must reach its Prometheus; when it is not, nothing
# receives them, so there is nothing to assert.
prom_has() {
  curl -fsS --max-time 10 -G "http://127.0.0.1:19090/api/v1/query" \
    --data-urlencode "query=count({__name__=~\"$1\"})" 2>/dev/null \
    | python3 -c 'import json, sys; sys.exit(0 if json.load(sys.stdin)["data"]["result"] else 1)'
}

assert_pushed_metrics() {
  local match="$1" what="$2"
  if ! docker ps --format '{{.Names}}' | grep -qx otel-lgtm; then
    echo "ℹ️  $PROFILE: telemetry is not up, so $what metrics are not checked"
    return 0
  fi
  retry 12 10 prom_has "$match" || fail "no $what series ($match) in Prometheus"
  pass "$what series ($match) in Prometheus"
}

kafka_topic() {
  docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server broker-1:19092 "$@"
}

# kafka-lite runs the guide's commands. kafka-full keeps smoke_kafka below,
# because its broker container is kafka-1, not the kafka the guide names.
guide_kafka() {
  local out
  retry 30 5 docker exec kafka /opt/kafka/bin/kafka-topics.sh \
    --bootstrap-server broker-1:19092 --list || fail "broker never became reachable"
  run_snippet kafka/commands.sh create-topic >/dev/null 2>&1 || fail "could not create the topic"
  # The consumer reads through a group on purpose. Assign mode bypasses the
  # coordinator and would pass even when __consumer_offsets cannot be created.
  local got
  got=$(run_snippet kafka/commands.sh produce-consume 2>/dev/null | grep -c '"n"')
  [ "$got" -eq 5 ] || fail "group-mode consume returned $got of 5 messages"
  pass "produced and consumed 5 messages through a consumer group"

  # demo was created without settings, so it shows the broker defaults.
  out=$(run_snippet kafka/commands.sh retention-default 2>/dev/null)
  { grep -Eq '^ *retention\.ms=86400000 ' <<<"$out" && grep -Eq '^ *retention\.bytes=524288000 ' <<<"$out"; } \
    || { echo "$out"; fail "a topic created without settings did not get one day and 500 MB"; }
  pass "the broker defaults are one day and 500 MB per partition"
  kafka_topic --delete --topic history >/dev/null 2>&1
  out=$(run_snippet kafka/commands.sh retention-unlimited 2>/dev/null)
  { grep -q 'retention.ms=-1' <<<"$out" && grep -q 'retention.bytes=-1' <<<"$out"; } \
    || { echo "$out"; fail "the topic did not take retention.ms=-1 and retention.bytes=-1"; }
  pass "a topic created with retention.ms and retention.bytes at -1 keeps both"
}

# The topic list that Kafka UI reads is refreshed on a timer, so this retries.
smoke_kafka_mcp() {
  retry 12 5 mcp_says kafka getTopics '{"clusterName":"odctl-cluster"}' '"name": *"demo"' \
    || fail "Kafka UI's MCP server did not list the topic demo"
  pass "Kafka UI's MCP server listed the topic demo"
}

smoke_kafka() {
  local container="$1"
  retry 30 5 docker exec "$container" /opt/kafka/bin/kafka-topics.sh \
    --bootstrap-server broker-1:19092 --list || fail "broker never became reachable"
  docker exec "$container" /opt/kafka/bin/kafka-topics.sh --bootstrap-server broker-1:19092 \
    --create --topic smoke --partitions 1 --replication-factor 1 >/dev/null 2>&1
  for i in 1 2 3 4 5; do echo "{\"n\":$i}"; done | docker exec -i "$container" \
    /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server broker-1:19092 --topic smoke >/dev/null 2>&1 \
    || fail "produce failed"
  # Group mode on purpose. Assign mode bypasses the coordinator and would pass
  # even when __consumer_offsets cannot be created on a single broker.
  local got
  got=$(docker exec "$container" /opt/kafka/bin/kafka-console-consumer.sh \
    --bootstrap-server broker-1:19092 --topic smoke --from-beginning \
    --max-messages 5 --timeout-ms 60000 2>/dev/null | grep -c '"n"')
  [ "$got" -eq 5 ] || fail "group-mode consume returned $got of 5 messages"
  pass "produced and consumed 5 messages through a consumer group"
}

# The plugins come from the deps volume, so a missing or misnamed folder only
# shows up here: Connect starts and simply does not list the class.
connect_plugins() {
  retry 40 5 http_ok "http://127.0.0.1:8083/connector-plugins" || fail "Connect REST never answered"
  local plugins
  plugins=$(run_snippet kafka-connect/commands.sh plugins 2>/dev/null)
  for cls in org.apache.iceberg.connect.IcebergSinkConnector \
    io.debezium.connector.postgresql.PostgresConnector \
    com.clickhouse.kafka.connect.ClickHouseSinkConnector; do
    grep -q "$cls" <<<"$plugins" || fail "Connect does not list $cls"
  done
  pass "Connect lists the Iceberg, Debezium and ClickHouse plugins"
}

# The Kafka Connect guide registers the MSK data generator, which needs only
# Kafka, reads three of its records, then checks and removes the connector.
connect_datagen() {
  (cd "$SNIPPETS/kafka-connect" && run_snippet kafka-connect/commands.sh register) >/dev/null 2>&1 \
    || fail "Connect rejected the data generator configuration"
  local got status
  got=$(run_snippet kafka-connect/commands.sh read 2>/dev/null | grep -c '"name"')
  [ "$got" -eq 3 ] || fail "read $got of 3 data generator records from customers"
  retry 12 5 sh -c "curl -fsS http://127.0.0.1:8083/connectors/demo-datagen/status | grep -q '\"state\":\"RUNNING\"'" \
    || fail "the data generator was not RUNNING"
  status=$(run_snippet kafka-connect/commands.sh status-remove 2>/dev/null)
  grep -q '"state":"RUNNING"' <<<"$status" || { echo "$status"; fail "the data generator status was not RUNNING"; }
  curl -fsS "http://127.0.0.1:8083/connectors/demo-datagen" >/dev/null 2>&1 \
    && fail "the data generator is still registered after the delete"
  pass "the data generator wrote records to customers, and was checked and removed"
}

# The Kafka Connect guide's Debezium section: a row that is there before the
# connector, a change to it, and a clean-up that leaves no slot behind.
connect_debezium() {
  local got
  odctl up postgres >/dev/null 2>&1 || fail "could not start postgres for the Debezium check"
  run_snippet kafka-connect/commands.sh cdc-table >/dev/null 2>&1 || fail "could not create the cdc table"
  (cd "$SNIPPETS/kafka-connect" && run_snippet kafka-connect/commands.sh cdc-register) >/dev/null 2>&1 \
    || fail "Connect rejected the Debezium configuration"
  got=$(run_snippet kafka-connect/commands.sh cdc-first 2>/dev/null)
  grep -q '"quantity":10}.*"op":"r"' <<<"$got" || fail "Debezium did not copy the first row: $got"
  got=$(run_snippet kafka-connect/commands.sh cdc-change 2>/dev/null)
  grep -q '"quantity":9}.*"op":"u"' <<<"$got" || fail "Debezium did not write the update: $got"
  got=$(run_snippet kafka-connect/commands.sh cdc-remove 2>&1)
  grep -q "DROP_REPLICATION_SLOT" <<<"$got" || fail "the replication slot was not dropped: $(tail -5 <<<"$got")"
  # getting_started checks that odctl down --volumes names odctl-shared-deps, which
  # odctl keeps while another profile has a container.
  odctl down postgres >/dev/null 2>&1 || fail "could not stop postgres after the Debezium check"
  pass "Debezium wrote a row and its change to a topic, and was removed with its slot"
}

# Getting Started runs each read-only command on kafka-lite, with and without
# --json, then restarts it.
getting_started() {
  local out
  out=$(run_snippet getting-started/commands.sh list 2>&1) || fail "odctl list failed"
  grep -q "kafka-lite" <<<"$out" || fail "odctl list does not name kafka-lite"
  out=$(run_snippet getting-started/commands.sh list-details 2>&1) || fail "odctl list -d failed"
  grep -q "kafka-ui" <<<"$out" || fail "odctl list -d does not name the kafka-ui service"
  out=$(run_snippet getting-started/commands.sh list-json 2>&1) || fail "odctl list --json failed"
  grep -q '"profile": "kafka-lite"' <<<"$out" || fail "odctl list --json does not give the kafka-lite profile"
  out=$(run_snippet getting-started/commands.sh explain 2>&1) || fail "odctl explain failed"
  grep -q "karapace" <<<"$out" || fail "odctl explain kafka-lite does not name karapace"
  out=$(run_snippet getting-started/commands.sh explain-json 2>&1) || fail "odctl explain --json failed"
  grep -q '"usage"' <<<"$out" || fail "odctl explain kafka-lite --json has no usage key"
  out=$(run_snippet getting-started/commands.sh info 2>&1) || fail "odctl info failed"
  grep -q "Reachable" <<<"$out" || fail "odctl info does not say Docker is reachable"
  out=$(run_snippet getting-started/commands.sh info-json 2>&1) || fail "odctl info --json failed"
  grep -q '"reachable": true' <<<"$out" || fail "odctl info --json does not say Docker is reachable"
  out=$(run_snippet getting-started/commands.sh ps 2>&1) || fail "odctl ps failed"
  grep -q "connect" <<<"$out" || fail "odctl ps kafka-lite does not list connect"
  out=$(run_snippet getting-started/commands.sh ps-json 2>&1) || fail "odctl ps --json failed"
  grep -q '"service": "connect"' <<<"$out" || fail "odctl ps kafka-lite --json does not list connect"
  out=$(run_snippet getting-started/commands.sh ps-all 2>&1) || fail "odctl ps --all failed"
  grep -q "karapace" <<<"$out" || fail "odctl ps --all does not list karapace"
  out=$(run_snippet getting-started/commands.sh logs 2>&1) || fail "odctl logs failed"
  grep -q "^connect" <<<"$out" || fail "odctl logs printed no connect lines"
  out=$(run_snippet getting-started/commands.sh logs-time 2>&1) || fail "odctl logs with --since and --until failed"
  grep -qE "^connect +\| [0-9]{4}-" <<<"$out" || fail "odctl logs -t printed no timestamped connect lines: $out"
  out=$(run_snippet getting-started/commands.sh down-dry-run 2>&1) || fail "odctl down --dry-run failed"
  docker inspect connect >/dev/null 2>&1 || fail "odctl down --dry-run removed a container"
  out=$(run_snippet getting-started/commands.sh down-volumes-dry-run 2>&1) || fail "odctl down --volumes --dry-run failed"
  grep -q "Remove Volume: odctl-shared-deps" <<<"$out" || fail "odctl down kafka-lite --volumes --dry-run does not name odctl-shared-deps"
  docker volume inspect odctl-shared-deps >/dev/null 2>&1 || fail "odctl down --volumes --dry-run removed the shared jar volume"
  out=$(run_snippet getting-started/commands.sh restart 2>&1) || fail "odctl restart failed"
  grep -q "Restart complete" <<<"$out" || fail "odctl restart did not complete"
  retry 40 5 http_ok "http://127.0.0.1:8083/connectors" || fail "Connect never answered after the restart"
  pass "Getting Started's list, explain, info, ps (each also with --json), logs, restart and down --dry-run (also with --volumes) ran on kafka-lite"
}

# The Iceberg sink is built from source, so prove it commits a snapshot rather
# than only loading. It needs the catalog, which kafka-lite does not start.
smoke_iceberg_sink() {
  odctl up catalog >/dev/null 2>&1 || fail "could not start the catalog for the Iceberg sink"
  retry 30 5 http_ok "http://127.0.0.1:8181/v1/config" || fail "REST catalog never answered"
  run_snippet iceberg-ingestion/commands.sh create-table >/dev/null 2>&1 \
    || fail "could not create the sink's target table"
  run_snippet iceberg-ingestion/commands.sh topics-produce >/dev/null 2>&1 \
    || fail "could not create the topics or produce to demo-iceberg"
  # From the snippet folder, where the guide's @demo-iceberg.json is.
  (cd "$SNIPPETS/iceberg-ingestion" && run_snippet iceberg-ingestion/commands.sh register) >/dev/null 2>&1 \
    || fail "Connect rejected the Iceberg sink configuration"

  # The first commit waits for the control consumer to join its group, which
  # takes a minute or more on a fresh worker.
  local api="http://127.0.0.1:8181/v1/namespaces" records=""
  for _ in $(seq 1 60); do
    records=$(curl -fsS "$api/demo/tables/kc" 2>/dev/null | python3 -c '
import json, sys
m = json.load(sys.stdin)["metadata"]
cur = m.get("current-snapshot-id")
snap = [s for s in m.get("snapshots", []) if s["snapshot-id"] == cur]
print(snap[0]["summary"].get("total-records", "") if snap else "")' 2>/dev/null)
    [ "$records" = "5" ] && break
    sleep 5
  done
  if [ "$records" != "5" ]; then
    run_snippet kafka-connect/commands.sh logs 2>&1
    fail "the Iceberg sink committed ${records:-no} records, expected 5"
  fi
  run_snippet kafka-connect/commands.sh logs >/dev/null 2>&1 || fail "could not read the Connect log"
  local status
  snippet_says iceberg-ingestion/commands.sh records -F '"total-records":"5"' \
    || fail "the guide's records step does not show 5 records"
  status=$(run_snippet iceberg-ingestion/commands.sh status-remove 2>/dev/null)
  grep -q '"state":"RUNNING"' <<<"$status" || { echo "$status"; fail "the connector status was not RUNNING"; }
  curl -fsS "http://127.0.0.1:8083/connectors/demo-iceberg" >/dev/null 2>&1 \
    && fail "the connector is still registered after the delete"
  pass "the Iceberg sink committed 5 records to an Iceberg table, and was checked and removed"
}

smoke_flink() {
  retry 40 5 http_ok "http://127.0.0.1:8082/config" || fail "JobManager REST never answered"
  local out
  out=$(docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1 <<'SQL'
CREATE CATALOG ice WITH ('type'='iceberg','catalog-type'='rest','uri'='http://catalog:8181','warehouse'='s3://warehouse','s3.endpoint'='http://seaweed:8333','s3.path-style-access'='true','s3.access-key-id'='user','s3.secret-access-key'='password');
SHOW CATALOGS;
SQL
)
  grep -q "ice" <<<"$out" || { echo "$out" | tail -20; fail "Iceberg catalog did not register (connector factory or Hadoop classes missing)"; }
  # The image ships --add-opens in config.yaml; mounting a replacement wipes them
  # and Kryo then fails on java.nio buffers at checkpoint time.
  docker exec flink-jobmanager sh -c 'ps ax | grep -q "add-opens=java.base/java.nio"' \
    || fail "JVM module flags missing from the TaskManager command line"
  pass "Iceberg catalog registered and JVM module flags present"

  # Registering the catalog loads the runtime jar but writes nothing. The Ingest
  # into Iceberg guide's batch insert and read proves the runtime, the Hadoop
  # classes and S3FileIO work together on this Flink minor.
  out=$(snippet iceberg-ingestion/steps.sql flink \
    | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  grep -qE "^\| +3 \|$" <<<"$out" || { echo "$out" | tail -30; fail "Flink could not write and read an Iceberg table"; }
  pass "Flink wrote 3 rows to an Iceberg table and read them back"
}

# Right after kafka-lite starts, Karapace answers its health check but times out
# on a schema write until its producer reaches the broker. Wait for a write.
wait_karapace_write() {
  retry 24 5 curl -fsS --max-time 10 -X POST -H 'Content-Type: application/vnd.schemaregistry.v1+json' \
    -d '{"schema": "{\"type\":\"string\"}"}' http://127.0.0.1:8081/subjects/smoke-ready/versions \
    >/dev/null 2>&1 || fail "Karapace never accepted a schema"
}

# The Kafka, Avro with schema registry, and JDBC jars come from the deps image
# and must match the Flink minor. Write Avro to Kafka through Karapace, read it
# back, and write an aggregate to PostgreSQL over JDBC. flink-lite already starts
# PostgreSQL through the catalog; Kafka is started here.
smoke_flink_kafka_jdbc() {
  odctl up kafka-lite >/dev/null 2>&1 || fail "could not start kafka-lite for the Flink Kafka and JDBC check"
  retry 30 5 kafka_topic --list >/dev/null 2>&1 || fail "broker never became reachable"
  wait_karapace_write
  run_snippet flink-sql/commands.sh create-topic-table >/dev/null 2>&1 \
    || fail "could not create the topic or the JDBC target table"
  local out
  out=$(snippet flink-sql/steps.sql kafka-to-postgres \
    | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  run_snippet flink-sql/commands.sh check >/dev/null 2>&1 || fail "the guide's check query failed"
  local rows
  rows=$(docker exec postgres psql -U user -d odctl -tAc \
    "SELECT string_agg(supplier || '=' || orders || '/' || total, ',' ORDER BY supplier) FROM supplier_stats" 2>/dev/null)
  [ "$rows" = "a=2/15,b=1/7.5" ] || { echo "$out" | grep -iE "error|exception" | tail -10; fail "Kafka Avro to JDBC through Flink SQL gave '$rows', expected a=2/15,b=1/7.5"; }
  pass "Flink read Avro from Kafka through the schema registry and wrote an aggregate to PostgreSQL over JDBC"

  # Two different OVER windows in one streaming query are refused, so the guide
  # runs one statement for each window size, each writing its own table, and then
  # one statement that nests the sizes in subqueries and writes one table.
  local refused
  refused=$(snippet rolling-windows/steps.sql windows-refused | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  grep -qF '[ERROR]' <<<"$refused" || fail "Flink did not refuse two different OVER windows: $(tail -5 <<<"$refused")"
  run_snippet rolling-windows/commands.sh create-window-tables >/dev/null 2>&1 || fail "could not create the window tables"
  out=$(snippet rolling-windows/steps.sql windows-one-per-size | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  run_snippet rolling-windows/commands.sh check-windows >/dev/null 2>&1 || fail "the guide's window check query failed"
  rows=$(docker exec postgres psql -U user -d odctl -tAc \
    "SELECT (SELECT count(*) FROM card_sum_10m) || ',' || (SELECT count(*) FROM card_sum_1h)" 2>/dev/null)
  [ "$rows" = "20,20" ] || { echo "$out" | grep -iE "error|exception" | tail -10; fail "one statement for each OVER window gave '$rows' rows, expected 20,20"; }
  pass "Flink refused two different OVER windows and one statement for each window size wrote its own table"
  run_snippet rolling-windows/commands.sh create-nested-table >/dev/null 2>&1 || fail "could not create the nested window table"
  out=$(snippet rolling-windows/steps.sql windows-nested | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  run_snippet rolling-windows/commands.sh check-nested >/dev/null 2>&1 || fail "the guide's nested window check query failed"
  rows=$(docker exec postgres psql -U user -d odctl -tAc \
    "SELECT count(*) || ',' || count(*) FILTER (WHERE sum_1h IS NOT NULL AND sum_10m IS NOT NULL) FROM card_sums" 2>/dev/null)
  [ "$rows" = "20,20" ] || { echo "$out" | grep -iE "error|exception" | tail -10; fail "nested OVER windows in one statement gave '$rows', expected 20,20"; }
  pass "one statement with nested OVER windows wrote both sums to one table"
}

# MATCH_RECOGNIZE needs flink-cep, which the official image holds. The Python
# function needs PyFlink in odctl's image and installs a package from PyPI.
smoke_flink_patterns_python() {
  local out rows
  out=$(snippet flink-patterns/steps.sql payments; snippet flink-patterns/steps.sql pattern)
  out=$(docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1 <<<"$out")
  { grep -qE '\| +card-1 \| +3 \| +900 \|' <<<"$out" && ! grep -qE '^\| \+I \| +card-2 ' <<<"$out"; } \
    || { echo "$out" | tail -20; fail "MATCH_RECOGNIZE did not find the one pattern of card-1"; }
  pass "Flink found the pattern of three small payments and a large one with MATCH_RECOGNIZE"

  (cd "$SNIPPETS/flink-python" && run_snippet flink-python/commands.sh copy) >/dev/null 2>&1 \
    || fail "could not copy the Python function into the JobManager"
  run_snippet flink-python/commands.sh create-table >/dev/null 2>&1 || fail "could not create the latency table"
  out=$(snippet flink-python/steps.sql function; snippet flink-python/steps.sql query)
  out=$(docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1 <<<"$out")
  run_snippet flink-python/commands.sh check >/dev/null 2>&1 || fail "the guide's latency check query failed"
  rows=$(docker exec postgres psql -U user -d odctl -tAc \
    "SELECT string_agg(service || '=' || requests || '/' || p95_ms, ',' ORDER BY service) FROM service_latency" 2>/dev/null)
  [ "$rows" = "orders=100/192,payments=100/191" ] \
    || { echo "$out" | grep -iE "error|exception" | tail -10; fail "the Python function gave '$rows', expected orders=100/192,payments=100/191"; }
  pass "Flink SQL called an aggregate function written in Python, with a package from requirements.txt"
}

# The HTTP jar comes from the deps image. Push a feature value to Feast's /push
# through the HTTP sink and read it back. The Flink job finishes even when Feast
# rejects the request, so the read-back is the only proof. Feast caches its
# registry for up to a minute after apply, and the read uses that cache too.
smoke_flink_http() {
  odctl up feast >/dev/null 2>&1 || fail "could not start feast for the Flink HTTP check"
  retry 40 5 http_ok "http://127.0.0.1:6566/health" || fail "Feast never answered on :6566"
  (cd "$SNIPPETS/feast-iceberg" && run_snippet feast-iceberg/commands.sh push-apply) >/dev/null 2>&1 \
    || fail "could not apply the Feast push source"
  local out
  out=$(snippet feast-iceberg/steps.sql feast-push | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  feast_value() { run_snippet feast-iceberg/commands.sh push-read 2>/dev/null | grep -F 0.8999999761581421; }
  retry 24 5 feast_value \
    || { echo "$out" | grep -iE "error|exception" | tail -10; fail "Feast never returned the value the Flink HTTP sink pushed"; }
  odctl down feast >/dev/null 2>&1 || fail "could not stop feast after the Flink HTTP check"
  pass "Flink sent a row to Feast's /push through the HTTP sink and the value came back"
}

smoke_spark() {
  local out
  out=$(run_snippet spark/commands.sh run-sql 2>&1)
  grep -qE "^3$" <<<"$out" || { echo "$out" | tail -20; fail "spark-sql could not round-trip an Iceberg table"; }
  out=$(run_snippet spark/commands.sh event-logs 2>/dev/null)
  [ -n "$out" ] || fail "no event log written, so the event log directory is not writable"
  pass "spark-sql wrote and read an Iceberg table, event logging works"

  # The Kafka connector and its dependencies come from the deps image, so the
  # job runs with no --packages option. kafka-lite is started here.
  odctl up kafka-lite >/dev/null 2>&1 || fail "could not start kafka-lite for the Spark Kafka check"
  retry 30 5 kafka_topic --list >/dev/null 2>&1 || fail "broker never became reachable"
  kafka_topic --delete --topic spark-demo >/dev/null 2>&1
  run_snippet spark/commands.sh kafka-topic >/dev/null 2>&1 || fail "could not create and fill the spark-demo topic"
  out=$(cd "$SNIPPETS/spark" && run_snippet spark/commands.sh kafka-read 2>&1)
  for n in 1 2 3; do
    grep -qF "{\"n\":$n}" <<<"$out" || { echo "$out" | grep -iE "error|exception" | tail -10; fail "spark.read.format(kafka) did not return {\"n\":$n}"; }
  done
  pass "Spark read 3 messages from a Kafka topic with no --packages option"

  # Avro records written with the schema registry, as the Flink SQL guide writes
  # the orders topic: the job reads the subject's latest schema from Karapace,
  # drops the 5-byte prefix and decodes the rest.
  wait_karapace_write
  kafka_topic --delete --topic orders >/dev/null 2>&1
  docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server broker-1:19092 \
    --create --topic orders --partitions 1 --replication-factor 1 >/dev/null 2>&1 || fail "could not create the orders topic"
  out=$(docker exec -i karapace python3 - < "$(dirname "$0")/spark_avro_producer.py" 2>&1) || { echo "$out" | tail -10; fail "could not write Avro records to the orders topic"; }
  out=$(cd "$SNIPPETS/spark" && run_snippet spark/commands.sh avro-read 2>&1)
  for row in "a|5.0" "a|10.0" "b|7.5"; do
    grep -qE "^\| *${row%|*} *\| *${row#*|} *\|$" <<<"$out" \
      || { echo "$out" | grep -iE "error|exception" | tail -10; fail "from_avro did not return ${row%|*} ${row#*|}"; }
  done
  pass "Spark decoded 3 Avro records written with the schema registry"
  odctl down kafka-lite >/dev/null 2>&1 || fail "could not stop kafka-lite after the Spark Kafka check"
}

smoke_ch_lite() {
  retry 30 5 docker exec ch-11 clickhouse-client --password password -q "SELECT 1" \
    || fail "ch-11 never answered"
  local out
  out=$(run_snippet clickhouse/commands.sh merge-tree 2>&1)
  # Databases come from /docker-entrypoint-initdb.d on every fresh server.
  grep -qx feature_store <<<"$out" || fail "feature_store database missing"
  [ "$(tail -1 <<<"$out")" = "10" ] || { echo "$out"; fail "MergeTree round trip failed"; }
  pass "databases initialised and MergeTree round trip works"
  mcp_says clickhouse run_query '{"query":"SELECT count() FROM default.demo"}' '\[\[10\]\]' \
    || fail "ClickHouse's MCP server did not count the 10 rows"
  pass "ClickHouse's MCP server counted the 10 rows"
  assert_metrics http://ch-11:9363/metrics http://ch-12:9363/metrics
}

smoke_ch_full() {
  retry 30 5 docker exec ch-21 clickhouse-client --password password -q "SELECT 1" \
    || fail "ch-21 never answered"
  # Exercises keeper and the dual-stack listeners: replicated DDL fails with
  # "Connection refused" when keeper listens on IPv4 only.
  local out
  out=$(run_snippet clickhouse/commands.sh replicated 2>&1) \
    || { echo "$out" | tail -20; fail "replicated DDL failed, check keeper reachability"; }
  # The guide reads ch-12 at once; replication can take a moment, so wait here.
  # shellcheck disable=SC2016 # the inner bash expands $(...) on each try
  retry 12 5 bash -c '[ "$(docker exec ch-12 clickhouse-client --password password -q "SELECT count() FROM default.repl" 2>/dev/null)" = "50" ]' \
    || fail "rows never replicated to the sibling replica"
  [ "$(ch ch-21 "SELECT count() FROM default.repl")" = "0" ] || fail "shard 2 unexpectedly holds shard 1 data"
  pass "replicated table converged on shard 1 and stayed off shard 2"
  assert_metrics http://ch-11:9363/metrics http://ch-12:9363/metrics \
    http://ch-21:9363/metrics http://ch-22:9363/metrics
}

# Catalog registration finishes after the health endpoint starts answering, so
# poll rather than asserting once. Catalogs load even when their backing service
# is absent, which is why this can be required in a trino-only profile group.
catalogs_loaded() {
  local cat
  cat=$(run_snippet trino-metabase/commands.sh catalogs 2>/dev/null | tr -d '"')
  for expected in iceberg kafka clickhouse postgres; do
    grep -q "^${expected}$" <<<"$cat" || return 1
  done
}

smoke_trino() {
  retry 40 5 http_ok "http://127.0.0.1:8080/v1/info" || fail "Trino never answered"
  retry 24 5 catalogs_loaded || {
    run_snippet trino-metabase/commands.sh catalogs 2>&1 | tail -10
    fail "not every catalog loaded within two minutes"
  }
  [ "$(run_snippet trino-metabase/commands.sh query 2>/dev/null | tr -d '"')" = "1" ] || fail "query execution failed"
  pass "all catalogs loaded and a query ran"
  # As Prometheus logs in: user prometheus with no password, which rules.json
  # allows to read system information.
  retry 12 5 metrics_ok --header "Authorization: Basic $(printf 'prometheus:' | base64)" \
    http://trino:8080/metrics || fail "no Prometheus samples at http://trino:8080/metrics"
  pass "Prometheus samples at http://trino:8080/metrics"
}

smoke_infra() {
  case "$PROFILE" in
    postgres)
      retry 30 5 docker exec postgres pg_isready -U user || fail "postgres never became ready"
      docker exec postgres psql -U user -d odctl -c "SELECT 1" >/dev/null 2>&1 || fail "psql query failed"
      pass "accepting connections and running queries"
      # odctl's image adds pgvector, pg_textsearch and PostGIS, and
      # 01-init-databases.sh creates them in a `vector` database. SELECT 1 on
      # `odctl` proves none of that, so run the hybrid search guide's SQL there.
      local nearest
      nearest=$(snippet hybrid-search/steps.sql vector \
        | docker exec -i postgres psql -U user -d vector -v ON_ERROR_STOP=1 -tAq 2>/dev/null | tr -d '[:space:]')
      [ "$nearest" = "3" ] || fail "pgvector similarity returned row '$nearest', expected 3"
      pass "pgvector: vector column, HNSW index and similarity ordering all work"
      # pg_textsearch only works when preloaded, so a BM25 index proves the
      # shared_preload_libraries setting as well as the extension. Its index
      # build reports NOTICE lines on stderr, which are left out.
      local bm25
      bm25=$(snippet hybrid-search/steps.sql bm25 \
        | docker exec -i postgres psql -U user -d vector -v ON_ERROR_STOP=1 -tAq 2>/dev/null | tr -d '[:space:]')
      [ "$bm25" = "2" ] || fail "pg_textsearch BM25 query returned '$bm25', expected 2"
      pass "pg_textsearch: BM25 index and ranking work"
      local combined
      combined=$(snippet hybrid-search/steps.sql combined \
        | docker exec -i postgres psql -U user -d vector -v ON_ERROR_STOP=1 -tAq 2>/dev/null | cut -d'|' -f1 | tr -d '[:space:]')
      [ "$combined" = "231" ] || fail "the combined ranking was '$combined', expected 231"
      pass "the vector and BM25 rankings combine in one query"
      local metres
      metres=$(docker exec postgres psql -U user -d vector -tAc \
        "SELECT round(ST_Distance('POINT(151.2093 -33.8688)'::geography, 'POINT(144.9631 -37.8136)'::geography) / 1000)" \
        2>&1 | tr -d '[:space:]')
      # Sydney to Melbourne is about 714 km on the spheroid.
      [ "$metres" = "714" ] || fail "PostGIS distance returned '$metres' km, expected 714"
      pass "PostGIS: geography distance works"
      # Read by the telemetry collector's postgresql receiver.
      assert_pushed_metrics 'postgresql_.+' PostgreSQL
      run_example hybrid-search '^ +2 \| 0\.0325$' ;;
    storage)
      retry 30 5 http_reachable "http://127.0.0.1:8333" || fail "S3 API never answered"
      # A port that answers is not a bucket that stores anything. Spark, Flink,
      # Iceberg and Airflow's DAG bundle all use it, so assert the round
      # trip. Signed, because the S3 API refuses anonymous requests with 403,
      # which also makes this a check on the credentials the whole stack uses.
      local s3="http://localhost:8333/warehouse/odctl-smoke-$$.txt"
      local sig='--aws-sigv4 aws:amz:us-east-1:s3 --user'
      local cred="${AWS_ACCESS_KEY_ID:-user}:${AWS_SECRET_ACCESS_KEY:-password}"
      docker exec seaweed sh -c "echo odctl-smoke > /tmp/odctl-smoke.txt" >/dev/null 2>&1
      docker exec seaweed sh -c \
        "curl -fsS $sig '$cred' -X PUT --data-binary @/tmp/odctl-smoke.txt '$s3'" \
        >/dev/null 2>&1 || fail "could not write an object to $s3"
      local body
      body=$(docker exec seaweed sh -c "curl -fsS $sig '$cred' '$s3'" 2>/dev/null | tr -d '[:space:]')
      docker exec seaweed sh -c "curl -fsS $sig '$cred' -X DELETE '$s3'" >/dev/null 2>&1 || true
      [ "$body" = "odctl-smoke" ] || fail "read back '$body' from S3, expected odctl-smoke"
      pass "signed write, read back and delete through the S3 API"
      # A model of a few hundred MB uploaded three times in a row. Without
      # GOMEMLIMIT, SeaweedFS grew to its 512 MB limit and the kernel killed it
      # during the second or third upload, with HTTP 500 for the client.
      local big="http://localhost:8333/warehouse/odctl-big-$$.bin" n
      docker exec seaweed sh -c "head -c 267832560 /dev/urandom > /tmp/odctl-big.bin" >/dev/null 2>&1 \
        || fail "could not create a 268 MB file in the seaweed container"
      for n in 1 2 3; do
        docker exec seaweed sh -c \
          "curl -fsS $sig '$cred' -X PUT --data-binary @/tmp/odctl-big.bin '$big'" >/dev/null 2>&1 \
          || fail "upload $n of 3 of a 268 MB file failed; seaweed OOMKilled=$(docker inspect -f '{{.State.OOMKilled}}' seaweed 2>&1)"
      done
      [ "$(docker inspect -f '{{.State.OOMKilled}} {{.State.Running}}' seaweed)" = "false true" ] \
        || fail "seaweed was killed or stopped during the large uploads"
      docker exec seaweed sh -c "curl -fsS $sig '$cred' -X DELETE '$big'; rm -f /tmp/odctl-big.bin" >/dev/null 2>&1 || true
      pass "three uploads of 268 MB passed and seaweed was not killed"
      # How It Works shows how to create a bucket of the reader's own.
      local buckets
      buckets=$(run_snippet how-it-works/commands.sh create-bucket 2>&1) || fail "the create-bucket example failed: $buckets"
      grep -q "'my-project'" <<<"$buckets" || fail "the bucket list has no my-project: $buckets"
      docker exec seaweed sh -c "curl -fsS $sig '$cred' -X DELETE 'http://localhost:8333/my-project'" >/dev/null 2>&1 || true
      pass "the create-bucket example created a bucket with the S3 login"
      how_it_works_edit seaweed-memory .odctl/compose-infra.yml storage '^2147483648$'
      assert_metrics http://seaweed:9327/metrics ;;
    catalog)
      retry 30 5 http_ok "http://127.0.0.1:8181/v1/config" || fail "REST catalog never answered"
      curl -fsS -X POST -H 'Content-Type: application/json' \
        -d '{"namespace":["smoke"]}' "http://127.0.0.1:8181/v1/namespaces" >/dev/null 2>&1
      curl -fsS "http://127.0.0.1:8181/v1/namespaces" 2>/dev/null | grep -q smoke \
        || fail "namespace create or list failed"
      pass "namespace created and listed through the REST API"
      # A namespace is metadata only. Creating a table exercises the JDBC
      # catalog backend and the S3FileIO write that every engine depends on.
      # Drop a table an earlier failed run left behind, or the create gets 409.
      curl -fsS -X DELETE "http://127.0.0.1:8181/v1/namespaces/smoke/tables/t" >/dev/null 2>&1 || true
      curl -fsS -X POST -H 'Content-Type: application/json' \
        -d '{"name":"t","schema":{"type":"struct","schema-id":0,"fields":[{"id":1,"name":"id","required":true,"type":"long"}]}}' \
        "http://127.0.0.1:8181/v1/namespaces/smoke/tables" >/dev/null 2>&1 \
        || fail "table create failed against the REST catalog"
      curl -fsS "http://127.0.0.1:8181/v1/namespaces/smoke/tables/t" 2>/dev/null \
        | grep -q 'metadata-location' || fail "table metadata did not read back"
      curl -fsS -X DELETE "http://127.0.0.1:8181/v1/namespaces/smoke/tables/t" >/dev/null 2>&1 || true
      pass "table created through the catalog and its metadata read back"
      # How It Works reaches the catalog from a container on the odctl network,
      # previews a start and pulls the catalog's images.
      snippet_says how-it-works/commands.sh reach '"defaults"' \
        || fail "a container on the odctl network did not reach catalog:8181"
      snippet_says how-it-works/commands.sh dry-run 'compose-flink.yml' \
        || fail "odctl up flink-lite --dry-run did not list compose-flink.yml"
      snippet_says how-it-works/commands.sh pull 'All images pulled successfully' \
        || fail "odctl pull catalog did not finish"
      run_snippet how-it-works/commands.sh up-pull >/dev/null 2>&1 || fail "odctl up catalog --pull failed"
      snippet_says how-it-works/commands.sh tag-override 'odctl/postgres:1.1.0' \
        || fail "a TAG in the shell did not change the image odctl explain shows"
      snippet_says how-it-works/commands.sh workspace-flag 'catalog' \
        || fail "odctl --workspace ps catalog listed no catalog container"
      run_snippet how-it-works/commands.sh recreate-pull >/dev/null 2>&1 || fail "odctl recreate catalog --pull failed"
      retry 30 5 http_ok "http://127.0.0.1:8181/v1/config" || fail "REST catalog never answered after the recreate"
      pass "How It Works' reach, dry-run, pull, up --pull, TAG, --workspace and recreate --pull examples ran"
      assert_metrics http://catalog:9404/metrics ;;
    valkey)
      retry 30 5 docker exec valkey valkey-cli --no-auth-warning -u "redis://user:password@localhost:6379" ping \
        || fail "valkey never answered PING"
      # product-recommender writes models as a multi-key write and reads them
      # back with a batch MGET, as the guide does, so assert that round trip.
      local got
      got=$(run_snippet valkey/commands.sh round-trip 2>/dev/null | grep -c '"a"')
      [ "$got" -eq 2 ] || fail "batch MGET returned $got of 2 values, expected 2"
      pass "authenticated, multi-key write and batch MGET round-tripped"
      # Read by the telemetry collector's redis receiver.
      assert_pushed_metrics 'redis_.+' Valkey
      run_example valkey '^\[5\]$' ;;
  esac
}

# Metabase: a bundled driver is not proof it can reach the host. Both clickhouse
# and starburst ship in the image, so the failure mode is the connection, not a
# missing JAR. Metabase sits on the odctl network, so it must use container
# names rather than the published host ports.
mb_session() {
  local props tok sid
  props=$(curl -fsS --max-time 10 http://127.0.0.1:3000/api/session/properties) || return 1
  tok=$(printf '%s' "$props" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("setup-token") or "")')
  if [ -n "$tok" ]; then
    curl -fsS -X POST http://127.0.0.1:3000/api/setup -H 'Content-Type: application/json' \
      -d "{\"token\":\"$tok\",\"user\":{\"first_name\":\"smoke\",\"last_name\":\"test\",\"email\":\"$MB_USER\",\"password\":\"$MB_PASS\",\"site_name\":\"odctl\"},\"prefs\":{\"site_name\":\"odctl\",\"allow_tracking\":false}}" \
      >/dev/null 2>&1
  fi
  sid=$(curl -fsS -X POST http://127.0.0.1:3000/api/session -H 'Content-Type: application/json' \
    -d "{\"username\":\"$MB_USER\",\"password\":\"$MB_PASS\"}" 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  [ -n "$sid" ] && printf '%s' "$sid"
}

# Create a database and run a query through it. Creating one tests the
# connection first, and the query proves the path end to end.
mb_query() {
  local sid="$1" name="$2" engine="$3" details="$4" sql="$5" id res
  # Reuse a database of this name if one exists, so a retry does not pile up
  # duplicates against a Metabase whose state outlives the run.
  id=$(curl -fsS http://127.0.0.1:3000/api/database -H "X-Metabase-Session: $sid" 2>/dev/null \
    | MB_NAME="$name" python3 -c 'import json,os,sys
d = json.load(sys.stdin)
for db in (d.get("data") if isinstance(d, dict) else d) or []:
    if db.get("name") == os.environ["MB_NAME"]:
        print(db["id"]); break' 2>/dev/null)
  if [ -z "$id" ]; then
    id=$(curl -fsS -X POST http://127.0.0.1:3000/api/database -H "X-Metabase-Session: $sid" \
      -H 'Content-Type: application/json' \
      -d "{\"name\":\"$name\",\"engine\":\"$engine\",\"details\":$details}" 2>/dev/null \
      | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  fi
  [ -n "$id" ] || return 1
  res=$(curl -fsS -X POST http://127.0.0.1:3000/api/dataset -H "X-Metabase-Session: $sid" \
    -H 'Content-Type: application/json' \
    -d "{\"database\":$id,\"type\":\"native\",\"native\":{\"query\":\"$sql\"}}" 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null)
  [ "$res" = "completed" ]
}

smoke_metabase() {
  local sid
  retry 60 5 http_ok "http://127.0.0.1:3000/api/health" || fail "no HTTP response from :3000"
  snippet_says trino-metabase/commands.sh metabase-health '"status":"ok"' \
    || fail "Metabase health did not report ok"
  assert_metrics http://metabase:9191/metrics
  sid=$(retry_out 12 5 mb_session) || fail "could not obtain a Metabase session"

  # Postgres always: it is Metabase's own application database, so this proves
  # the network path before any analytics engine is involved.
  retry 12 5 mb_query "$sid" pg-smoke postgres \
    '{"host":"postgres","port":5432,"dbname":"metabase","user":"'"${POSTGRES_USER:-user}"'","password":"'"${POSTGRES_PASSWORD:-password}"'"}' \
    'SELECT 1 AS one' || fail "postgres query did not complete"
  pass "queried postgres"

  # ch-11 is in both ch-lite and ch-full, so one connection covers either.
  if docker ps --format '{{.Names}}' | grep -q '^ch-11$'; then
    retry 12 5 mb_query "$sid" ch-smoke clickhouse \
      '{"host":"ch-11","port":8123,"user":"default","password":"password","dbname":"default","ssl":false}' \
      'SELECT 1 AS one' || fail "clickhouse query did not complete"
    pass "queried clickhouse through ch-11"
  fi

  # starburst is the bundled driver, and it does speak to open-source Trino.
  # A catalog is required, and postgres is one of the five already defined.
  if docker ps --format '{{.Names}}' | grep -q '^trino$'; then
    retry 12 5 mb_query "$sid" trino-smoke starburst \
      '{"host":"trino","port":8080,"catalog":"postgres","schema":"public","user":"admin","ssl":false}' \
      'SELECT 1 AS one' || fail "trino query did not complete"
    pass "queried trino through the starburst driver"
  fi
}

# MLflow: the health endpoint answers long before artifact logging works, and
# artifacts are the part that breaks. A client uploads to the artifact store
# directly unless the server proxies, and s3://mlflow resolves only inside the
# odctl network, so a run that logs params but no artifact is the failure this
# asserts against.
smoke_mlflow() {
  retry 60 5 http_ok "http://127.0.0.1:5004/health" || fail "no HTTP response from :5004"
  local out
  out=$(mlflow_snippet log-run 2>/dev/null) || fail "could not log a run with a proxied artifact"
  # Proxied artifacts get an mlflow-artifacts:/ URI. An s3:// URI means the
  # server handed the client a location only reachable inside the network.
  grep -q "^mlflow-artifacts:" <<<"$out" || fail "artifact URI is not mlflow-artifacts:/: $out"
  grep -q "notes.txt" <<<"$out" || fail "artifact not listed back: $out"
  pass "logged a run with a proxied artifact and read it back"
  mcp_says mlflow search_experiments '{}' 'mlflow-artifacts:/' \
    || fail "MLflow's MCP server did not list the experiments"
  pass "MLflow's MCP server listed the experiments"
  assert_metrics http://mlflow:5000/metrics
  smoke_model_server
  smoke_model_features
  smoke_mlflow_webhook
  smoke_mlflow_budget
  smoke_mlflow_gateway_host
}

# The guide runs its Python on the host, with the client versions the server
# image pins, so read them from the Dockerfile the image is built from.
# mlflow_snippet <section> [sed expression] [timeout in seconds]: the optional
# sed expression changes the section before it runs, and the timeout stops a
# call that hangs, as a download from the host would if the server sent it to
# presigned URLs for seaweed:8333.
mlflow_snippet() {
  local dockerfile="$SNIPPETS/../../src/odctl/resources/docker/mlflow/Dockerfile" mlflow xgboost
  local edit="${2:-}" limit="${3:-}"
  mlflow=$(grep -oE 'mlflow/mlflow:v[0-9.]+' "$dockerfile" | head -1 | cut -dv -f2)
  xgboost=$(grep -oE "xgboost~=[0-9.]+" "$dockerfile" | head -1 | cut -d= -f2)
  (cd "$(mktemp -d)" && cp "$SNIPPETS/mlflow/driver_score.py" . && snippet mlflow/steps.py "$1" \
    | if [ -n "$edit" ]; then sed -e "$edit"; else cat; fi \
    | GIT_PYTHON_REFRESH=quiet ${limit:+timeout -k 5 "$limit"} uv run --no-project --quiet --python 3.12 \
      --with "mlflow==$mlflow" --with "xgboost~=$xgboost" python -)
}

# mlflow-serve starts with the mlflow profile and waits idle while MODEL_URI is
# empty. A model has to exist before it can serve one, so this registers the
# guide's model, sets MODEL_URI as the guide does and runs its serve step.
smoke_model_server() {
  [ "$(docker inspect -f '{{.State.Health.Status}}' mlflow-serve 2>/dev/null)" = healthy ] \
    || fail "mlflow-serve is not waiting healthy with MODEL_URI empty"
  pass "mlflow-serve waiting idle with MODEL_URI empty"
  mlflow_snippet register-model >/dev/null 2>&1 || fail "could not register a model to serve"

  # Assert on the response body. A scoring failure answers 400 with the error
  # in the body, and curl without --fail still exits 0 on it. The
  # model can still be loading when `odctl up` returns, so wait and run again.
  local got
  got=$(run_snippet mlflow/commands.sh serve 2>/dev/null)
  if [[ "$got" != *'"predictions"'* ]]; then
    retry 30 5 http_ok "http://127.0.0.1:5003/ping" || fail "no HTTP response from :5003"
    got=$(run_snippet mlflow/commands.sh serve 2>/dev/null)
  fi
  case "$got" in
    *'"predictions"'*) pass "served models:/demo-model@champion and scored: $(tail -1 <<<"$got")" ;;
    *) fail "/invocations returned no predictions: ${got:-<empty>}" ;;
  esac

  # A MODEL_URI line in .odctl/.env still works, with nothing set in the shell.
  if [ -f .odctl/.env ]; then
    sed -i.bak 's|^MODEL_URI=.*|MODEL_URI="models:/demo-model@champion"|' .odctl/.env
    (unset MODEL_URI; odctl recreate mlflow >/dev/null 2>&1) || fail "could not recreate mlflow with MODEL_URI in .env"
    mv .odctl/.env.bak .odctl/.env
    [ "$(docker exec mlflow-serve printenv MODEL_URI 2>/dev/null)" = "models:/demo-model@champion" ] \
      || fail "a MODEL_URI line in .odctl/.env did not reach mlflow-serve"
    retry 30 5 http_ok "http://127.0.0.1:5003/ping" || fail "mlflow-serve did not load the model named in .env"
    pass "a MODEL_URI line in .odctl/.env reached mlflow-serve, which loaded the model"
  fi

  # The server resolves the alias once, at start. Register a second version
  # whose trees split, so that it predicts differently. That moves champion to
  # it, and the server must keep answering as version 1 until the restart.
  local before stale rc out
  before=$(tail -1 <<<"$got")
  mlflow_snippet register-model 's/max_depth=2)/max_depth=2, min_child_weight=0)/' >/dev/null 2>&1 \
    || fail "could not register a second version of demo-model"
  stale=$(curl -s -X POST http://127.0.0.1:5003/invocations \
    -H 'Content-Type: application/json' -d '{"inputs": [[0.0], [3.0]]}')
  [ "$stale" = "$before" ] || fail "the served model changed before a restart: '$stale', was '$before'"
  out=$(timeout 300 bash -o pipefail -c "$(snippet mlflow/commands.sh new-version)" 2>/dev/null); rc=$?
  [ "$rc" -ne 124 ] || fail "the restarted mlflow-serve gave no answer within 300 seconds"
  grep -q 'Restart complete' <<<"$out" || fail "odctl restart mlflow did not complete: $out"
  [ "$rc" -eq 0 ] || fail "the scoring request after the restart failed with exit $rc"
  got=$(tail -1 <<<"$out")
  case "$got" in
    *'Restart complete'*) fail "the restarted mlflow-serve answered with an empty body" ;;
    *'"predictions"'*) [ "$got" != "$before" ] || fail "the restarted server still serves version 1: $got" ;;
    *) fail "no predictions after the restart: $got" ;;
  esac
  pass "a new version behind the alias is served after odctl restart mlflow: $got"

  # From the host, a download goes through the tracking server with no setting.
  # If it went to presigned URLs for seaweed:8333, it would wait until the timeout.
  local files
  files=$(mlflow_snippet download "" 120 2>&1) || fail "the download from the host failed: $files"
  grep -q MLmodel <<<"$files" || fail "the downloaded model has no MLmodel file: $files"
  pass "a registered model downloads from the host with no setting"
}

# A model that reads online features calls feast-serve over HTTP from inside
# mlflow-serve. This starts feast itself, applies the Flink guide's push source
# and pushes one value, then serves the guide's model against it.
smoke_model_features() {
  odctl up feast >/dev/null 2>&1 || fail "could not start feast for the features model"
  retry 40 5 http_ok "http://127.0.0.1:6566/health" || fail "Feast never answered on :6566"
  (cd "$SNIPPETS/feast-iceberg" && run_snippet feast-iceberg/commands.sh push-apply) >/dev/null 2>&1 \
    || fail "could not apply the Feast push source"
  local now
  now=$(date -u +%Y-%m-%dT%H:%M:%S)
  retry 12 5 curl -fsS -X POST http://127.0.0.1:6566/push -H 'Content-Type: application/json' \
    -d "{\"push_source_name\": \"driver_push\", \"allow_registry_cache\": false, \"df\": {\"driver_id\": [1001], \"conv_rate\": [0.9], \"event_timestamp\": [\"$now\"]}}" \
    >/dev/null 2>&1 || fail "could not push a feature value to Feast"
  # feast-serve runs with --max-requests 0. With Feast's default of 1000 its one
  # worker restarted after 1000 requests and lost a push sent during the
  # restart, so 1100 pushes, one request each, must all read back.
  local missing
  missing=$(python3 - <<'PY'
import json, urllib.request
from datetime import datetime, timezone

def post(path, body):
    req = urllib.request.Request(f"http://127.0.0.1:6566/{path}", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r) if path.startswith("get") else r.status

ids = list(range(20000, 21100))
now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")
for i in ids:
    post("push", {"push_source_name": "driver_push", "allow_registry_cache": True, "to": "online",
                  "df": {"driver_id": [i], "conv_rate": [0.5], "event_timestamp": [now]}})
got = post("get-online-features", {"features": ["driver_pushed:conv_rate"], "entities": {"driver_id": ids}})
values = got["results"][1]["values"]
print(sum(v is None for v in values))
PY
) || fail "the 1100 pushes to feast-serve failed: $missing"
  [ "$missing" = "0" ] || fail "$missing of 1100 pushed rows are missing from the online store"
  pass "feast-serve took 1100 pushes, one request each, and every row read back"
  mlflow_snippet features-model >/dev/null 2>&1 || fail "could not register the features model"
  run_snippet mlflow/commands.sh features-serve >/dev/null 2>&1 \
    || fail "could not recreate mlflow-serve with the features model"
  retry 30 5 http_ok "http://127.0.0.1:5003/ping" || fail "no HTTP response from :5003 for the features model"
  local got
  # feast-serve caches its registry for up to a minute after apply, and until it
  # refreshes the model gets an error from it, so score again until it answers.
  for _ in $(seq 1 24); do
    got=$(run_snippet mlflow/commands.sh features-score 2>/dev/null)
    grep -Eq '"predictions": ?\[' <<<"$got" && break
    sleep 5
  done
  grep -Eq '"predictions": ?\[1\]' <<<"$got" || fail "the features model did not score driver 1001 as 1: ${got:-<empty>}"
  # The Feast UI's MLflow page reads runs from mlflow, which needs the mlflow
  # package in odctl's Feast image, and links them to the host address.
  retry 30 5 http_ok "http://127.0.0.1:8890/api/v1/projects" || fail "no HTTP response from the feast UI on :8890"
  local runs
  runs=$(curl -fsS --max-time 30 http://127.0.0.1:8890/api/mlflow-runs 2>&1) \
    || fail "GET /api/mlflow-runs on the Feast UI failed: $runs"
  python3 -c '
import json, sys
reply = json.loads(sys.argv[1])
sys.exit(0 if reply.get("mlflow_uri") == "http://127.0.0.1:5004" and "error" not in reply else 1)' "$runs" \
    || fail "the Feast UI's MLflow page did not reach mlflow: $runs"
  pass "the Feast UI's MLflow page read runs from mlflow and links to http://127.0.0.1:5004"
  odctl down feast >/dev/null 2>&1 || fail "could not stop feast after the features model"
  pass "mlflow-serve scored a driver with a feature read from feast-serve: $got"
}

# A webhook needs both settings for a receiver on the odctl network, where every
# address is private, and one fixed key, because each worker made its own and a
# secret saved by one could not be read by the other (InvalidToken). Six events
# across two workers would hit that, so every one must arrive signed.
smoke_mlflow_webhook() {
  [ -n "$(docker exec mlflow printenv MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY)" ] \
    || fail "the mlflow service has no MLFLOW_WEBHOOK_SECRET_ENCRYPTION_KEY"
  local dir log want
  dir=$(mktemp -d)
  cp "$SNIPPETS/mlflow/webhook_receiver.py" "$dir/"
  docker rm -f webhook-receiver >/dev/null 2>&1
  (cd "$dir" && run_snippet mlflow/commands.sh webhook-receiver) >/dev/null 2>&1 \
    || fail "could not start the webhook receiver on the odctl network"
  mlflow_snippet webhook >/dev/null 2>&1 || fail "could not register the webhook and cause its events"
  # Deliveries leave from a background thread, so wait for all six.
  for _ in $(seq 1 15); do
    log=$(run_snippet mlflow/commands.sh webhook-logs 2>&1)
    [ "$(grep -c 'signature ok' <<<"$log")" -ge 6 ] && break
    sleep 2
  done
  mlflow_snippet webhook-delete >/dev/null 2>&1 || fail "could not delete the webhook"
  run_snippet mlflow/commands.sh webhook-stop >/dev/null 2>&1
  for want in registered_model.created model_version.created model_version_tag.set \
    model_version_tag.deleted model_version_alias.created model_version_alias.deleted; do
    grep -qx "$want signature ok" <<<"$log" || fail "no signed delivery of $want: ${log:-<empty>}"
  done
  pass "six webhook events reached a receiver on the odctl network, each signed with the secret"
}

# The budget is kept in Valkey so that both workers count against one spend. A
# spend added once in Valkey must be what every worker reports for the window.
smoke_mlflow_budget() {
  local out id
  out=$(mlflow_snippet budget 2>&1) || fail "could not create a budget policy: $out"
  id=$(grep -E '^[0-9a-zA-Z_-]+$' <<<"$out" | head -1)
  [ -n "$id" ] || fail "the budget step printed no policy ID: $out"
  grep -q "$id" <<<"$(tail -1 <<<"$out")" || fail "the budget windows do not list policy $id: $out"
  snippet_says mlflow/commands.sh budget-keys -Fx "mlflow:budget:window:$id" \
    || fail "Valkey holds no budget window for policy $id"
  docker exec valkey valkey-cli --no-auth-warning -u redis://user:password@localhost:6379 \
    HINCRBYFLOAT "mlflow:budget:window:$id" cumulative_spend 0.25 >/dev/null \
    || fail "could not add a spend to the window in Valkey"
  for _ in $(seq 1 10); do
    curl -fsS --max-time 10 http://127.0.0.1:5004/api/3.0/mlflow/gateway/budgets/windows \
      | python3 -c '
import json, sys
w = [x for x in json.load(sys.stdin).get("windows", []) if x["budget_policy_id"] == sys.argv[1]]
sys.exit(0 if w and abs(float(w[0].get("current_spend", 0)) - 0.25) < 1e-9 else 1)
' "$id" || fail "a worker reported a spend other than the one in Valkey for policy $id"
  done
  pass "both MLflow workers report the budget spend held in Valkey"
}

# Start the e2e model server on the host for an LLM_BASE_URL such as
# http://host.docker.internal:18434/v1, bound to 0.0.0.0 as the guide tells a
# reader to bind theirs, unless a server already answers on that port (Ollama).
llm_stub_up() {
  local port
  port=$(sed -E 's#^[a-z]+://[^:/]+:([0-9]+).*#\1#' <<<"$1")
  [[ "$port" =~ ^[0-9]+$ ]] || fail "no port in LLM_BASE_URL $1"
  http_ok "http://127.0.0.1:$port/v1/models" && return 0
  nohup python3 "$(dirname "$0")/llm_stub.py" "$port" >/dev/null 2>&1 &
  LLM_STUB_PID=$!
  trap 'kill "${LLM_STUB_PID:-}" 2>/dev/null' EXIT
  retry 10 1 http_ok "http://127.0.0.1:$port/v1/models" || fail "the model server stub did not start on :$port"
}

# A gateway endpoint on a model server on the host needs http and private
# addresses allowed, which MLflow refuses by default.
smoke_mlflow_gateway_host() {
  local base model out
  base=$(docker exec mlflow printenv LLM_BASE_URL 2>/dev/null)
  [ -n "$base" ] || fail "the mlflow container has no LLM_BASE_URL"
  llm_stub_up "$base"
  # LLM_MODEL has no default; the stub serves the model llm_stub.py names.
  model=$(docker exec mlflow printenv LLM_MODEL 2>/dev/null)
  model=${model:-$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import llm_stub; print(llm_stub.MODEL)' "$(dirname "$0")")}
  out=$(LLM_BASE_URL="$base" LLM_MODEL="$model" mlflow_snippet gateway-host 2>&1) \
    || fail "the gateway endpoint on $base failed: $(tail -5 <<<"$out")"
  [ -n "$(tail -1 <<<"$out")" ] || fail "the gateway endpoint on $base gave an empty reply"
  pass "a gateway endpoint on $base answered: $(tail -1 <<<"$out")"
}

# Run sections of the Host Model Access guide in one shell, from the current
# folder, where the .odctl workspace is, so a later section sees the MODEL an
# earlier one sets: local_models model task. llm_task.py is copied beside the
# workspace for the task section, as a reader saves it, and removed after; a
# file already there is kept aside and put back.
local_models() {
  local code="" s rc=0 kept=""
  for s in "$@"; do
    code+="$(snippet local-models/commands.sh "$s")"$'\n'
  done
  if [ -e llm_task.py ]; then
    kept=$(mktemp)
    cp llm_task.py "$kept"
  fi
  cp "$SNIPPETS/local-models/llm_task.py" .
  bash -o pipefail -c "$code" || rc=$?
  if [ -n "$kept" ]; then
    mv "$kept" llm_task.py
  else
    rm -f llm_task.py
  fi
  return "$rc"
}

# Host model access (#109): each container that calls a model server on the host
# reaches $LLM_BASE_URL/models, and so does `odctl check llm`. On the Linux runner
# the e2e workflow sets ODCTL_HOST_GATEWAY=true, so this also proves the override
# adds host.docker.internal to the marked services.
smoke_host_llm() {
  local base c out
  base=$(docker exec "$1" printenv LLM_BASE_URL 2>/dev/null)
  [ -n "$base" ] || fail "the $1 container has no LLM_BASE_URL"
  llm_stub_up "$base"
  for c in "$@"; do
    # Each container is checked with its own LLM_BASE_URL, which must be the same.
    [ "$(docker exec "$c" printenv LLM_BASE_URL 2>/dev/null)" = "$base" ] \
      || fail "the $c container's LLM_BASE_URL is not $base"
    if docker exec "$c" sh -c 'command -v curl' >/dev/null 2>&1; then
      out=$(docker exec "$c" curl -sf --max-time 10 "$base/models") \
        || fail "$c cannot reach $base/models"
    else
      out=$(docker exec "$c" wget -q -T 10 -O - "$base/models") \
        || fail "$c cannot reach $base/models"
    fi
    grep -q '"data"' <<<"$out" || fail "$c got no model list from $base/models: $out"
  done
  out=$(local_models check 2>&1) || fail "odctl check llm failed: $(tail -3 <<<"$out")"
  grep -q 'answered with' <<<"$out" || fail "odctl check llm did not list the models: $out"
  pass "$* and odctl check llm reach $base"
}

# The guide's calls from Airflow: the address seen from the container, and a chat
# completion from llm_task.py.
smoke_host_llm_airflow() {
  local out
  out=$(local_models container) || fail "the container section failed"
  grep -q '"data"' <<<"$out" || fail "the container section listed no models: $out"
  out=$(local_models model task 2>&1) || fail "llm_task.py failed: $(tail -3 <<<"$out")"
  [ -n "$(tail -1 <<<"$out")" ] || fail "llm_task.py printed no reply"
  pass "llm_task.py in airflow answered: $(tail -1 <<<"$out")"
}

# Langfuse accepts an LLM connection whose base URL is the host's model server,
# which it refuses without LANGFUSE_LLM_CONNECTION_WHITELISTED_HOST.
smoke_host_llm_langfuse() {
  local code
  code=$(local_models model langfuse) || fail "the langfuse section failed"
  [[ "$code" =~ ^20[01]$ ]] || fail "Langfuse answered $code to the LLM connection on the host"
  pass "Langfuse accepted an LLM connection to the host ($code)"
}

# Trino's ai catalog calls the host's model server: the guide names the model in
# ai.properties, restarts Trino, and ai_gen answers through the server.
smoke_host_llm_trino() {
  local out
  local_models model trino-model >/dev/null 2>&1 || fail "the trino-model section failed"
  retry 60 5 http_ok http://127.0.0.1:8080/v1/info || fail "trino did not answer after the restart"
  out=$(retry_out 24 5 local_models trino) || fail "ai.ai.ai_gen gave no reply from the model server"
  pass "ai.ai.ai_gen in Trino answered: $(tail -1 <<<"$out")"
}

# The guide's Metabase from Code section: a key, a login, a dashboard from the
# JSON files, and the MCP server's login address. A runner has no keychain, so mb
# keeps the key in a file of its own folder.
smoke_metabase_code() {
  local dir out
  dir=$(mktemp -d)
  cp "$SNIPPETS"/trino-metabase/{metabase_key.py,card.json,dashboard.json} "$dir/"
  npm install --prefix "$dir/cli" --no-fund --no-audit \
    "$(snippet trino-metabase/commands.sh mb-install | grep -o '@metabase/cli@[0-9.]*')" >/dev/null 2>&1 \
    || fail "could not install Metabase's command line client"
  out=$(
    cd "$dir" || exit 1
    export XDG_CONFIG_HOME="$dir/config" MB_CLI_DISABLE_KEYRING=1
    export MB_EMAIL="$MB_USER" MB_PASSWORD="$MB_PASS"
    PATH="$dir/cli/node_modules/.bin:$PATH" run_snippet trino-metabase/commands.sh mb-login >/dev/null 2>&1 \
      || { echo "mb could not log in"; exit 1; }
    PATH="$dir/cli/node_modules/.bin:$PATH" run_snippet trino-metabase/commands.sh mb-build 2>&1
  ) || fail "Metabase from Code: $(tail -5 <<<"$out")"
  rm -rf "$dir"
  { grep -qE '^metabase,[0-9]+' <<<"$out" && grep -qE '/dashboard/[0-9]+$' <<<"$out"; } \
    || fail "the dashboard's card returned no database sizes: $(tail -5 <<<"$out")"
  pass "mb built a dashboard from the guide's files"

  out=$(curl -s -i -X POST http://127.0.0.1:3000/api/metabase-mcp -H 'Content-Type: application/json' \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
  grep -qi 'resource_metadata="http://127.0.0.1:3000/' <<<"$out" \
    || fail "the MCP server did not send its client to 127.0.0.1:3000 to log in: $(head -5 <<<"$out")"
  pass "the MCP server is on and logs clients in at 127.0.0.1:3000"
}

# Metabase's vLLM connection comes from MB_LLM_VLLM_API_BASE_URL, and listing its
# models proves Metabase's own client reaches the host under its network policy.
smoke_host_llm_metabase() {
  local sid out
  sid=$(retry_out 12 5 mb_session) || fail "could not obtain a Metabase session"
  out=$(curl -fsS --max-time 30 http://127.0.0.1:3000/api/llm/models -H "X-Metabase-Session: $sid") \
    || fail "Metabase did not list the models of its LLM connections"
  python3 -c '
import json, sys
conns = json.load(sys.stdin)
ok = any(m.get("id") for c in conns if not c.get("error") for m in c.get("models", []))
sys.exit(0 if ok else 1)
' <<<"$out" || fail "Metabase listed no model from the host's server: $out"
  pass "Metabase's vLLM connection lists the host server's models"
}

# Airflow: a healthy api-server proves nothing. On Airflow 3 the profile shipped
# for months with no dag-processor, so DAG files were never parsed, and then with
# tasks that could not reach the Execution API and whose tokens were rejected.
# The container was healthy through all of it. Only a DAG run reaching success
# catches that, so this drives one the whole way: into s3://airflow, through the
# S3 DAG bundle, past the parser, to a task that actually executes.
# The libraries the Airflow image installs for the benchtop projects' DAGs load
# with no _AIRFLOW_PIP_DEPS, and the Kafka client reaches a broker: one message
# produced and consumed from the Airflow container.
smoke_airflow_libraries() {
  [ -z "$(docker exec airflow printenv _AIRFLOW_PIP_DEPS 2>/dev/null)" ] \
    || fail "_AIRFLOW_PIP_DEPS is set in the airflow container, so the import check proves nothing"
  docker exec airflow python -c "import evidently, confluent_kafka, optuna, desflow, pydantic_ai, dateparser" \
    || fail "the Airflow image cannot import evidently, confluent_kafka, optuna, desflow, pydantic_ai and dateparser"
  pass "evidently, confluent_kafka, optuna, desflow, pydantic_ai and dateparser import with _AIRFLOW_PIP_DEPS empty"

  odctl up kafka-lite >/dev/null 2>&1 || fail "could not start kafka-lite for the Airflow Kafka check"
  retry 30 5 kafka_topic --list >/dev/null 2>&1 || fail "broker never became reachable"
  local out
  out=$(docker exec airflow python -c '
import uuid
from confluent_kafka import Consumer, Producer
topic, value = "airflow-smoke", uuid.uuid4().hex
p = Producer({"bootstrap.servers": "broker-1:19092"})
p.produce(topic, value.encode())
p.flush(30)
c = Consumer({"bootstrap.servers": "broker-1:19092", "group.id": value, "auto.offset.reset": "earliest"})
c.subscribe([topic])
for _ in range(60):
    m = c.poll(1)
    if m is not None and m.error() is None and m.value().decode() == value:
        print("read", value)
        break
c.close()
' 2>&1)
  grep -q "^read " <<<"$out" || { echo "$out" | tail -5; fail "the Airflow container did not read back the message it produced"; }
  pass "the Airflow container produced a message to Kafka and read it back"
  odctl down kafka-lite --volumes --yes >/dev/null 2>&1
}

smoke_airflow() {
  retry 60 5 http_ok "http://127.0.0.1:8085/api/v2/monitor/health" \
    || fail "no HTTP response from :8085"

  # Every component, because the endpoint answers even when one is missing.
  local health
  health=$(curl -fsS --max-time 10 "http://127.0.0.1:8085/api/v2/monitor/health" 2>/dev/null)
  printf '%s' "$health" | python3 -c '
import json, sys
d = json.load(sys.stdin)
bad = [p for p in ("metadatabase", "scheduler", "dag_processor", "triggerer")
       if d.get(p, {}).get("status") != "healthy"]
if bad:
    sys.exit("unhealthy: " + ", ".join(bad))
' || fail "airflow component unhealthy: $health"
  pass "metadatabase, scheduler, dag_processor and triggerer all healthy"

  # standalone forces SimpleAuthManager, so check the fixed login still holds.
  curl -fsS --max-time 10 -X POST "http://127.0.0.1:8085/auth/token" \
    -H 'Content-Type: application/json' -d '{"username":"user","password":"password"}' \
    | grep -q access_token || fail "login as user/password was refused"
  pass "login as user/password works"

  # Written to s3://airflow only. The S3 DAG bundle reads it from there, so this
  # tests the real path rather than a file placed in the container.
  run_snippet airflow-dags/commands.sh upload >/dev/null 2>&1 \
    || fail "could not upload the DAG to s3://airflow/dags"

  # The bundle refreshes every 30 seconds, then the dag-processor parses it.
  retry 30 10 bash -c \
    "docker exec airflow airflow dags list 2>/dev/null | grep -q hello" \
    || fail "the S3 DAG bundle never delivered the DAG, or it was never parsed"
  pass "the S3 DAG bundle delivered the DAG and it was parsed"

  run_snippet airflow-dags/commands.sh run >/dev/null 2>&1 \
    || fail "the guide's list, unpause, trigger and list-runs commands failed"

  local state=""
  for _ in $(seq 1 30); do
    state=$(docker exec airflow airflow dags list-runs hello -o plain 2>/dev/null \
      | grep -E "^hello" | head -1 | tr -s ' ' | cut -d' ' -f3)
    case "$state" in success|failed) break ;; esac
    sleep 10
  done
  [ "$state" = "success" ] || fail "DAG run finished in state ${state:-none}, not success"
  pass "DAG run reached success, so a task really executed"

  # With AIRFLOW_OPENLINEAGE_TRANSPORT empty, as init writes it, Airflow's OpenLineage
  # provider turns itself off. A transport error would show in the scheduler's log or
  # in the log of the run's task, so look in both.
  local ol_logs
  ol_logs=$( { docker logs airflow 2>&1; docker exec airflow sh -c 'find /opt/airflow/logs -name "*.log" -exec cat {} +' 2>&1; } | grep -i openlineage || true)
  ! grep -qiE 'error|exception' <<<"$ol_logs" \
    || { echo "$ol_logs" | tail -10; fail "airflow logged an OpenLineage error with no transport set"; }
  pass "no OpenLineage error in the scheduler or task logs with no transport set"

  # Airflow pushes OTLP to the telemetry collector rather than being scraped.
  assert_pushed_metrics 'airflow_.+' Airflow

  smoke_airflow_materialize
}

# Feast guide's On a Schedule section: a DAG that builds a FeatureStore from
# FEAST_REGISTRY and calls materialize_incremental. It needs the registry entry and
# the Iceberg table the guide's earlier steps make, so this runs those from the
# host as the guide does, then uploads the DAG, runs it and reads the value it
# copied into Valkey. The feature view source has no catalog address, so the
# registry entry works from the host here and from the Airflow container in the DAG.
# Its own project, so that the guide's Runnable Example can still register demo.
smoke_airflow_materialize() {
  odctl up feast >/dev/null 2>&1 || fail "could not start feast for the materialise DAG"
  retry 30 5 http_ok "http://127.0.0.1:6566/health" || fail "Feast never answered on :6566"

  local work="${TMPDIR:-/tmp}/odctl-airflow-feast-smoke"
  rm -rf "$work"; mkdir -p "$work"
  uv venv --python 3.12 "$work/.venv" >/dev/null 2>&1 || fail "could not create a venv for the feast client"
  VIRTUAL_ENV="$work/.venv" uv pip install -q \
    "feast[duckdb,iceberg,redis,postgres]==$(feast_version)" "pyarrow" >/dev/null 2>&1 \
    || fail "could not install the feast client"

  cp -r "$SNIPPETS/feast-iceberg/feature_repo" "$work/"
  sed 's/^project: demo$/project: airflow_smoke/' "$work/feature_repo/feature_store.yaml" \
    > "$work/feature_store.yaml" && mv "$work/feature_store.yaml" "$work/feature_repo/feature_store.yaml"
  sed 's/project="demo"/project="airflow_smoke"/' "$SNIPPETS/feast-iceberg/feast_materialize.py" \
    > "$work/feast_materialize.py"
  snippet feast-iceberg/steps.py create-table > "$work/build.py"
  snippet feast-iceberg/steps.py append > "$work/append.py"
  snippet feast-iceberg/steps.py read > "$work/read.py"

  local py="$work/.venv/bin/python" log="$work/step.log"
  run_step() {
    local what="$1"; shift
    if ! (cd "$work" && "$@") >"$log" 2>&1; then
      echo "---- $what ----"
      tail -25 "$log"
      fail "$what"
    fi
  }

  # A table left by the Runnable Example would make the guide's create step fail.
  local code
  code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X DELETE "http://127.0.0.1:8181/v1/namespaces/demo/tables/driver_stats?purgeRequested=true")
  case "$code" in 204|404) ;; *) fail "could not delete demo.driver_stats before the guide's create step (HTTP $code)";; esac
  eval "$(snippet feast-iceberg/commands.sh catalog-env)"
  run_step "could not create the Iceberg table through the catalog" "$py" build.py
  # Delete the view, so that materialise starts again and the check reads this run's values.
  (cd "$work" && "$work/.venv/bin/feast" -c feature_repo delete driver_stats) >/dev/null 2>&1 || true
  run_step "feast apply or materialize failed without a catalog address in the source" \
    env PATH="$work/.venv/bin:$PATH" bash -e -o pipefail -c "$(snippet feast-iceberg/commands.sh apply-materialize)"
  pass "the guide's source, with no catalog address, applied and materialised from the host"

  run_step "could not upload the materialise DAG to s3://airflow/dags" \
    run_snippet feast-iceberg/commands.sh dag-upload
  retry 30 10 bash -c \
    "docker exec airflow airflow dags list 2>/dev/null | grep -q feast_materialize" \
    || fail "the S3 DAG bundle never delivered the materialise DAG, or it was never parsed"

  # The new row is newer than the host's materialise, so only the DAG can copy it.
  run_step "could not append a row to the Iceberg table" "$py" append.py
  run_step "the guide's unpause and trigger commands failed" \
    run_snippet feast-iceberg/commands.sh dag-run

  # Unpausing also starts a scheduled run, so wait until every run has finished.
  local states=""
  for _ in $(seq 1 30); do
    states=$(docker exec airflow airflow dags list-runs feast_materialize -o plain 2>/dev/null \
      | grep -E "^feast_materialize" | tr -s ' ' | cut -d' ' -f3)
    grep -qE 'queued|running' <<<"$states" || [ -z "$states" ] || break
    sleep 10
  done
  { [ -n "$states" ] && ! grep -qvx success <<<"$states"; } \
    || fail "the materialise DAG runs ended in states: ${states:-none}"
  pass "the materialise DAG ran to success inside the Airflow container"

  local got
  got=$(cd "$work" && "$py" read.py 2>"$log") || { tail -25 "$log"; fail "the online read failed"; }
  [ "$got" = "{'driver_id': [1001, 1002], 'conv_rate': [0.6000000238418579, 0.75]}" ] \
    || fail "Valkey holds $got, not the 0.6 the DAG should have copied"
  pass "the DAG copied the new value from Iceberg into Valkey"

  # Leave no hourly run behind: a DAG that stays unpaused fails on its next run once
  # the table below is gone, and the next smoke run would read that failed run.
  docker exec airflow airflow dags pause feast_materialize >/dev/null 2>&1 \
    || fail "could not pause the materialise DAG"
  docker exec airflow python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="airflow", Key="dags/feast_materialize.py")' >/dev/null 2>&1 \
    || fail "could not delete the materialise DAG from s3://airflow/dags"

  # No feast teardown: it leaves the view's row in feature_view_version_history, and
  # a second run of this check would then fail to apply the view again.
  curl -fsS --max-time 10 -X DELETE \
    "http://127.0.0.1:8181/v1/namespaces/demo/tables/driver_stats?purgeRequested=true" >/dev/null 2>&1 || true
  curl -fsS --max-time 10 -X DELETE "http://127.0.0.1:8181/v1/namespaces/demo" >/dev/null 2>&1 || true
  rm -rf "$work"
}

# deps is a one-shot copy into a shared volume, so there is no container to
# probe afterwards. Every Flink and Spark profile mounts that volume read-only
# and copies jars out of it, and `cp ... || true` there means a missing jar is
# silent until a connector factory cannot be found at query time. Assert the
# directories the consumers actually read.
smoke_deps() {
  local vol=odctl-shared-deps
  docker volume inspect "$vol" >/dev/null 2>&1 || fail "$vol does not exist"

  # Read through a throwaway container, because init-deps has already exited.
  local listing
  listing=$(docker run --rm -v "$vol":/d alpine sh -c 'ls /d' 2>/dev/null)
  [ -n "$listing" ] || fail "$vol is empty, so init-deps copied nothing"

  local missing=""
  for dir in shared flink spark; do
    printf '%s\n' "$listing" | grep -qx "$dir" || missing="$missing $dir"
  done
  [ -z "$missing" ] || fail "shared-deps is missing:$missing (has: ${listing//$'\n'/ })"
  pass "shared-deps holds: ${listing//$'\n'/ }"

  # A directory can exist and hold nothing, which is the same failure later.
  local jars
  jars=$(docker run --rm -v "$vol":/d alpine sh -c 'find /d -name "*.jar" | wc -l' 2>/dev/null | tr -d '[:space:]')
  [ "${jars:-0}" -gt 0 ] || fail "no jars under $vol, so the Flink and Spark copies would be silent no-ops"
  pass "$jars jars present for the Flink and Spark profiles to copy"

  # The HTTP jar for Flink and the Kafka and Avro jars for Spark are not checked by name above.
  local jar
  for jar in flink/2.x/http.jar spark/spark-sql-kafka.jar spark/spark-token-provider-kafka.jar \
      spark/kafka-clients.jar spark/commons-pool2.jar spark/spark-avro.jar; do
    docker run --rm -v "$vol":/d alpine sh -c "[ -s /d/$jar ]" || fail "$jar is missing or empty in $vol"
  done
  pass "the Flink HTTP jar, the four Spark Kafka jars and the Spark Avro jar are in $vol"

  # An upgrade must not leave the previous version's jars beside the new ones:
  # Kafka Connect loaded Debezium 3.5.1 over 3.7.0 that way (#126). Plant a jar
  # the image does not ship, run deps again, and expect it gone.
  docker run --rm -v "$vol":/d alpine sh -c \
    'mkdir -p /d/connect/old-plugin && echo x > /d/connect/old-plugin/stale-1.0.jar' \
    || fail "could not plant a stale jar in $vol"
  odctl up deps >/dev/null 2>&1 || fail "odctl up deps failed on the second run"
  docker run --rm -v "$vol":/d alpine sh -c '[ ! -e /d/connect/old-plugin ]' \
    || fail "a jar the image does not ship stayed in $vol after odctl up deps"
  pass "deps removed a jar the image no longer ships"
}

# Prometheus: /-/ready answers before the config is loaded, and a scrape config
# an image bump moved looks identical from outside. The matrix runs telemetry on
# its own, so the services it scrapes are absent and 8 of 9 targets are legitimately
# down. Assert what holds alone: the config parsed into targets, the self-scrape
# works, a query returns data, OTLP reaches Prometheus both directly and through
# the collector, and Grafana logs in, queries Prometheus and loads odctl's
# dashboards. All of it runs in the one grafana/otel-lgtm container.
smoke_telemetry() {
  retry 60 5 http_ok "http://127.0.0.1:19090/-/ready" || fail "no HTTP response from :19090"

  # The self-scrape target reports unknown until the first scrape completes,
  # one scrape_interval after start, so this has to be retried.
  retry 24 5 bash -c '
    curl -fsS --max-time 10 "http://127.0.0.1:19090/api/v1/targets?state=active" 2>/dev/null \
      | python3 -c "
import json, sys
t = json.load(sys.stdin)[\"data\"][\"activeTargets\"]
jobs = {x[\"labels\"].get(\"job\") for x in t}
up = [x for x in t if x[\"labels\"].get(\"job\") == \"prometheus\" and x[\"health\"] == \"up\"]
sys.exit(0 if (t and \"prometheus\" in jobs and up) else 1)
"' || fail "prometheus never reported a loaded scrape config with its self-scrape up"
  pass "scrape config loaded and the self-scrape target is up"

  curl -fsS --max-time 10 "http://127.0.0.1:19090/api/v1/query?query=up" 2>/dev/null \
    | python3 -c '
import json, sys
d = json.load(sys.stdin)
if d.get("status") != "success" or not d["data"]["result"]:
    sys.exit("PromQL returned no series for up")
' || fail "prometheus could not answer a PromQL query"
  pass "PromQL query returned series"

  # The OTLP receiver is off by default, so this asserts the flag took effect
  # and that a metric posted over OTLP is queryable afterwards. Prometheus
  # accepts the JSON encoding, which keeps this to curl with no SDK.
  ts=$(python3 -c "import time;print(int(time.time()*1e9))")
  cat > /tmp/odctl-otlp.json <<JSON
{"resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"odctl-smoke"}}]},
"scopeMetrics":[{"scope":{"name":"smoke"},"metrics":[{"name":"odctl_smoke_total","unit":"1",
"sum":{"aggregationTemporality":2,"isMonotonic":true,"dataPoints":[
{"asDouble":42,"timeUnixNano":"${ts}","startTimeUnixNano":"${ts}","attributes":[]}]}}]}]}]}
JSON
  curl -fsS --max-time 10 -X POST -H "Content-Type: application/json" \
    --data-binary @/tmp/odctl-otlp.json \
    "http://127.0.0.1:19090/api/v1/otlp/v1/metrics" >/dev/null \
    || fail "prometheus rejected an OTLP metric, check --web.enable-otlp-receiver"
  retry 12 5 bash -c '
    curl -fsS --max-time 10 "http://127.0.0.1:19090/api/v1/query?query=odctl_smoke_total" 2>/dev/null \
      | python3 -c "
import json, sys
d = json.load(sys.stdin)
r = d[\"data\"][\"result\"]
sys.exit(0 if r and r[0][\"value\"][1] == \"42\" else 1)
"' || fail "the OTLP metric never became queryable"
  pass "OTLP metrics receiver accepted a metric and it queried back"

  # The guide's metric, through the collector's OTLP HTTP receiver, which
  # forwards to Prometheus. This is the path an OpenTelemetry SDK uses.
  snippet_says telemetry/commands.sh container -qx '200' \
    || fail "the guide's container command got no 200 from otel-lgtm:4318"
  pass "a container on the odctl network reaches the collector"

  run_snippet telemetry/commands.sh send-metric >/dev/null 2>&1 \
    || fail "the OTLP collector rejected a metric on :4318"
  retry 12 5 bash -c '
    curl -fsS --max-time 10 "http://127.0.0.1:19090/api/v1/query?query=demo_total" 2>/dev/null \
      | python3 -c "
import json, sys
r = json.load(sys.stdin)[\"data\"][\"result\"]
sys.exit(0 if r and r[0][\"value\"][1] == \"42\" else 1)
"' || fail "a metric sent to the collector never reached Prometheus"
  pass "OTLP collector on :4318 forwarded a metric to Prometheus"

  # Grafana: the image enables anonymous Admin by default, and odctl turns that off
  # in favour of user/password, so both the login and the data source are checked.
  retry 30 5 http_ok "http://127.0.0.1:3004/api/health" || fail "grafana never answered on :3004"
  curl -sS --max-time 10 -o /dev/null -w "%{http_code}" "http://127.0.0.1:3004/api/datasources" 2>/dev/null \
    | grep -q "^401$" || fail "grafana answered without a login, anonymous access is still on"
  # Grafana answers "Unable to find datasource plugin" for a few seconds after
  # its health check passes, so the query is retried.
  retry 12 5 bash -c '
    curl -fsS --max-time 10 -u user:password \
      "http://127.0.0.1:3004/api/datasources/proxy/uid/prometheus/api/v1/query?query=up" 2>/dev/null \
      | python3 -c "
import json, sys
d = json.load(sys.stdin)
sys.exit(0 if d.get(\"status\") == \"success\" and d[\"data\"][\"result\"] else \"no series\")
"' || fail "grafana could not query prometheus through its data source"
  pass "grafana logs in as user/password and queries prometheus"

  # A dashboard that fails to parse is logged and skipped, so count what loaded.
  local want
  want=$(find .odctl/grafana/dashboards -name '*.json' | wc -l | tr -d '[:space:]')
  [ "$want" -gt 0 ] || fail "no dashboards in .odctl/grafana/dashboards"
  retry 12 5 bash -c "
    curl -fsS --max-time 10 -u user:password 'http://127.0.0.1:3004/api/search?type=dash-db' 2>/dev/null \
      | python3 -c 'import json, sys
sys.exit(0 if sum(d.get(\"folderTitle\") == \"odctl\" for d in json.load(sys.stdin)) == $want else 1)'
  " || fail "grafana did not load all $want dashboards into the odctl folder"
  pass "grafana loaded all $want dashboards into the odctl folder"

  smoke_telemetry_mcp
  smoke_gcx
  smoke_telemetry_alerts
}

# Send one span to the collector and find it with Tempo's MCP server, through
# Grafana. A span takes a few seconds to become searchable.
smoke_telemetry_mcp() {
  local now
  now=$(python3 -c "import time;print(int(time.time()))")
  curl -fsS --max-time 10 -X POST -H "Content-Type: application/json" http://127.0.0.1:4318/v1/traces \
    -d '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"mcp-smoke"}}]},"scopeSpans":[{"spans":[{"traceId":"'"$(openssl rand -hex 16)"'","spanId":"'"$(openssl rand -hex 8)"'","name":"mcp-span","kind":1,"startTimeUnixNano":"'"$((now - 1))"'000000000","endTimeUnixNano":"'"$now"'000000000"}]}]}]}' \
    >/dev/null || fail "the collector rejected a span on :4318"
  retry 12 5 mcp_says telemetry traceql-search \
    '{"query":"{ resource.service.name = \"mcp-smoke\" }"}' 'mcp-span' \
    || fail "Tempo's MCP server did not find the span"
  pass "Tempo's MCP server found a span through Grafana"
}

# The guide's gcx commands, with a release whose checksum its own file confirms.
smoke_gcx() {
  local version=1.12.0 dir os arch file url out
  dir=$(mktemp -d)
  os=$(uname -s | tr '[:upper:]' '[:lower:]')
  arch=$(uname -m | sed -e s/x86_64/amd64/ -e s/aarch64/arm64/)
  file="gcx_${version}_${os}_${arch}.tar.gz"
  url="https://github.com/grafana/gcx/releases/download/v$version"
  curl -fsSL --max-time 120 -o "$dir/$file" "$url/$file" || fail "could not download gcx $version"
  curl -fsSL --max-time 30 -o "$dir/sums" "$url/gcx_${version}_checksums.txt" \
    || fail "could not download the checksums of gcx $version"
  (cd "$dir" && grep -F "$file" sums | shasum -a 256 -c - >/dev/null) || fail "gcx has the wrong checksum"
  tar xzf "$dir/$file" -C "$dir" gcx
  out=$(HOME="$dir" PATH="$dir:$PATH" run_snippet telemetry/commands.sh gcx 2>&1) \
    || { echo "$out" | tail -20; fail "a gcx command of the telemetry guide failed"; }
  { grep -qE '^tempo +Tempo' <<<"$out" && grep -qE '^[0-9]+ +20' <<<"$out" \
    && grep -q '^Dashboard ' <<<"$out"; } \
    || { echo "$out" | tail -20; fail "gcx did not list the data sources, the metric and the dashboards"; }
  pass "gcx listed the data sources and dashboards and ran a query"
}

# Wait for a DAG run to end, and print its state: telemetry_run_state drift_check drifted.
telemetry_run_state() {
  local state=""
  for _ in $(seq 1 30); do
    state=$(docker exec airflow airflow dags list-runs "$1" -o plain 2>/dev/null \
      | grep -F "$2" | head -1 | tr -s ' ' | cut -d' ' -f3)
    case "$state" in success|failed) break ;; esac
    sleep 10
  done
  printf '%s' "$state"
}

# The telemetry guide's Add an Alert Rule section. It starts airflow itself, as the
# guide does, and stops it before the last check, which restarts telemetry.
smoke_telemetry_alerts() {
  retry 12 5 snippet_says telemetry/commands.sh alert-rules -F 'Airflow DAG run failed' \
    || fail "grafana's API does not list the shipped alert rule"
  pass "grafana lists the shipped alert rule"

  # The Airflow image installs Evidently, at the version of the Evidently server.
  local evidently
  evidently=$(grep -oE 'evidently/evidently-service:[0-9.]+' \
    "$SNIPPETS/../../src/odctl/resources/compose-mlops.yml" | head -1 | cut -d: -f2)
  odctl up airflow >/dev/null 2>&1 || fail "could not start airflow"
  retry 60 5 http_ok "http://127.0.0.1:8085/api/v2/monitor/health" || fail "airflow never answered on :8085"
  [ "$(docker exec airflow python -c 'import evidently; print(evidently.__version__)' 2>/dev/null)" = "$evidently" ] \
    || fail "the Airflow image does not hold the Evidently version of the server, $evidently"

  # A DAG that always fails, as the first failed run of a DAG the rule has not seen.
  local work="${TMPDIR:-/tmp}/odctl-telemetry-smoke"
  rm -rf "$work"; mkdir -p "$work"
  cat > "$work/always_fails.py" <<'PY'
import pendulum
from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG

with DAG(
    dag_id="always_fails",
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    schedule=None,
    catchup=False,
):
    BashOperator(task_id="fail", bash_command="exit 1")
PY
  { docker cp "$work/always_fails.py" airflow:/tmp/always_fails.py >/dev/null 2>&1 \
    && docker exec airflow python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").upload_file(
    "/tmp/always_fails.py", "airflow", "dags/always_fails.py")' >/dev/null 2>&1; } \
    || { rm -rf "$work"; fail "could not upload the failing DAG to s3://airflow/dags"; }
  rm -rf "$work"
  retry 30 10 bash -c "docker exec airflow airflow dags list 2>/dev/null | grep -q always_fails" \
    || fail "the S3 DAG bundle never delivered the failing DAG, or it was never parsed"
  { docker exec airflow airflow dags unpause always_fails >/dev/null 2>&1 \
    && docker exec airflow airflow dags trigger always_fails --run-id failing >/dev/null 2>&1; } \
    || fail "could not trigger the failing DAG"
  [ "$(telemetry_run_state always_fails failing)" = "failed" ] || fail "the failing DAG's run did not end in state failed"
  # Airflow exports metrics every 15 seconds and Grafana evaluates the rule every minute.
  retry 48 5 snippet_says telemetry/commands.sh alert-state -F 'Airflow DAG run failed always_fails Alerting' \
    || fail "the shipped rule never fired after a DAG run failed"
  pass "the shipped rule fired after the first failed run of a DAG"

  # The guide's drift DAG, above and below its threshold.
  (cd "$SNIPPETS/telemetry" && run_snippet telemetry/commands.sh drift-upload >/dev/null 2>&1) \
    || fail "could not upload the drift DAG to s3://airflow/dags"
  retry 30 10 bash -c "docker exec airflow airflow dags list 2>/dev/null | grep -q drift_check" \
    || fail "the S3 DAG bundle never delivered the drift DAG, or it was never parsed"
  run_snippet telemetry/commands.sh drift-run >/dev/null 2>&1 \
    || fail "the guide's unpause and trigger commands failed for the drift DAG"
  [ "$(telemetry_run_state drift_check drifted)" = "failed" ] \
    || fail "the drift DAG did not fail with the data shifted by 3 standard deviations"
  retry 48 5 snippet_says telemetry/commands.sh alert-state -F 'Airflow DAG run failed drift_check Alerting' \
    || fail "the shipped rule never fired after the drift DAG failed"
  run_snippet telemetry/commands.sh drift-steady >/dev/null 2>&1 \
    || fail "the guide's command failed to trigger the drift DAG with no shift"
  [ "$(telemetry_run_state drift_check steady)" = "success" ] \
    || fail "the drift DAG failed with the data not shifted"
  snippet_says telemetry/commands.sh drift-score -E 'run_id=drifted.*Wasserstein distance of x: [0-9.]+, threshold 0.5' \
    || fail "the drifted run's log has no distance"
  snippet_says telemetry/commands.sh drift-score -E 'run_id=steady.*Wasserstein distance of x: [0-9.]+, threshold 0.5' \
    || fail "the steady run's log has no distance"
  pass "the drift DAG failed above its threshold, raised the shipped rule, and passed below it"

  docker exec airflow python -c '
import boto3
s3 = boto3.client("s3", endpoint_url="http://seaweed:8333")
for name in ("always_fails", "drift_check"):
    s3.delete_object(Bucket="airflow", Key=f"dags/{name}.py")' >/dev/null 2>&1 \
    || fail "could not delete the DAGs from s3://airflow/dags"
  odctl down airflow >/dev/null 2>&1 || fail "could not stop airflow after the alert checks"

  # The budget sample is not provisioned. Grafana reads the alerting folder when it
  # starts, so the guide copies the file in and restarts telemetry.
  cp "$SNIPPETS/telemetry/token_budget.yaml" token_budget.yaml
  run_snippet telemetry/commands.sh add-rule >/dev/null 2>&1 \
    || { rm -f token_budget.yaml; fail "the guide's copy and restart commands failed"; }
  rm -f token_budget.yaml
  retry 30 5 http_ok "http://127.0.0.1:3004/api/health" || fail "grafana never answered after the restart"
  retry 12 5 snippet_says telemetry/commands.sh alert-rules -F 'Model call tokens over budget' \
    || fail "grafana's API does not list the budget sample after the restart"
  rm -f .odctl/grafana/alerting/token_budget.yaml
  pass "grafana listed the budget sample copied into the alerting folder"
}

# Marquez: the namespaces endpoint answers on an empty database, so it proves
# only that the service started. Lineage is the product, so post a real
# OpenLineage event and read the dataset back out.
smoke_lineage() {
  retry 60 5 http_ok "http://127.0.0.1:5002/api/v1/namespaces" || fail "no HTTP response from :5002"
  run_snippet lineage/commands.sh send >/dev/null 2>&1 || fail "could not post the OpenLineage events"
  pass "posted START and COMPLETE OpenLineage events"

  # Marquez writes the job, run and dataset from those events. Reading them
  # back proves it persisted them rather than accepting and dropping.
  retry 12 5 lineage_read_back || fail "the job or the dataset never read back from Marquez"
  pass "dataset and job both read back from Marquez"
  assert_metrics http://marquez-api:5000/metrics

  smoke_lineage_airflow
  smoke_lineage_spark
  smoke_lineage_feast
}

lineage_read_back() {
  local out
  out=$(run_snippet lineage/commands.sh read 2>/dev/null)
  grep -q '"name":"demo-job"' <<<"$out" && grep -q '"name":"demo-dataset"' <<<"$out"
}

# Run one of the guide's read-back sections and check that its output holds every
# string given: lineage_says airflow-read 'a.b' "['x']". A sender reports to Marquez
# after its own run ends, so the callers retry this.
lineage_says() {
  local section="$1" out want
  shift
  out=$(run_snippet "lineage/commands.sh" "$section" 2>/dev/null) || return 1
  for want in "$@"; do grep -qF -- "$want" <<<"$out" || return 1; done
}

# The lineage guide's Airflow section. Compose reads a shell variable before .env,
# and odctl runs docker compose with its own environment, so setting the key in this
# shell has the effect of the guide's .env line without editing the workspace.
smoke_lineage_airflow() {
  AIRFLOW_OPENLINEAGE_TRANSPORT='{"type": "http", "url": "http://marquez-api:5000"}' \
    odctl up airflow >/dev/null 2>&1 || fail "could not start airflow with the OpenLineage transport"
  retry 60 5 http_ok "http://127.0.0.1:8085/api/v2/monitor/health" || fail "airflow never answered on :8085"
  docker exec airflow printenv AIRFLOW__OPENLINEAGE__TRANSPORT | grep -qF '"url": "http://marquez-api:5000"' \
    || fail "the transport set in the shell did not reach the Airflow container"

  # An earlier run leaves the connection in Airflow's database, and add refuses a duplicate.
  docker exec airflow airflow connections delete odctl_postgres >/dev/null 2>&1 || true
  (cd "$SNIPPETS/lineage" && run_snippet lineage/commands.sh airflow-connection >/dev/null 2>&1) \
    || fail "could not add the odctl_postgres connection"
  (cd "$SNIPPETS/lineage" && run_snippet lineage/commands.sh airflow-upload >/dev/null 2>&1) \
    || fail "could not upload the lineage DAG to s3://airflow/dags"
  retry 30 10 bash -c \
    "docker exec airflow airflow dags list 2>/dev/null | grep -q lineage_orders" \
    || fail "the S3 DAG bundle never delivered the lineage DAG, or it was never parsed"
  run_snippet lineage/commands.sh airflow-run >/dev/null 2>&1 \
    || fail "the guide's list, unpause and trigger commands failed for the lineage DAG"

  local state=""
  for _ in $(seq 1 30); do
    state=$(docker exec airflow airflow dags list-runs lineage_orders -o plain 2>/dev/null \
      | grep -E "^lineage_orders" | head -1 | tr -s ' ' | cut -d' ' -f3)
    case "$state" in success|failed) break ;; esac
    sleep 10
  done
  [ "$state" = "success" ] || fail "the lineage DAG run finished in state ${state:-none}, not success"

  retry 24 5 lineage_says airflow-read \
    "lineage_orders.build_daily_orders ['odctl.dev.raw_orders'] ['odctl.dev.daily_orders']" \
    || { run_snippet lineage/commands.sh airflow-read 2>&1 | tail -10; fail "Marquez has no job for the lineage DAG's task with its input and output tables"; }
  pass "Airflow reported the lineage DAG's job, its input table and its output table to Marquez"

  docker exec airflow python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="airflow", Key="dags/lineage_orders.py")' >/dev/null 2>&1 \
    || fail "could not delete the lineage DAG from s3://airflow/dags"
  odctl down airflow >/dev/null 2>&1 || fail "could not stop airflow after the lineage check"
}

# Spark section: a job that writes two Iceberg tables, with the listener set.
smoke_lineage_spark() {
  odctl up spark-lite >/dev/null 2>&1 || fail "could not start spark-lite for the lineage check"
  retry 30 5 http_ok "http://127.0.0.1:9080" || fail "Spark master never answered on :9080"
  (cd "$SNIPPETS/lineage" && run_snippet lineage/commands.sh spark-submit >/dev/null 2>&1) \
    || fail "the Spark job with the OpenLineage listener failed"
  retry 24 5 lineage_says spark-read \
    "spark_orders.append_data.iceberg_demo_daily_orders ['demo/raw_orders'] ['demo/daily_orders']" \
    || { run_snippet lineage/commands.sh spark-read 2>&1 | tail -10; fail "Marquez has no job for the Spark job with its input and output tables"; }
  pass "Spark reported the job's input table and output table to Marquez"
  odctl down spark-lite >/dev/null 2>&1 || fail "could not stop spark-lite after the lineage check"
}

# Feast section: feast apply from the airflow container, which has the extra.
# The registry is PostgreSQL's feast database, so only airflow has to run.
smoke_lineage_feast() {
  odctl up airflow >/dev/null 2>&1 || fail "could not start airflow for the Feast lineage check"
  retry 60 5 http_ok "http://127.0.0.1:8085/api/v2/monitor/health" || fail "airflow never answered on :8085"
  local work="${TMPDIR:-/tmp}/odctl-lineage-feast-smoke"
  rm -rf "$work"; mkdir -p "$work/lineage_repo" "$work/feature_repo"
  cp "$SNIPPETS/lineage/lineage_repo/feature_store.yaml" "$work/lineage_repo/"
  cp "$SNIPPETS/feast-iceberg/feature_repo/definitions.py" "$work/feature_repo/"
  (cd "$work" && run_snippet lineage/commands.sh feast-apply >/dev/null 2>&1) \
    || { rm -rf "$work"; fail "feast apply with the openlineage block failed in the airflow container"; }
  rm -rf "$work"
  retry 24 5 lineage_says feast-read \
    "feast_feature_views_lineage_demo ['driver', '.demo.driver_stats'] ['driver_stats']" \
    || { run_snippet lineage/commands.sh feast-read 2>&1 | tail -10; fail "Marquez has no job for the Feast feature views"; }
  pass "feast apply reported the feature views' job, its entity and source, and the feature view to Marquez"
  odctl down airflow >/dev/null 2>&1 || fail "could not stop airflow after the Feast lineage check"
}

# Fluss: both containers ran while the cluster did nothing at all. The
# coordinator pointed at a ZooKeeper hostname that did not exist, then at a
# ClickHouse Keeper that rejects opcode 19 and dropped the session every eight
# seconds. Neither port was ever open. Assert the cluster formed, not that the
# processes are alive.
smoke_fluss() {
  for c in fluss-zookeeper fluss-coordinator fluss-tablet-1; do
    local state
    state=$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null) || fail "$c does not exist"
    [ "$state" = "running" ] || fail "$c is $state, not running"
  done
  pass "zookeeper, coordinator and tablet server all running"

  # bind.listeners binds the container hostname, so localhost is refused here.
  for c in fluss-coordinator fluss-tablet-1; do
    retry 24 5 docker exec "$c" bash -c "timeout 3 bash -c '</dev/tcp/$c/9123'" \
      || fail "$c is not accepting connections on 9123"
  done
  pass "coordinator and tablet server both accept client connections"

  # The registrations live in ZooKeeper, so this proves the cluster formed
  # rather than that two processes opened a socket. Retried, because a port
  # opens before the server has written its node.
  retry 24 5 bash -c \
    "docker exec fluss-zookeeper zkCli.sh -server localhost:2181 ls /fluss/tabletservers/ids 2>/dev/null | grep -q '\[0'" \
    || fail "no tablet server registered in ZooKeeper"
  pass "tablet server 0 registered in ZooKeeper"

  retry 24 5 bash -c \
    "docker exec fluss-zookeeper zkCli.sh -server localhost:2181 get /fluss/coordinators/active 2>/dev/null | grep -q fluss-coordinator:9123" \
    || fail "no active coordinator registered in ZooKeeper"
  pass "coordinator registered itself as the active leader"
  local out
  out=$(run_snippet fluss/commands.sh registrations 2>/dev/null)
  { grep -q '\[0' <<<"$out" && grep -q fluss-coordinator:9123 <<<"$out"; } \
    || { echo "$out"; fail "the guide's ZooKeeper commands did not show the registrations"; }
  assert_metrics http://fluss-coordinator:9249/metrics http://fluss-tablet-1:9249/metrics

  # The Flink client jar comes from the deps image and must match the server
  # version, so write and read a table through it, with the guide's SQL.
  odctl up flink-lite >/dev/null 2>&1 || fail "could not start flink-lite for the Fluss client check"
  retry 40 5 http_ok "http://127.0.0.1:8082/config" || fail "JobManager REST never answered"
  out=$(snippet fluss/steps.sql table | docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh 2>&1)
  local got
  got=$(grep -cE '^\| +[123] \| +[abc] +\|$' <<<"$out")
  [ "$got" -eq 3 ] || { echo "$out" | tail -30; fail "Flink read $got of 3 rows from a Fluss table"; }
  pass "Flink wrote 3 rows to a Fluss table and read them back"
}

# OpenMetadata: the version endpoint answers through every failure an
# upgrade could cause. The ingestion container runs its own Airflow 3, whose
# health path moved to /api/v2/monitor/health, and a stale image or a failed
# migration both leave a server that still reports a version. Drive the whole
# path: migrate, login, a real ingestion, then the 2.0 features the upgrade was
# for.
smoke_metadata() {
  retry 90 5 http_ok "http://127.0.0.1:8585/api/v1/system/version" \
    || fail "no HTTP response from :8585"

  local migrate
  migrate=$(docker inspect -f '{{.State.ExitCode}}' openmetadata-migrate 2>/dev/null || echo NA)
  [ "$migrate" = "0" ] || fail "openmetadata-migrate exited $migrate, so the schema is not migrated"
  pass "schema migration completed"
  assert_metrics http://openmetadata-server:8586/prometheus

  # The principal domain odctl sets is odctl.io, not the upstream
  # default. A wrong domain fails with a misleading invalid password error.
  local token
  # om_step runs its last argument after the guide's step, where the variables are set.
  # shellcheck disable=SC2016
  token=$(om_step login 'echo "$TOKEN"' 2>/dev/null | tail -1)
  [ -n "$token" ] || fail "admin@odctl.io could not log in"
  pass "admin logged in and received a JWT"
  local auth="Authorization: Bearer $token"

  # The admins who are not bots are admin and user, and openmetadata-init changed
  # user's first password too. OpenMetadata 2.1 takes each AUTHORIZER_ADMIN_PRINCIPALS
  # entry whole as a name, so an entry such as admin:password would add an admin
  # of that name.
  local code admins
  admins=$(curl -fsS -H "$auth" 'http://127.0.0.1:8585/api/v1/users?isAdmin=true&isBot=false&limit=100' \
    | python3 -c 'import json,sys; print(" ".join(sorted(u["name"] for u in json.load(sys.stdin)["data"])))')
  [ "$admins" = "admin user" ] || fail "the admins who are not bots are '${admins:-none}', not admin and user"
  om_login user@odctl.io >/dev/null || fail "user@odctl.io could not log in with the password Passw0rd!"
  pass "admin and user are the only admins, and user logged in with the password Passw0rd!"

  # Airflow 3 moved this path. The old /health returns 404 with a message saying so.
  retry 60 5 http_ok "http://127.0.0.1:8087/api/v2/monitor/health" \
    || fail "ingestion Airflow never answered on 8087"
  docker exec openmetadata-server sh -c \
    'wget -q -O- http://openmetadata-ingestion:8080/api/v2/monitor/health' >/dev/null 2>&1 \
    || fail "the server cannot reach the ingestion container, so no pipeline can deploy"
  pass "ingestion Airflow healthy and reachable from the server"

  # AIRFLOW_ADMIN_USER and AIRFLOW_ADMIN_PASSWORD set this login. A new token
  # answers 201, and a wrong login 401.
  code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
    -d '{"username":"user","password":"password"}' http://127.0.0.1:8087/auth/token)
  [ "$code" = "201" ] || fail "the ingestion Airflow refused user / password (HTTP $code)"
  pass "ingestion Airflow accepted user / password"

  # openmetadata-init sets AutoPilot from METADATA_AUTOPILOT, false by default.
  retry 24 5 om_autopilot_is "$token" False \
    || fail "AutoPilot does not report active: false after the start"
  [ "$(docker inspect -f '{{.State.ExitCode}}' openmetadata-init)" = "0" ] \
    || fail "openmetadata-init did not exit with code 0"
  pass "AutoPilot reports active: false and openmetadata-init exited 0"

  # Added now and checked after the connector checks, which take longer than the
  # wait the off-case needs, so the wait costs no time of its own.
  om_add_service_like_the_ui "$token" demo_ui
  local ui_added=$SECONDS

  # A real ingestion, with the guide's steps. Postgres is already running, so it
  # is its own source.
  local svc
  # shellcheck disable=SC2016
  svc=$(TOKEN="$token" om_step service 'echo "$SVC"' 2>/dev/null | tail -1)
  [ -n "$svc" ] || fail "could not create a database service"

  local out pipe
  # shellcheck disable=SC2016
  out=$(TOKEN="$token" SVC="$svc" om_step pipeline 'echo; echo "$PIPE"' 2>/dev/null)
  pipe=$(tail -1 <<<"$out")
  [ -n "$pipe" ] || fail "could not create an ingestion pipeline"
  grep -q 'has been created' <<<"$out" || { echo "$out"; fail "the pipeline did not deploy a DAG into Airflow"; }
  pass "ingestion pipeline deployed a DAG"

  # Airflow's dag_processor has to parse the new file before it can be
  # triggered, so the guide's trigger can come too early. Trigger again here.
  if ! grep -q 'has been triggered' <<<"$out"; then
    om_trigger "$token" "$pipe" || fail "the pipeline never triggered"
  fi

  local state
  state=$(om_run_state "$token" om_step "")
  [ "$state" = "success" ] || fail "ingestion run finished in state ${state:-none}, not success"
  pass "ingestion run reached success"

  # Elasticsearch moved to 9.3.0 with this upgrade, so assert the catalogue is
  # searchable rather than merely populated. The guide's step starts indexing
  # and searches once; the index fills over the next minutes.
  TOKEN="$token" om_step search >/dev/null 2>&1 || fail "the guide's search step failed"
  local hits=0
  for _ in $(seq 1 60); do
    hits=$(curl -fsS --max-time 20 -H "$auth" \
      'http://127.0.0.1:8585/api/v1/search/query?q=*&index=table_search_index&size=1' 2>/dev/null \
      | python3 -c 'import json,sys; print(json.load(sys.stdin)["hits"]["total"]["value"])' 2>/dev/null || echo 0)
    [ "${hits:-0}" -gt 100 ] && break
    sleep 5
  done
  [ "${hits:-0}" -gt 100 ] || fail "only ${hits:-0} tables searchable in Elasticsearch"
  pass "$hits tables ingested and searchable through Elasticsearch"

  # 2.0 features the upgrade was for. A 1.13 server has neither.
  curl -fsS --max-time 15 -X POST "http://127.0.0.1:8585/mcp" -H "$auth" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"odctl-smoke","version":"1"}}}' \
    2>/dev/null | grep -q serverInfo || fail "the MCP server did not answer an initialize handshake"
  pass "MCP server completed an initialize handshake"

  for collection in contextCenter/pages contextCenter/memories; do
    curl -fsS --max-time 10 -H "$auth" \
      "http://127.0.0.1:8585/api/v1/$collection?limit=1" >/dev/null 2>&1 \
      || fail "2.0 API /v1/$collection does not answer"
  done
  pass "Context Center pages and memories both answer"

  smoke_metadata_domains "$token"
  smoke_metadata_users "$token"
  smoke_metadata_connector "$token"
  smoke_metadata_autopilot "$token" "$ui_added"

  TOKEN="$token" om_step remove >/dev/null 2>&1 || fail "the guide's remove step failed"
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "$auth" \
    http://127.0.0.1:8585/api/v1/services/databaseServices/name/demo_connector)
  [ "$code" = "404" ] || fail "the guide's remove step left the demo_connector service (HTTP $code)"
  retry 12 5 bash -c '! docker exec openmetadata-ingestion test -e /opt/airflow/connectors/demo_connector.py' \
    || fail "the ingestion container kept the connector after the remove step deleted it from S3"
  pass "the guide's remove step deleted both services, their pipelines and the uploaded connector"
}

# The Explore page's Domains filter lists the buckets of the search API's aggregation
# on domains.displayName.keyword. On 2.0.x the Context Center index had no domains
# mapping, so a domain with an article and a table showed twice, in two letter cases.
# This puts an article and a table in one domain and checks the filter has one entry.
# Usage: smoke_metadata_domains <token>
smoke_metadata_domains() {
  local auth="Authorization: Bearer $1" om=http://127.0.0.1:8585/api/v1 buckets="" _
  om_put() {
    curl -fsS -o /dev/null -X PUT -H "$auth" -H 'Content-Type: application/json' -d "$1" "$om/$2" \
      || fail "could not create $2 for the Domains filter check"
  }
  om_put '{"name":"SmokeDomain","displayName":"Smoke Domain","description":"Smoke test domain","domainType":"Aggregate"}' domains
  om_put '{"name":"smoke_article","pageType":"Article","page":{},"domains":["SmokeDomain"]}' contextCenter/pages
  om_put '{"name":"smoke_domain_svc","serviceType":"CustomDatabase","connection":{"config":{"type":"CustomDatabase","sourcePythonClass":"demo_connector.DemoSource"}}}' services/databaseServices
  om_put '{"name":"db","service":"smoke_domain_svc"}' databases
  om_put '{"name":"sch","database":"smoke_domain_svc.db"}' databaseSchemas
  om_put '{"name":"orders","databaseSchema":"smoke_domain_svc.db.sch","columns":[{"name":"id","dataType":"INT"}],"domains":["SmokeDomain"]}' tables
  # The buckets whose key is the domain in any letter case, once the table and the
  # article are both indexed: as "<key>:<count>" lines.
  for _ in $(seq 1 12); do
    buckets=$(curl -fsS -H "$auth" \
      "$om/search/aggregate?index=dataAsset&field=domains.displayName.keyword&value=.*&q=&deleted=false" 2>/dev/null \
      | python3 -c '
import json, sys
for agg in json.load(sys.stdin).get("aggregations", {}).values():
    for b in agg.get("buckets", []):
        if b["key"].lower() == "smoke domain":
            print(b["key"] + ":" + str(b["doc_count"]))' 2>/dev/null)
    [ "$(grep -c . <<<"$buckets")" -ge 2 ] && break
    [ "${buckets##*:}" -ge 2 ] 2>/dev/null && break
    sleep 5
  done
  curl -s -o /dev/null -X DELETE -H "$auth" "$om/contextCenter/pages/name/smoke_article?hardDelete=true"
  om_delete_service "$1" smoke_domain_svc
  curl -s -o /dev/null -X DELETE -H "$auth" "$om/domains/name/SmokeDomain?hardDelete=true&recursive=true"
  [ "$(grep -c . <<<"$buckets")" = "1" ] && [ "${buckets##*:}" -ge 2 ] 2>/dev/null \
    || fail "the Domains filter does not show Smoke Domain once for its table and article: ${buckets:-none}"
  pass "the Domains filter shows a domain once for its table and its Context Center article"
}

# Trigger an ingestion pipeline until the server accepts it: Airflow has to parse
# a new DAG file first. Usage: om_trigger <token> <pipeline id>
om_trigger() {
  local _
  for _ in $(seq 1 24); do
    if curl -fsS --max-time 90 -X POST -H "Authorization: Bearer $1" \
        "http://127.0.0.1:8585/api/v1/services/ingestionPipelines/trigger/$2" 2>/dev/null \
        | grep -q 'has been triggered'; then return 0; fi
    sleep 5
  done
  return 1
}

# The latest run of the pipeline a guide's status step reads, as "<run id> <state>",
# or nothing when there is no run yet. The step is the guide's own: om_step for
# demo_pg, om_connector_step for the custom connector.
# Usage: om_latest_run <token> <om_step|om_connector_step>
om_latest_run() {
  TOKEN="$1" "$2" status 2>/dev/null | python3 -c '
import json, sys
runs = json.load(sys.stdin).get("pipelineStatuses") or []
if runs:
    print(runs[0]["runId"], runs[0]["pipelineState"])' 2>/dev/null
}

# Wait for the first run whose id is not <previous run id> to finish, and print its
# state. Usage: om_run_state <token> <om_step|om_connector_step> <previous run id>
om_run_state() {
  local _ run state
  for _ in $(seq 1 30); do
    read -r run state < <(om_latest_run "$1" "$2")
    if [ -n "${run:-}" ] && [ "$run" != "$3" ]; then
      case "$state" in success|failed|partialSuccess) echo "$state"; return ;; esac
    fi
    sleep 10
  done
  echo ""
}

# Whether the guide's autopilot step prints <value>. Usage: om_autopilot_is <token> <True|False>
om_autopilot_is() {
  [ "$(TOKEN="$1" om_step autopilot 2>/dev/null | tail -1)" = "$2" ]
}

# Add a service the way the UI does: create it, then trigger AutoPilotApplication with
# the service's entityLink. Usage: om_add_service_like_the_ui <token> <service name>
om_add_service_like_the_ui() {
  local auth="Authorization: Bearer $1"
  curl -fsS -X PUT -H "$auth" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$2\",\"serviceType\":\"CustomDatabase\",\"connection\":{\"config\":{\"type\":\"CustomDatabase\",\"sourcePythonClass\":\"demo_connector.DemoSource\"}}}" \
    http://127.0.0.1:8585/api/v1/services/databaseServices >/dev/null || fail "could not create the $2 service"
  curl -fsS -X POST -H "$auth" -H 'Content-Type: application/json' \
    -d "{\"entityLink\":\"<#E::databaseService::$2>\"}" \
    http://127.0.0.1:8585/api/v1/apps/trigger/AutoPilotApplication >/dev/null \
    || fail "the server refused the AutoPilot trigger the UI sends"
}

# The number of agents a service has. Usage: om_agent_count <token> <service name>
om_agent_count() {
  curl -fsS -H "Authorization: Bearer $1" "http://127.0.0.1:8585/api/v1/services/ingestionPipelines?service=$2" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["paging"]["total"])'
}

om_delete_service() {
  curl -s -o /dev/null -X DELETE -H "Authorization: Bearer $1" \
    "http://127.0.0.1:8585/api/v1/services/databaseServices/name/$2?hardDelete=true&recursive=true"
}

# With AutoPilot off, a service added the way the UI adds one gets no agent. The
# check counts at least 60 seconds after the service was added, as long as the
# on-case below allows AutoPilot to create its agent.
# Usage: smoke_metadata_autopilot <token> <SECONDS when demo_ui was added>
smoke_metadata_autopilot() {
  local agents waited=$((SECONDS - $2))
  [ "$waited" -ge 60 ] || sleep $((60 - waited))
  agents=$(om_agent_count "$1" demo_ui)
  om_delete_service "$1" demo_ui
  [ "$agents" = "0" ] || fail "a service added the way the UI adds one got $agents agents with AutoPilot off"
  pass "a service added the way the UI adds one, with its AutoPilot trigger, got no agent"
}

# Log in as a user with the password Passw0rd! and print its JWT.
# Usage: om_login <email>
om_login() {
  local password
  password=$(printf '%s' 'Passw0rd!' | base64)
  curl -fsS -H 'Content-Type: application/json' \
    -d "{\"email\":\"$1\",\"password\":\"$password\"}" \
    http://127.0.0.1:8585/api/v1/users/login \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])'
}

# Send a JSON patch that sets a table's description and print the HTTP code.
# Usage: om_set_description <token> <table id> <JSON patch>
om_set_description() {
  curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "Authorization: Bearer $1" \
    -H 'Content-Type: application/json-patch+json' -d "$3" \
    "http://127.0.0.1:8585/api/v1/tables/$2"
}

# steward and viewer are not admins. openmetadata-init gives steward DataSteward,
# which may edit a description, and viewer the read-only Viewer role. The guide's
# viewer step reads the first table of demo_pg's database omt and is refused an
# edit of it; steward edits the same table and puts its description back.
smoke_metadata_users() {
  local steward out id code original undo
  steward=$(om_login steward@odctl.io) || fail "steward@odctl.io could not log in with the password Passw0rd!"
  # shellcheck disable=SC2016 # om_step expands it after the guide's viewer step
  out=$(om_step viewer 'echo "$TABLE"' 2>/dev/null)
  id=$(tail -1 <<<"$out")
  [ -n "$id" ] || fail "viewer@odctl.io could not log in or read a table of demo_pg.omt"
  code=$(head -1 <<<"$out")
  [ "$code" = "403" ] || fail "the viewer's edit of a description answered HTTP $code, not 403"
  pass "viewer@odctl.io read a table and was refused an edit of its description"

  original=$(curl -fsS -H "Authorization: Bearer $1" "http://127.0.0.1:8585/api/v1/tables/$id" \
    | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("description")))') \
    || fail "could not read the description of table $id"
  code=$(om_set_description "$steward" "$id" '[{"op":"add","path":"/description","value":"Edited by the steward"}]')
  [ "$code" = "200" ] || fail "steward could not edit the description of table $id (HTTP $code)"
  if [ "$original" = "null" ]; then
    undo='[{"op":"remove","path":"/description"}]'
  else
    undo="[{\"op\":\"add\",\"path\":\"/description\",\"value\":$original}]"
  fi
  code=$(om_set_description "$steward" "$id" "$undo")
  [ "$code" = "200" ] || fail "steward could not put back the description of table $id (HTTP $code)"
  pass "steward@odctl.io edited a table's description and put it back"
}

# The same two calls with AutoPilot on create at least one agent. It proves
# METADATA_AUTOPILOT=true works and that the off-case above could have failed.
smoke_metadata_autopilot_on() {
  local agents=0 _
  om_add_service_like_the_ui "$1" demo_ui_on
  for _ in $(seq 1 12); do
    agents=$(om_agent_count "$1" demo_ui_on)
    [ "${agents:-0}" -ge 1 ] && break
    sleep 5
  done
  om_delete_service "$1" demo_ui_on
  [ "${agents:-0}" -ge 1 ] || fail "a service added the way the UI adds one got no agent with AutoPilot on"
  pass "with METADATA_AUTOPILOT true, a service added the way the UI adds one got $agents agent(s)"
}

# The How It Works example turns AutoPilot on and recreates metadata. While it is on,
# check the UI's calls create an agent, then put the key back and check it is off.
how_it_works_autopilot() {
  local out
  out=$(run_snippet how-it-works/commands.sh metadata-autopilot 2>&1) || { echo "$out" | tail -20; fail "the metadata-autopilot example failed"; }
  grep -qE -- 'AutoPilot active: true' <<<"$out" || { echo "$out" | tail -20; fail "the metadata-autopilot example printed no 'AutoPilot active: true'"; }
  pass "How It Works' metadata-autopilot example printed 'AutoPilot active: true'"
  smoke_metadata_autopilot_on "$(om_token)"
  mv .odctl/.env.bak .odctl/.env || fail "the metadata-autopilot example left no .env.bak"
  odctl recreate metadata >/dev/null 2>&1 || fail "could not recreate metadata after the metadata-autopilot example"
  retry 24 5 om_autopilot_is "$(om_token)" False \
    || fail "AutoPilot is not off again after the key was put back"
  pass "AutoPilot is off again after the key was put back"
}

# How It Works raises the running ingestion container's memory with docker update.
# A recreate puts back the limit of the compose file.
how_it_works_ingestion_memory() {
  local out
  out=$(run_snippet how-it-works/commands.sh ingestion-memory 2>&1) || { echo "$out"; fail "the ingestion-memory example failed"; }
  [ "$(tail -1 <<<"$out")" = "3221225472" ] || { echo "$out"; fail "the ingestion-memory example did not print 3221225472"; }
  pass "How It Works' ingestion-memory example raised openmetadata-ingestion to 3221225472 bytes"
  odctl recreate metadata >/dev/null 2>&1 || fail "could not recreate metadata after the ingestion-memory example"
  [ "$(docker inspect openmetadata-ingestion --format '{{.HostConfig.Memory}}')" = "1572864000" ] \
    || fail "odctl recreate metadata did not put back the ingestion container's limit of 1500m"
  pass "odctl recreate metadata put back the ingestion container's limit of 1500m"
}

# Run a connector section until its output has <text>. Usage: om_connector_says <section> <text>
om_connector_says() {
  om_connector_step "$1" 2>/dev/null | grep -qF "$2"
}

# The guide's custom connector steps, run from the folder that holds the file, as
# the guide tells the reader. Usage: om_connector_step <section> [extra commands]
om_connector_step() {
  local code
  code=$(snippet openmetadata/connector/commands.sh "$1")
  (cd "$CONNECTOR_DIR" && bash -o pipefail -c 'AUTH="Authorization: Bearer ${TOKEN:-}"
'"$code"'
'"${2:-}")
}

# A custom connector uploaded to s3://openmetadata/connectors is importable in the
# ingestion container, and a service and an agent made through the API run it.
# Then a changed connector is used by the next run with no restart, which is why
# nothing here restarts the container: its start time must not move.
smoke_metadata_connector() {
  local token="$1" auth="Authorization: Bearer $1" started svc pipe out run state agents
  CONNECTOR_DIR=$(mktemp -d)
  cp "$SNIPPETS/openmetadata/connector/demo_connector.py" "$CONNECTOR_DIR/"
  started=$(docker inspect -f '{{.State.StartedAt}}' openmetadata-ingestion)

  om_connector_step upload >/dev/null 2>&1 || fail "could not upload the connector to s3://openmetadata/connectors"
  retry 12 5 om_connector_says copied demo_connector.py \
    || fail "the ingestion container never copied the connector from S3"
  pass "the connector reached /opt/airflow/connectors in the ingestion container"

  # om_connector_step runs its last argument after the guide's step, where the variables are set.
  # shellcheck disable=SC2016
  svc=$(TOKEN="$token" om_connector_step service 'echo "$SVC"' 2>/dev/null | tail -1)
  [ -n "$svc" ] || fail "could not create the CustomDatabase service through the API"
  # shellcheck disable=SC2016
  out=$(TOKEN="$token" SVC="$svc" om_connector_step agent 'echo; echo "$PIPE"' 2>/dev/null)
  pipe=$(tail -1 <<<"$out")
  [ -n "$pipe" ] || fail "could not create the custom connector's agent"
  grep -q 'has been created' <<<"$out" || { echo "$out"; fail "the custom connector's agent did not deploy a DAG"; }
  grep -q 'has been triggered' <<<"$out" || om_trigger "$token" "$pipe" || fail "the custom connector's agent never triggered"
  state=$(om_run_state "$token" om_connector_step "")
  [ "$state" = "success" ] || fail "the custom connector's run finished in state ${state:-none}, not success"
  out=$(TOKEN="$token" om_connector_step table 2>/dev/null)
  { grep -q '"fullyQualifiedName":"demo_connector.demo_db.public.orders"' <<<"$out" \
    && grep -q '"name":"id"' <<<"$out" && grep -q '"name":"amount"' <<<"$out"; } \
    || fail "the custom connector's table orders, with its columns id and amount, is not in the catalogue"
  pass "the custom connector's agent ran and its table orders is in the catalogue"

  # A service made through the API starts no AutoPilot agents. The UI does.
  agents=$(curl -fsS -H "$auth" "http://127.0.0.1:8585/api/v1/services/ingestionPipelines?service=demo_connector" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["paging"]["total"])')
  [ "$agents" = "1" ] || fail "the demo_connector service has $agents agents, not only its own"
  pass "the demo_connector service has only its own agent"

  # Change the connector, upload it again and trigger the same agent.
  read -r run _ < <(om_latest_run "$token" om_connector_step)
  om_connector_step change >/dev/null 2>&1 || fail "could not change the connector"
  om_connector_step upload >/dev/null 2>&1 || fail "could not upload the changed connector"
  retry 12 5 om_connector_says copied-change 1 \
    || fail "the ingestion container never copied the changed connector"
  TOKEN="$token" PIPE="$pipe" om_connector_step retrigger 2>/dev/null | grep -q 'has been triggered' \
    || fail "the custom connector's agent did not trigger again"
  state=$(om_run_state "$token" om_connector_step "$run")
  [ "$state" = "success" ] || fail "the second run finished in state ${state:-none}, not success"
  TOKEN="$token" om_connector_step changed-table 2>/dev/null \
    | grep -q '"name":"orders_v2"' || fail "the changed connector's table orders_v2 is not in the catalogue"
  [ "$(docker inspect -f '{{.State.StartedAt}}' openmetadata-ingestion)" = "$started" ] \
    || fail "the ingestion container restarted while the connector changed"
  pass "the changed connector was used by the next run, with no restart"
  rm -rf "$CONNECTOR_DIR"
}

# The guide's runnable example needs demo_connector.py in the folder it runs in.
smoke_metadata_example() {
  local out
  cp "$SNIPPETS/openmetadata/connector/demo_connector.py" .
  out=$(bash "$SNIPPETS/openmetadata/example.sh" 2>&1) || { rm -f demo_connector.py; echo "$out" | tail -20; fail "the openmetadata example failed"; }
  rm -f demo_connector.py
  local want
  for want in 'autopilot active: False' 'demo_pg ingestion: success' 'demo_connector ingestion: success' \
      '^custom table: orders$' 'removed demo_pg and demo_connector'; do
    grep -qE -- "$want" <<<"$out" || { echo "$out" | tail -20; fail "the openmetadata example printed no '$want'"; }
  done
  pass "the openmetadata guide's runnable example ran both services and printed its results"
}

# An admin token, from the guide's login step.
om_token() {
  # shellcheck disable=SC2016 # om_step expands it after the guide's login step
  om_step login 'echo "$TOKEN"' 2>/dev/null | tail -1
}

# The MCP server is on with no compose change: the guide's tools/list returns
# OpenMetadata's tools. Usage: smoke_metadata_mcp <token>
smoke_metadata_mcp() {
  local out
  out=$(TOKEN="$1" om_step mcp-tools 2>&1) || { echo "$out" | tail -20; fail "the guide's MCP tools/list failed"; }
  { grep -qx search_metadata <<<"$out" && grep -qx get_entity_lineage <<<"$out"; } \
    || { echo "$out" | tail -20; fail "the MCP server did not list search_metadata and get_entity_lineage"; }
  pass "the MCP server listed $(wc -l <<<"$out" | tr -d ' ') tools with the API token"
}

# Whether the guide's lineage-read step prints <want>. Usage: om_lineage_upstream_is <token> <want>
om_lineage_upstream_is() {
  [ "$(TOKEN="$1" om_step lineage-read 2>/dev/null | tail -1)" = "$2" ]
}

# Airflow sends its lineage to OpenMetadata over OpenLineage, with the ingestion
# bot's token, once the odctl database is catalogued. The guide's steps: catalogue
# odctl, read the bot token, start airflow with the transport, run the lineage
# guide's DAG, and read raw_orders upstream of daily_orders.
smoke_metadata_lineage() {
  local token out svc pipe bot state="" _
  # As in smoke_metadata, the API answers before the login is tried.
  retry 90 5 http_ok "http://127.0.0.1:8585/api/v1/system/version" \
    || fail "no HTTP response from :8585"
  token=$(om_token)
  [ -n "$token" ] || fail "admin@odctl.io could not log in"
  run_snippet openmetadata/commands.sh lineage-tables >/dev/null 2>&1 \
    || fail "could not create the DAG's two tables before the catalogue"
  # shellcheck disable=SC2016 # om_step expands them after the guide's step
  out=$(TOKEN="$token" om_step lineage-service 'echo; echo "$PIPE"' 2>/dev/null)
  pipe=$(tail -1 <<<"$out")
  [ -n "$pipe" ] || { echo "$out" | tail -20; fail "could not create the odctl_pg service and its agent"; }
  grep -q 'has been triggered' <<<"$out" || om_trigger "$token" "$pipe" || fail "the odctl_pg agent never triggered"
  for _ in $(seq 1 30); do
    state=$(curl -fsS -H "Authorization: Bearer $token" \
      "http://127.0.0.1:8585/api/v1/services/ingestionPipelines/name/odctl_pg.odctl_pg_metadata?fields=pipelineStatuses" 2>/dev/null \
      | python3 -c 'import json,sys; print((json.load(sys.stdin).get("pipelineStatuses") or [{}])[0].get("pipelineState", ""))' 2>/dev/null)
    case "$state" in success|failed|partialSuccess) break ;; esac
    sleep 10
  done
  [ "$state" = "success" ] || fail "the odctl_pg ingestion finished in state ${state:-none}, not success"
  pass "the odctl database is catalogued as odctl_pg"

  # shellcheck disable=SC2016
  bot=$(TOKEN="$token" om_step lineage-token 'echo "$BOT_TOKEN"' 2>/dev/null | tail -1)
  [ -n "$bot" ] || fail "could not read the ingestion bot's token"
  # The transport in the shell, as smoke_lineage_airflow does, rather than in .env.
  AIRFLOW_OPENLINEAGE_TRANSPORT="{\"type\": \"transform\", \"transformer_class\": \"odctl_openlineage.UtcEventTime\", \"transport\": {\"type\": \"http\", \"url\": \"http://openmetadata-server:8585\", \"endpoint\": \"api/v1/openlineage/lineage\", \"auth\": {\"type\": \"api_key\", \"apiKey\": \"$bot\"}}}" \
    odctl up airflow >/dev/null 2>&1 || fail "could not start airflow with the OpenMetadata transport"
  retry 60 5 http_ok "http://127.0.0.1:8085/api/v2/monitor/health" || fail "airflow never answered on :8085"
  docker exec airflow airflow connections delete odctl_postgres >/dev/null 2>&1 || true
  (cd "$SNIPPETS/lineage" && run_snippet lineage/commands.sh airflow-connection >/dev/null 2>&1) \
    || fail "could not add the odctl_postgres connection"
  (cd "$SNIPPETS/lineage" && run_snippet lineage/commands.sh airflow-upload >/dev/null 2>&1) \
    || fail "could not upload the lineage DAG to s3://airflow/dags"
  retry 30 10 bash -c "docker exec airflow airflow dags list 2>/dev/null | grep -q lineage_orders" \
    || fail "Airflow never listed the lineage DAG"
  run_snippet lineage/commands.sh airflow-run >/dev/null 2>&1 || fail "could not unpause and trigger the lineage DAG"
  state=""
  for _ in $(seq 1 30); do
    state=$(docker exec airflow airflow dags list-runs lineage_orders -o plain 2>/dev/null \
      | grep -E "^lineage_orders" | head -1 | tr -s ' ' | cut -d' ' -f3)
    case "$state" in success|failed) break ;; esac
    sleep 10
  done
  [ "$state" = "success" ] || fail "the lineage DAG run finished in state ${state:-none}, not success"

  retry 24 5 om_lineage_upstream_is "$token" "['odctl_pg.odctl.dev.raw_orders']" \
    || { TOKEN="$token" om_step lineage-read 2>&1 | tail -10; fail "OpenMetadata has no lineage from raw_orders to daily_orders"; }
  pass "Airflow's lineage reached OpenMetadata: raw_orders is upstream of daily_orders"

  docker exec airflow python -c '
import boto3
boto3.client("s3", endpoint_url="http://seaweed:8333").delete_object(
    Bucket="airflow", Key="dags/lineage_orders.py")' >/dev/null 2>&1 || true
  om_delete_service "$token" odctl_pg
}

# The OpenMetadata guide's steps share shell variables: login sets TOKEN, the
# service step sets SVC from AUTH, and so on. Run one section with the
# variables earlier steps set, passed in the environment, then any extra
# commands, such as echoing the variable the section set.
om_step() {
  local code
  code=$(snippet openmetadata/commands.sh "$1")
  bash -o pipefail -c 'AUTH="Authorization: Bearer ${TOKEN:-}"
'"$code"'
'"${2:-}"
}

# Feast keeps no feature values of its own, so liveness proves nothing here.
# This builds a real Iceberg table through the catalog, registers a feature view
# over it, takes a point-in-time join, materializes to Valkey and reads it back.
# It also retrieves the nearest rows from a second repository on PostgreSQL with
# pgvector. A failure in any of those is a broken profile even when both
# containers are up.
smoke_feast() {
  retry 60 5 http_ok "http://127.0.0.1:8890/api/v1/projects" || fail "no HTTP response from the feast UI on :8890"
  pass "feast UI answering, registry reachable"
  retry 30 5 http_ok "http://127.0.0.1:6566/health" || fail "no HTTP response from the feast online server on :6566"
  pass "feast online server answering"
  assert_metrics http://feast-serve:8000/metrics

  local work="${TMPDIR:-/tmp}/odctl-feast-smoke"
  rm -rf "$work"; mkdir -p "$work/feature_repo"

  # The guide's client steps run their offline half in the caller's environment,
  # so the client gets the same extras the guide installs.
  uv venv --python 3.12 "$work/.venv" >/dev/null 2>&1 || fail "could not create a venv for the feast client"
  VIRTUAL_ENV="$work/.venv" uv pip install -q \
    "feast[duckdb,iceberg,redis,postgres]==$(feast_version)" "pyarrow" "mcp>=1.24,<2" >/dev/null 2>&1 \
    || fail "could not install the feast and mcp clients"

  # Repository from the guide, whose source passes warehouse="" so that PyIceberg
  # takes the warehouse from PYICEBERG_CATALOG__ODCTL__WAREHOUSE.
  cp "$SNIPPETS/feast-iceberg/feature_repo/"* "$work/feature_repo/"
  # Its own project, so that the guide's Runnable Example can still register demo.
  # No feast teardown: it deletes every project in the registry, and it leaves each
  # view's row in feature_view_version_history, so the next apply of that view fails
  # on its key. feast delete removes one view and its online values, and the view applies again.
  sed 's/^project: demo$/project: smoke/' "$work/feature_repo/feature_store.yaml" \
    > "$work/feature_store.yaml" && mv "$work/feature_store.yaml" "$work/feature_repo/feature_store.yaml"

  cat > "$work/check.py" <<'PYCHECK'
import datetime, sys, pandas as pd
from feast import FeatureStore
fs = FeatureStore(repo_path="feature_repo")
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
hist = fs.get_historical_features(
    entity_df=pd.DataFrame({"driver_id": [1001, 1002], "event_timestamp": [now] * 2}),
    features=["driver_stats:conv_rate"],
).to_df().sort_values("driver_id")
if list(hist["conv_rate"].round(2)) != [0.5, 0.75]:
    sys.exit(f"point-in-time join returned {list(hist['conv_rate'])}")
print("offline ok")
PYCHECK

  cat > "$work/online.py" <<'PYONLINE'
import sys
from feast import FeatureStore
fs = FeatureStore(repo_path="feature_repo")
r = fs.get_online_features(
    features=["driver_stats:conv_rate"],
    entity_rows=[{"driver_id": 1001}, {"driver_id": 1002}],
).to_dict()
got = [round(v, 2) for v in r["conv_rate"]]
if got != [0.5, 0.75]:
    sys.exit(f"online read returned {got}")
print("online ok")
PYONLINE

  # Catalog settings from the guide, exported as the guide does.
  eval "$(snippet feast-iceberg/commands.sh catalog-env)"
  snippet feast-iceberg/steps.py create-table > "$work/build.py"

  local py="$work/.venv/bin/python"
  local feast_bin="$work/.venv/bin/feast"
  local log="$work/step.log"

  # Output goes to a file rather than /dev/null: a swallowed stderr here turns
  # a one-line cause into an afternoon, so a failure prints what actually broke.
  run_step() {
    local what="$1"; shift
    if ! (cd "$work" && "$@") >"$log" 2>&1; then
      echo "---- $what ----"
      tail -25 "$log"
      fail "$what"
    fi
  }

  # A table left by the Runnable Example or by a reader would make the guide's create step fail.
  local code
  code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X DELETE "http://127.0.0.1:8181/v1/namespaces/demo/tables/driver_stats?purgeRequested=true")
  case "$code" in 204|404) ;; *) fail "could not delete demo.driver_stats before the guide's create step (HTTP $code)";; esac
  run_step "could not create the Iceberg table through the catalog" "$py" build.py
  pass "Iceberg table created through the REST catalog on SeaweedFS"

  # Delete the view, so that materialise starts again and the check reads this run's values.
  (cd "$work" && "$feast_bin" -c feature_repo delete driver_stats) >/dev/null 2>&1 || true
  run_step "feast apply or materialize failed" \
    env PATH="$work/.venv/bin:$PATH" bash -e -o pipefail -c "$(snippet feast-iceberg/commands.sh apply-materialize)"
  pass "feast apply registered the feature view, and materialize wrote to valkey"

  run_step "the point-in-time join returned the wrong values" "$py" check.py
  pass "get_historical_features read Iceberg through DuckDB"

  run_step "the online read from valkey returned the wrong values" "$py" online.py
  pass "get_online_features read the materialised values from valkey"

  # The guide's Trino offline store over the same table, in its own project, as
  # the guide's second repository has.
  odctl up trino >/dev/null 2>&1 || fail "could not start trino for the Feast Trino read"
  # odctl up returns while Trino is still initializing, and a query then fails.
  retry 40 5 http_ok "http://127.0.0.1:8080/v1/info" || fail "Trino never answered for the Feast Trino read"
  retry 24 5 catalogs_loaded || fail "Trino did not load its catalogs for the Feast Trino read"
  VIRTUAL_ENV="$work/.venv" uv pip install -q "feast[trino]==$(feast_version)" >/dev/null 2>&1 \
    || fail "could not install feast's trino extra"
  cp -r "$SNIPPETS/feast-iceberg/trino_repo" "$work/"
  sed 's/^project: demo_trino$/project: trino_smoke/' "$work/trino_repo/feature_store.yaml" \
    > "$work/feature_store.yaml" && mv "$work/feature_store.yaml" "$work/trino_repo/feature_store.yaml"
  snippet feast-iceberg/steps.py trino-read > "$work/read_trino.py"
  run_step "feast apply failed on the Trino repository" \
    env PATH="$work/.venv/bin:$PATH" bash -e -o pipefail -c "$(snippet feast-iceberg/commands.sh trino-apply)"
  local trino_read
  trino_read=$(cd "$work" && "$py" read_trino.py 2>"$log" | tail -1) \
    || { tail -25 "$log"; fail "the read through the Trino offline store failed"; }
  [ "$trino_read" = "{'driver_id': [1001, 1002], 'conv_rate': [0.5, 0.75]}" ] \
    || fail "the read through the Trino offline store returned $trino_read"
  pass "get_historical_features read Iceberg through Trino, with the DuckDB read's values"

  # Vector retrieval, from the vector page: a second repository, with
  # PostgreSQL and pgvector as its online store. Its own project, because the
  # Runnable Example registers vector_demo afterwards.
  mkdir -p "$work/vector_repo"
  cp "$SNIPPETS/feast-vector-retrieval/vector_repo/"* "$work/vector_repo/"
  sed 's/^project: vector_demo$/project: vector_smoke/' "$work/vector_repo/feature_store.yaml" \
    > "$work/feature_store.yaml" && mv "$work/feature_store.yaml" "$work/vector_repo/feature_store.yaml"
  snippet feast-vector-retrieval/steps.py write > "$work/vector_write.py"
  snippet feast-vector-retrieval/steps.py retrieve > "$work/vector_retrieve.py"
  run_step "feast apply failed on the vector repository" \
    env PATH="$work/.venv/bin:$PATH" bash -o pipefail -c "$(snippet feast-vector-retrieval/commands.sh apply)"
  run_step "writing the documents to the PostgreSQL online store failed" "$py" vector_write.py
  local nearest
  nearest=$(cd "$work" && "$py" vector_retrieve.py 2>"$log") \
    || { tail -25 "$log"; fail "retrieve_online_documents_v2 failed"; }
  [ "$nearest" = "['Feast', 'Iceberg']" ] \
    || fail "retrieve_online_documents_v2 returned $nearest, not the two nearest documents"
  pass "retrieve_online_documents_v2 returned the nearest rows from pgvector"

  curl -fsS --max-time 10 -X DELETE \
    "http://127.0.0.1:8181/v1/namespaces/demo/tables/driver_stats?purgeRequested=true" >/dev/null 2>&1 || true
  curl -fsS --max-time 10 -X DELETE "http://127.0.0.1:8181/v1/namespaces/demo" >/dev/null 2>&1 || true
  # The venv stays: the guide's Runnable Example runs with it next, and the feast
  # case removes $work after that.
}

# The checks run after the guide's Runnable Example, so they reuse its push
# definitions in feast-serve; the HTTP push then stores a newer value than the
# example's Flink push. Read it back until the feature server's cached registry
# knows the feature view, then read it through the MCP endpoint.
smoke_feast_push_and_mcp() {
  local work="${TMPDIR:-/tmp}/odctl-feast-smoke"
  local out
  out=$(cd "$work" && run_snippet feast-iceberg/commands.sh push-http 2>&1) \
    || { echo "$out" | tail -20; fail "the HTTP push to /push failed"; }
  [ "$out" = "200" ] || { echo "$out" | tail -20; fail "the HTTP push to /push answered '$out', not 200"; }
  retry 24 5 snippet_says feast-iceberg/commands.sh push-read -F 0.699999988079071 \
    || fail "the value pushed over HTTP was not read back from /get-online-features"
  pass "a value pushed over HTTP was read back from the feature server"

  cp "$SNIPPETS/feast-iceberg/mcp_client.py" "$work/"
  out=$(cd "$work" && "$work/.venv/bin/python" mcp_client.py 2>&1) \
    || { echo "$out" | tail -20; fail "the MCP client failed"; }
  { grep -qx 'get_online_features_get_online_features_post' <<<"$out" \
    && grep -qx 'push_push_post' <<<"$out"; } \
    || { echo "$out" | tail -20; fail "the MCP endpoint did not list Feast's tools"; }
  grep -qxF '[0.699999988079071]' <<<"$out" \
    || { echo "$out" | tail -20; fail "the MCP tool did not return the pushed value"; }
  pass "an MCP client listed Feast's tools and read the pushed value"
}

# odctl's Feast image reads Iceberg inside feast-serve, so /materialize copies
# the guide's table into Valkey with no client on the host. It runs after the
# guide's Runnable Example, which leaves demo.driver_stats with its two rows.
smoke_feast_materialize() {
  local work="${TMPDIR:-/tmp}/odctl-feast-smoke" out
  out=$(cd "$work" && run_snippet feast-iceberg/commands.sh serve-apply 2>&1) \
    || { echo "$out" | tail -20; fail "feast apply of the Iceberg view inside feast-serve failed"; }
  # The server caches its registry for up to a minute after apply.
  retry 24 5 snippet_says feast-iceberg/commands.sh serve-materialize -Fx 200 \
    || fail "POST /materialize on feast-serve did not answer 200"
  out=$(run_snippet feast-iceberg/commands.sh serve-read 2>&1)
  python3 -c '
import json, sys
reply = json.loads(sys.argv[1])
names = reply["metadata"]["feature_names"]
got = [round(v, 2) for v in reply["results"][names.index("conv_rate")]["values"]]
sys.exit(0 if got == [0.5, 0.75] else f"read {got}")' "$out" \
    || { echo "$out" | tail -20; fail "the values materialised by feast-serve were not read back"; }
  pass "feast-serve materialised the Iceberg table into Valkey and served the values"
}

# feast-vector serves its own project on PostgreSQL with pgvector: apply the
# vector page's definitions inside it, write three documents over HTTP, search
# with a query vector, then search again through its MCP endpoint.
smoke_feast_vector_server() {
  local work="${TMPDIR:-/tmp}/odctl-feast-smoke" out titles
  retry 30 5 http_ok "http://127.0.0.1:6568/health" || fail "no HTTP response from feast-vector on :6568"
  pass "feast-vector answering"
  assert_metrics http://feast-vector:8000/metrics
  mkdir -p "$work/vector_repo"
  cp "$SNIPPETS/feast-vector-retrieval/vector_repo/definitions.py" "$work/vector_repo/"
  out=$(cd "$work" && run_snippet feast-vector-retrieval/commands.sh serve-apply 2>&1) \
    || { echo "$out" | tail -20; fail "feast apply inside feast-vector failed"; }
  retry 24 5 snippet_says feast-vector-retrieval/commands.sh serve-write -Fx 200 \
    || fail "POST /write-to-online-store on feast-vector did not answer 200"
  titles='import json, sys
reply = json.loads(sys.stdin.read())
names = reply["metadata"]["feature_names"]
print(reply["results"][names.index("title")]["values"])'
  for _ in $(seq 1 24); do
    out=$(run_snippet feast-vector-retrieval/commands.sh serve-search 2>&1)
    [ "$(python3 -c "$titles" <<<"$out" 2>/dev/null)" = "['Feast', 'Iceberg']" ] && break
    sleep 5
  done
  [ "$(python3 -c "$titles" <<<"$out" 2>/dev/null)" = "['Feast', 'Iceberg']" ] \
    || { echo "$out" | tail -20; fail "POST /search on feast-vector did not return the two nearest documents"; }
  pass "feast-vector returned the two nearest documents for a query vector"

  cp "$SNIPPETS/feast-vector-retrieval/mcp_client.py" "$work/vector_mcp_client.py"
  out=$(cd "$work" && "$work/.venv/bin/python" vector_mcp_client.py 2>&1) \
    || { echo "$out" | tail -20; fail "the MCP client on feast-vector failed"; }
  { grep -qx 'search_search_post' <<<"$out" && grep -qxF "['Feast', 'Iceberg']" <<<"$out"; } \
    || { echo "$out" | tail -20; fail "feast-vector's MCP endpoint did not list and run its search tool"; }
  pass "an MCP client listed feast-vector's tools and searched through them"
}

# feast-registry serves the registry over gRPC. A client with registry_type:
# remote and no database login lists the views applied in feast-serve's project.
smoke_feast_registry() {
  local work="${TMPDIR:-/tmp}/odctl-feast-smoke" out
  VIRTUAL_ENV="$work/.venv" uv pip install -q "feast[remote]==$(feast_version)" >/dev/null 2>&1 \
    || fail "could not install feast[remote]"
  cp "$SNIPPETS/feast-iceberg/registry_client.py" "$work/"
  # The registry server caches the registry for up to a minute.
  for _ in $(seq 1 24); do
    out=$(cd "$work" && "$work/.venv/bin/python" registry_client.py 2>&1)
    grep -qx driver_stats <<<"$out" && grep -qx driver_pushed <<<"$out" && break
    sleep 5
  done
  { grep -qx driver_stats <<<"$out" && grep -qx driver_pushed <<<"$out"; } \
    || { echo "$out" | tail -20; fail "the remote registry client did not list driver_stats and driver_pushed"; }
  pass "a client with registry_type: remote listed the views through feast-registry"
}

# The Feast guide's Use Your Own Repository: the uploaded files replace the bundled
# repository, and the services go back to it once the files are deleted.
feast_repo_is() {
  docker logs --since 90s feast-serve 2>&1 | grep "Feature repository:" | tail -1 | grep -qF "$1"
}
smoke_feast_own_repo() {
  local dir
  dir=$(mktemp -d)
  mkdir -p "$dir/.odctl/feast"
  cp "$SNIPPETS/../../src/odctl/resources/feast/feature_store.yaml" "$dir/.odctl/feast/"
  cp -R "$SNIPPETS/feast-iceberg/feature_repo" "$dir/"
  (cd "$dir" && run_snippet feast-iceberg/commands.sh repo-upload) >/dev/null 2>&1 \
    || fail "could not upload the feature repository"
  rm -rf "$dir"
  retry 24 5 feast_repo_is "s3://feast/repo/" || fail "feast-serve did not load the uploaded repository"
  run_snippet feast-iceberg/commands.sh repo-remove >/dev/null 2>&1 || fail "could not delete the uploaded repository"
  retry 24 5 feast_repo_is "bundled" || fail "feast-serve did not go back to the bundled repository"
  retry 40 5 http_ok "http://127.0.0.1:6566/health" || fail "Feast never answered after the repository changed"
  pass "feast-serve loaded an uploaded repository and went back to the bundled one"
}

# Temporal: a healthy server proves only that it answers. Workflows run in the
# caller's worker, so this runs one with the temporalio SDK from the host: an
# activity that fails once and succeeds on retry, and a workflow that waits for
# a signal. A third workflow is left waiting across `odctl restart`, then
# signalled, which proves the history in the database file survived and the
# workflow resumed from it.
smoke_temporal() {
  retry 60 5 http_ok "http://127.0.0.1:8233" || fail "no HTTP response from the Web UI on :8233"
  pass "Web UI answering on :8233"

  local work="${TMPDIR:-/tmp}/odctl-temporal-smoke"
  rm -rf "$work"; mkdir -p "$work"
  uv venv --python 3.12 "$work/.venv" >/dev/null 2>&1 || fail "could not create a venv for the temporal client"
  VIRTUAL_ENV="$work/.venv" uv pip install -q "temporalio==1.34.0" >/dev/null 2>&1 \
    || fail "could not install the temporalio SDK"

  # The worker step as the guide writes it, then the Runnable Example, which
  # adds the Approval workflow and its signal to the same script.
  snippet temporal-workers/steps.py worker > "$work/greet.py"
  local got
  got=$(cd "$work" && "$work/.venv/bin/python" greet.py 2>&1 | tail -1)
  [ "$got" = "hello odctl" ] || fail "the guide's worker printed '$got', expected hello odctl"
  got=$(cd "$work" && "$work/.venv/bin/python" "$SNIPPETS/temporal-workers/example.py" 2>&1 | tail -1)
  [ "$got" = "approved by alice" ] || fail "the guide's example printed '$got', expected approved by alice"
  pass "the guide's worker retried its activity, and its approval workflow completed on a signal"

  cat > "$work/workflows.py" <<'PYEOF'
import asyncio, os, sys
from datetime import timedelta
from temporalio import activity, workflow
from temporalio.client import Client, WorkflowExecutionStatus
from temporalio.common import RetryPolicy
from temporalio.worker import Worker


@activity.defn
async def greet(name: str) -> str:
    # Fails on the first attempt, so a result means the retry policy ran it again.
    if activity.info().attempt < 2:
        raise RuntimeError("first attempt fails on purpose")
    return f"hello {name}"


@workflow.defn
class Greet:
    @workflow.run
    async def run(self, name: str) -> str:
        return await workflow.execute_activity(
            greet, name,
            start_to_close_timeout=timedelta(seconds=30),
            retry_policy=RetryPolicy(initial_interval=timedelta(seconds=1), maximum_attempts=3),
        )


@workflow.defn
class Approval:
    def __init__(self) -> None:
        self.approver = None

    @workflow.signal
    def approve(self, approver: str) -> None:
        self.approver = approver

    @workflow.run
    async def run(self) -> str:
        await workflow.wait_condition(lambda: self.approver is not None)
        return f"approved by {self.approver}"


async def status(client, workflow_id):
    return (await client.get_workflow_handle(workflow_id).describe()).status


async def approve(client, workflow_id, approver):
    if await status(client, workflow_id) != WorkflowExecutionStatus.RUNNING:
        sys.exit(f"{workflow_id} is not waiting for its signal")
    handle = client.get_workflow_handle(workflow_id)
    await handle.signal(Approval.approve, approver)
    got = await asyncio.wait_for(handle.result(), 60)
    if got != f"approved by {approver}":
        sys.exit(f"{workflow_id} returned {got!r}")


async def main(phase: str) -> None:
    run = os.environ["SMOKE_RUN"]
    client = await Client.connect(os.environ["SMOKE_ADDRESS"])
    queue = f"odctl-smoke-{run}"
    async with Worker(client, task_queue=queue, workflows=[Greet, Approval], activities=[greet]):
        if phase == "run":
            got = await client.execute_workflow(
                Greet.run, "odctl", id=f"greet-{run}", task_queue=queue,
                execution_timeout=timedelta(seconds=60),
            )
            if got != "hello odctl":
                sys.exit(f"greet-{run} returned {got!r}")
            for workflow_id in (f"approval-{run}", f"pending-{run}"):
                await client.start_workflow(Approval.run, id=workflow_id, task_queue=queue)
            await approve(client, f"approval-{run}", "smoke")
            if await status(client, f"pending-{run}") != WorkflowExecutionStatus.RUNNING:
                sys.exit(f"pending-{run} is not waiting for its signal")
        else:
            if await status(client, f"greet-{run}") != WorkflowExecutionStatus.COMPLETED:
                sys.exit(f"greet-{run} is not in the history as completed")
            await approve(client, f"pending-{run}", "resume")
    print(f"{phase} ok")


# The workflow sandbox imports this file again, so running main on import fails.
if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
PYEOF

  SMOKE_RUN="$$-$(date -u +%Y%m%d%H%M%S)"
  export SMOKE_RUN SMOKE_ADDRESS="127.0.0.1:7233"
  local py="$work/.venv/bin/python" log="$work/step.log"

  # Output goes to a file, so a failure prints what broke rather than nothing.
  run_temporal() {
    local what="$1"; shift
    if ! (cd "$work" && "$py" workflows.py "$@") >"$log" 2>&1; then
      echo "---- $what ----"
      tail -25 "$log"
      fail "$what"
    fi
  }

  run_temporal "the workflows did not complete against 127.0.0.1:7233" run
  pass "an activity succeeded on retry, and a workflow completed once its signal was sent"

  assert_metrics http://temporal:9090/metrics

  # A restart keeps the container, so the database file and its history stay.
  odctl restart temporal >/dev/null 2>&1 || fail "odctl restart temporal failed"
  retry 24 5 docker exec temporal temporal operator cluster health --address 127.0.0.1:7233 >/dev/null 2>&1 \
    || fail "temporal did not become healthy after odctl restart"
  run_temporal "history did not survive odctl restart" resume
  pass "history survived odctl restart, and a waiting workflow resumed and completed"

  rm -rf "$work"
}

# Evidently answers /api/version with no database behind it, and its dataset
# files go to a different store from its reports. So this pushes a data drift
# report and reads it back through the API, which proves Postgres, and stores a
# dataset and finds its file under s3://evidently, which proves SeaweedFS and
# the s3fs the odctl image adds. It runs in the container, which already has
# the evidently client.
smoke_evidently() {
  retry 60 5 http_ok "http://127.0.0.1:8089/api/v2/projects" || fail "no HTTP response from :8089"
  pass "evidently answering and its database reachable"

  # The guide's two steps run on the host in one process, as a reader runs them,
  # with the client version the compose file pins. The checks after them read
  # back what the steps stored.
  local version
  version=$(grep -oE 'evidently/evidently-service:[0-9.]+' \
    "$SNIPPETS/../../src/odctl/resources/compose-mlops.yml" | head -1 | cut -d: -f2)
  {
    snippet evidently-reports/steps.py report
    snippet evidently-reports/steps.py dataset
    cat <<'PYEOF'
import sys, requests
url = "http://127.0.0.1:8089"
# Column x moves by three standard deviations and y does not, so exactly one
# column should drift.
listed = requests.get(f"{url}/api/projects/{project.id}/snapshots", timeout=30).json()
if len(listed) != 1:
    sys.exit(f"expected one report listed back, got {listed}")
stored = requests.get(f"{url}/api/projects/{project.id}/{listed[0]['id']}/download",
                      params={"report_format": "json"}, timeout=30).json()
drift = next(m for m in stored["metrics"] if m["metric_name"].startswith("DriftedColumnsCount"))
if drift["value"]["count"] != 1:
    sys.exit(f"stored report has {drift['value']} drifted columns, expected 1")
back = ws.load_dataset(dataset_id).as_dataframe()
pd.testing.assert_frame_equal(back[list(data.columns)].reset_index(drop=True), data, check_dtype=False)
ws.delete_project(project.id)
PYEOF
  } | (cd "$(mktemp -d)" && uv run --no-project --quiet --python 3.12 \
      --with "evidently==$version" --with "pandas<3.1" --with requests python -) \
    || fail "report or dataset round trip failed"
  pass "pushed a drift report and read it back, and a dataset round-tripped"
}

# MCP Server guide. The client runs in its own environment, as the guide
# says, because odctl's extra needs mcp 2.3.0 or later and other clients pin mcp
# below 2. The server that the last two checks start is the one that the guide's
# mcp.json names, which `claude mcp add` wrote. The example ends with `down
# kafka-lite`, so this runs last.
smoke_mcp_server() {
  local work="${TMPDIR:-/tmp}/odctl-mcp-smoke" client out command arguments
  rm -rf "$work"; mkdir -p "$work"
  uv venv --python 3.12 "$work/.venv" >/dev/null 2>&1 || fail "could not create a venv for the MCP client"
  VIRTUAL_ENV="$work/.venv" uv pip install -q "mcp>=2.3.0,<3" >/dev/null 2>&1 \
    || fail "could not install the MCP client"
  client="$work/.venv/bin"

  # From the folder that holds the snippet files, where the guide says to run
  # the client. The read tools need no workspace.
  out=$(cd "$SNIPPETS/mcp-server" && PATH="$client:$PATH" run_snippet mcp-server/commands.sh list-tools 2>&1) \
    || { echo "$out" | tail -20; fail "the MCP list-tools step failed"; }
  grep -q '^ps: ' <<<"$out" || { echo "$out"; fail "the read-only server does not list ps"; }
  grep -q '^up: ' <<<"$out" && fail "the read-only server lists up"
  out=$(cd "$SNIPPETS/mcp-server" && PATH="$client:$PATH" run_snippet mcp-server/commands.sh list-tools-changes 2>&1) \
    || { echo "$out" | tail -20; fail "the MCP list-tools-changes step failed"; }
  { grep -q '^up: ' <<<"$out" && grep -q '^down: ' <<<"$out"; } \
    || { echo "$out"; fail "the server started with --allow-changes does not list up and down"; }
  pass "odctl mcp lists five read tools, and up and down with --allow-changes"

  command=$(jq -r '.mcpServers.odctl.command' "$SNIPPETS/mcp-server/mcp.json")
  read -r -a arguments <<<"$(jq -r '.mcpServers.odctl.args | join(" ")' "$SNIPPETS/mcp-server/mcp.json")"
  out=$(cd "$SNIPPETS/mcp-server" && PATH="$client:$PATH" python mcp_client.py "$command" "${arguments[@]}" 2>&1) \
    || { echo "$out" | tail -20; fail "the server that mcp.json names did not start"; }
  grep -q '^ps: ' <<<"$out" || { echo "$out"; fail "the server that mcp.json names does not list ps"; }
  pass "the server that the guide's mcp.json names started"

  # From the folder that holds the workspace, as the example runs it.
  out=$(PATH="$client:$PATH" python "$SNIPPETS/mcp-server/example.py" 2>&1) \
    || { echo "$out" | tail -30; fail "the MCP Server example failed"; }
  # mcp 2.4 and later write a tool's JSON on one line, without spaces.
  grep -qE '"service": ?"connect"' <<<"$out" || { echo "$out" | tail -30; fail "the MCP Server example did not list connect"; }
  grep -q 'Teardown complete.' <<<"$out" || { echo "$out" | tail -30; fail "the MCP Server example did not stop kafka-lite"; }
  pass "the MCP Server example started, read and stopped kafka-lite through the tools"
}

# The versions the guide installs for the OpenTelemetry clients, as the runner
# that run_example takes.
langfuse_runner() {
  local withs
  withs=$(snippet langfuse/commands.sh run | grep -oE -- '--with "[^"]+"' | tr -d '"' | tr '\n' ' ')
  echo "uv run --no-project --quiet $withs python"
}

# Run the named sections of the guide's steps.py as send.py, with the guide's run
# command, in a new folder. It prints the trace IDs, one on each line.
langfuse_send() {
  local dir section
  dir=$(mktemp -d)
  for section in "$@"; do snippet langfuse/steps.py "$section"; done >"$dir/send.py"
  (cd "$dir" && run_snippet langfuse/commands.sh run)
}

# Print what the guide's read command returns for a trace ID.
langfuse_read() { TRACE_ID="$1" run_snippet langfuse/commands.sh read 2>/dev/null; }

# Succeed when the guide's tempo command prints 200 for a trace ID.
langfuse_in_tempo() { [ "$(TRACE_ID="$1" run_snippet langfuse/commands.sh tempo 2>/dev/null)" = "200" ]; }

langfuse_has_both() { [ "$(langfuse_read "$1" | sort | tr '\n' ' ')" = "answer-question SPAN model-call GENERATION " ]; }

# A healthy langfuse-web and langfuse-worker do not show that a trace is stored:
# the worker's health check tests only PostgreSQL and Valkey, so it stays healthy
# when it cannot read from SeaweedFS or write to ClickHouse. So this sends the
# guide's trace and reads its two observations back through the v2 API. The
# guide's telemetry step then sends one trace to Langfuse and to Tempo.
smoke_langfuse() {
  retry 60 5 http_ok "http://127.0.0.1:3005/api/public/health" || fail "no HTTP response from :3005"
  pass "langfuse-web answering"

  # The ClickHouse migrations create their tables in the langfuse database, and
  # Langfuse needs the server in UTC.
  [ "$(ch ch-11 'SELECT timezone()')" = "UTC" ] || fail "ch-11 does not run in UTC"
  [ "$(ch ch-11 "SELECT count() > 0 FROM system.tables WHERE database = 'langfuse'")" = "1" ] \
    || fail "Langfuse's migrations created no table in the langfuse database on ch-11"
  pass "ch-11 runs in UTC and holds Langfuse's tables"

  local users
  users=$(docker exec postgres psql -U user -d langfuse -tAc 'SELECT email FROM users' 2>&1)
  grep -qx 'user@odctl.io' <<<"$users" || fail "the langfuse database has no user user@odctl.io"
  pass "the langfuse database holds the initial user"

  local id
  id=$(langfuse_send send | tail -1)
  [[ "$id" =~ ^[0-9a-f]{32}$ ]] || fail "the guide's send step printed no trace ID"
  retry 24 5 langfuse_has_both "$id" || fail "Langfuse never returned the trace's two observations"
  pass "a trace sent over OTLP came back as two observations, one a generation"

  # The tool takes a time range of at most 14 days.
  local range
  range=$(python3 -c 'import datetime as d
now, day = d.datetime.now(d.timezone.utc), d.timedelta(days=1)
print(f"\"fromStartTime\":\"{now - day:%Y-%m-%dT%H:%M:%SZ}\",\"toStartTime\":\"{now + day:%Y-%m-%dT%H:%M:%SZ}\"")')
  mcp_says langfuse listObservations "{\"traceId\":\"$id\",$range}" 'model-call' \
    || fail "Langfuse's MCP server did not return the trace's observations"
  pass "Langfuse's MCP server returned the trace's observations"

  snippet_says langfuse/commands.sh container -qx '200' \
    || fail "the guide's container command got no 200 from langfuse-web:3000"
  pass "a container on the odctl network reaches the OTLP endpoint"

  # One trace to both Langfuse and the collector, which hands it to Tempo.
  odctl up telemetry >/dev/null 2>&1 || fail "could not start telemetry for the Langfuse check"
  id=$(langfuse_send send telemetry | tail -1)
  [[ "$id" =~ ^[0-9a-f]{32}$ ]] || fail "the guide's telemetry step printed no trace ID"
  retry 24 5 langfuse_has_both "$id" || fail "Langfuse never returned the trace sent to both"
  retry 24 5 langfuse_in_tempo "$id" || fail "Tempo never returned the trace sent to both"
  pass "one trace reached Langfuse and Tempo"
}

# desflow guide. Its steps run in one shell, in page order, because later steps use
# the RUN_ID that an earlier one sets. Both profiles run the same steps: in
# desflow-lite the server runs the simulation, in desflow-full a worker does.
smoke_desflow() {
  local want_workers="$1" out image
  retry 12 5 http_ok "http://127.0.0.1:8090/api/v1/health" || fail "no HTTP response from :8090/api/v1/health"
  image=$(docker inspect desflow --format '{{.Config.Image}}')
  grep -qE '^ghcr\.io/jaehyeon-kim/desflow:[0-9]+\.[0-9]+\.[0-9]+$' <<<"$image" \
    || fail "desflow runs $image, not a released version"
  pass "desflow answers and runs $image"

  out=$( (cd "$SNIPPETS/desflow" && for section in upload run telemetry table; do
      snippet desflow/commands.sh "$section"
    done | bash -o pipefail) 2>&1) || { echo "$out" | tail -20; fail "the guide's steps failed"; }
  grep -qx 'finished' <<<"$out" || { echo "$out" | tail -20; fail "the run of the shop did not finish"; }
  grep -qE '^tasks\.pack\.wait_mean [0-9.]+$' <<<"$out" || { echo "$out" | tail -20; fail "the run has no statistics"; }
  grep -qE '^ packed \| +[1-9][0-9]*' <<<"$out" || { echo "$out" | tail -20; fail "the run wrote no rows to dev.shop_orders"; }
  pass "a simulation was uploaded, ran, and wrote its rows to PostgreSQL"

  curl -fsS -o /dev/null "http://127.0.0.1:8889/buckets/desflow/sims/shop/main.yaml" \
    || fail "s3://desflow/sims/shop has no main.yaml"
  pass "the simulation is in the desflow bucket"

  snippet_says desflow/commands.sh container -F '"status":"ok"' \
    || fail "a container on the odctl network could not reach desflow:8090"
  pass "a container on the odctl network reaches the server"

  snippet_says desflow/commands.sh version -F 'ghcr.io/jaehyeon-kim/desflow:1.6.0' \
    || fail "DESFLOW_VERSION in the shell does not set the image"
  pass "DESFLOW_VERSION in the shell sets the image"

  if [ "$want_workers" -gt 0 ]; then
    snippet_says desflow/commands.sh workers -qx "$want_workers 8" \
      || fail "the server does not see $want_workers workers with 4 runs each"
    [ "$(docker exec postgres psql -U user -d desflow -tAc "SELECT worker_id IS NOT NULL FROM runs ORDER BY created_at DESC LIMIT 1")" = "t" ] \
      || fail "the last run was not taken by a worker"
    pass "the server sees $want_workers workers, and one ran the simulation"
  fi
}

# The guide's way back to an older version: the server makes a new database, and reads
# the simulations from the bucket again.
smoke_desflow_new_database() {
  local out
  out=$(run_snippet desflow/commands.sh new-database 2>&1) || { echo "$out" | tail -20; fail "the new-database example failed"; }
  odctl up desflow-lite >/dev/null 2>&1 || fail "desflow did not start on a new database"
  desflow_lists_shop() {
    curl -fsS -u user:password "http://127.0.0.1:8090/api/v1/sims" \
      | python3 -c "import json, sys; sys.exit(0 if any(s['name'] == 'shop' and not s['recent_runs'] for s in json.load(sys.stdin)['sims']) else 1)"
  }
  retry 12 5 desflow_lists_shop || fail "the new database does not list the simulation in the bucket, with no runs"
  pass "a new database lists the simulations that are in the bucket"
}

# ag-ui-kit guide. The gallery first runs alone, with an uploaded app. Then PostgreSQL and
# desflow start, and the examples load their data. The model server stub takes the place
# of Ollama. It calls no tool, so the guide's agent needs no PostgreSQL here. The settings
# step edits gallery.yaml in the reader's .odctl, and the end puts odctl's file back.
ag_ui_kit_says() {
  # ag_ui_kit_says <name> <status>...: the app has one of these states
  local name="$1"
  shift
  curl -fsS -u user:password "http://127.0.0.1:8091/api/apps/$name" \
    | python3 -c "import json, sys; sys.exit(json.load(sys.stdin)['status'] not in sys.argv[1:])" "$@"
}

# Opens an app as a browser does: the page of the gallery starts it, and its own page
# answers through the gallery. The third argument is the title of that page.
ag_ui_kit_open() {
  local jar="$1" name="$2" title="$3" base="http://127.0.0.1:8091" page
  curl -fsS -o /dev/null -b "$jar" "$base/open/$name" || fail "the page of $name did not open"
  retry 60 2 ag_ui_kit_says "$name" running || {
    curl -fsS -u user:password "$base/api/apps/$name"
    fail "$name did not start"
  }
  page=$(curl -fsS -b "$jar" "$base/apps/$name/") || fail "$name does not answer"
  grep -q "$title" <<<"$page" || fail "the page of $name has no title $title"
  pass "$name opens in the gallery"
}

smoke_ag_ui_kit() {
  local base="http://127.0.0.1:8091" key="smoke-key-of-no-provider" image out jar llm resources work pid
  resources="$SNIPPETS/../../src/odctl/resources/ag-ui-kit"
  retry 12 5 http_ok "$base/health" || fail "no HTTP response from :8091/health"
  image=$(docker inspect ag-ui-kit --format '{{.Config.Image}}')
  grep -qE '^ghcr\.io/jaehyeon-kim/ag-ui-kit:[0-9]+\.[0-9]+\.[0-9]+$' <<<"$image" \
    || fail "ag-ui-kit runs $image, not a released version"
  pass "ag-ui-kit answers and runs $image"

  [ "$(curl -s -o /dev/null -w '%{http_code}' "$base/")" = 401 ] || fail "the gallery asks for no login"
  jar=$(mktemp)
  curl -fsS -o /dev/null -c "$jar" -d "user=user&password=password" "$base/" || fail "the login was refused"
  out=$(curl -fsS -b "$jar" "$base/") || fail "the gallery did not open after the login"
  grep -q 'Support Desk' <<<"$out" || fail "the gallery does not list the examples"
  pass "the gallery opens with the login user and password"

  llm_stub_up "$(docker exec ag-ui-kit printenv LLM_BASE_URL)"
  docker exec ag-ui-kit python -c "
import os
from urllib.request import urlopen
urlopen(os.environ['LLM_BASE_URL'] + '/models', timeout=10)" || fail "the gallery does not reach the model server on the host"
  pass "the gallery reaches the model server on the host"

  work=$(mktemp -d)
  cp -R "$resources/databases" "$SNIPPETS/ag-ui-kit/my-agent" "$work/"
  if out=$( (cd "$work" && run_snippet ag-ui-kit/commands.sh upload) 2>&1); then
    fail "an app.yaml without a model was uploaded"
  fi
  grep -q 'llm_model' <<<"$out" || { echo "$out" | tail -20; fail "the refusal does not name llm_model"; }
  # The reader's edit of app.yaml, with a key that no log may show
  sed -i.bak -e 's|<provider>:<model>|ollama:llama3.2|' -e "s|^  llm_api_key:\$|  llm_api_key: $key|" "$work/databases/app.yaml"
  rm "$work/databases/app.yaml.bak"
  grep -q "llm_api_key: $key" "$work/databases/app.yaml" || fail "app.yaml has no line llm_api_key to fill in"
  out=$( (cd "$work" && run_snippet ag-ui-kit/commands.sh upload) 2>&1) \
    || { echo "$out" | tail -20; fail "the guide's upload step failed"; }
  grep -qx "uploaded Databases as databases: $base/open/databases" <<<"$out" \
    || { echo "$out" | tail -20; fail "the upload step printed another line than the guide shows"; }
  ag_ui_kit_open "$jar" databases Databases
  out+=$(docker logs ag-ui-kit 2>&1 && odctl logs ag-ui-kit 2>&1 && odctl explain ag-ui-kit --json 2>&1 \
    && curl -fsS -u user:password "$base/api/apps" && curl -fsS -b "$jar" "$base/") \
    || fail "an output or a log to look for the key in could not be read"
  if grep -q "$key" <<<"$out"; then fail "the key in app.yaml is in an output or a log"; fi
  pass "the key in app.yaml is in no output and no log"

  run_snippet ag-ui-kit/commands.sh keep >/dev/null 2>&1 || fail "the guide's keep step failed"
  retry 12 5 http_ok "$base/health" || fail "the gallery did not start again"
  ag_ui_kit_says databases ready || fail "the uploaded app did not outlive the container"
  pass "an uploaded app outlives the container"

  run_snippet ag-ui-kit/commands.sh up >/dev/null 2>&1 || fail "the guide's up step failed"
  run_example ag-ui-kit '^Support Desk, ollama:[^ ]+: (ready|running)$' python3
  curl -fsS -o /dev/null -c "$jar" -d "user=user&password=password" "$base/" || fail "the login was refused after a restart"
  ag_ui_kit_open "$jar" support-desk 'Main Street Shop'
  ag_ui_kit_open "$jar" warehouse-operations 'Warehouse Operations'
  ag_ui_kit_open "$jar" delivery-dispatch 'Larkwing Parcels'

  (cd "$work" && run_snippet ag-ui-kit/commands.sh example-get) >/dev/null 2>&1 || fail "the guide's example-get step failed"
  grep -q 'llm_model:' "$work/support-desk/app.yaml" || fail "the downloaded example names no llm_model"
  pass "the folder of an example can be downloaded"

  # An agent that already runs, as the guide's connect step needs one
  llm="http://127.0.0.1:$(sed -E 's#.*:([0-9]+).*#\1#' <<<"$(docker exec ag-ui-kit printenv LLM_BASE_URL)")/v1"
  (cd "$work" && exec env AGENT_HOST=0.0.0.0 LLM_MODEL=ollama:llama3.2 OLLAMA_BASE_URL="$llm" \
    DATABASE_URL=postgresql://user:password@127.0.0.1:5432/odctl \
    uv run --no-project --python 3.12 --with-requirements databases/requirements.txt python databases/agent.py >agent.log 2>&1) &
  pid=$!
  # A step that fails exits, and must not leave the agent on port 8000. The stub's own
  # clean-up is part of it, because a shell has one trap for EXIT.
  # shellcheck disable=SC2064
  trap "pkill -P $pid; kill $pid ${LLM_STUB_PID:-}; rm -rf '$work' '$jar'" EXIT
  # Any answer proves that the agent listens. It refuses a GET.
  retry 60 2 http_reachable "http://127.0.0.1:8000/" || { tail -20 "$work/agent.log"; fail "the agent on the host did not start"; }
  out=$(docker exec ag-ui-kit python -c "
import asyncio
from ag_ui_kit import ChatSession
session = ChatSession('http://host.docker.internal:8000/')
asyncio.run(session.send('Which databases are there?'))
print(session.items[-1].text)")
  grep -q 'hello from the odctl stub' <<<"$out" || fail "the agent on the host answered: $out"
  pass "a container reaches the agent on the host"

  out=$( (cd "$work" && run_snippet ag-ui-kit/commands.sh connect) 2>&1) \
    || { echo "$out" | tail -20; fail "the guide's connect step failed"; }
  ag_ui_kit_open "$jar" order-assistant 'Order Assistant'

  run_snippet ag-ui-kit/commands.sh settings >/dev/null 2>&1 || fail "the guide's settings step failed"
  cp "$SNIPPETS/ag-ui-kit/gallery.yaml" .odctl/ag-ui-kit/gallery.yaml || fail "odctl init copied no ag-ui-kit folder"
  AG_UI_KIT_AGENT=http://host.docker.internal:8000/ run_snippet ag-ui-kit/commands.sh apply >/dev/null 2>&1 \
    || fail "the guide's apply step failed"
  retry 12 5 http_ok "$base/health" || fail "the gallery did not start with the edited gallery.yaml"
  curl -fsS -o /dev/null -c "$jar" -d "user=maya&password=another-password" "$base/" || fail "the new user cannot log in"
  out=$(curl -fsS -b "$jar" "$base/") || fail "the gallery did not open for the new user"
  grep -q 'Agents of the Team' <<<"$out" || fail "the gallery does not show the title in gallery.yaml"
  for out in databases order-assistant; do
    ag_ui_kit_says "$out" ready running || fail "$out did not outlive the change of gallery.yaml"
  done
  [ "$(docker exec ag-ui-kit printenv AG_UI_KIT_AGENT)" = "http://host.docker.internal:8000/" ] \
    || fail "AG_UI_KIT_AGENT in the shell did not reach the gallery"
  pass "gallery.yaml sets the title and the users, and the uploaded apps stay"

  curl -fsS -o /dev/null -X DELETE -u user:password "$base/api/apps/databases" || fail "the app could not be deleted"
  out=$(curl -fsS -u user:password "$base/api/apps") || fail "the list of the apps could not be read"
  grep -q '"name":"order-assistant"' <<<"$out" || fail "the list does not have the app that stays"
  if grep -q '"name":"databases"' <<<"$out"; then fail "the deleted app is still there"; fi
  pass "an app can be deleted"

  pkill -P "$pid" 2>/dev/null
  kill "$pid" 2>/dev/null
  cp "$resources/gallery.yaml" .odctl/ag-ui-kit/gallery.yaml
  rm -rf "$work" "$jar"
  trap 'kill "${LLM_STUB_PID:-}" 2>/dev/null' EXIT

  snippet_says ag-ui-kit/commands.sh version -F 'ghcr.io/jaehyeon-kim/ag-ui-kit:0.7.0' \
    || fail "AG_UI_KIT_VERSION in the shell does not set the image"
  pass "AG_UI_KIT_VERSION in the shell sets the image"

  # The guide's remove step, with --yes, because odctl asks when no other profile has data
  odctl down ag-ui-kit --volumes --yes >/dev/null 2>&1 || fail "odctl down ag-ui-kit --volumes failed"
  if docker volume inspect ag-ui-kit-data >/dev/null 2>&1; then
    fail "odctl down --volumes kept the apps"
  fi
  pass "odctl down --volumes removes the apps and the conversations"
}

# Label Studio guide. Its steps run in one shell, in page order, because each
# step uses the PROJECT_ID that the first one sets. The annotate step stands in
# for the labelling a person does in the UI.
smoke_label_studio() {
  retry 60 5 http_ok "http://127.0.0.1:8088/health/" || fail "no HTTP response from :8088/health/"
  [ "$(docker exec postgres psql -U user -d odctl -tAc "SELECT count(*) FROM pg_database WHERE datname = 'labelstudio'")" = "1" ] \
    || fail "PostgreSQL has no labelstudio database"
  pass "label-studio answering and its database on postgres"

  local work out
  work=$(mktemp -d)
  snippet label-studio/steps.py load >"$work/load.py"
  out=$( (cd "$work" && for section in project import read annotate export load; do
      snippet label-studio/commands.sh "$section"
    done | bash -o pipefail) 2>&1) || { echo "$out" | tail -20; fail "the guide's steps failed"; }
  grep -q '^r-2 Driver 1002, conv_rate 0\.75$' <<<"$out" || { echo "$out" | tail -20; fail "the imported tasks were not read back"; }
  { grep -qE '^ r-1 +\| 1 +\| label-studio' <<<"$out" && grep -qE '^ r-2 +\| 0 +\| label-studio' <<<"$out"; } \
    || { echo "$out" | tail -20; fail "the label table does not hold the exported annotations"; }
  pass "a project, two tasks and their annotations reached the label table"

  # A second annotation on r-1, as the guide's script adds after a UI label:
  # the load keeps one row per task, from its latest annotation. The table is in
  # dev, so the CDC publication of the cdc schema does not stream it.
  local auth="Authorization: Token odctl-label-studio-token" task project
  read -r task project < <(python3 -c "import json, sys; t = next(t for t in json.load(open(sys.argv[1])) if t['data']['sample_id'] == 'r-1'); print(t['id'], t['project'])" "$work/annotations.json")
  curl -fsS -o /dev/null -X POST "http://127.0.0.1:8088/api/tasks/$task/annotations" -H "$auth" -H "Content-Type: application/json" \
    -d '{"result": [{"from_name": "label", "to_name": "text", "type": "choices", "value": {"choices": ["0"]}}]}' \
    || fail "could not add a second annotation to r-1"
  { curl -fsS "http://127.0.0.1:8088/api/projects/$project/export?exportType=JSON" -H "$auth" -o "$work/annotations.json" \
    && (cd "$work" && python3 load.py); } || fail "the second export or load failed"
  [ "$(docker exec postgres psql -U user -d odctl -tAc "SELECT label FROM dev.labels WHERE sample_id = 'r-1'")" = "0" ] \
    || fail "a task with two annotations did not keep its latest label"
  [ "$(docker exec postgres psql -U user -d odctl -tAc "SELECT count(*) FROM pg_publication_tables WHERE tablename = 'labels'")" = "0" ] \
    || fail "the label table is in the CDC publication"
  pass "a task with two annotations keeps its latest label, outside the CDC publication"

  snippet_says label-studio/commands.sh container -qx 'user@odctl.io' \
    || fail "a container on the odctl network could not call the API with the token"
  pass "a container on the odctl network reaches the API with the token"
}

# The data folder is in the label-studio-data volume: an uploaded file and a
# personal access token, which the generated SECRET_KEY in that folder signs,
# must survive a recreate, and the guide's backup must bring both back after
# the volume is removed. Error reports and the PyPI check are off.
smoke_label_studio_recreate() {
  local url=http://127.0.0.1:8088 auth="Authorization: Token odctl-label-studio-token"
  local work project file pat token
  [ -z "$(docker exec label-studio printenv SENTRY_DSN)" ] && [ -z "$(docker exec label-studio printenv FRONTEND_SENTRY_DSN)" ] \
    || fail "label-studio has a Sentry DSN set"
  [ "$(docker exec label-studio printenv LATEST_VERSION_CHECK)" = "false" ] \
    || fail "label-studio still checks PyPI for its latest version"
  pass "label-studio sends no error reports and does not ask PyPI for its version"

  work=$(mktemp -d)
  # $text is Label Studio's name for the task's text field, not a shell variable.
  # shellcheck disable=SC2016
  project=$(curl -fsS -X POST "$url/api/projects" -H "$auth" -H "Content-Type: application/json" \
    -d '{"title": "Recreate check", "label_config": "<View><Text name=\"text\" value=\"$text\"/></View>"}' \
    | python3 -c "import json, sys; print(json.load(sys.stdin)['id'])") || fail "could not create a project"
  printf 'text\nThe kettle matches the photo.\n' >"$work/recreate.csv"
  curl -fsS -o /dev/null -X POST "$url/api/projects/$project/import" -H "$auth" -F "file=@$work/recreate.csv" \
    || fail "could not upload a file to the project"
  file=$(curl -fsS "$url/api/projects/$project/file-uploads?all=true" -H "$auth" \
    | python3 -c "import json, sys; print(json.load(sys.stdin)[0]['file'])") || fail "the project lists no uploaded file"
  # One personal access token per user: revoke any left, then create one.
  for token in $(curl -fsS "$url/api/token/" -H "$auth" | python3 -c "import json, sys; print(*[t['token'] for t in json.load(sys.stdin)])"); do
    curl -fsS -o /dev/null -X POST "$url/api/token/blacklist/" -H "$auth" -H "Content-Type: application/json" \
      -d "{\"refresh\": \"$token\"}" || fail "could not revoke an old personal access token"
  done
  pat=$(curl -fsS -X POST "$url/api/token/" -H "$auth" | python3 -c "import json, sys; print(json.load(sys.stdin)['token'])") \
    || fail "could not create a personal access token"

  ls_data_kept() {
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/data/$file" -H "$auth")" = "200" ] \
      && [ "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$url/api/token/refresh/" \
        -H "Content-Type: application/json" -d "{\"refresh\": \"$pat\"}")" = "200" ]
  }
  ls_data_kept || fail "the upload or the personal access token did not work before the recreate"

  odctl recreate label-studio >/dev/null 2>&1 || fail "odctl recreate label-studio failed"
  retry 60 5 http_ok "$url/health/" || fail "label-studio did not answer after the recreate"
  retry 6 5 ls_data_kept || fail "the upload or the personal access token was lost in the recreate"
  pass "an uploaded file and a personal access token survived odctl recreate label-studio"

  (cd "$work" && run_snippet label-studio/commands.sh backup) || fail "the guide's backup failed"
  [ -s "$work/label-studio-data.tgz" ] || fail "the guide's backup wrote an empty file"
  odctl down label-studio --volumes --yes >/dev/null 2>&1 || fail "odctl down label-studio --volumes failed"
  docker volume inspect label-studio-data >/dev/null 2>&1 && fail "odctl down label-studio --volumes left label-studio-data"
  odctl up label-studio >/dev/null 2>&1 || fail "could not start label-studio again"
  retry 60 5 http_ok "$url/health/" || fail "label-studio did not answer on a new volume"
  (cd "$work" && run_snippet label-studio/commands.sh restore) >/dev/null 2>&1 || fail "the guide's restore failed"
  retry 60 5 http_ok "$url/health/" || fail "label-studio did not answer after the restore"
  retry 6 5 ls_data_kept || fail "the restored volume did not bring back the upload and the personal access token"
  pass "the guide's backup and restore brought back the upload and the token after the volume was removed"
  rm -rf "$work"
}

# A profile with no functional assertion yet still has to expose its endpoint.
smoke_http_only() {
  local url="$1"
  retry 60 5 http_ok "$url" || fail "no HTTP response from $url"
  pass "HTTP endpoint answering at $url"
}

# The metrics targets for these profiles are the ones prometheus.yml lists for
# each, except Spark's applications endpoint. It has samples only once an
# application registers with the master, and smoke_spark's spark-sql runs in
# local mode, so none does.
KAFKA_SIDE=(http://connect:9404/metrics http://karapace:8081/metrics)
SPARK_MASTER=http://spark-master:8080/metrics/master/prometheus/

case "$PROFILE" in
  kafka-lite)
    guide_kafka; smoke_kafka_mcp; connect_plugins; connect_datagen; connect_debezium; getting_started
    assert_metrics http://kafka:9404/metrics "${KAFKA_SIDE[@]}"
    smoke_iceberg_sink
    run_example kafka 'Processed a total of 5 messages'
    run_example kafka-connect 'Processed a total of 3 messages'
    smoke_mcp_server ;;
  kafka-full)
    smoke_kafka kafka-1; connect_plugins
    assert_metrics http://kafka-{1,2,3}:9404/metrics "${KAFKA_SIDE[@]}" ;;
  flink-lite)
    smoke_flink
    smoke_flink_kafka_jdbc
    smoke_flink_patterns_python
    smoke_flink_http
    assert_metrics http://jobmanager:9249/metrics http://taskmanager-a:9249/metrics
    run_example flink-sql 'b +\| +1 +\| +7\.5'
    run_example rolling-windows '20 +\| +20'
    run_example flink-patterns 'card-1 \| +3 \| +900'
    run_example flink-python 'orders +\| +100 \| +192'
    run_example iceberg-ingestion 'records written by the Kafka Connect sink'
    smoke_host_llm flink-jobmanager flink-taskmanager-a ;;
  flink-full)
    smoke_flink
    assert_metrics http://jobmanager:9249/metrics http://taskmanager-{a,b,c}:9249/metrics
    smoke_host_llm flink-jobmanager flink-taskmanager-{a,b,c} ;;
  spark-lite)
    smoke_spark
    assert_metrics "$SPARK_MASTER" http://spark-worker-1:8081/metrics/prometheus/
    run_example spark '"n":3'
    smoke_host_llm spark-master spark-worker-1 ;;
  spark-full)
    smoke_spark
    assert_metrics "$SPARK_MASTER" http://spark-worker-{1,2,3}:8081/metrics/prometheus/
    smoke_host_llm spark-master spark-worker-{1,2,3} ;;
  ch-lite)               smoke_ch_lite; run_example clickhouse 'ch-12 holds 50 rows' ;;
  ch-full)               smoke_ch_full ;;
  trino)
    smoke_trino; how_it_works_trino
    # Trino loads its ai catalog only when LLM_MODEL is set. A new workspace
    # leaves it empty; the local models guide, run by an earlier profile in the
    # same group, sets it.
    if [ -z "$(docker exec trino printenv LLM_MODEL 2>/dev/null)" ]; then
      catalogs=$(run_snippet trino-metabase/commands.sh catalogs 2>/dev/null) \
        || fail "SHOW CATALOGS failed on trino"
      if tr -d '"' <<<"$catalogs" | grep -qx ai; then
        fail "trino loaded its ai catalog with LLM_MODEL empty"
      fi
      pass "trino started without its ai catalog while LLM_MODEL is empty"
    fi
    smoke_host_llm trino; smoke_host_llm_trino ;;
  deps)       smoke_deps ;;
  postgres|storage|catalog|valkey) smoke_infra ;;
  metabase)
    smoke_metabase; smoke_metabase_code; run_example trino-metabase '"status":"ok"'
    smoke_host_llm metabase; smoke_host_llm_metabase ;;
  airflow)
    smoke_airflow; smoke_airflow_libraries; run_example airflow-dags 'success'; how_it_works_airflow
    smoke_host_llm airflow; smoke_host_llm_airflow ;;
  temporal)   smoke_temporal ;;
  desflow-lite)
    smoke_desflow 0; run_example desflow '^3 packers: an order waited [0-9.]+ seconds' python3
    smoke_desflow_new_database ;;
  desflow-full) smoke_desflow 2; run_example desflow '^3 packers: an order waited [0-9.]+ seconds' python3 ;;
  ag-ui-kit) smoke_ag_ui_kit ;;
  mlflow)
    smoke_mlflow
    how_it_works_edit mlops-deps .odctl/.env mlflow '^0\.9\.0$'
    how_it_works_edit timezone .odctl/.env mlflow '^AE[DS]T$'
    run_example mlflow '"predictions": \[0, 0\]' "$(mlflow_runner) bash"
    smoke_host_llm mlflow mlflow-serve ;;
  lineage)    smoke_lineage; run_example lineage 'COMPLETED' ;;
  telemetry)  smoke_telemetry; run_example telemetry '"42"' ;;
  metadata)
    smoke_metadata
    smoke_metadata_mcp "$(om_token)"
    smoke_metadata_example
    how_it_works_ingestion_memory ;;
  # Airflow's lineage to OpenMetadata starts airflow beside metadata, so it runs
  # in a group of its own.
  metadata:lineage)
    smoke_metadata_lineage ;;
  # Two How It Works examples that recreate metadata, in a group of their own so
  # that they run in parallel with the checks above. Each recreates metadata
  # twice, once for the example and once to restore it.
  metadata:examples)
    how_it_works_edit metadata-deps .odctl/.env metadata '^1\.4\.3$'
    how_it_works_autopilot
    retry 60 5 http_ok "http://127.0.0.1:8087/api/v2/monitor/health" \
      || fail "ingestion Airflow did not answer after the package was put back" ;;
  fluss)      smoke_fluss; run_example fluss '\| +3 +\| +c +\|' ;;
  feast)
    smoke_feast
    run_example feast-iceberg '0.8999999761581421' "env PATH=${TMPDIR:-/tmp}/odctl-feast-smoke/.venv/bin:$PATH bash"
    smoke_feast_push_and_mcp
    smoke_feast_materialize
    smoke_feast_vector_server
    smoke_feast_registry
    smoke_feast_own_repo
    run_example feast-vector-retrieval "\['Feast', 'Iceberg'\]" "env PATH=${TMPDIR:-/tmp}/odctl-feast-smoke/.venv/bin:$PATH bash"
    # The two examples write their repositories into the current folder, as a reader's would.
    rm -rf feature_repo vector_repo push_definitions.py
    rm -rf "${TMPDIR:-/tmp}/odctl-feast-smoke" ;;
  evidently)  smoke_evidently; run_example evidently-reports 'report pushed to project' "$(evidently_runner)" ;;
  label-studio) smoke_label_studio; run_example label-studio 'e-2 +\| 0 +\| label-studio' python3; smoke_label_studio_recreate ;;
  langfuse)
    smoke_langfuse; run_example langfuse 'has 2 observations' "$(langfuse_runner)"
    smoke_host_llm langfuse-web langfuse-worker; smoke_host_llm_langfuse ;;
  *)
    echo "ℹ️  $PROFILE: no functional assertion defined, checking containers only"
    [ "$(docker ps -q | wc -l)" -ge 1 ] || fail "no containers running"
    pass "containers running" ;;
esac

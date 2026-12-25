#!/usr/bin/env bash
# Starts flink-lite and finds, in eight generated card payments, three or more
# small payments of one card followed by a large one, with MATCH_RECOGNIZE.
set -euo pipefail

odctl up flink-lite

docker exec -i flink-jobmanager /opt/flink/bin/sql-client.sh <<'SQL' | grep -E '^[|+]|ERROR|Exception'
SET 'sql-client.execution.result-mode' = 'tableau';
CREATE TABLE payments (
  seq BIGINT,
  card AS IF(MOD(seq, 2) = 1, 'card-1', 'card-2'),
  amount AS CASE WHEN seq > 6 THEN 900 WHEN MOD(seq, 2) = 1 THEN 2 ELSE 30 END,
  ts AS TO_TIMESTAMP_LTZ(seq * 60000, 3),
  WATERMARK FOR ts AS ts
) WITH ('connector'='datagen','fields.seq.kind'='sequence','fields.seq.start'='1','fields.seq.end'='8');
SELECT card, small_payments, amount
FROM payments MATCH_RECOGNIZE (
  PARTITION BY card
  ORDER BY ts
  MEASURES
    COUNT(SMALL.amount) AS small_payments,
    BIG.amount AS amount
  ONE ROW PER MATCH
  AFTER MATCH SKIP PAST LAST ROW
  PATTERN (SMALL{3,} BIG) WITHIN INTERVAL '10' MINUTE
  DEFINE
    SMALL AS SMALL.amount < 5,
    BIG AS BIG.amount > 500
);
SQL

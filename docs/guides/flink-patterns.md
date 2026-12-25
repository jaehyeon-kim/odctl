# Patterns in Flink SQL

Someone who tests a stolen card number often makes a few very small payments and then a large one. No single payment shows this, only their order does. `MATCH_RECOGNIZE` finds such a sequence of rows in a stream. This guide finds three or more payments under 5 followed by one over 500, by the same card within 10 minutes. The end-to-end tests run the SQL below on every release.

This guide builds on [Flink SQL](flink-sql.md), which explains the SQL client and lists the endpoints. It needs only `flink-lite`:

```bash title="docs/snippets/flink-patterns/commands.sh:up"
odctl up flink-lite
```

Open the SQL client:

```bash title="docs/snippets/flink-patterns/commands.sh:sql-client"
docker exec -it flink-jobmanager /opt/flink/bin/sql-client.sh
```

## Create the Payments

These statements print results in the terminal and declare eight generated payments, one a minute. `card-1` pays 2 three times and then 900. `card-2` pays 30 three times and then 900:

```sql title="docs/snippets/flink-patterns/steps.sql:payments"
SET 'sql-client.execution.result-mode' = 'tableau';
CREATE TABLE payments (
  seq BIGINT,
  card AS IF(MOD(seq, 2) = 1, 'card-1', 'card-2'),
  amount AS CASE WHEN seq > 6 THEN 900 WHEN MOD(seq, 2) = 1 THEN 2 ELSE 30 END,
  ts AS TO_TIMESTAMP_LTZ(seq * 60000, 3),
  WATERMARK FOR ts AS ts
) WITH ('connector'='datagen','fields.seq.kind'='sequence','fields.seq.start'='1','fields.seq.end'='8');
```

A pattern needs a time column to order the rows by. Here it is the event time `ts`, which `WATERMARK` declares.

## Find the Pattern

```sql title="docs/snippets/flink-patterns/steps.sql:pattern"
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
```

The query prints one row, for `card-1`:

```text
+----+--------------------------------+----------------------+-------------+
| op |                           card |       small_payments |      amount |
+----+--------------------------------+----------------------+-------------+
| +I |                         card-1 |                    3 |         900 |
+----+--------------------------------+----------------------+-------------+
```

`card-2` also pays 900, but its payments before that are not small, so it does not match. The parts of the statement:

- `PARTITION BY card` looks for the pattern in each card's payments on their own.
- `DEFINE` says which row counts as `SMALL` and which as `BIG`.
- `PATTERN (SMALL{3,} BIG)` is the order to find: three or more small payments, then a large one, with no other payment of that card between them.
- `WITHIN INTERVAL '10' MINUTE` limits the time from the first row of the match to the last. It also lets Flink forget unfinished matches, so the job's state does not grow for ever.
- `MEASURES` gives the columns of the result, one row for each match.

To run the pattern on a Kafka topic, declare `payments` with the Kafka connector, as [Flink SQL](flink-sql.md#run-the-sql) does, with a `WATERMARK` on its time column.

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace:

```bash title="docs/snippets/flink-patterns/example.sh"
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
```

It prints the same table with the one match of `card-1`.

## Clean Up

```bash
odctl down flink-lite
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

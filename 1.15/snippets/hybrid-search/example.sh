#!/usr/bin/env bash
# Starts postgres, then ranks three texts by vector and by BM25 in the vector
# database and combines the two rankings, on a table it creates again on every run.
set -euo pipefail

odctl up postgres

docker exec -i postgres psql -U user -d vector -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS demo_docs;

CREATE TABLE demo_docs (id int primary key, content text, embedding vector(3));
INSERT INTO demo_docs VALUES
  (1, 'PostgreSQL is a powerful database system', '[1,0,0]'),
  (2, 'BM25 is an effective ranking function', '[0.3,0.8,0]'),
  (3, 'Full text search with custom scoring', '[0,1,0]');
CREATE INDEX demo_docs_hnsw ON demo_docs USING hnsw (embedding vector_l2_ops);
CREATE INDEX demo_docs_bm25 ON demo_docs USING bm25(content) WITH (text_config='english');

WITH by_vector AS (
  SELECT id, row_number() OVER (ORDER BY distance) AS place
  FROM (SELECT id, embedding <-> '[0,1,0]' AS distance
        FROM demo_docs ORDER BY distance LIMIT 20) AS nearest
), by_words AS (
  SELECT id, row_number() OVER (ORDER BY score) AS place
  FROM (SELECT id, content <@> 'ranking function' AS score
        FROM demo_docs ORDER BY score LIMIT 20) AS best
  WHERE score < 0
)
SELECT id,
  round(coalesce(1.0 / (60 + by_vector.place), 0)
      + coalesce(1.0 / (60 + by_words.place), 0), 4) AS score
FROM by_vector FULL JOIN by_words USING (id)
ORDER BY score DESC;
SQL

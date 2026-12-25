-- SQL from docs/guides/hybrid-search.md, run by .github/scripts/smoke.sh in the
-- vector database.

-- --8<-- [start:vector]
CREATE TABLE docs (id int primary key, content text, embedding vector(3));
INSERT INTO docs VALUES
  (1, 'PostgreSQL is a powerful database system', '[1,0,0]'),
  (2, 'BM25 is an effective ranking function', '[0.3,0.8,0]'),
  (3, 'Full text search with custom scoring', '[0,1,0]');
CREATE INDEX docs_hnsw ON docs USING hnsw (embedding vector_l2_ops);

SELECT id FROM docs ORDER BY embedding <-> '[0,1,0]' LIMIT 1;
-- --8<-- [end:vector]

-- --8<-- [start:bm25]
CREATE INDEX docs_bm25 ON docs USING bm25(content) WITH (text_config='english');

SELECT id FROM docs ORDER BY content <@> 'ranking function' LIMIT 1;
-- --8<-- [end:bm25]

-- --8<-- [start:combined]
WITH by_vector AS (
  SELECT id, row_number() OVER (ORDER BY distance) AS place
  FROM (SELECT id, embedding <-> '[0,1,0]' AS distance
        FROM docs ORDER BY distance LIMIT 20) AS nearest
), by_words AS (
  SELECT id, row_number() OVER (ORDER BY score) AS place
  FROM (SELECT id, content <@> 'ranking function' AS score
        FROM docs ORDER BY score LIMIT 20) AS best
  WHERE score < 0
)
SELECT id,
  round(coalesce(1.0 / (60 + by_vector.place), 0)
      + coalesce(1.0 / (60 + by_words.place), 0), 4) AS score
FROM by_vector FULL JOIN by_words USING (id)
ORDER BY score DESC;
-- --8<-- [end:combined]

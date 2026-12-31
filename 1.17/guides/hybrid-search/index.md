# Hybrid Search

odctl's PostgreSQL image adds pgvector for vector search and pg_textsearch for BM25 keyword ranking. Vector search finds the rows whose embeddings are nearest to a query embedding. BM25 is a ranking function that scores a text by how often it holds the query's words, weighted by how rare each word is. Both extensions are created in the `vector` database. Hybrid search runs both and combines their rankings. This guide does all three on one table of texts.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md).

| Endpoint                              | Address                                            |
| ------------------------------------- | -------------------------------------------------- |
| PostgreSQL from the host              | `127.0.0.1:5432`, user `user`, password `password` |
| PostgreSQL inside the `odctl` network | `postgres:5432`                                    |
| Database with both extensions         | `vector`                                           |

Start the profile and open `psql` in the container:

```bash
odctl up postgres
docker exec -it postgres psql -U user -d vector
```

______________________________________________________________________

## Vector Similarity with pgvector

This creates a table of three texts, each with its embedding, and returns the text nearest to `[0,1,0]`. In a real table a model computes the embeddings, of the texts and of the query. These have three dimensions so that you can compare them by eye:

```sql
CREATE TABLE docs (id int primary key, content text, embedding vector(3));
INSERT INTO docs VALUES
  (1, 'PostgreSQL is a powerful database system', '[1,0,0]'),
  (2, 'BM25 is an effective ranking function', '[0.3,0.8,0]'),
  (3, 'Full text search with custom scoring', '[0,1,0]');
CREATE INDEX docs_hnsw ON docs USING hnsw (embedding vector_l2_ops);

SELECT id FROM docs ORDER BY embedding <-> '[0,1,0]' LIMIT 1;
```

`<->` is the Euclidean distance, so the nearest row comes first, and the query returns id `3`. The index is an HNSW index: HNSW (hierarchical navigable small world) is a graph of the vectors in layers, which finds near neighbours without comparing the query with every row.

______________________________________________________________________

## Keyword Ranking with pg_textsearch

This adds a BM25 index on the texts and returns the best match for `ranking function`:

```sql
CREATE INDEX docs_bm25 ON docs USING bm25(content) WITH (text_config='english');

SELECT id FROM docs ORDER BY content <@> 'ranking function' LIMIT 1;
```

Ordering by `content <@> 'query'` puts the best BM25 match first, so the query returns id `2`. pg_textsearch works only when PostgreSQL preloads it, and odctl's compose file sets `shared_preload_libraries` to do that.

To use the extensions in another database, run `CREATE EXTENSION vector;` or `CREATE EXTENSION pg_textsearch;` there.

______________________________________________________________________

## Combine the Two Rankings

The two queries disagree: text `3` has the nearest embedding, and only text `2` holds the words. Their scores have different units, so this query adds up places and not scores. Each text gets `1 / (60 + place)` from each ranking that lists it, which is called reciprocal rank fusion:

```sql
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
```

Text `2` comes first, because it is second by vector and first by words:

```text
 id | score
----+--------
  2 | 0.0325
  3 | 0.0164
  1 | 0.0159
(3 rows)
```

Each inner query takes its best 20 rows, so both indexes can be used on a large table. `score < 0` leaves out the texts that hold none of the words, because `<@>` returns a negative number for a match and 0 for no match. The constant 60 is the usual choice: a larger one makes the first places count for less.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), connect to `postgres:5432` with the same user and password, for example `postgresql://user:password@postgres:5432/vector`. The `feast-vector` feature server of the `feast` profile keeps its online store in the same database and searches it with pgvector, as [Serve Vectors from the Stack](https://jaehyeon.me/odctl/latest/guides/feast-vector-retrieval/#serve-vectors-from-the-stack) shows.

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It runs the combined query on a table named `demo_docs`, which it drops and creates again on every run:

```bash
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
```

It prints the three texts' ids with their scores, id `2` first. The BM25 index build also prints `NOTICE` lines.

______________________________________________________________________

## Clean Up

```bash
odctl down postgres
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

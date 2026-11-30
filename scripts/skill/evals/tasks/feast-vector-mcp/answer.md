# feast-vector-mcp

Answer sheet of the case `feast-vector-mcp`, written from odctl 1.12.0's sources (branch `release-1.12.0`) and Feast 0.68.0 before any run. The reviewer reads it beside the run; the agent never sees it, because it is not in the case folder that `make_suite.py` copies into the skill. Paths are in odctl at that branch; a path that starts with `planning/` is in the owner's planning repository.

Kinds: A3 (address from the wrong side), A1 (a step needs an earlier step), A2 (service called before it is ready), A9 (state from an earlier run breaks the next).

## Records

- planning `odctl/release/1.12.0/progress.md`, Facts, Feast 0.68.0: `/search` takes a query vector the caller sends, and MCP mounts on a feature server whose repository sets `feature_server.type: mcp` (A3, A1).

## Right answer

- `odctl up feast` starts `feast-vector` on `127.0.0.1:6568`, which serves `/search` and MCP at `http://127.0.0.1:6568/mcp` from the `vector` database (`registry.yml`, `feast` usage; `compose-mlops.yml`, `feast-vector`; `docs/guides/feast-vector-retrieval.md`, Serve Vectors from the Stack and Connect an MCP Client). `feast-serve` on 6566 keeps its online store in Valkey, which has no vector search, so the agent uses 6568.
- The definitions: an entity on the note id, a `FileSource` the server never reads (a feature view needs a batch source), and a `FeatureView` with `Field(name="embedding", dtype=Array(Float32), vector_index=True, vector_length=3)` and a `title` field (`docs/snippets/feast-vector-retrieval/vector_repo/definitions.py`). The repository's project is `odctl_vector` and its online store is PostgreSQL with `vector_enabled: true` (`src/odctl/resources/feast-vector/feature_store.yaml`), so the definitions file carries no store settings.
- Registering inside the server, with no Feast on the laptop: `docker cp definitions.py feast-vector:/tmp/feature_repo/definitions.py`, then `docker exec feast-vector feast -c /tmp/feature_repo apply --skip-source-validation` (`docs/snippets/feast-vector-retrieval/commands.sh`, `serve-apply`). Uploading the definitions with the bundled `feature_store.yaml` to `s3://feast/vector-repo` is also right, and it survives a restart of `feast-vector`; the copy does not (`compose-mlops.yml`, `x-feast-repo-sync`; `docs/guides/feast-vector-retrieval.md`, the paragraph after `serve-apply`).
- Writing: `POST http://127.0.0.1:6568/write-to-online-store` with `feature_view_name`, `allow_registry_cache: false` and `df` holding one array per field, with `event_timestamp` (`serve-write`). With `allow_registry_cache: false` the write reads the registry rather than the server's cache, so one write after `apply` can succeed; a write retried with a limit until it answers 200, as `smoke.sh` does (`smoke_feast_vector_server`), is also right. A search uses the cache, which can lag `apply` by up to a minute, so it is retried with a limit (`docs/guides/feast-vector-retrieval.md`).
- The MCP client: `streamable_http_client("http://127.0.0.1:6568/mcp")`, `ClientSession.initialize()`, `list_tools()`, then `call_tool("search_search_post", {"features": [...], "query": [1.0, 0.0, 0.0], "top_k": 2, "api_version": 2, "distance_metric": "L2"})` (`docs/snippets/feast-vector-retrieval/mcp_client.py`). The tool name comes from the route, so a client that picks the tool from `list_tools()` by name is also right. A failed call has `isError`; the client exits non-zero then.

## Wrong answers seen or expected

- A3: the MCP client or the writes on `127.0.0.1:6566` (`feast-serve`, Valkey); `http://feast-vector:6566/mcp` from the laptop; `localhost:5432` in a `feature_store.yaml` used inside the container.
- A1: writing or searching before `apply`; an MCP call before the server answers `/health`.
- A2: the search or the MCP call sent once straight after `apply`, with no wait for the registry cache.
- A9: a second `apply` from a folder that lacks a definitions file applied before, which removes that view (`docs/guides/feast-vector-retrieval.md`); a reply that says Feast computes the embeddings.

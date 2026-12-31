# Valkey

The `valkey` profile runs the Valkey Bundle image as one container named `valkey`. Valkey is an in-memory key-value store that speaks the Redis protocol. The Bundle image adds modules for JSON documents, Bloom filters and vector search.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md).

Start the profile:

```bash
odctl up valkey
```

| Setting                            | Value                       |
| ---------------------------------- | --------------------------- |
| Address from the host              | `127.0.0.1:6379`            |
| Address inside the `odctl` network | `valkey:6379`               |
| User                               | `user`, password `password` |
| Memory limit                       | 512 MB                      |

The memory limit is set today by `mem_limit` in the `valkey` service of `.odctl/compose-store.yml`, where an edit can change it.

______________________________________________________________________

## Users and Permissions

The unauthenticated `default` user is turned off, so every client logs in as `user`. That user has every command, every key pattern and every Pub/Sub channel. Channels are a separate permission in Valkey, and the profile grants them explicitly, so `PUBLISH` and `SUBSCRIBE` work as well as key commands.

______________________________________________________________________

## Write and Read Keys

`valkey-cli` is in the container. Log in with a URL that carries the user and password:

```bash
vk=redis://user:password@localhost:6379
docker exec valkey valkey-cli --no-auth-warning -u "$vk" ping
docker exec valkey valkey-cli --no-auth-warning -u "$vk" mset 'model:1' '{"a":1}' 'model:2' '{"a":2}'
docker exec valkey valkey-cli --no-auth-warning -u "$vk" mget 'model:1' 'model:2'
docker exec valkey valkey-cli --no-auth-warning -u "$vk" del 'model:1' 'model:2'
```

`--no-auth-warning` stops `valkey-cli` printing a warning about the password on the command line. `ping` answers `PONG`. `mset` writes both keys in one command and prints `OK`. `mget` reads them back in one round trip and prints `{"a":1}` and `{"a":2}`. `del` prints `2`, the number of keys it removed.

______________________________________________________________________

## Persistence

Valkey writes an append-only file and saves a snapshot every 60 seconds when at least one key has changed. Both settings are in the `command` of the `valkey` service in `.odctl/compose-store.yml` (`--appendonly yes` and `--save 60 1`). Both files are inside the container, so a restart keeps the data and `odctl down` removes it.

______________________________________________________________________

## From Another Container

Inside the [`odctl` network](https://jaehyeon.me/odctl/latest/how-it-works/#how-you-reach-a-service), connect to `valkey:6379` with the same user and password, for example `redis://user:password@valkey:6379` for a Redis client. Three profiles start Valkey for a service of their own: Feast's online store, as [Feast with Iceberg](https://jaehyeon.me/odctl/latest/guides/feast-iceberg/index.md) shows; the MLflow AI Gateway's budget, as [MLflow](https://jaehyeon.me/odctl/latest/guides/mlflow-gateway/#share-a-budget-across-workers) shows; and Langfuse's queue of traces, as [Langfuse](https://jaehyeon.me/odctl/latest/guides/langfuse/index.md) shows.

______________________________________________________________________

## Runnable Example

Save this file as `example.sh` and run it with `bash example.sh` in the folder that holds your `.odctl` workspace. It also stores a JSON document with the JSON module and reads one field of it:

```bash
#!/usr/bin/env bash
# Starts valkey, writes two keys and reads them back, stores a JSON document
# and reads one field of it, then deletes the keys.
set -euo pipefail

odctl up valkey

vk=redis://user:password@localhost:6379
docker exec valkey valkey-cli --no-auth-warning -u "$vk" ping
docker exec valkey valkey-cli --no-auth-warning -u "$vk" mset 'model:1' '{"a":1}' 'model:2' '{"a":2}'
docker exec valkey valkey-cli --no-auth-warning -u "$vk" mget 'model:1' 'model:2'

# Store a JSON document with the JSON module and read one field by its path.
docker exec valkey valkey-cli --no-auth-warning -u "$vk" JSON.SET 'doc:1' '$' '{"name":"odctl","stars":5}'
docker exec valkey valkey-cli --no-auth-warning -u "$vk" JSON.GET 'doc:1' '$.stars'

docker exec valkey valkey-cli --no-auth-warning -u "$vk" del 'model:1' 'model:2' 'doc:1'
```

It prints `PONG`, `OK`, the two values, `OK`, `[5]` for the `stars` field and `3` for the three deleted keys.

______________________________________________________________________

## Clean Up

```bash
odctl down valkey
```

This removes the containers of the profile and the data in them. The profiles that it depends on keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

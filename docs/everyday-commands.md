# Everyday Commands

This page shows the commands you use once a stack runs: look at a profile before you start it, read its state and its logs, restart it and stop it. It continues with `kafka-lite` from [Getting Started](getting-started.md). The [CLI Reference](cli.md) lists every option.

## Look Before You Start

This lists each profile with its services and host ports:

```bash title="docs/snippets/getting-started/commands.sh:list-details"
odctl list -d
```

This shows what one profile runs: its compose file, the profiles it requires, its containers with their images, the host ports and how to reach each service:

```bash title="docs/snippets/getting-started/commands.sh:explain"
odctl explain kafka-lite
```

This shows the profiles `kafka-lite` would start, in order, without starting anything:

```bash title="docs/snippets/getting-started/commands.sh:dry-run"
odctl up kafka-lite --dry-run
```

The dry run prints which compose files and profiles it would start:

![odctl up kafka-lite --dry-run output](images/odctl-dry-run.png){ .screenshot }

## See the State

This prints the installed CLI version and whether Docker is reachable:

```bash title="docs/snippets/getting-started/commands.sh:info"
odctl info
```

The output has a title line, `Open Data Stack (ODCTL)`, then `CLI Version:` with the version and `Docker Daemon: ✅ Reachable`.

This lists every container odctl manages, from every profile, including one-shot containers that have finished, such as `odctl-init-deps`:

```bash title="docs/snippets/getting-started/commands.sh:ps-all"
odctl ps --all
```

## Read the Logs

This prints the last three log lines of one service, `connect`:

```bash title="docs/snippets/getting-started/commands.sh:logs"
odctl logs kafka-lite -s connect -n 3
```

Each line starts with the service name, such as `connect  | [2026-10-24 05:14:03,065] INFO [Worker clientId=connect-connect:8083, ...`. Leave out `-s connect` to read every service of the profile, and add `-f` to follow the logs until you press Ctrl+C. This prints the last two lines written between ten minutes and one second ago, each with a timestamp before it:

```bash title="docs/snippets/getting-started/commands.sh:logs-time"
odctl logs kafka-lite -s connect --since 10m --until 1s -t -n 2
```

`--since` and `--until` each take a time such as `2026-10-24T05:00:00` or a duration before now such as `10m`.

## Restart a Profile

This restarts the profile's containers and keeps them, with their data:

```bash title="docs/snippets/getting-started/commands.sh:restart"
odctl restart kafka-lite
```

It prints `Restarting containers...` and `Restart complete.` A restart does not apply an edit to a compose file or `.env`. `odctl recreate` replaces the containers to apply one, as [Change the Stack's Settings](guides/customise.md) shows. `odctl pull` downloads a profile's images before you start it, as [Which Images Run](how-it-works.md#which-images-run) shows.

## Preview a Stop

This prints what `odctl down` would stop, without stopping anything:

```bash title="docs/snippets/getting-started/commands.sh:down-dry-run"
odctl down kafka-lite --dry-run
```

With `--volumes`, the dry run also lists the named volumes that `odctl down --volumes` would remove, and adds a line for each container it stops that has unnamed volumes, with their number:

```bash title="docs/snippets/getting-started/commands.sh:down-volumes-dry-run"
odctl down kafka-lite --volumes --dry-run
```

```text
╭──────────────────────────────────────────────────────────────────────────────╮
│ Dry Run Teardown Plan                                                        │
╰──────────────────────────────────────────────────────────────────────────────╯
🛑 compose-kafka.yml
  └─ 💥 Stop Profile: kafka-lite
  └─ 🗑  Remove Volume: 3 unnamed volume(s) of connect
  └─ 🗑  Remove Volume: 3 unnamed volume(s) of kafka
🛑 compose-deps.yml
  └─ 💥 Stop Profile: deps
  └─ 🗑  Remove Volume: odctl-shared-deps
```

`kafka-lite` has no named volume of its own, and no other profile has a container, so the only named volume listed is the shared jar volume `odctl-shared-deps`. The dry run reads each container's volumes from Docker, so `connect` and `kafka` show their three unnamed volumes each, and a container with none, such as `karapace`, gets no line. Without Docker the dry run cannot count them, and says so. `odctl down --volumes` removes the shared jar volume with the last profile, and the unnamed volumes with their containers, as [Where Data Lives](how-it-works.md#where-data-lives) explains.

## Stop Everything

`odctl down` with a name leaves the profiles it depends on in place, as [Which Containers a Command Touches](how-it-works.md#which-containers-a-command-touches) explains. This stops every profile and also removes the named volumes, such as the shared jar volume `odctl-shared-deps`. It asks `Are you sure?` first, and stops only after you answer `y`:

```bash title="docs/snippets/getting-started/commands.sh:down-all"
odctl down --all --volumes
```

In a script, `--yes` answers the prompt:

```bash title="docs/snippets/getting-started/commands.sh:down-all-yes"
odctl down --all --volumes --yes
```

## JSON for Scripts

`list`, `explain`, `ps` and `info` print JSON with `--json`, which a script or an AI assistant reads more easily than a table. odctl prints the JSON on standard output and every warning on standard error, so a pipe receives only the JSON. [JSON Output](json-output.md) lists the keys of each command. The outputs below are cut where they show `...`.

`list` gives one object for each profile, and `starts` lists the profiles that `odctl up` starts:

```bash title="docs/snippets/getting-started/commands.sh:list-json"
# Print only kafka-lite; the full output lists every profile.
odctl list --json | python3 -c 'import json, sys; profiles = {p["profile"]: p for p in json.load(sys.stdin)}; print(json.dumps(profiles["kafka-lite"], indent=4))'
```

```text
{
    "profile": "kafka-lite",
    "stack": "kafka",
    ...
    "starts": [
        "deps",
        "kafka-lite"
    ],
    "services": [
        {
            "name": "connect",
            "image": "apache/kafka:4.3.2",
            "ports": [{"host": 8083, "container": 8083, "protocol": "tcp"}]
        },
        ...
    ]
}
```

`explain` gives the same object for one profile, with `usage`, `role` and `volumes` added. `usage` is text for people to read, not a value to parse:

```bash title="docs/snippets/getting-started/commands.sh:explain-json"
odctl explain kafka-lite --json | python3 -m json.tool
```

`ps` gives the containers. Like the table, it needs profile names or `--all`:

```bash title="docs/snippets/getting-started/commands.sh:ps-json"
odctl ps kafka-lite --json | python3 -m json.tool
```

```text
{
    "active_profiles": [
        "kafka-lite"
    ],
    "containers": [
        {
            "name": "connect",
            "service": "connect",
            "state": "running",
            "health": null,
            "ports": [{"host": 8083, "container": 8083, "protocol": "tcp"}]
        },
        ...
    ]
}
```

A missing health check is `null`. `active_profiles` lists the profiles you named whose services are all running, with their prerequisites from the same compose file. It never holds `deps`, and it leaves out a profile whose services all belong to another listed profile, such as `spark-lite` beside `spark-full`.

`info` also gives the image tag, the workspace, and odctl's own images with whether each is already on your machine:

```bash title="docs/snippets/getting-started/commands.sh:info-json"
odctl info --json | python3 -m json.tool
```

`stale_tag` in it is `null` unless the workspace's `TAG` differs from the CLI version and no `TAG` is set in the shell; then it shows the workspace's `TAG`.

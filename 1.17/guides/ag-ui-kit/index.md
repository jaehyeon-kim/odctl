# Agent Chat

The `ag-ui-kit` profile runs the gallery of [ag-ui-kit](https://jaehyeon.me/ag-ui-kit/), a page that lists agent apps and runs the ones that you open. An app is a chat and an agent, which is a program that lets a language model call tools, such as a database query. The two talk [AG-UI](https://docs.ag-ui.com/), an open protocol that Pydantic AI, LangGraph, CrewAI, Google ADK and other agent frameworks support.

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md). Start the gallery and the services of its examples:

```bash
odctl up ag-ui-kit desflow-lite
```

| Endpoint                                                 | Address                 |
| -------------------------------------------------------- | ----------------------- |
| Gallery from the host (user `user`, password `password`) | `http://127.0.0.1:8091` |
| Gallery inside the `odctl` network                       | `http://ag-ui-kit:8080` |

`odctl up ag-ui-kit` alone starts the gallery without PostgreSQL and desflow. Uploaded apps then work, and each example says which service it waits for.

______________________________________________________________________

## Open an Example

Each example is a full app with data that [desflow](https://jaehyeon.me/odctl/latest/guides/desflow/index.md) generates:

| Example                                                                                     | Who uses it                  | What it shows                                                | A message to send                                  |
| ------------------------------------------------------------------------------------------- | ---------------------------- | ------------------------------------------------------------ | -------------------------------------------------- |
| [Support Desk](https://jaehyeon.me/ag-ui-kit/latest/examples/support-desk/)                 | a customer of an online shop | orders, returns and refunds, with the orders beside the chat | "Where is my order?"                               |
| [Warehouse Operations](https://jaehyeon.me/ag-ui-kit/latest/examples/warehouse-operations/) | the manager of a warehouse   | simulated days that show how many people it needs            | "Orders wait too long. Would a third packer help?" |
| [Delivery Dispatch](https://jaehyeon.me/ag-ui-kit/latest/examples/delivery-dispatch/)       | a dispatcher of parcel vans  | the routes of five vans on a map                             | "Van 3 broke down. Who can take its stops?"        |

The page of each example has more messages to send, and explains its code.

The examples use the model `qwen3.5:4b` of [Ollama](https://ollama.com/) on your machine, which needs no key:

```bash
ollama pull qwen3.5:4b
```

Open `http://127.0.0.1:8091`, log in as `user` with the password `password`, and open Support Desk:

- **Data:** the gallery loads it again at each start, with dates that end today or yesterday. Changes that you made in an example are gone then.
- **Ollama on Linux:** it listens only on `127.0.0.1` at first, which no container reaches. Start it with `OLLAMA_HOST=0.0.0.0 ollama serve`. The gallery says so when Ollama does not answer.
- **Another model server:** `LLM_BASE_URL` names it, as [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/index.md) describes. The gallery needs no `ODCTL_HOST_GATEWAY`.

______________________________________________________________________

## Add an App

An app is a folder with an `app.yaml`, the program of the agent, the program of the chat, and a `requirements.txt`. This one answers questions about the databases of odctl's PostgreSQL. Save the four files in a folder `databases`:

```yaml
title: Databases
description: Answers questions about the databases of odctl's PostgreSQL
icon: 🗄️
model: ollama:qwen3.5:4b
agent: agent.py
web: web.py
```

```python
"""An agent that looks into odctl's PostgreSQL, and speaks AG-UI."""

import os

import psycopg
import uvicorn
from pydantic_ai import Agent
from pydantic_ai.ui.ag_ui import AGUIAdapter
from starlette.applications import Starlette
from starlette.routing import Route

# The gallery sets the model of app.yaml, and runs the agent in the odctl network
MODEL = os.environ.get("LLM_MODEL", "ollama:qwen3.5:4b")
DATABASE = os.environ.get(
    "DATABASE_URL", "postgresql://user:password@postgres:5432/odctl"
)

agent = Agent(
    MODEL,
    instructions="You answer questions about the databases of a PostgreSQL server.",
)


@agent.tool_plain
def list_databases() -> list[str]:
    """List the databases of the PostgreSQL server."""
    with psycopg.connect(DATABASE) as connection:
        rows = connection.execute("SELECT datname FROM pg_database ORDER BY datname")
        return [name for (name,) in rows]


async def run(request):
    """Answer one message of the chat."""
    return await AGUIAdapter.dispatch_request(request, agent=agent)


app = Starlette(routes=[Route("/", run, methods=["POST"])])

if __name__ == "__main__":
    uvicorn.run(
        app,
        host=os.environ.get("AGENT_HOST", "127.0.0.1"),
        port=int(os.environ.get("AGENT_PORT", "8000")),
    )
```

```python
"""The chat with the agent of agent.py."""

import os

from ag_ui_kit import ConversationStore, web

web.run(
    os.environ.get("AGENT_URL", "http://127.0.0.1:8000"),
    title="Databases",
    suggestions=["Which databases are there?"],
    conversations=ConversationStore("conversations.db"),
    port=int(os.environ.get("WEB_PORT", "8080")),
    show=False,
)
```

```text
ag-ui-kit[web]>=0.6.0
pydantic-ai-slim[ag-ui,openai,anthropic,google]>=2.84.0
psycopg[binary]>=3.2
uvicorn>=0.38.0
```

The button **Upload** takes a zip file of the folder. A command does the same from the folder that holds `databases`:

```bash
# Uploads the folder databases, and waits until its packages are installed.
export AG_UI_KIT_GALLERY_URL=http://127.0.0.1:8091
export AG_UI_KIT_PASSWORD=password
uvx --python 3.12 "ag-ui-kit[gallery]" apps upload databases
```

The gallery installs the packages in an environment of the app, so two apps can need different versions. Open Databases, and ask "Which databases are there?". The agent calls its tool and names them, such as `odctl` and `airflow`.

```bash
# The apps of the gallery, with their status.
uvx --python 3.12 "ag-ui-kit[gallery]" apps list
```

A second upload of the same title stands beside the first as `databases-2`. Delete an app on the page or with a command:

```bash
uvx --python 3.12 "ag-ui-kit[gallery]" apps delete databases
```

An app is code that runs in the container, in the `odctl` network. [Gallery](https://jaehyeon.me/ag-ui-kit/latest/server/gallery/) in the docs of ag-ui-kit describes every field of `app.yaml` and the limits of an upload.

______________________________________________________________________

## Choose a Model

Each app names its own model in `app.yaml`, with its provider. No setting of odctl changes it, and `LLM_MODEL` does not apply to an app. A model of Ollama needs no key. For a model in the cloud, set the key of its provider in the shell:

```bash
# Only the key of a provider that an app names is needed.
export ANTHROPIC_API_KEY="the key"
export OPENAI_API_KEY="the key"
export GOOGLE_API_KEY="the key"
odctl recreate ag-ui-kit
```

| `model` in `app.yaml`         | Key                 |
| ----------------------------- | ------------------- |
| `ollama:qwen3.5:4b`           | none                |
| `anthropic:claude-sonnet-5-6` | `ANTHROPIC_API_KEY` |
| `openai:gpt-5.6-sol`          | `OPENAI_API_KEY`    |
| `google:gemini-3.8-flash`     | `GOOGLE_API_KEY`    |

An app gets only the key of its own provider. To keep a key for every shell, run `odctl init` once and write it to `.odctl/.env`, which git should not track.

An example runs with another model as an app of yours. Download its folder, change `model` in `app.yaml`, and upload the folder. It is in the list as `support-desk-2`:

```bash
# Downloads the folder support-desk, whose app.yaml names the model.
uvx --python 3.12 ag-ui-kit examples get support-desk
```

______________________________________________________________________

## Connect an Agent

An agent that already runs needs no upload. This starts the agent of `databases` on your machine, in a terminal of its own:

```bash
AGENT_HOST=0.0.0.0 \
  DATABASE_URL=postgresql://user:password@127.0.0.1:5432/odctl \
  OLLAMA_BASE_URL=http://127.0.0.1:11434/v1 \
  uv run --no-project --python 3.12 --with-requirements databases/requirements.txt python databases/agent.py
```

`AG_UI_KIT_AGENT` holds its address as a container reaches it. An agent on your machine is at `host.docker.internal`, and one in a container on the `odctl` network at the name of the container, such as `http://my-agent:8000/`:

```bash
export AG_UI_KIT_AGENT=http://host.docker.internal:8000/
odctl recreate ag-ui-kit
```

The list then has the entry Agent, with a chat. `AGENT_HOST=0.0.0.0` lets a container reach the agent on Linux, and other computers on your network too. Keep your firewall closed to port 8000 if that matters.

The entry goes when the variable is empty again. `.odctl/.env` holds it for every shell, as with a key.

______________________________________________________________________

## Change the Look, the Login and the Headers

ag-ui-kit reads its settings from variables. Add them under `environment` of the service `ag-ui-kit` in `.odctl/compose-aieng.yml`:

| Variable                                    | Sets                                                                                                                                                                       |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `AG_UI_KIT_GALLERY_TITLE`                   | the title of the gallery                                                                                                                                                   |
| `AG_UI_KIT_GALLERY_IDLE`                    | the minutes after which an app without an open page stops, 15 without it                                                                                                   |
| `AG_UI_KIT_USER`, `AG_UI_KIT_PASSWORD`      | the login, `user` and `password` in odctl                                                                                                                                  |
| `AG_UI_KIT_USERS`                           | the path in the container of a file with a line `name:password` for each user, in place of the one login. Remove `AG_UI_KIT_USER` and `AG_UI_KIT_PASSWORD` when you add it |
| `AG_UI_KIT_TITLE`, `AG_UI_KIT_LOGO`         | the title and the picture of the agent in `AG_UI_KIT_AGENT`                                                                                                                |
| `AG_UI_KIT_COLORS`, `AG_UI_KIT_DARK_COLORS` | the colours of its chat by role, such as `primary=#0f766e`                                                                                                                 |
| `AG_UI_KIT_HEADERS`                         | the headers of each request to it, such as a token, one `Name: value` a line                                                                                               |

The look of an uploaded app is in its own `web.py`. This example changes the title of the gallery, and the chat of the connected agent. You can also make the change in an editor:

```bash
# Copies the files of odctl to .odctl, unless they are there already.
odctl init
# Adds a title for the gallery, and a title, a colour and a header for the agent.
python3 - <<'PY'
from pathlib import Path

file = Path(".odctl/compose-aieng.yml")
line = "      AG_UI_KIT_USER: user\n"
more = """      AG_UI_KIT_GALLERY_TITLE: Agents of the Team
      AG_UI_KIT_TITLE: Database Assistant
      AG_UI_KIT_COLORS: primary=#0f766e
      AG_UI_KIT_HEADERS: "Authorization: Bearer my-token"
"""
file.write_text(file.read_text().replace(line, line + more, 1))
PY
odctl recreate ag-ui-kit
```

A file, such as a logo or the list of users, has to be mounted into the container: add a line such as `- ./users.txt:/run/users.txt:ro` under `volumes`, with the path beginning at `.odctl`.

______________________________________________________________________

## Keep and Remove Apps

The volume `ag-ui-kit-data` holds the uploaded apps with the files that they write, such as `conversations.db` of Databases, and the conversations with the agent in `AG_UI_KIT_AGENT`. They stay when the container is replaced. The examples keep no conversation:

```bash
# Removes the container and starts a new one. The uploaded apps are still there.
odctl down ag-ui-kit
odctl up ag-ui-kit
```

`--volumes` removes them:

```bash
# Removes the container and the volume with the uploaded apps.
odctl down ag-ui-kit --volumes
```

The data of the examples is in PostgreSQL, and goes with it.

______________________________________________________________________

## Choose the Version

`AG_UI_KIT_VERSION` works as `DESFLOW_VERSION` does for desflow. While it is empty, `odctl up`, `odctl pull` and `odctl recreate` use the newest release, whose number they read from PyPI. A version in `.odctl/.env` or in the shell fixes it. The first version with the gallery is 0.6.0, and odctl refuses an earlier one. [Choose the Version](https://jaehyeon.me/odctl/latest/guides/desflow/#choose-the-version) in the desflow guide describes what happens when PyPI does not answer.

This shows the image that one version would run, without starting it:

```bash
AG_UI_KIT_VERSION=0.6.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
```

______________________________________________________________________

## Runnable Example

The gallery has an API at `/api/apps`, which takes the login as HTTP Basic. This program waits until the examples have their data, and prints each app. Save it as `example.py`, start the profiles, and run it with `python3 example.py`:

```python
"""Waits until the examples of the gallery have their data, and prints each app.

Start the gallery with `odctl up ag-ui-kit desflow-lite` first, then run
`python3 example.py`. It uses only the Python standard library.
"""

import base64
import json
import sys
import time
import urllib.request

API = "http://127.0.0.1:8091/api/apps"
LOGIN = base64.b64encode(b"user:password").decode()


def apps():
    """Return the apps of the gallery."""
    request = urllib.request.Request(API, headers={"Authorization": f"Basic {LOGIN}"})
    with urllib.request.urlopen(request) as response:
        return json.load(response)["apps"]


for _ in range(120):
    found = apps()
    examples = [app for app in found if app["group"] == "examples"]
    if all(app["status"] in ("ready", "running") for app in examples):
        break
    time.sleep(1)
else:
    # The reason names the service that does not answer
    sys.exit("\n".join(f"{app['title']}: {app['reason']}" for app in examples))

for app in found:
    print(f"{app['title']}, {app['model']}: {app['status']}")
```

```text
Delivery Dispatch, ollama:qwen3.5:4b: ready
Support Desk, ollama:qwen3.5:4b: ready
Warehouse Operations, ollama:qwen3.5:4b: ready
```

______________________________________________________________________

## Clean Up

```bash
odctl down ag-ui-kit desflow-lite
```

This removes the containers, and keeps the volume `ag-ui-kit-data`. PostgreSQL and SeaweedFS keep running; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

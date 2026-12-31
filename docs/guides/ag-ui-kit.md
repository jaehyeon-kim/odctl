# Agent Chat

The `ag-ui-kit` profile runs the gallery of [ag-ui-kit](https://jaehyeon.me/ag-ui-kit/), a page that lists agent apps and runs the ones that you open. An app is a chat and an agent, which is a program that lets a language model call tools, such as a database query. The two talk [AG-UI](https://docs.ag-ui.com/), an open protocol that Pydantic AI, LangGraph, CrewAI, Google ADK and other agent frameworks support.

![A browser opens the gallery ag-ui-kit on port 8091, which runs the three examples and the uploaded apps in one container; the examples read PostgreSQL, which the desflow server fills, each app calls its model in Ollama on the host or in the cloud, and the volume ag-ui-kit-data keeps the uploaded apps and the conversations](../assets/diagrams/path-ag-ui-kit.png)

This guide builds on [Getting Started](../getting-started.md). Start the gallery and the services of its examples:

```bash title="docs/snippets/ag-ui-kit/commands.sh:up"
odctl up ag-ui-kit desflow-lite
```

| Endpoint | Address |
| --- | --- |
| Gallery from the host (user `user`, password `password`) | `http://127.0.0.1:8091` |
| Gallery inside the `odctl` network | `http://ag-ui-kit:8080` |

`odctl up ag-ui-kit` alone starts the gallery without PostgreSQL and desflow. Uploaded apps that do not need them then work, and each example says which service it waits for.

---

## Open an Example

The gallery has three examples, with data that [desflow](desflow.md) generates:

| Example | Who uses it | What it shows | A message to send |
| --- | --- | --- | --- |
| [Support Desk](https://jaehyeon.me/ag-ui-kit/latest/examples/support-desk/) | a customer of an online shop | orders, returns and refunds, with the orders beside the chat | "Where is my order?" |
| [Warehouse Operations](https://jaehyeon.me/ag-ui-kit/latest/examples/warehouse-operations/) | the manager of a warehouse | simulated days that show how many people it needs | "Orders wait too long. Would a third packer help?" |
| [Delivery Dispatch](https://jaehyeon.me/ag-ui-kit/latest/examples/delivery-dispatch/) | a dispatcher of parcel vans | the routes of five vans on a map | "Van 3 broke down. Who can take its stops?" |

**1. Install [Ollama](https://ollama.com/download)** on your machine. It runs the language model of the examples, and needs no key. On Linux, start it with `OLLAMA_HOST=0.0.0.0 ollama serve`, because a container cannot reach it otherwise.

**2. Download the model:**

```bash title="docs/snippets/ag-ui-kit/commands.sh:model"
ollama pull qwen3.5:4b
```

**3. Open the gallery** at `http://127.0.0.1:8091`, and log in as `user` with the password `password`:

![The gallery with the three examples and the uploaded app Databases](../images/ag-ui-kit.png){ .screenshot }

**4. Open Support Desk.** The page shows the orders of a customer. Open the chat with the round button at the bottom right, and send "Where is my order?". The agent looks up the orders and answers.

The page of each example, which the table links to, has more messages to send and explains the code. The gallery loads the data of the examples again at each start, so a change that you made in an example is gone then.

---

## Add an App

An app is a folder with four files. This one answers questions about the databases of odctl's PostgreSQL, which `desflow-lite` has started.

### Save the Files

Make a folder `databases`, and save these four files in it. If you have run `odctl init`, you have them already: `cp -R .odctl/ag-ui-kit/databases .` copies the folder to the place where you are.

`app.yaml` has the title of the app and its settings:

```yaml title="src/odctl/resources/ag-ui-kit/databases/app.yaml"
title: Databases
description: Answers questions about the databases of odctl's PostgreSQL
icon: 🗄️
agent: agent.py
web: web.py

# Settings of the app. The programs read them in upper case, such as LLM_MODEL
env:
  # Replace this with a provider and a model
  llm_model: <provider>:<model>
  # The key of a cloud model. Leave it empty for Ollama
  llm_api_key:
  database_url: postgresql://user:password@postgres:5432/odctl

# Address and login of the gallery, for the upload command
gallery:
  url: http://127.0.0.1:8091
  user: user
  password: password
```

`agent.py` is the agent, with one tool that lists the databases:

```python title="src/odctl/resources/ag-ui-kit/databases/agent.py"
"""An agent that looks into odctl's PostgreSQL, and speaks AG-UI."""

import os

import psycopg
import uvicorn
from pydantic_ai import Agent
from pydantic_ai.models import infer_model
from pydantic_ai.providers import infer_provider_class
from pydantic_ai.ui.ag_ui import AGUIAdapter
from starlette.applications import Starlette
from starlette.routing import Route

# These three come from the section env in app.yaml
MODEL = os.environ["LLM_MODEL"]
API_KEY = os.environ.get("LLM_API_KEY")
DATABASE = os.environ["DATABASE_URL"]


def provider(name):
    """Return the provider that the model names, with the key when there is one."""
    kind = infer_provider_class(name)
    return kind(api_key=API_KEY) if API_KEY else kind()


agent = Agent(
    infer_model(MODEL, provider_factory=provider),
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

`web.py` is the chat:

```python title="src/odctl/resources/ag-ui-kit/databases/web.py"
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

`requirements.txt` names the Python packages of both programs:

```text title="src/odctl/resources/ag-ui-kit/databases/requirements.txt"
ag-ui-kit[web]>=0.6.0
pydantic-ai-slim[ag-ui,openai,anthropic,google]>=2.84.0
psycopg[binary]>=3.2
uvicorn>=0.38.0
```

### Choose a Model

In `app.yaml`, replace `<provider>:<model>` with a model from this table, or with another model of the same provider. For a model in the cloud, write its key after `llm_api_key:`.

| Provider | `llm_model` | `llm_api_key` |
| --- | --- | --- |
| Anthropic | `anthropic:claude-sonnet-5-6` | a key from the [Claude Console](https://platform.claude.com/settings/keys) |
| OpenAI | `openai:gpt-5.6-sol` | a key from the [OpenAI platform](https://platform.openai.com/api-keys) |
| Google | `google:gemini-3.8-flash` | a key from [Google AI Studio](https://aistudio.google.com/apikey) |
| Ollama | `ollama:qwen3.5:4b` | empty |

- **Key:** keep an `app.yaml` with a key out of git, for example with the line `databases/app.yaml` in `.gitignore`.
- **More settings:** any other entry that you add under `env` reaches the programs of the app too. An entry `page_size: 20` is the environment variable `PAGE_SIZE`.

### Upload the Folder

The command needs [uv](https://docs.astral.sh/uv/getting-started/installation/), which has `uvx`. Run it in the folder that holds `databases`:

```bash title="docs/snippets/ag-ui-kit/commands.sh:upload"
uvx --python 3.12 "ag-ui-kit[gallery]>=0.7.0" apps upload databases
```

It installs the packages of the app in the gallery, and ends with this line:

```text
uploaded Databases as databases: http://127.0.0.1:8091/open/databases
```

There are two other ways:

- **Virtual environment** with Python 3.11 or later: run `pip install "ag-ui-kit[gallery]>=0.7.0"` once, and then `ag-ui-kit apps upload databases`.
- **Browser:** compress the folder into a zip file, and choose it with the button **Upload** in the gallery. This needs no installation.

### Open the App

Open Databases in the gallery, and ask "Which databases are there?". The agent calls its tool and names them, such as `odctl` and `airflow`. If the app does not start, its entry in the list gives the reason.

### Change or Delete the App

To change the app, edit its files and upload the folder again. The new upload is in the list as `databases-2`, beside the first one. Delete the first one with the bin button of its entry, which also removes its conversations.

An app is code that runs in the container of the gallery, in the `odctl` network, so upload only code that you trust. [Gallery](https://jaehyeon.me/ag-ui-kit/latest/server/gallery/) in the docs of ag-ui-kit describes every field of `app.yaml` and the limits of an upload.

### Use Another Model in an Example

Download the folder of the example:

```bash title="docs/snippets/ag-ui-kit/commands.sh:example-get"
uvx --python 3.12 "ag-ui-kit>=0.7.0" examples get support-desk
```

In `support-desk/app.yaml`, change `llm_model` and `llm_api_key` under `env`, as in [Choose a Model](#choose-a-model). Then upload the folder `support-desk` in the same way as `databases`. It is in the list as `support-desk-2`.

---

## Connect an Agent

An agent that already runs, on your machine or in a container, needs only an `app.yaml`. The gallery makes the chat.

**1. Save this file** as `app.yaml` in a folder `my-agent`:

```yaml title="docs/snippets/ag-ui-kit/my-agent/app.yaml"
title: Order Assistant
description: An agent that runs on this computer
# Address of the agent, as the container of the gallery reaches it
agent: http://host.docker.internal:8000/

# Optional: colours of the chat
colors:
  primary: "#0f766e"
# Optional: headers of each request to the agent, such as a token
headers:
  Authorization: Bearer my-token

# Address and login of the gallery, for the upload command
gallery:
  url: http://127.0.0.1:8091
  user: user
  password: password
```

**2. Set `agent`** to the AG-UI address of the agent:

| Where the agent runs | Address |
| --- | --- |
| on your machine, on port 8000 | `http://host.docker.internal:8000/` |
| in a container `my-agent` on the `odctl` network | `http://my-agent:8000/` |

On Linux, an agent on your machine has to listen on `0.0.0.0`, not only on `127.0.0.1`. Other computers on your network can then reach it too.

**3. Set the look and the headers,** or remove `colors` and `headers`. `dark_colors` sets the colours of the dark look, and `logo` names a picture in the folder, such as `logo: logo.svg`.

**4. Upload the folder:**

```bash title="docs/snippets/ag-ui-kit/commands.sh:connect"
uvx --python 3.12 "ag-ui-kit[gallery]>=0.7.0" apps upload my-agent
```

```text
uploaded Order Assistant as order-assistant: http://127.0.0.1:8091/open/order-assistant
```

Open Order Assistant in the gallery, and send a message to the agent.

---

## Change the Gallery

The title of the gallery, its users and the time after which an unused app stops are in one file.

**1. Copy the files of odctl** to the folder `.odctl`:

```bash title="docs/snippets/ag-ui-kit/commands.sh:settings"
odctl init
```

**2. Edit `.odctl/ag-ui-kit/gallery.yaml`,** for example like this:

```yaml title="docs/snippets/ag-ui-kit/gallery.yaml"
# Settings of the ag-ui-kit gallery.

# Title of the page with the list of apps
title: Agents of the Team
# Minutes after which an app that nobody uses stops
idle_minutes: 30
# Name and password of each user
users:
  user: password
  maya: another-password
```

The gallery needs at least one user. If you change the name or the password of `user`, change it under `gallery` in each `app.yaml` too, because the upload command logs in with it.

**3. Apply the change:**

```bash title="docs/snippets/ag-ui-kit/commands.sh:apply"
odctl recreate ag-ui-kit
```

The gallery then has the new title, and both users can log in. Uploaded apps stay. The data of the examples is loaded again. If the gallery has not been started yet, `odctl up ag-ui-kit` applies the file, and this step is not needed.

---

## Keep and Remove Apps

The volume `ag-ui-kit-data` holds the uploaded apps and the conversations with them. They stay when the container is replaced. The examples keep no conversation:

```bash title="docs/snippets/ag-ui-kit/commands.sh:keep"
# Removes the container and starts a new one. The uploaded apps are still there.
odctl down ag-ui-kit
odctl up ag-ui-kit
```

`--volumes` removes them:

```bash title="docs/snippets/ag-ui-kit/commands.sh:remove"
# Removes the container and the volume with the uploaded apps.
odctl down ag-ui-kit --volumes
```

The data of the examples is in PostgreSQL, and goes with it.

---

## Choose the Version

`AG_UI_KIT_VERSION` works as `DESFLOW_VERSION` does for desflow. While it is empty, `odctl up`, `odctl pull` and `odctl recreate` use the newest release, whose number they read from PyPI. A version in `.odctl/.env` or in the shell fixes it. The first version that reads `gallery.yaml` is 0.7.0, and odctl refuses an earlier one. [Choose the Version](desflow.md#choose-the-version) in the desflow guide describes what happens when PyPI does not answer.

This shows the image that one version would run, without starting it:

```bash title="docs/snippets/ag-ui-kit/commands.sh:version"
AG_UI_KIT_VERSION=0.7.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
```

---

## Runnable Example

The gallery has an API at `/api/apps`, which takes the login as HTTP Basic. This program waits until the examples have their data, and prints each app. Save it as `example.py`, start the profiles, and run it with `python3 example.py`:

```python title="docs/snippets/ag-ui-kit/example.py"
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


examples = []
for _ in range(120):
    try:
        found = apps()
    except ConnectionError:  # the gallery is still starting
        time.sleep(1)
        continue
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

---

## Clean Up

```bash
odctl down ag-ui-kit desflow-lite
```

This removes the containers, and keeps the volume `ag-ui-kit-data`. PostgreSQL and SeaweedFS keep running; `odctl down --all` stops everything. [Where Data Lives](../how-it-works.md#where-data-lives) says what each command keeps.

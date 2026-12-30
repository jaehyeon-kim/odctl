# Agent Chat

The `ag-ui-kit` profile runs the web chat of [ag-ui-kit](https://github.com/jaehyeon-kim/ag-ui-kit) for any agent that speaks [AG-UI](https://docs.ag-ui.com/), an open protocol between an agent and its user interface. An agent is a program that lets a language model call tools, such as a database query. Pydantic AI, LangGraph, CrewAI, Google ADK and other agent frameworks support AG-UI.

The profile runs two containers and starts one other profile, `deps`, which creates the `odctl` network:

| Container        | What it does                                                               |
| ---------------- | -------------------------------------------------------------------------- |
| `ag-ui-kit`      | the web chat, which keeps the conversations in the volume `ag-ui-kit-data` |
| `shop-assistant` | an example agent, which answers questions about the orders of a shop       |

This guide builds on [Getting Started](https://jaehyeon.me/odctl/latest/getting-started/index.md) and [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/index.md). Run the commands in the folder that holds your `.odctl` workspace. Start the profile:

```bash
odctl up ag-ui-kit
```

| Endpoint                                                  | Address                       |
| --------------------------------------------------------- | ----------------------------- |
| Web chat from the host (user `user`, password `password`) | `http://127.0.0.1:8091`       |
| Web chat inside the `odctl` network                       | `http://ag-ui-kit:8080`       |
| Example agent inside the `odctl` network                  | `http://shop-assistant:8000/` |

______________________________________________________________________

## Chat with the Example Agent

The example agent needs a model that can call tools. Without one, it answers which setting is missing. `LLM_MODEL` in `.odctl/.env` names the model, and `LLM_BASE_URL` the server, which is Ollama on your machine unless you change it. This uses `qwen3:4b`, which `ollama pull qwen3:4b` downloads:

```bash
sed -i.bak 's|^LLM_MODEL=.*|LLM_MODEL="qwen3:4b"|' .odctl/.env
odctl recreate ag-ui-kit
```

Open `http://127.0.0.1:8091`, log in as `user` with the password `password`, and send "Which orders are late? Cancel order 1042.". The agent lists the orders, and asks before it cancels one:

A small model can answer wrongly or leave out a step. A larger one is more reliable.

______________________________________________________________________

## Connect an Agent

Save this agent as `agent.py`. It uses Pydantic AI, and its one tool lists the databases of odctl's PostgreSQL:

```python
"""An agent on your machine that looks into odctl's PostgreSQL, and speaks AG-UI."""

import os

import psycopg
import uvicorn
from pydantic_ai import Agent
from pydantic_ai.models.openai import OpenAIChatModel
from pydantic_ai.providers.openai import OpenAIProvider
from pydantic_ai.ui.ag_ui import AGUIAdapter
from starlette.applications import Starlette
from starlette.routing import Route

# Ollama on this machine. The agent runs outside Docker, so it uses 127.0.0.1.
MODEL_SERVER = os.environ.get("MODEL_SERVER", "http://127.0.0.1:11434/v1")
MODEL = os.environ.get("MODEL", "qwen3:4b")
DATABASE = "postgresql://user:password@127.0.0.1:5432/odctl"

agent = Agent(
    OpenAIChatModel(
        MODEL, provider=OpenAIProvider(base_url=MODEL_SERVER, api_key="none")
    ),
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
    # 0.0.0.0 lets a container reach the agent on Linux too
    uvicorn.run(app, host="0.0.0.0", port=8000)
```

Start PostgreSQL with `odctl up postgres`, then run the agent in a terminal of its own:

```bash
uv run --python 3.12 --with "pydantic-ai-slim[openai,ag-ui]>=2.84,<3" \
  --with "uvicorn>=0.58,<1" --with "psycopg[binary]>=3.2,<4" python agent.py
```

`AG_UI_KIT_AGENT` in `.odctl/.env` holds the address of the agent as a container reaches it. An agent on your machine is at `host.docker.internal`, and one in a container on the `odctl` network at the name of the container, such as `http://my-agent:8000/`. Point the chat to the agent in the other terminal:

```bash
sed -i.bak 's|^AG_UI_KIT_AGENT=.*|AG_UI_KIT_AGENT="http://host.docker.internal:8000/"|' .odctl/.env
odctl recreate ag-ui-kit
```

Ask "Which databases are there?". The agent calls its tool and names them, such as `odctl` and `airflow`.

On Linux, set `ODCTL_HOST_GATEWAY` to `true` first, as [Host Model Access](https://jaehyeon.me/odctl/latest/guides/local-models/#settings-by-platform) describes. The agent listens on `0.0.0.0`, so other computers on your network can reach it too. Keep your firewall closed to port 8000 if that matters.

Empty `AG_UI_KIT_AGENT` again to go back to the example agent.

______________________________________________________________________

## Change the Look, the Login and the Headers

ag-ui-kit reads its settings from variables, and the profile sets the ones above. Add others under `environment` of the service `ag-ui-kit` in `.odctl/compose-aieng.yml`:

| Variable                                    | Sets                                                                                                                                                       |
| ------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `AG_UI_KIT_TITLE`                           | the title of the chat, which is Chat without it                                                                                                            |
| `AG_UI_KIT_LOGO`                            | the web address of a picture before the title, or its path in the container                                                                                |
| `AG_UI_KIT_COLORS`, `AG_UI_KIT_DARK_COLORS` | colours by role, such as `primary=#0f766e`, for the light and the dark mode                                                                                |
| `AG_UI_KIT_MODE`                            | `light`, `dark`, or `system` for the mode of the browser                                                                                                   |
| `AG_UI_KIT_HEADERS`                         | the headers of each request to the agent, such as a token, one `Name: value` a line                                                                        |
| `AG_UI_KIT_USER`, `AG_UI_KIT_PASSWORD`      | the login, `user` and `password` in odctl                                                                                                                  |
| `AG_UI_KIT_USERS`                           | the path in the container of a file with a line `name:password` for each user, in place of the one login; each user then sees only their own conversations |

This example gives the chat a title and a colour, and sends a token to the agent. You can also make the change in an editor:

```bash
# Adds a title, a colour and a header for the agent to the chat's variables.
python3 - <<'PY'
from pathlib import Path

file = Path(".odctl/compose-aieng.yml")
line = "      AG_UI_KIT_USER: user\n"
more = """      AG_UI_KIT_TITLE: Database Assistant
      AG_UI_KIT_COLORS: primary=#0f766e
      AG_UI_KIT_HEADERS: "Authorization: Bearer my-token"
"""
file.write_text(file.read_text().replace(line, line + more, 1))
PY
odctl recreate ag-ui-kit
```

A file, such as a logo or the list of users, has to be mounted into the container: add a line such as `- ./users.txt:/run/users.txt:ro` under `volumes`, with the path beginning at `.odctl`.

______________________________________________________________________

## Keep and Remove Conversations

The list on the left of the chat holds your earlier conversations. They are in the volume `ag-ui-kit-data`, so they stay when the containers are replaced:

```bash
# Removes the containers and starts new ones. The conversations are still there.
odctl down ag-ui-kit
odctl up ag-ui-kit
```

`--volumes` removes them:

```bash
# Removes the containers and the volume with the conversations.
odctl down ag-ui-kit --volumes
```

______________________________________________________________________

## Choose the Version

`AG_UI_KIT_VERSION` works as `DESFLOW_VERSION` does for desflow. While it is empty, `odctl up`, `odctl pull` and `odctl recreate` use the newest release, whose number they read from PyPI. A version in `.odctl/.env` or in the shell fixes it. The first version with an image is 0.4.0. [Choose the Version](https://jaehyeon.me/odctl/latest/guides/desflow/#choose-the-version) in the desflow guide describes what happens when PyPI does not answer.

This shows the image that one version would run, without starting it:

```bash
AG_UI_KIT_VERSION=0.4.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
```

______________________________________________________________________

## Runnable Example

The image also holds the Python package, so a script can talk to the agent without a browser. Save this file as `example.sh`, start the profile, and run it with `bash example.sh`:

```bash
# Sends one message to the agent of the web chat, without a browser, and prints the
# answer. Start the chat with `odctl up ag-ui-kit` first, then run `bash example.sh`.
docker exec -i ag-ui-kit python - <<'PY'
import asyncio
import os

from ag_ui_kit import ChatSession


async def main():
    # The chat reads the address of its agent from the same variable
    session = ChatSession(os.environ["AG_UI_KIT_AGENT"])
    await session.send("Which orders are late?")
    print(session.items[-1].text)


asyncio.run(main())
PY
```

It prints the agent's answer. Without a model, the answer of the example agent starts like this:

```text
I have no language model yet. Set `LLM_MODEL` to the name of a model, such as `qwen3:4b`
```

______________________________________________________________________

## Clean Up

```bash
odctl down ag-ui-kit
```

This removes the containers and keeps the conversations. PostgreSQL keeps running if you started it; `odctl down --all` stops everything. [Where Data Lives](https://jaehyeon.me/odctl/latest/how-it-works/#where-data-lives) says what each command keeps.

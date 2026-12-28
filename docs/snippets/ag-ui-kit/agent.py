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

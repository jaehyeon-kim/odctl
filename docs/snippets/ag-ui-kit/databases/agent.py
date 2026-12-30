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

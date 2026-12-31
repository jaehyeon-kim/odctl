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

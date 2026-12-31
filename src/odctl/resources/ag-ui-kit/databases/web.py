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

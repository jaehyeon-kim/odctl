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

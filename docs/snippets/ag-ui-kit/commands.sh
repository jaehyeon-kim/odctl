# Commands of the ag-ui-kit guide, docs/guides/ag-ui-kit.md. The end-to-end tests run
# them in smoke_ag_ui_kit, .github/scripts/smoke.sh.

# --8<-- [start:up]
odctl up ag-ui-kit
# --8<-- [end:up]

# --8<-- [start:model]
sed -i.bak 's|^LLM_MODEL=.*|LLM_MODEL="qwen3:4b"|' .odctl/.env
odctl recreate ag-ui-kit
# --8<-- [end:model]

# smoke.sh starts the agent itself, in the background and with its model server stub.
# --8<-- [start:agent]
uv run --python 3.12 --with "pydantic-ai-slim[openai,ag-ui]>=2.84,<3" \
  --with "uvicorn>=0.58,<1" --with "psycopg[binary]>=3.2,<4" python agent.py
# --8<-- [end:agent]

# --8<-- [start:connect]
sed -i.bak 's|^AG_UI_KIT_AGENT=.*|AG_UI_KIT_AGENT="http://host.docker.internal:8000/"|' .odctl/.env
odctl recreate ag-ui-kit
# --8<-- [end:connect]

# --8<-- [start:settings]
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
# --8<-- [end:settings]

# --8<-- [start:keep]
# Removes the containers and starts new ones. The conversations are still there.
odctl down ag-ui-kit
odctl up ag-ui-kit
# --8<-- [end:keep]

# --8<-- [start:remove]
# Removes the containers and the volume with the conversations.
odctl down ag-ui-kit --volumes
# --8<-- [end:remove]

# --8<-- [start:version]
AG_UI_KIT_VERSION=0.4.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
# --8<-- [end:version]

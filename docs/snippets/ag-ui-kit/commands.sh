# Commands of the ag-ui-kit guide, docs/guides/ag-ui-kit.md. The end-to-end tests run
# them in smoke_ag_ui_kit, .github/scripts/smoke.sh.

# --8<-- [start:up]
odctl up ag-ui-kit desflow-lite
# --8<-- [end:up]

# smoke.sh leaves this out: a stub takes the place of Ollama there.
# --8<-- [start:model]
ollama pull qwen3.5:4b
# --8<-- [end:model]

# --8<-- [start:upload]
# Uploads the folder databases, and waits until its packages are installed.
export AG_UI_KIT_GALLERY_URL=http://127.0.0.1:8091
export AG_UI_KIT_PASSWORD=password
uvx --python 3.12 "ag-ui-kit[gallery]" apps upload databases
# --8<-- [end:upload]

# --8<-- [start:list]
# The apps of the gallery, with their status.
uvx --python 3.12 "ag-ui-kit[gallery]" apps list
# --8<-- [end:list]

# --8<-- [start:delete]
uvx --python 3.12 "ag-ui-kit[gallery]" apps delete databases
# --8<-- [end:delete]

# --8<-- [start:keys]
# Only the key of a provider that an app names is needed.
export ANTHROPIC_API_KEY="the key"
export OPENAI_API_KEY="the key"
export GOOGLE_API_KEY="the key"
odctl recreate ag-ui-kit
# --8<-- [end:keys]

# --8<-- [start:example-get]
# Downloads the folder support-desk, whose app.yaml names the model.
uvx --python 3.12 ag-ui-kit examples get support-desk
# --8<-- [end:example-get]

# smoke.sh starts the agent itself, in the background and with its model server stub.
# --8<-- [start:agent]
AGENT_HOST=0.0.0.0 \
  DATABASE_URL=postgresql://user:password@127.0.0.1:5432/odctl \
  OLLAMA_BASE_URL=http://127.0.0.1:11434/v1 \
  uv run --no-project --python 3.12 --with-requirements databases/requirements.txt python databases/agent.py
# --8<-- [end:agent]

# --8<-- [start:connect]
export AG_UI_KIT_AGENT=http://host.docker.internal:8000/
odctl recreate ag-ui-kit
# --8<-- [end:connect]

# --8<-- [start:settings]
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
# --8<-- [end:settings]

# --8<-- [start:keep]
# Removes the container and starts a new one. The uploaded apps are still there.
odctl down ag-ui-kit
odctl up ag-ui-kit
# --8<-- [end:keep]

# --8<-- [start:remove]
# Removes the container and the volume with the uploaded apps.
odctl down ag-ui-kit --volumes
# --8<-- [end:remove]

# --8<-- [start:version]
AG_UI_KIT_VERSION=0.6.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
# --8<-- [end:version]

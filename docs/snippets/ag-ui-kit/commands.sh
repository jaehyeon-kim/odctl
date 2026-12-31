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
uvx --python 3.12 "ag-ui-kit[gallery]>=0.7.0" apps upload databases
# --8<-- [end:upload]

# --8<-- [start:example-get]
uvx --python 3.12 "ag-ui-kit>=0.7.0" examples get support-desk
# --8<-- [end:example-get]

# --8<-- [start:connect]
uvx --python 3.12 "ag-ui-kit[gallery]>=0.7.0" apps upload my-agent
# --8<-- [end:connect]

# --8<-- [start:settings]
odctl init
# --8<-- [end:settings]

# --8<-- [start:apply]
odctl recreate ag-ui-kit
# --8<-- [end:apply]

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
AG_UI_KIT_VERSION=0.7.0 odctl explain ag-ui-kit | grep jaehyeon-kim/ag-ui-kit
# --8<-- [end:version]

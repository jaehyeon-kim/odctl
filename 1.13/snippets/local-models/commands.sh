# Commands from docs/guides/local-models.md. .github/scripts/smoke.sh runs the
# check, container, model, task and langfuse sections, with a model server stub on
# the runner at LLM_BASE_URL. The task and langfuse sections use the MODEL that
# the model section sets, so smoke.sh runs the model section before each.

# smoke.sh does not run the two Ollama sections: they change the host's Ollama
# service. They are Ollama's own steps (docs.ollama.com/faq).
# --8<-- [start:ollama-macos]
launchctl setenv OLLAMA_HOST "0.0.0.0:11434"
# Then quit Ollama and start it again.
# --8<-- [end:ollama-macos]

# --8<-- [start:ollama-linux]
sudo systemctl edit ollama.service
# In the editor, add these two lines, then save and exit:
#   [Service]
#   Environment="OLLAMA_HOST=0.0.0.0:11434"
sudo systemctl daemon-reload
sudo systemctl restart ollama
# --8<-- [end:ollama-linux]

# smoke.sh does not run the two .env sections: the e2e workflow sets both values
# in the job's environment, which Compose reads before .env.
# --8<-- [start:gateway-flag]
sed -i.bak 's|^ODCTL_HOST_GATEWAY=.*|ODCTL_HOST_GATEWAY="true"|' .odctl/.env
# --8<-- [end:gateway-flag]

# --8<-- [start:base-url]
sed -i.bak 's|^LLM_BASE_URL=.*|LLM_BASE_URL="http://host.docker.internal:1234/v1"|' .odctl/.env
# --8<-- [end:base-url]

# --8<-- [start:check]
odctl check llm
odctl check llm --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["models"])'
# --8<-- [end:check]

# --8<-- [start:container]
# The models the server lists, as the airflow container reaches it.
docker exec airflow sh -c 'curl -s "$LLM_BASE_URL/models"'
# --8<-- [end:container]

# --8<-- [start:model]
# The first model the server lists, made the services' default in .env. A server
# that lists none leaves .env as it is.
MODEL=$(odctl check llm --json | python3 -c 'import json, sys; m = json.load(sys.stdin)["models"]; print(m[0]) if m else sys.exit("The server lists no model: pull one first, such as ollama pull llama3.2")')
[ -n "$MODEL" ] && sed -i.bak "s|^LLM_MODEL=.*|LLM_MODEL=\"$MODEL\"|" .odctl/.env
# --8<-- [end:model]

# --8<-- [start:task]
# Run the task's function once in the airflow container, with that model. The
# running container still has the old LLM_MODEL until it is recreated.
docker exec -i -e LLM_MODEL="$MODEL" airflow python - < llm_task.py
# --8<-- [end:task]

# --8<-- [start:langfuse]
# Langfuse answers 201 for a new connection and 200 for an update. Its secretKey
# is required; a server that needs no key ignores it.
curl -s -o /dev/null -w '%{http_code}\n' -X PUT -u pk-lf-odctl:sk-lf-odctl \
  -H 'Content-Type: application/json' \
  -d "{\"provider\": \"host\", \"adapter\": \"openai\", \"secretKey\": \"none\", \"baseURL\": \"$(docker exec langfuse-web printenv LLM_BASE_URL)\", \"customModels\": [\"$MODEL\"], \"withDefaultModels\": false}" \
  http://127.0.0.1:3005/api/public/llm-connections
# --8<-- [end:langfuse]

# --8<-- [start:trino-model]
# Recreate Trino so that its ai catalog reads LLM_MODEL from .env.
odctl recreate trino
# --8<-- [end:trino-model]

# --8<-- [start:trino]
# Catalogs load a minute or so after Trino starts; until then this fails.
docker exec trino trino --execute "SELECT ai.ai.ai_gen('Say hello in five words.')"
# --8<-- [end:trino]

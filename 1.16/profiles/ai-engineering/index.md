# AI Engineering

______________________________________________________________________

## Langfuse

Profiles: `langfuse`. Stack `aieng`, defined in `compose-aieng.yml`.

### langfuse

Depends on: `postgres`, `storage`, `ch-lite`, `valkey`. `odctl up langfuse` also starts: `ch-lite`, `deps`, `postgres`, `storage`, `valkey`.

```text
• Langfuse UI (Credentials: user@odctl.io / password):
  - External (host): http://127.0.0.1:3005
  - Internal (Docker): http://langfuse-web:3000
• OTLP endpoint for traces, over HTTP:
  - External (host): http://127.0.0.1:3005/api/public/otel
  - Internal (Docker): http://langfuse-web:3000/api/public/otel
• MCP endpoint, with the project keys as the login:
  http://127.0.0.1:3005/api/public/mcp
• Project keys: public key pk-lf-odctl, secret key sk-lf-odctl, sent as
  HTTP Basic auth. Send the header x-langfuse-ingestion-version: 4 so
  Langfuse shows a trace at once, not up to 10 minutes later.
• Starts ch-lite, so it cannot run beside ch-full.
```

| Service           | Image                             | Host:container ports | Memory limit |
| ----------------- | --------------------------------- | -------------------- | ------------ |
| `langfuse-web`    | `langfuse/langfuse:4.72.0`        | `3005:3000`          | `2g`         |
| `langfuse-worker` | `langfuse/langfuse-worker:4.72.0` | none                 | `2g`         |

______________________________________________________________________

## ag-ui-kit

Profiles: `ag-ui-kit`. Stack `aieng`, defined in `compose-aieng.yml`.

### ag-ui-kit

Depends on: `deps`. `odctl up ag-ui-kit` also starts: `deps`.

```text
• Web chat (Credentials: user / password):
  - External (host): http://127.0.0.1:8091
  - Internal (Docker): http://ag-ui-kit:8080
• Example agent shop-assistant, which answers questions about the orders
  of a shop at http://shop-assistant:8000/ inside Docker. It calls the
  model in LLM_MODEL on the model server at LLM_BASE_URL, both in .env.
  Without LLM_MODEL it answers which key to set.
• Your own agent: set AG_UI_KIT_AGENT in .env to its AG-UI endpoint, such
  as http://host.docker.internal:8000/ for an agent on your machine.
• Conversations stay in the volume ag-ui-kit-data, which
  `odctl down ag-ui-kit --volumes` removes.
• AG_UI_KIT_VERSION in .env fixes the version, 0.4.0 or later. Empty means
  the newest release at each `odctl up`.
```

| Service          | Image                                                | Host:container ports | Memory limit |
| ---------------- | ---------------------------------------------------- | -------------------- | ------------ |
| `ag-ui-kit`      | `ghcr.io/jaehyeon-kim/ag-ui-kit:<ag-ui-kit version>` | `8091:8080`          | `512m`       |
| `shop-assistant` | `ghcr.io/jaehyeon-kim/ag-ui-kit:<ag-ui-kit version>` | none                 | `512m`       |

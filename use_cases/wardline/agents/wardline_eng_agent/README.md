# Agent Manager sample agent: a Python agent and its UI, run on your own machine

A small, readable agent you can run in two minutes and then copy to build your own. It runs on your laptop
("externally hosted"), and everything it uses comes from **WSO2 Agent Manager**:

| What | From Agent Manager | In `config.env` |
|---|---|---|
| LLM | your agent's **LLM configuration** (a proxy on the Agent Manager gateway; the gateway holds the provider key) | `LLM_URL`, `LLM_API_KEY`, `LLM_MODEL` |
| Tools | your agent's **MCP configuration** (an MCP server on the gateway, Agent ID security) | `MCP_URL` |
| Identity | your agent's **Agent ID** (OAuth client). Its token gets the MCP scopes held by the roles assigned to the agent | `AGENTID_CLIENT_ID`, `AGENTID_CLIENT_SECRET`, `AGENTID_TOKEN_ENDPOINT`, `AGENTID_SCOPES` |
| Traces | your agent's **Traces** page (optional) | `OTEL_ENDPOINT`, `OTEL_API_KEY` |

## Run it

1. In Agent Manager, create (or open) your agent with an LLM configuration, an MCP configuration and an Agent ID.
   Give a role to the agent that holds one of the MCP server's scopes (Agent ID → Roles).
2. Copy the config file and fill it in. Each value says where to find it in the console:
   ```bash
   cp config.example.env config.env
   ```
3. Ask the demo owner for `k8demo-root-ca.crt` (put it in this folder) and for the Agent Manager lines for
   `/etc/hosts` (`default-default.agents…`, `default-idp…`).
4. Start both the agent and the UI:
   ```bash
   ./start.sh
   ```
   Open **http://localhost:3000**. Ctrl-C stops both. The first run creates `.venv` and installs the packages.

Needs Python 3.10–3.13 (`brew install python@3.12` on macOS). Both servers listen on 127.0.0.1 only, because there
is no login.

## What to try

1. Ask something that only reads. The chips under the answer show `Agent ID token` with the scopes granted, then
   each MCP tool call (green = allowed).
2. Ask it to change something that needs a scope no assigned role holds. The gateway refuses the tool (red chip, 403).
   The agent reports the refusal.
3. Assign a role holding that scope (Agent ID → Roles), and ask again. The next turn mints a new token, so the call
   is allowed with no restart.
4. Agent Manager → your agent → **Traces**: one `invoke_agent` span per question, with the LLM `chat` spans and the
   `execute_tool` spans under it.

## Build your own

```
config.example.env   every setting, with where to find it in Agent Manager
start.sh             checks the settings, creates .venv, starts agent (:8000) and UI (:3000)
agent/               the Python agent: an HTTP API, no UI
  main.py              FastAPI: /info /chat /tokens /reset /health
  agent.py             the prompt and the tool-calling loop  ← start here
  agent_identity.py    Agent ID token: client_credentials, resource = the MCP URL
  mcp_client.py        MCP streamable-HTTP client; a 401/403 from the gateway becomes "refused"
  tracing.py           Traceloop → Agent Manager (header x-amp-api-key); agent and tool spans
  config.py            reads config.env
ui/                  the UI: static HTML/JS that only calls the agent's API
  index.html, app.js, style.css
  serve.py             serves the folder and /config.js (the agent's port)
```

- **Another prompt or MCP server:** set `SYSTEM_PROMPT`, `SAMPLE_QUESTIONS` and `AGENTID_SCOPES` in `config.env`.
  The built-in prompt targets GitHub only when `GITHUB_OWNER` and `GITHUB_REPO` are set.
- **Another agent framework** (LangGraph, CrewAI, …): replace `agent.py`. Keep the three Agent Manager pieces:
  - Call the LLM at `LLM_URL` with header `API-Key`; it is OpenAI-compatible.
  - Mint a token per turn with `mint_token()`.
  - Call the MCP server with `Authorization: Bearer <token>`.
- **Another UI:** call the API directly:
  ```bash
  curl -s localhost:8000/chat -H 'Content-Type: application/json' -d '{"message":"hello","sessionId":"s1"}'
  ```

## Gotchas

- The token request must send `resource=<MCP URL>`. Without it the identity provider grants no scopes, and every
  tool call is refused.
- `AGENTID_SCOPES` asks for scopes; the token only gets those that the agent's assigned roles hold. "No scopes" in the
  UI means no role is assigned.
- The tracing packages are pinned to Agent Manager's own versions (see `agent/requirements.txt`); newer
  `opentelemetry-sdk` versions break `traceloop-sdk` 0.62.4.

## Demo owner: Wardline setup

`use_cases/wardline/scripts/40-setup-agent-manager-github-agent.sh` creates the Wardline agent in Agent Manager:

- provider `wardline-openai`
- MCP server `wardline-githubmcp` with scopes `issue-read` and `issue-write`
- roles `wardline-github-reader` (assigned) and `wardline-github-writer` (not assigned)

It writes the values to `credentials.json`. Then:

```bash
./start.sh --from-credentials   # writes config.env from credentials.json
./start.sh
```

The default sample questions are for that agent. To let the agent write, assign `wardline-github-writer`; remove it
again after the demo.

Agent Manager 2026.11.0 setup gotchas:

- **Provider security.** A provider created through the API without `security.apiKey` gives agent proxies that
  accept calls with no key. The script sets it. To fix one afterwards:
  1. `PUT /llm-providers/<uuid>` (the UUID, not the handle).
  2. Redeploy the provider.
  3. Delete and recreate the agent's LLM configuration.
- **Scope lookup.** `GET /mcp-proxies/<id>/scopes/<action>` returns 405; use the list.
- **Agent creation.** `amctl agent create --provisioning external` rejects `--subtype`, and prints the tracing key.

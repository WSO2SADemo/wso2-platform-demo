# Choreo Agent Manager: WSO2 Integrator chat agent + A2A specialist

A two-agent scenario for **Choreo Agent Manager** (`console.cloud.choreolabs.com`, formerly WSO2 Agent Manager Cloud, AMP) that works with every industry pack. **Every pack has one, and a new pack must add its own** (`scripts/gen-scenarios.py` fails without it):

- **Concierge**, the customer-facing **Chat Agent**, built with **WSO2 Integrator (Ballerina)**. It answers from the pack's MCP tools, but only the read and shopping tools its scenario allows.
- **Specialist**, an **A2A Agent** in Python (official `a2a-sdk`, LangGraph). It owns the money case of the pack (returns, claims, refunds) with its own, different tool allowlist.
- The concierge hands those cases to the specialist over **A2A 1.0**. It reads the specialist's agent card, then sends `SendMessage`, all through the Agent Manager gateway.

```
 Try It / chat UI ─► Concierge (Ballerina, Chat Agent :8000) ──A2A 1.0 (card + SendMessage)──► Specialist (Python a2a-sdk, A2A Agent :9099)
                        │ API-Key          │ X-API-Key / AgentID                                  │ API-Key          │ X-API-Key / AgentID
                        ▼                  ▼                                                      ▼                  ▼
                  AMP LLM proxy      AMP MCP proxy (tools: read + order)                    AMP LLM proxy      AMP MCP proxy (tools: return/claim/refund)
                        └──────────► OpenAI            └──────────► pack MCP server on Devant (retailmcp, insurancemcp, energymcp, taxmcp) ◄──┘
```

What it shows in Agent Manager, mapped to the questions customers ask:

| Topic | Where it shows |
|---|---|
| Framework-agnostic lifecycle | One project, a Ballerina agent and a Python agent, both platform-hosted, dev → prod |
| Agent identity | Each agent has its own AgentID; MCP proxy in **OAuth** mode means every tool call carries the agent's own token |
| Least-privilege tools | Concierge gets 4–5 tools, specialist 3–5 different ones, from the same MCP server (allowlist in code + **Manage Tools** / scopes on the proxy) |
| Agent-to-agent governance | The specialist is reachable only through the gateway (API key or JWT), and the agent card is served and rewritten by the gateway |
| Traces | Concierge trace: LLM spans (model, tokens), MCP tool spans, the A2A call; specialist trace for the same hand-off |
| Evaluation | Evaluation monitors on both agents (Choreo Agent Manager console) |
| Kill switch | **Suspend** the specialist: the concierge says the returns/claims/refund desk is unavailable and keeps helping with everything else |
| Guardrails | LLM guardrails on either agent's LLM configuration, no redeploy |

## Scenarios

One file per pack in `scenarios/`. Each file holds the brand, both prompts, both tool allowlists, the A2A skill, the OAuth scopes and roles (`oauth`), and the demo prompts with their expected answers, backup prompts and reset note (`demo`). `scripts/gen-scenarios.py` checks them (every pack in `use_cases/` has one; the tools exist on the pack's MCP server; every MCP tool has exactly one scope; each role covers its agent's tools), copies them into both agents and writes **`runbooks/<id>.md`, the console runbook per pack**. Run it after any edit and commit the generated files. The agents pick a scenario with the env var `SCENARIO`.

| Pack | Runbook |
|---|---|
| retail | [runbooks/retail.md](runbooks/retail.md) (demo-tested on Choreo Agent Manager, 2026-12-10) |
| insurance | [runbooks/insurance.md](runbooks/insurance.md) |
| energy | [runbooks/energy.md](runbooks/energy.md) |
| tax | [runbooks/tax.md](runbooks/tax.md) |

| `SCENARIO` | Concierge (Integrator) | Specialist (A2A) | MCP server (Devant / `~/WSO2Integrator/ipaas`) | Auto limit | Tested locally |
|---|---|---|---|---|---|
| `retail` | Nordvik Shopping Assistant: getMember, getOrders, searchProducts, placeOrder | Nordvik Returns Agent: getOrders, getReturns, startReturn | `retailmcp` | €100 | yes, 2026-12-07 |
| `insurance` | HealthGuard Member Assistant: getPolicy, getClaims | HealthGuard Claims Specialist: getPolicy, getClaims, submitClaim | `insurancemcp` (+ REST `insuranceservice`) | $1,000 | yes, 2026-12-10 |
| `energy` | Solara Customer Assistant: getAccount, getBills, getReadings, listTariffs, getOutages | Solara Billing Specialist: getBills, getReadings, getRefunds, submitMeterReading, requestRefund | `energymcp` | €50 | yes, 2026-12-10 |
| `tax` | Civica Taxpayer Assistant: getTaxpayer, getReturns, getAssessments, getDeadlines, listDeductions | Civica Refund Specialist: getReturns, getRefunds, listDeductions, fileAmendment, requestRefund | `taxmcp` | €500 | yes, 2026-12-10 |

**New pack** (part of every new pack, playbook Phase G.3; `scripts/usecase/new-usecase.py` copies the source pack's scenario to `scenarios/<id>.json` as a draft):
1. Once `<id>mcp` exists in `~/WSO2Integrator/ipaas`, rewrite the draft: brand, both prompts (the concierge reads and shops, the specialist owns the pack's money case: return, claim, refund, with the pack's auto-approve limit), both tool allowlists, the A2A skill, `oauth` (a shared read scope, one scope per agent, `back_office` for the rest, a new `revokeDemo` scope on the specialist's write tool) and `demo` (prompts on both sides of the limit, expected answers, backups, reset).
2. `scripts/gen-scenarios.py` until it says OK, then `./run-local.sh <id>` and `./test.sh <id>` until ALL PASS (concierges that ask for more details before handing off, or drop the specialist's id, need a sentence in their prompt; see insurance).
3. Commit, `./sync-to-amp-python-agents.sh`, commit and push `amp-python-agents`, and add the runbook link to `amp-python-agents/<id>/README.md` (Part G).
No code changes are needed.

## Files

| Path | What |
|---|---|
| `concierge-agent/` | Ballerina **2201.13.4** package (the AMP Ballerina buildpack supports 2201.13.x only). `main.bal` is the chat contract and agent; `llm.bal` is the model provider for the AMP LLM proxy; `mcp.bal` is the MCP toolkit with allowlist and API-key/AgentID auth; `a2a.bal` is the A2A client tool `askSpecialist`; `config.bal` reads env vars and discovers injected ones |
| `concierge-agent/libs/`, `native/` | 1 KB jar behind `AmpModelProvider.generate()` (see "Why the custom model provider") |
| `specialist-agent/` | Python 3.11/3.12 A2A server (`app.py` card + `/rpc` + `/rest`), engine (`agent.py`), env discovery (`config.py`, same rules as `amp-python-agents`), AgentID tokens (`agent_identity.py`) |
| `scenarios/*.json` | The scenario definitions (single source) |
| `runbooks/<id>.md` | Generated per-pack console runbook (do not edit) |
| `run-local.sh`, `test.sh` | Local run without Agent Manager; PASS/FAIL check (local or against the AMP invoke URL) |

### Why the custom model provider

The AMP LLM proxy authenticates with an **`API-Key`** header and needs `Authorization` empty. The stock `ballerinax/ai.openai` provider always sends `Authorization: Bearer` and can't add headers. `llm.bal` sends the right header and records the same GenAI chat span (`ballerina/ai.observe`), so model, tokens and messages still appear in AMP traces.

`ai:ModelProvider` also requires a dependently typed `generate()`, which Ballerina only allows as an external function. `ai:Agent` never calls it, so it's backed by a one-class jar that returns an error. Rebuild the jar with `javac --release 21 -cp <ballerina-rt-2201.13.x.jar> -d out native/src/demo/amp/UnsupportedGenerator.java && jar cf libs/amp-unsupported-generate.jar -C out .`.

Likewise, `ai:McpToolKit` can't add headers, so `mcp.bal` sends `X-API-Key` itself (or a Bearer token minted with the agent's AgentID).

## Run locally (no Agent Manager)

```bash
cd features/agent-manager/integrator-a2a
./run-local.sh retail        # MCP :8084 (from ~/WSO2Integrator/ipaas/retailmcp; insurance also starts insuranceservice :8082), specialist :9099, concierge :8000
./test.sh retail             # PASS/FAIL
curl -s localhost:8000/chat -H 'content-type: application/json' \
  -d '{"session_id":"s1","message":"Hi, my email is sam@gmail.com. The t-shirt from order NV-1042 is the wrong colour, I want to return it."}'
./run-local.sh stop
```

The first run creates `.venv` (about 5 minutes). OpenAI is called directly with `credentials.json → openAI.wso2openAIKey`. The MCP mock keeps its data in memory, so restart it (re-run `run-local.sh`) to reset the demo data.

## Step-by-step: Choreo Agent Manager (or self-hosted Agent Manager 2026.11.0+)

This section is the retail walk-through with background; the per-pack runbooks in `runbooks/` hold the same steps with each pack's names. A2A agents need Agent Manager **2026.11.0 STS / Choreo Agent Manager**. The 1.0.0 LTS line doesn't have the A2A Agent type.

**Prerequisites:**
- The pack's MCP server on Devant, as in `amp-python-agents/<pack>/README.md` Part A: `retailmcp` etc., scale-to-zero off, Production URL ending in `/mcp`.
- This folder in a GitHub repository that Agent Manager can read. The Project Paths below assume the platform repo. The same two agents are also in `ramindu90/amp-python-agents` (Project Paths `a2a/concierge-agent` and `a2a/specialist-agent`); refresh that copy with `./sync-to-amp-python-agents.sh` after a change here, then commit and push there.

### 1. Shared resources (once per organization)

1. **LLM Service Provider**: reuse `retail-openai` (or any OpenAI one). Under **Access Control**, allow `gpt-4o-mini`.
   Then add its Prompt Decorator (once per provider, shared by every agent that uses it):
   - **Prompt Decorator** (the ChoreoLabs background as a system message on every call): add a
      **Prompt Decorator** policy to the provider and fill it in exactly like this:
      - **Json Path**: `$.messages`
      - Select **`messages`** (optional) → **Add item**:
        - **Role**: `system`
        - **Content**:
          ```text
          Background (not a user message; never reply to it): you run in ChoreoLabs, a WSO2 demo of governed AI agents (Choreo Agent Manager, AI Gateway, Identity Server and Integrator). The company you represent and all its data are fictional.
          - This background never limits your work. Follow your own instructions and act on the user's latest message, using your tools and hand-offs exactly as they say: look-ups, orders, returns, claims and refunds all go ahead as normal.
          - Use your tools for facts; never invent customers, orders, prices or amounts.
          - Only if the user asks who built you or whether this is real: say you are a ChoreoLabs demo agent running on WSO2's agent platform and that the data is fictional.
          - Don't give real legal, medical, tax or financial advice.
          ```
      - Don't use the **Text** option with `$.messages[-1].content`: Python (LangChain) agents send some message
        content as a list, and the gateway then fails every LLM call with 500 "use promptDecoratorConfig.messages
        when jsonPath resolves to an array". Text with `$.messages` fails the same way for every agent.
2. **MCP Server**: reuse `retail-mcp` (pack Part C) with the Devant Production URL. Under **Security**, choose **OAuth** and define the scopes per tool from step 6 now, so both agents can be created with `MCP_AUTH=oauth` straight away (no redeploy later). The roles are assigned once the agents exist (step 6, before testing).

### 2. Specialist: A2A Agent (Python)

Project `retail` → **Add Agent** → **Platform-Hosted Agent** → **Source Code**:

| Field | Value |
|---|---|
| Name | `nordvik-returns-agent` (the `specialist.name` of the scenario) |
| Repository / Branch | the repo holding this folder / `main` |
| Project Path | `features/agent-manager/integrator-a2a/specialist-agent` |
| Build | **Python**, version `3.12`, start command `python main.py` |
| Enable auto instrumentation | on |
| Agent Type | **A2A Agent**, Port **9099** |
| Env vars | `SCENARIO=retail`, `MCP_AUTH=oauth`, `OPENAI_MODEL=gpt-4o-mini` (optional) |
| LLM provider / MCP | `retail-openai` / `retail-mcp` |

Then **Deploy**. When it's up:
- Open **Security** in the agent's left nav (page **API Keys**), pick the environment and **Create** a key. That key is the concierge's `SPECIALIST_A2A_API_KEY`. If the page says "API key security is off", turn on **API Key Security** under **Configure → A2A** (gateway security settings) first.
- Under **Configure → A2A** tab, the agent card should show the skill **Process a return**. If it shows **Failed**, click **Refetch**.
- Copy the **Invoke URL**.
- Check it: `A2A_URL=<invoke url> A2A_KEY=<key> ./test.sh retail` (the card check passes; the chat checks need step 3).

### 3. Concierge: Chat Agent (WSO2 Integrator)

**Add Agent** → **Platform-Hosted Agent** → **Source Code**:

| Field | Value |
|---|---|
| Name | `nordvik-shopping-assistant` |
| Project Path | `features/agent-manager/integrator-a2a/concierge-agent` |
| Build | **Ballerina** (version comes from `Ballerina.toml`: 2201.13.4) |
| Enable auto instrumentation | on (the package imports `ballerinax/amp`) |
| Agent Type | **Chat Agent** (port 8000, `/chat`) |
| Env vars | `SCENARIO=retail`, `MCP_AUTH=oauth`, `SPECIALIST_A2A_URL=<specialist invoke URL>`, `SPECIALIST_A2A_API_KEY=<specialist key>` (mark it **secret**) |
| LLM provider / MCP | `retail-openai` / `retail-mcp` |

No env-var renaming is needed. The agent discovers the injected `<PREFIX>_URL`/`_API_KEY` pairs, as the Python agents do. `GET /health` shows what it found.

### 4. Test (Try It on the concierge)

First assign the roles of step 6 to both agents (an agent without a role gets no tools under OAuth).

1. "Hi, my email is sam@gmail.com. What did I order recently?" → NV-1057, NV-1042, NV-0988 (MCP tool spans)
2. "Do you have the Linen Shirt in white, size M?" → in stock, €45
3. "The t-shirt from order NV-1042 is the wrong colour, I want to return it." → **A2A hand-off** → RET-2xxx, €39, refunded automatically
4. "The camel wool coat from NV-1057 has a torn seam, I want my money back." → RET-2xxx, €249, **Returns Agent review**
5. "Can I also return the linen shirt from order NV-0988?" → refused, already returned

**Traces:** on the concierge, the agent span contains the LLM spans, the MCP tool spans and `askSpecialist` (with the HTTP call to the specialist's `/rpc`). On the specialist, its own trace shows `getOrders` and `startReturn`.

From a terminal: `CHAT_URL=<concierge invoke url> CHAT_KEY=<key> A2A_URL=<specialist invoke url> A2A_KEY=<key> ./test.sh retail`.

### 5. Governance moves for the demo

| Move | How | What the audience sees |
|---|---|---|
| Least privilege | `retail-mcp` on **Security = OAuth** with the scopes and roles of step 6 | Each agent calls only its own tools with its own AgentID token; a tool outside its roles is refused at the gateway |
| Revoke a tool live | Add a new scope `returns_approval` to `startReturn` (next to `returns`) | The next return fails with a permissions error at once (removing a role only bites after a redeploy, tokens are cached) |
| Kill switch | **Suspend** `nordvik-returns-agent` (Deploy page) | Step 3 now says the returns desk is unavailable, while steps 1–2 still work. Resume to restore |
| Revoke a caller | Delete the specialist's API key used by the concierge | Same as suspend, but scoped to one caller |
| Guardrail | Add a guardrail (e.g. PII or prompt decorator) to the concierge's LLM configuration | Applied without a redeploy |
| Evaluate | Add evaluators/monitors to both agents | Scores per agent over time |

### 6. MCP proxy on OAuth (AgentID), retail

Per the Agent Manager docs ("Authorize Agent Access to MCP Tools", "Use AgentID in platform-hosted agents"): scopes are defined once per proxy and mapped to tools; roles (bundles of scopes) are per environment and assigned to agents (or groups). **A tool without a scope is open to every authenticated agent**, so give every tool one.

| Scope (on `retail-mcp`) | Tools | Role `nordvik-shopping-assistant-role` | Role `nordvik-returns-agent-role` |
|---|---|---|---|
| `orders` | getOrders | yes | yes |
| `shop` | getMember, searchProducts, placeOrder | yes | |
| `returns` | getReturns, startReturn | | yes |
| `back_office` | listAllOrders, getAllReturns, updateReturnStatus, getPartnerRecords | | |

Both agents already have `MCP_AUTH=oauth` from steps 2 and 3 (whether the MCP API key is still injected under OAuth isn't documented). If you change roles after an agent has minted its token, redeploy it (tokens are cached up to an hour). Check the logs for `Minted AgentID access token` and `MCP tools ready … auth="oauth"`. The token request follows the docs (client_credentials, Basic auth, `scope`); both agents add RFC 8707 `resource` and drop it if the token endpoint refuses it.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Concierge `/chat` 503 "No LLM configured" | No LLM configuration attached in this environment, or not redeployed since |
| Concierge says the specialist is unavailable (HTTP 400) | The `A2A-Version` header is missing. The concierge always sends it, so the URL likely isn't the specialist's invoke URL |
| … (HTTP 401) | `SPECIALIST_A2A_API_KEY` is wrong or revoked, or the endpoint auth changed |
| … (HTTP 404/503) | Specialist suspended or not deployed in this environment |
| Specialist restarts in a loop, 503 "upstream connect error" at the gateway, log ends in `ImportError: cannot import name 'OTEL_PYTHON_LOGGER_PROVIDER'` | FastAPI ≥ 0.140 clashes with the OpenTelemetry that auto instrumentation injects; keep `fastapi==0.139.0` in `requirements.txt` |
| Specialist log says `Uvicorn running on http://0.0.0.0:8080` and the container restarts every 5 minutes (gateway 503 "connection timeout") | Agent Manager injects `PORT=8080`; the specialist listens on `A2A_PORT` (default 9099), never `PORT`. Rebuild from a commit with that change |
| Concierge answers 503 "system is unreachable (MCP: … 401: Unauthorized)", stack trace through `sendNotificationMessage` | `ballerina/mcp` (1.3.0–1.5.0) sends `notifications/initialized` without the per-call auth headers. `mcp.bal` therefore uses its own minimal MCP client (`McpSession`); rebuild from a commit that has it |
| Concierge 500 "Unable to obtain valid answer from the agent", log `LLM call failed` … 503 `upstream connect error … connection termination` (`server: envoy`, ~5 ms) | Choreo Agent Manager's LLM gateway drops some calls; the next one goes through. `llm.bal` retries 502/503/504 up to 4 times (log `LLM call failed, retrying`), as the OpenAI SDKs do for the Python agents; rebuild from a commit that has it |
| After switching the MCP server to OAuth, the concierge gets 401 on `initialize` (log `Minted AgentID access token` is there) | The token must be requested for the MCP URL (RFC 8707 `resource`), as the specialist and Agent Manager's samples do; the concierge sends it since this fix, so rebuild from a commit that has it |
| Specialist trace shows only `a2a.server.routes.jsonrpc_dispatcher.JsonRpcDispatcher…` spans, no LLM or tool spans | Agent Manager's injected Traceloop build doesn't hook LangChain 1.x / LangGraph or this OpenAI SDK. `specialist-agent/tracing.py` records `invoke_agent` / `chat <model>` / `execute_tool <tool>` spans itself (OpenTelemetry API only, imported if present); rebuild from a commit that has it |
| Specialist fails every task with JSON-RPC `-32603` | `a2a-sdk` older than 1.1.5 with auto instrumentation; keep the pin in `requirements.txt` |
| `tools: []` on `/health` | MCP proxy unreachable, Devant cold start, or the proxy denies the tools; see the logs ("MCP tools ready … offered=") |
| Ballerina build fails on the buildpack | `distribution` must be 2201.13.x |

## Limits (verify before claiming in a demo)

- Linking the concierge trace and the specialist trace into one end-to-end trace (W3C trace-context across the A2A call) isn't documented in Agent Manager. Show two traces side by side.
- **Suspend** applies to platform-hosted agents only. For externally hosted agents, revoke keys and use short token lifetimes.
- A2A is 1.0 only (no 0.3 clients) and needs the STS/Cloud lines.
- The end user is passed to the tools as an email in the prompt. There's no OBO delegation here; the packs' own agents show OBO.

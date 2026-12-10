# Nordvik Studio — retail use case

A fictional Scandinavian fashion brand (charcoal `#1c1c1c`, red `#d6243a`, prices in €), kept deliberately small:
**orders and returns only** — no deliveries/tracking, exchanges, loyalty or vouchers, and **no return period in
days**. Design and the agreed scenarios: [`DESIGN.md`](DESIGN.md). Scaffolded 2026-12-04 from `use_cases/tax`
(`scripts/usecase/new-usecase.py`, skill `industry-usecase`) and rewritten layer by layer (Phase C, 2026-12-05/07).

Same building blocks as every pack, on the shared platform (IS 7.4, APIM AIO, Platform GW, AI Gateway, ICP,
Temporal): customer and employee portals, customer + internal AI agents (OBO, MCP, RAG), guardrail lab, durable
return-refund workflow, B2B partner orgs, wallet (VC) login.

| Piece | Where |
|---|---|
| Mock backend + MCP server (10 tools) | `mock_retail_backend/` — rules and demo data in `openapi-specs.md` |
| APIs (classic + `Platform*` twins) | `apim_artefacts/`, scope maps in `scripts/02.1` / `02.3` / `02.2` (MCP) |
| Identity (personas, scopes, B2B orgs SwiftParcel Logistics / Baltic Fashion Franchise, branding) | `identity.json` |
| Agents | `integration/retail_customer_agent` (placeOrder / startReturn via OBO), `retail_internal_agent` (Returns Agent / Store Finance) |
| Durable workflow | `integration/retail_refund_workflow` — ≤ €100 automatic, above it ReturnsAgent → StoreFinance in ICP |
| RAG | `integration/vectordbingectionintegration/resources/NordvikStudio-Customer-Care-Guide.md`, Pinecone namespace `retail` (script 33) |
| UIs | `sample_ui_apps/` (customer portal, employee portal, guardrail lab), `b2b_portal/` |

## Demo stories

| Who / where | Story |
|---|---|
| sam@gmail.com, customer agent | "What did I order last month?" · "Do you have the Linen Shirt in white, size M?" → "buy it" (OBO consent → placeOrder) · "The t-shirt from order 1042 is the wrong colour, return it" (OBO → startReturn) · "How do I wash a wool coat?" (RAG) |
| sam@gmail.com, Returns (Standard / Agent) | €39 t-shirt NV-1042 → refunded automatically · €249 coat NV-1057, torn seam → Returns Agent asks for a photo → Store Finance releases · linen shirt NV-0988 → rejected (already returned) · Pam's NV-1063 → rejected (not your receipt) |
| emp@ / manager@nvk.demo.choreolabs.com | employee portal: all returns + order lines; only Store Finance (manager) can change a return's status; ICP tasks ReturnsAgent / StoreFinance |
| ana@swiftparcel / carmen@balticfashion | B2B portal + customer portal: return pickups / Riga-Tallinn franchise orders |
| guardrail lab | sizes / care / returns on-topic; other customers' orders, "return worn clothes as new" blocked; PII entity `MEMBER_ID` = `NV[0-9]{8}` |

## Agent Manager (Phase E)

- MCP server on Devant: GitHub `ramindu90/iPaaSMocks`, folder `retailmcp` (10 tools, same code as `mock_retail_backend`)
- Python agent: GitHub `ramindu90/amp-python-agents`, **Project Path `retail`** — its README is the runbook (Parts A–F)
- A2A agent pair on Choreo Agent Manager (Nordvik Studio: `nordvik-shopping-assistant` WSO2 Integrator chat agent → `nordvik-returns-agent` Python A2A agent, OAuth scopes/roles on `retail-mcp`): [runbook](../../features/agent-manager/integrator-a2a/runbooks/retail.md), scenario `features/agent-manager/integrator-a2a/scenarios/retail.json`
- Diagram: [`docs/architecture-agents.svg`](docs/architecture-agents.svg) (PNG + @2x next to it)

## Claude Code + GitHub MCP through the AI Gateway

Claude Code in the demo project (the folder holding `credentials.json → claude.codeDemoSettingsFile`'s `.claude/`,
e.g. `general_demo/demo_resources/claude-code-demo`) talks only to the AI Gateway: model calls go to
`claudecodeproxy` (LLM proxy, deploy step `claude-code-proxy`) and GitHub tools go to `githubmcp`.
`githubmcp` is an MCP proxy in AI Workspace project `retail`, created by deploy step `github-mcp-proxy`
(`scripts/usecase/github-mcp-proxy.sh retail`).

| Layer | What enforces it |
|---|---|
| GitHub token | fine-grained PAT `credentials.json → github.mcpPat`, held by the gateway as upstream `Authorization: Bearer` — never on the laptop's Claude Code side |
| Who may call | `mcp-auth` (issuer WSO2IS740): JWT of the is740 M2M app `ClaudeCodeGitHubMcp` (client id/secret → `github.mcpClient`, 8 h tokens). AI Workspace has no API keys for MCP proxies |
| What may be called | `mcp-acl-list`: tools **deny + allowlist** = [`ai_workspace/githubmcp.json`](ai_workspace/githubmcp.json) `allowedTools` (17 read-only tools of GitHub's 46); every resource and prompt denied. Denied calls → HTTP 400 `MCP capability not allowed` |
| Which MCP servers Claude Code sees | the demo project only: `.mcp.json` server `github-via-wso2-gateway`, enabled in `.claude/settings.local.json` `enabledMcpjsonServers`; `deniedMcpServers: [{"serverUrl":"https://*"}]` hides the presenter's claude.ai connectors (all `https://`; the gateway is `http://`) |

**1. GitHub PAT (once, before the deploy step).** GitHub → Settings → Developer settings → Personal access
tokens → **Fine-grained tokens** → Generate new token: name `ai-gw-github-mcp`, expiry 30–90 days, Repository
access **Only select repositories** (the demo repos), Repository permissions **Metadata: Read** (automatic),
**Contents: Read**, **Issues: Read**, **Pull requests: Read** (Actions: Read optional). The PAT is the hard
ceiling; the gateway ACL narrows it further. Copy the `github_pat_…` value into `credentials.json`:
`"github": { "mcpPat": "github_pat_…" }` (gitignored — never in `credentials.json_example`).

**2. Run** (part of `deploy-usecase.sh retail`; re-run any time, idempotent):
`scripts/usecase/github-mcp-proxy.sh retail` → creates the is740 app, discovers GitHub's tools
(`POST /mcp-proxies/fetch-server-info`), creates/updates `githubmcp` and deploys it to `onprem-ai-gw`. It writes the
demo client's `.mcp.json`, `.claude/github-mcp-token.sh` (`headersHelper`; it holds no secrets and reads
`credentials.json` each run) and `settings.local.json`. Then it checks: no token → 401, `tools/list` = exactly
`allowedTools`, a denied read-only tool → 400.

**3. Change the restriction:** edit `allowedTools` in `ai_workspace/githubmcp.json` and re-run the script. A change
made in the AI Workspace UI is overwritten on the next run.

**4. Show it** (start `claude` from the demo project folder itself, the helper path is relative):
open `.mcp.json` + `.claude/settings.local.json` ("model and tools both go through the gateway") → `/mcp` shows only
`github-via-wso2-gateway`, 17 tools → "list the latest commits in <repo>" works → "create an issue" is
impossible (tool not offered; a direct call is refused) → AI Workspace → `githubmcp` → MCP Access Control policy.
On startup Claude Code prints *"claude.ai MCP servers blocked by enterprise policy"* — that's the deny rule, and
part of the story.

Gotchas: `resources/templates/list` is not filtered (reads are). Right after a deploy the route answers 404/500 for
a few seconds. A Claude Code session longer than 8 h needs `/mcp` → reconnect (new token). PAT expired → the
script fails at `fetch-server-info`; generate a new PAT, update `github.mcpPat`, re-run.

### Issue management in the employee portal (same governance, in the portal's own agent)

Employee portal → Workspace → **Issue management** (2026-12-11): the open/closed issues and recent commits of
`ramindu90/ai-governance-demo`, and an **Issue agent** chat with the four demo prompts as one-click chips. Backend
`integration/retail_issue_agent` (deploy step `issue-agent`, `scripts/37-deploy-integration-retail-issue-agent.sh`;
no Agent Manager tracing, no ICP):

- GitHub only through the gateway's `githubmcp` proxy: is740 client_credentials token of the same M2M app as
  Claude Code (`github.mcpClient`), so the same 17-tool allowlist applies.
- Claude only through the generic `/retail/claudecodeproxy` (key `claude.codeProxy.retail.apiKey`). The agent sends
  the Claude Code environment line (`Primary working directory: /workspace/claude-code-demo`) as the first message
  block, because the proxy's regex guardrail requires it.
- APIs on both gateways: `RetailIssueAPI` (classic, Dev Portal, RetailPortalApp subscribed by 09) and
  `PlatformRetailIssueAPI` (jwt-auth, API Portal via 27); the sidebar's gateway toggle picks one.

| Prompt (chip) | Result |
|---|---|
| "Explain what this project does." | answered through the gateway |
| "Give me a recipe for pancakes." | politely declined (Claude Code proxy's prompt decorator) |
<<<<<<< ours
| "Using only the github-via-wso2-gateway MCP server, not git or gh, list the branches in …" | no tool for it (`list_branches` not approved) |
| "… list the latest commits in …" | works (`list_commits` approved) |

The agent is read-only like the allowlist: issues are created on GitHub directly.
=======
| "List the branches in ramindu90/ai-governance-demo." | no tool for it (`list_branches` not approved) |
| "List the latest commits in ramindu90/ai-governance-demo." | works (`list_commits` approved) |

The agent has no git or gh, only the gateway's tools, so the prompts don't need Claude Code's "using only the MCP server"
wording. It is read-only like the allowlist: issues are created on GitHub directly.
>>>>>>> theirs

## Run

- Deploy / switch: `scripts/usecase/switch-usecase.sh retail` (tears down the active use case first; ~25 min offline)
- Status / audit: `scripts/usecase/status-usecase.sh retail`, `scripts/usecase/audit-usecase.sh`
- Smoke: `use_cases/retail/scripts/ai-gw-smoke-test.sh`
- Open items: `TODO.md`

Verified offline before the first deploy: backend REST + MCP stories, `bal build` of every changed integration, the
standard return-refund workflow end to end (throwaway MySQL + IN_MEMORY mode, ICP tasks via the management API),
`npm run build` of the three UIs, `check-identity.sh retail`. Not yet verified: anything needing the live gateways
or the LLM (agents, the AI-agent workflow, guardrail policies) — Phase D.

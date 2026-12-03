# Travel Use Case — Deployment Log & Reference

Much smaller footprint than the insurance use case: the actual agents
(`travel-planner-agent`, `travel-policy-agent`) are **externally hosted and
self-registered**, not built or deployed by this repo — source:
https://github.com/NatashaWso2/Travel-Agent-Demo. They do not touch
Asgardeo, APIM, the AI Gateway, or AI Workspace. What this repo automates is
everything Agent Manager-side: evaluators today, and (in progress) an LLM
provider + MCP proxy registered directly inside Agent Manager for a
tool-calling demo against WSO2's SaaS console.

This is a **working log, not a spec written in advance** — steps below are
recorded as they were actually run, including the bugs hit.

## Folder layout

```
use_cases/travel/
  mock_travel_backend/   Ballerina mock backend — Customer API (8092) + Agent API (8093) + MCP
                          server (8094, tools: searchFlights/searchHotels/bookFlight/bookHotel/
                          getBooking/listAllBookings/updateBookingStatus). Same shape as
                          use_cases/insurance/mock_insurance_backend. Its Deployment carries a
                          cloudflared sidecar (see "Exposing the MCP server" below) — this is new,
                          added specifically to give WSO2's SaaS Agent Manager console something
                          real to register an MCP proxy against (see "Current status").
  scripts/
    01-configure-agent-manager-evaluators.sh   Registers an org-level OpenAI LLM provider +
                          one evaluation Monitor per agent on the SELF-HOSTED AMP instance
                          (console.amp.20.102.109.189.sslip.io) — the same one used for the
                          insurance use case's evaluators. Does not create the agents themselves.
```

## Two separate Agent Manager instances — don't confuse them

- **Self-hosted AMP** — `console.amp.20.102.109.189.sslip.io` (Azure VM, public IP
  `20.102.109.189`, "on-a-vm" installer). Already used for insurance's evaluation
  monitors (see [[project_agent_manager_evaluators]] in memory) and now travel's
  (`scripts/01-configure-agent-manager-evaluators.sh`), both via `amctl api`.
- **SaaS Agent Manager** — `console.agent-manager.cloud.wso2.com` (WSO2-hosted,
  multi-tenant). This is the NEW target for the travel use case: deploy an LLM
  provider + MCP proxy directly inside it (mirroring how AI Gateway hosts the
  insurance use case's LLM proxies/MCP proxy — see
  `use_cases/insurance/scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`), so an
  agent registered there can actually call tools.

The SaaS console's own gateway runs in WSO2's cloud — it cannot reach this repo's
local k3s cluster's private LoadBalancer IP (`192.168.5.1`) the way the
self-hosted AMP's evaluators can reach `ai-gw` internally. That's the reason for
the tunnel below.

## Mock backend + MCP server

`use_cases/travel/mock_travel_backend/` — mirrors
`use_cases/insurance/mock_insurance_backend`'s structure exactly (`main.bal`,
`mcp_server.bal`, `types.bal`, `data_mappings.bal`, `Ballerina.toml`/`Cloud.toml`,
hand-written Service). Mock data: a handful of NYC/LON/PAR flights and
LON/PAR hotels, and an in-memory booking store.

Deploy:
```bash
cd use_cases/travel/mock_travel_backend
./deploy.sh
```
Builds the image (`ramilu90/travel_backend`), applies the ConfigMap + the
bal-generated Deployment/HPA, patches in the `cloudflared` sidecar (below),
applies the Service (`travel-backend-svc.ballerina.svc.cluster.local`, ports
8092/8093/8094), and prints both the cluster-internal URLs and the public
tunnel URL at the end. Idempotent — safe to re-run.

### Exposing the MCP server to the SaaS console: Cloudflare Quick Tunnel

Since the SaaS Agent Manager needs a genuinely public URL and this cluster
only has a private LoadBalancer IP, `deploy.sh` adds a **`cloudflared`
sidecar container** to the same Pod (`kubectl patch deployment ... --type
strategic`, so re-running `bal build` + re-applying the generated YAML never
has to know about it). It shares the pod's network namespace and runs:
```
cloudflared tunnel --no-autoupdate --url http://localhost:8094
```
i.e. a **free Cloudflare Quick Tunnel** — no Cloudflare account, no domain,
no paid plan. `deploy.sh` polls the sidecar's own logs for the assigned
`https://*.trycloudflare.com` URL and prints it, e.g.:
```
https://featured-sufficiently-ada-miller.trycloudflare.com/mcp
```
That full URL (with `/mcp`) is what gets registered as the MCP proxy's
upstream in `console.agent-manager.cloud.wso2.com`. Confirmed live
2026-09-20 — `tools/list` through the tunnel returns all 7 tools.

**Caveat — the URL is not stable.** Quick Tunnels have no persistent
identity: every time the pod restarts (crash, node reboot, `bal build` +
redeploy), `cloudflared` gets a brand new random hostname. Re-run
`deploy.sh` (or just `kubectl logs <pod> -c cloudflared -n ballerina`) to
get the current URL, and re-register it in Agent Manager if it changed. If
this needs to survive longer without re-registration, the upgrade path is a
**named tunnel** (free, but needs a domain added to Cloudflare DNS) instead
of a quick tunnel — not set up yet, no domain available at time of writing.

## Evaluators (self-hosted AMP)

`scripts/01-configure-agent-manager-evaluators.sh` — prerequisites,
idempotency notes, and the exact evaluator/monitor config are documented in
the script's own header comment. Summary: registers LLM provider
`travel-eval-openai` (OpenAI, keyed from `credentials.json`'s
`openAI.wso2openAIKey`) plus `travel-planner-quality-monitor` (rule +
LLM-judge evaluators for the tool-calling planner agent) and
`travel-policy-quality-monitor` (rule + LLM-judge evaluators for the
deterministic policy-rule agent), both `future`/15-min interval. View
results: AMP console → travel project → agent → Evaluation tab.

## Current status (2026-09-20)

- Self-hosted AMP evaluators: **live** (script 01).
- `mock_travel_backend` + MCP server + cloudflared Quick Tunnel sidecar:
  **live**, confirmed working end to end.
- SaaS Agent Manager (`console.agent-manager.cloud.wso2.com`) LLM provider +
  MCP proxy registration: **not done yet** — next step, mirroring
  `use_cases/insurance/scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`'s
  API-driven approach but against Agent Manager's own LLM-provider/MCP-proxy
  endpoints instead of the AI Gateway's Platform API. Needs `amctl` logged
  into the SaaS org first.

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

## Run

- Deploy / switch: `scripts/usecase/switch-usecase.sh retail` (tears down the active use case first; ~25 min offline)
- Status / audit: `scripts/usecase/status-usecase.sh retail`, `scripts/usecase/audit-usecase.sh`
- Smoke: `use_cases/retail/scripts/ai-gw-smoke-test.sh`
- Open items: `TODO.md`

Verified offline before the first deploy: backend REST + MCP stories, `bal build` of every changed integration, the
standard return-refund workflow end to end (throwaway MySQL + IN_MEMORY mode, ICP tasks via the management API),
`npm run build` of the three UIs, `check-identity.sh retail`. Not yet verified: anything needing the live gateways
or the LLM (agents, the AI-agent workflow, guardrail policies) — Phase D.

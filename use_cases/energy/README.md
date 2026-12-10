# Solara Energía — energy use case

Scaffolded 2026-11-21 from `use_cases/insurance` by
`scripts/usecase/new-usecase.py` (skill `industry-usecase`). Same building blocks as insurance: customer and
employee portals, customer + internal AI agents (OBO, MCP, RAG), guardrail lab, durable workflow, B2B partner
orgs, wallet (VC) login — on the shared platform (IS 7.4, APIM AIO, Platform GW, AI Gateway, ICP, Temporal).

- Manifest: `usecase.json` (owned objects, deploy steps, smoke checks); identity: `identity.json`
- Deploy / switch: `scripts/usecase/switch-usecase.sh energy` (tears down the active use case first)
- Status / audit: `scripts/usecase/status-usecase.sh energy`, `scripts/usecase/audit-usecase.sh`
- Design and as-built notes: `DESIGN.md`; open items and Phase D manual steps: `TODO.md`
- Agent architecture: [docs/architecture-agents.png](docs/architecture-agents.png)
- Agent Manager Cloud Python agent: [`ramindu90/amp-python-agents`](https://github.com/ramindu90/amp-python-agents)
  folder `energy` (Project Path); MCP server on Devant: `ramindu90/iPaaSMocks` folder `energymcp` (14 tools)
- A2A agent pair on Choreo Agent Manager (Solara: `solara-customer-assistant` WSO2 Integrator chat agent → `solara-billing-agent` Python A2A agent, OAuth scopes/roles on `energy-mcp`): [runbook](../../features/agent-manager/integrator-a2a/runbooks/energy.md), scenario `features/agent-manager/integrator-a2a/scenarios/energy.json`

**Status (2026-11-24): not deployed** — torn down by the switch to tax on 2026-11-23; its images were removed then
(the next `switch-usecase.sh energy` rebuilds them, ~25-30 min). Deploy fixes found on tax that also apply here:
the HPA name is read from the generated YAML, teardown deletes HPAs, check free disk first
(`scripts/usecase/README.md` "Disk space"). The guardrail lab's Time Routing page is hidden on purpose (as in every
pack), so `energyguardrailproxy5` was dropped from the manifest.

# Nordvik Studio — retail use case

Scaffolded 2026-12-04 from `use_cases/tax` by
`scripts/usecase/new-usecase.py` (skill `industry-usecase`). Same building blocks as tax: customer and
employee portals, customer + internal AI agents (OBO, MCP, RAG), guardrail lab, durable workflow, B2B partner
orgs, wallet (VC) login — on the shared platform (IS 7.4, APIM AIO, Platform GW, AI Gateway, ICP, Temporal).

- Manifest: `usecase.json` (owned objects, deploy steps, smoke checks); identity: `identity.json`
- Deploy / switch: `scripts/usecase/switch-usecase.sh retail` (tears down the active use case first)
- Status / audit: `scripts/usecase/status-usecase.sh retail`, `scripts/usecase/audit-usecase.sh`
- Open domain rewrites: `REVIEW.md` (delete it when done); open items: `TODO.md`

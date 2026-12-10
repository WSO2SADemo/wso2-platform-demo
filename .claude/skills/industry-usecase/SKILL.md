---
name: industry-usecase
description: Whenever the user wants a NEW industry use case / use-case pack for this demo (e.g. "let's do an Energy use case like Repsol EyG", "create a banking/telco/retail use case", "new industry pack"), or wants to switch between existing ones — design it with the user, scaffold use_cases/<id>/ from the insurance pack with scripts/usecase/new-usecase.py, rewrite the business content, verify offline, then (with the user's OK) switch the live platform to it. Use this before copying use_cases/insurance by hand, before hand-writing a new usecase.json/identity.json, and before deploying any industry other than insurance. Also covers each pack's Choreo Agent Manager Python agent (one shared repo amp-python-agents, one folder per use case), its required A2A agent pair (features/agent-manager/integrator-a2a/scenarios/<id>.json + generated runbook) and its MCP server on Devant (iPaaSMocks/<id>mcp), and removing the previous pack's Docker images on a switch.
---

# Industry use-case packs

A use case = `use_cases/<id>/` (manifest `usecase.json`, `identity.json`, scripts, integrations, UIs, APIM
artefacts, branding) on top of the **shared platform** that is never removed: IS 7.4 (is740, the only IdP),
APIM AIO, Platform GW, AI Workspace/AI Gateway, ICP, Temporal, API Portal. Only **one** use case is deployed at a
time; `scripts/usecase/switch-usecase.sh <id>` tears the active one down through the products' REST APIs and
deploys the target. Tooling: `scripts/usecase/README.md`.

Every industry has the same building blocks, themed: customer portal, employee/manager portal, customer agent
and internal agent (OBO + MCP + RAG), guardrail lab, durable workflow (ICP human tasks), **B2B partner orgs and
wallet (VC) login are required**, Claude Code proxy, API Portal. Shared (not per pack): Moesif/llm-cost wiring,
Agent Manager/ICP plumbing, the gov VC issuer (`vc_issuers/`), and the add-ons in `features/<product>/<feature>/` (e.g. Curity; enable/disable/test scripts, never copied into a pack). Curity login on a pack's employee portal = `features/curity/portal-login/enable.sh <id>` + `deploy-usecase.sh <id> --only ui-apps` (button hidden otherwise).

**Rules:** the user confirms the plan before execution · commit after each step · ask before any live run
(switch, IS/APIM changes) — the demo is offline ~20 min · never commit credentials.json, the ngrok domain or
generated config.js · **fictional brand only** (no real company name, logo or domain — the login pages are
public on ngrok; "inspired by Repsol EyG" → e.g. "Solara Energía") · Agent Manager registration stays manual.

**Detailed playbook (every step done for energy, the failures hit on first deploy and their fixes, the prompt for a
new scenario): `docs/INDUSTRY_USECASE_PLAYBOOK.md` — read it before starting a new pack.** The pack's gitignored local configs
(`Config.toml`, config-maps, secret YAMLs) come from the tracked `*.tmpl` templates, which the scaffolder copies and
renames; `scripts/usecase/render-local-config.py <id>` renders them (the deploy runs it automatically).

## Phase A — design with the user (no cluster changes)

Ask, in one message, and record the answers in `use_cases/<id>/DESIGN.md` after scaffolding:

1. **Brand:** fictional name, primary + accent colour (or propose them), country/language flavour.
2. **Scenarios:** propose the industry mapping of each building block as a table (insurance → new) and let the
   user edit it — customer portal objects, agent questions, MCP tools, internal agent tasks, RAG documents,
   guardrail on/off-topic presets, the durable workflow + its human-approval roles, APIs.
3. **Workflow story — always ask, before designing the durable workflow:** "How would a customer ask for it?"
   One or two sentences per path, in the customer's words. Insurance example: *"I want to submit my claim for knee
   surgery for $45"* (→ auto-approved) and *"… for $4,500"* (→ adjuster review, may ask for the invoice, finance
   release). Energy: *"my October bill is estimated — my meter shows 10900 kWh"* (≈ €42, auto) / *"… 10840 kWh"*
   (≈ €52, reviewer → finance). Derive and confirm from the stories: trigger(s) (portal form tab + agent chat tab),
   request fields, validation activity, **auto-approve limit**, human tasks + ICP roles (employee/manager groups),
   requested documents per type, timeouts, what the agent asks for when details are missing, and demo numbers on
   both sides of the limit (designed into the mock data). Table and example: `docs/INDUSTRY_USECASE_PLAYBOOK.md` A.3.
4. **B2B partner orgs** (2, industry partners) and **VC**: reuse the gov `person-identity` credential, or a new
   industry credential (a new credential in the never-torn-down `vc_issuers/` catalog — confirm first).
5. **Personas:** customer(s), employee, manager (+ emails); a wallet holder that matches a customer.
6. **The user's own design input** (bullets or a Google Doc → skill `google-doc-reader`).
7. **RAG:** one shared index (`pinecone.url`), one **namespace per pack** (`pineconeNamespace` configurable in the agents + ingestion package; insurance = default namespace). Copy energy's `scripts/33-load-rag-documents-into-pinecone.sh` + `rag-documents` deploy step (idempotent loader).

**Hero image (right after brand + palette are agreed):** fill `scripts/lib/is-branding/hero-image-prompt.txt`
for the industry (skill `usecase-image-prompt`, step 2), give the user the prompt (states 1536 × 1024), save the
values as `use_cases/<id>/branding/hero-prompt.json`, and ask them to drop the image at
`use_cases/<id>/branding/login-hero.jpg` (a `.png` also works, but `login-hero.png` is gitignored; convert it to
`.jpg` so the original gets committed). They generate it while the pack is built (Phases B–C may go on). Zoom in: no text/numbers.
**USER-INPUT GATE — the login image.** Before Phase D, STOP and ask the user for the image if
`branding/login-hero.jpg` isn't there yet ("Drop the login image at use_cases/<id>/branding/login-hero.jpg and say
done"). Wait for their answer, then look at the image (Read it) and check it has no text/numbers before making the
WebP. Never start the live deploy without it. `switch-usecase.sh` refuses (before the teardown) when
`login-hero.webp` is missing or > 28 KB. Use `ALLOW_NO_HERO=1` only when the user explicitly says to go ahead
with the plain gradient.
The login page embeds only `branding/login-hero.webp` (`identity.json` `branding.heroImage.file`). `new-usecase.py`
makes it **only if the original is already there at scaffold time**. If the image arrives later, make it yourself:
`cwebp -q 50 -resize 1200 0 login-hero.jpg -o login-hero.webp` (step down, e.g. `-q 38 -resize 1000 0`, until
≤ 28 KB). Then commit `login-hero.jpg` + `login-hero.webp`.

## Phase B — scaffold

```bash
scripts/usecase/new-usecase.py <id> --brand "<Brand Name>" --primary '#rrggbb' --accent '#rrggbb' \
  --industry "<hero INDUSTRY text>" --hero-prompt use_cases/<id>/branding/hero-prompt.json [--short abcd] [--dry-run]
```

Copies the source pack's tracked files (minus `scaffold.exclude`) plus `scaffold.external` (insurance owns
`use_cases/b2busecase` → `<id>/b2b_portal`, `scripts/tools/ai-gw-smoke-test.sh` → `<id>/scripts/`), renames
insurance/Insurance/INSURANCE, typos (insurnce), HealthGuard, healthguard, `insu_`/`@insu.demo.choreolabs.com` in contents and
paths, sets manifest id/displayName/scaffold/audit.terms, palette (light/tint/onHero derived), heroPrompt, makes
`login-hero.webp` with cwebp (steps quality down until ≤ 28 KB — IS caps a login page at ~50 KB), writes
README.md, TODO.md and **REVIEW.md** (insurance domain words left, per file). Exit 1 if a JSON/`bash -n`
check fails or a source name survives. `use_cases/<id>/` may pre-exist with only `branding/`.
Check `scripts/usecase/deploy-usecase.sh <id> --list`, then commit ("scaffold").

## Phase C — rewrite the business content (offline), one commit per layer

Work through REVIEW.md, in dependency order:

1. **Mock backend + MCP** (`mock_<id>_backend/`: data_mappings.bal, main.bal, mcp_server.bal, openapi-specs.md).
2. **APIs:** `apim_artefacts/*` (swagger, api.yaml), API/MCP-tool definitions embedded in scripts 02.x, api_portal.
   **Every API exists on both gateways** (classic `<Id>…API` Published in the Dev Portal, `Platform<Id>…API` Created +
   API Portal) so the portals' and guardrail lab's gateway toggle works: a new API gets its twin via
   `scripts/usecase/make-classic-api-twin.py` or `make-platform-api-twin.py`, then 02.1 / 02.3 / 09 / usecase.json
   (`apim.apis`, `apiPortal.apis`). Publisher views per gateway: deploy step `publisher-roles`.
3. **identity.json:** users/personas, roles/scopes, groups, B2B orgs (+ palettes), `branding.page` texts,
   VC holders; manifest `description`, `audit.terms` (B2B org keys), `scaffold.review` (this industry's words).
4. **Integrations:** agent system prompts + tools (customer, internal, guardrailed), relay, the durable workflow
   (rename the claims domain consistently: package, DB tables, ICP task roles, `icp.accessControl`).
5. **RAG documents** (`integration/vectordbingectionintegration/resources/`) — load into Pinecone.
6. **UIs** (customer, employee, guardrail lab presets, b2b_portal texts).
7. **Smoke** (`scripts/ai-gw-smoke-test.sh` on-/off-topic prompts) and the guardrail scripts' topic lists.

Offline checks per layer: `bal build` of each touched integration (Ballerina 2201.14.1; 4 insurance projects
already fail on 13.5 too — compare with the source), `npm run build` for UIs, `jq empty` for JSON, `bash -n`,
`grep -ri` the REVIEW words. Delete REVIEW.md when nothing relevant is left ("claim" also matches JWT claims).

## Phase D — live (only after the user says go)

0. Pre-flight: Mac disk (`df -h /System/Volumes/Data`) — a deploy builds ~5 Ballerina jars + images; tax's first
   deploy died at "No space left on device" with 0.5 GB free. Free scratch build copies first.
   Hero image: `use_cases/<id>/branding/login-hero.webp` must exist (≤ 28 KB) and be committed next to
   `login-hero.jpg`. If it's missing, STOP and ask the user for the image (the Phase A user-input gate). Don't go
   on until they've dropped it in. `switch-usecase.sh` enforces this before the teardown; without the image the IS
   login page would silently fall back to the palette gradient.
1. `scripts/usecase/switch-usecase.sh <id> --yes` (teardown ~1.5 min + cold deploy ~16 min; `--reuse-images`
   after the first build). Resume a failed step: `deploy-usecase.sh <id> --from <step>`. After the teardown the
   switch removes the OLD pack's Docker images (`scripts/usecase/remove-usecase-images.sh <old-id>`: images whose
   name contains the id, never one a running pod uses, then `fstrim` in Colima so macOS gets the space back;
   `KEEP_IMAGES=1` keeps them). First deploy of a new pack: run teardown, `deploy-usecase.sh <id> --only identity`,
   then `--from is-key-manager` (local configs render from the scaffolded `*.tmpl`; the UI `package-lock.json`s are
   tracked and scaffolded too — regenerate one with `npm install --package-lock-only` only if you change a package.json).
2. Hosts: print the full /etc/hosts lines for the new `<id>-*.demo.choreolabs.com` hosts (skill `print-hosts-after-deploy`,
   `scripts/usecase/print-hosts.sh`); the user adds them.
2b. Logins: `deploy-usecase.sh` (so every switch) regenerates `site_passwords.json` (repo root, git-ignored) for the new
   pack via `scripts/usecase/generate-site-passwords.py`. Check it lists every `<id>-*` portal with users; "no IS login app
   found" = the host is missing from a public app's `oidc.allowedOrigins` in the pack's `identity.json`. Point the user to it.
3. `scripts/usecase/status-usecase.sh <id>` all present, smoke green (a 429 right after a run = per-minute rate
   limit, wait ~75 s), `scripts/usecase/audit-usecase.sh` after a teardown = 0 HITs.
4. **User follow-ups — ALWAYS show them at the end of a deploy/switch/new pack:** run
   `python3 scripts/usecase/print-manual-steps.py <id>` (deploy-usecase.sh prints it too, after its banner; add
   `--platform` after a clean-cluster install) and give the user its output — every step no script can do, step by
   step, with live ✓/✗ status: /etc/hosts, first logins + TOTP enrolment, OBO consent pop-ups, wallet (Heidi, gov-id
   portal, Personal Wallet login, JIT activation via group), ICP human tasks (SSO, roles), Agent Manager tracing
   registrations (user pastes OTel endpoint/key into `credentials.json agentManagerCredentials.<agent>` and says
   "updated" → redeploy the agent), the Devant MCP server + AMP Python agent (Phase E Parts A–F), restarting the
   Claude Code demo session (new proxy key), optional Curity/evaluators. Everything is read from the pack's
   usecase.json/identity.json, so a new pack needs no edits there; a NEW kind of manual step goes into the script.
5. Prove both directions: switch back to insurance and to `<id>` again; record times in the pack README.
   Round trip done 2026-11-23 (insurance → energy → insurance): see the playbook's section J. The deploy step
   `icp-register` (`scripts/usecase/register-icp-integrations.sh <id>`) re-registers the pack's 4 integrations in ICP
   after a teardown deleted them; a pack's first teardown needs the snapshot fix already in
   `snapshot-ai-workspace.sh`. Ask before every switch: the active demo is offline for ~25-30 min.

## Phase E — Choreo Agent Manager Python agent + A2A pair + Devant MCP server + diagram (part of every new pack)

Do it after Phase C layer 1 (the MCP server copies `mock_<id>_backend`), any time before or after go-live. AMP is
**Cloud** (SaaS): Claude prepares code and runbooks; the user does the console steps (agent, MCP registration,
evaluators) — never try to automate them.

1. **Devant MCP server** — `~/WSO2Integrator/ipaas` (GitHub `ramindu90/iPaaSMocks`), new folder `<id>mcp`:
   copy the pack's `mock_<id>_backend/{types,logic,data_mappings,mcp_server}.bal` (NO `main.bal`/REST, no ICP bridge);
   `Ballerina.toml`, `.wso2/component.yaml`, `.gitignore` from `energymcp` with names changed; README (tools, demo
   data, local run). Do NOT add it to the workspace root `Ballerina.toml` (Devant builds by project path).
   Verify: `bal build`, `bal run`, `tools/list` = all tools, one `tools/call` with a demo story. The working tree
   has the user's own uncommitted changes → `git add <id>mcp` only, commit, push.
2. **Python agent** — ONE repo for all packs: `~/WSO2Integrator/amp-python-agents` (GitHub
   `ramindu90/amp-python-agents`), new folder `<id>/` copied from the closest pack folder (`tax/` is the newest).
   Rename the env prefix (`<ID>_MCP_*`), names/logger, and rewrite: `agent.py` SYSTEM_PROMPT (domain, which tool for
   which request, confirm before writes, never invent data), folder README (description, tool table, demo data,
   Part F test prompts, **Project Path `<id>`**), root README table row. `.env.example` = placeholders only (check
   with a length/prefix listing, never print values). `python3 -c "import ast…"` on every .py. Commit, push.
   Never create a separate `amp-<id>-agent` repo (`amp-insurance-agent`/`amp-energy-agent` are superseded); if a
   new GitHub repo is ever needed, the user creates it (no `gh` CLI here).
3. **Give the user the runbook** (the folder README, Parts A–F):
   A. Devant: Create → Integration → `ramindu90/iPaaSMocks`, branch `main`, project path `<id>mcp`, type
      **MCP Service**; disable scale-to-zero (cold start → 504 at the AMP gateway); promote to Production; copy the
      URL ending in `/mcp`.
   B. AMP → LLM Service Providers: reuse the OpenAI provider or add `<id>-openai`; allow `gpt-4o-mini`.
   C. AMP → MCP Servers → Register `<id>-mcp`, context `/<id>`, endpoint = Devant URL, Fetch Server Info.
   D. AMP → Add Agent → Platform-Hosted → Source Code: repo `https://github.com/ramindu90/amp-python-agents`,
      branch `main`, **Project Path `<id>`**, Python 3.12, `python main.py`, Chat Agent; attach LLM + MCP; Deploy.
   E/F. Attach later if skipped (redeploy), optional AgentID/OAuth on the MCP server; Try It prompts.
   The agent is NOT OBO (it says who the user is in the prompt); AMP injects `<PREFIX>_URL/_API_KEY` pairs with no
   fixed names and the agent auto-discovers them (memory project_amp_python_agent_devant_mcp). Known AMP gotcha: a
   Prompt Decorator with **Text** needs Json Path `$.messages[-1].content` (or empty); `$.messages` needs **Messages**
   — otherwise every call fails with 500 "use promptDecoratorConfig.messages when jsonPath resolves to an array".
4. **k8s agents' tracing in AMP**: the user registers (or reuses) Externally-Hosted agents and puts
   `AMP_OTEL_ENDPOINT`/`AMP_AGENT_API_KEY` into `credentials.json agentManagerCredentials.{customer,internal,guardrail}_agent`
   (generic, reused by EVERY pack since 2026-12-10 — today the insurance registrations; a `<id>_<role>_agent` entry overrides for one pack); then redeploy the three agents
   (`deploy-usecase.sh <id> --only customer-agent|internal-agent|guardrail-agent --reuse-images`) and let the user
   confirm traces. Evaluators on AMP Cloud are set up by the user.
5. **A2A agent pair on Choreo Agent Manager (required for every pack)** — playbook G.3. `new-usecase.py` drafts
   `features/agent-manager/integrator-a2a/scenarios/<id>.json` from the source pack; rewrite it for the pack (concierge =
   WSO2 Integrator Chat Agent that reads/shops, specialist = Python A2A Agent for the money case, tool allowlists,
   `oauth` scopes/roles/revokeDemo, `demo` prompts + expected answers), drop `"draft"`, then
   `scripts/gen-scenarios.py` (fails if any pack lacks a scenario; writes `runbooks/<id>.md`), `./run-local.sh <id>` +
   `./test.sh <id>` until ALL PASS, commit, `./sync-to-amp-python-agents.sh` + push amp-python-agents, link the runbook
   from `amp-python-agents/<id>/README.md` Part G. The user does the console steps from the runbook.
6. **Architecture diagram**: `use_cases/<id>/docs/architecture-agents.{svg,png,@2x.png}` — copy
   `use_cases/tax/docs/architecture-agents.svg`, change the three pack labels (`<id>mcp MCP proxy`, `Devant <id>mcp`,
   `<n> <industry> tools`), render with headless Chrome (sips/qlmanage drop arrowheads/bold or crop):
   `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars
   --force-device-scale-factor=1|2 --window-size=1440,1030 --screenshot=<abs png> file://<abs svg>`.

## Gotchas (already solved — don't rediscover)

- IS branding preference > ~50 KB → HTTP 500, and bursts of oversized PUTs restart IS: never probe the limit live.
- Platform API can't take a BYO proxy key — restore mints new keys, consumers are redeployed after it.
- After any colima restart: `scripts/deployment/fix-platform-gw-after-restart.sh` (Platform GW 503).
- ICP GraphQL: inline UUIDs (variables fail); delete order SSO mappings → group-role → groups → roles → runtimes → components → project.
- Teardown clears `useCase.active`; deploy exports `USECASE_ACTIVE`, so steps resolve the target use case.
- Deployments use `imagePullPolicy: IfNotPresent` with locally built images — bump the tag or the cache when an image changes.
- Teardown also deletes the HPAs that scale the pack's deployments (fixed 2026-11-24; before that orphans stayed).
- c2c names: `<pkg with - >` cut to 15 chars, and the HPA is `<name>-hpa` cut to 15 (`tax-backend-hpa` but
  `energy-backend`) — read the HPA name from the generated YAML, never hard-code it.

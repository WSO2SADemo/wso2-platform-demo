# Civica Tax Agency — tax use case

A fictional national tax agency of a euro-area European country (no real agency, emblem or domain). Scaffolded
2026-11-23 from `use_cases/energy` by `scripts/usecase/new-usecase.py` (skill `industry-usecase`) and rewritten
for tax in seven layers (Phase C). Same building blocks as the other packs, on the shared platform (IS 7.4,
APIM AIO, Platform GW, AI Gateway, ICP, Temporal):

| Block | Tax |
|---|---|
| Taxpayer portal | `tax-customer.demo.choreolabs.com` — returns, assessments, refunds, deadlines; Refunds (Standard / Agent) |
| Employee portal | `tax-employee.demo.choreolabs.com` — taxpayer assessments + refund requests (tax officer / supervisor) |
| Customer agent | taxpayer assistant: 14 MCP tools; OBO `fileAmendment`, `requestPaymentPlan`, `requestRefund` |
| Internal agent | tax officer / supervisor; OBO `updateAssessmentStatus`, `updateRefund` |
| Durable workflow | `tax_refund_workflow`: ≤ €500 paid automatically, else ICP **TaxOfficer** → **RevenueFinance** |
| RAG | `CivicaTaxAgency-Taxpayer-Guide.md`, Pinecone namespace `tax` |
| Guardrail lab | `tax-guardrail.demo.choreolabs.com` — tax presets, PII entity TIN `CT[0-9]{9}` |
| B2B partners | Ledgerline Accountants (tax agent), PayBridge Payroll (payroll) — `tax-b2b.demo.choreolabs.com` |
| Wallet login | gov person-identity credential (shared `vc_issuers/`) |

- Design and demo numbers: `DESIGN.md`; the tax rules and stories in the mock data: `mock_tax_backend/openapi-specs.md`
- Manifest: `usecase.json` (owned objects, deploy steps, smoke checks); identity: `identity.json`
- Deploy / switch: `scripts/usecase/switch-usecase.sh tax` (tears down the active use case first; ~25-30 min
  for a first deploy); resume with `scripts/usecase/deploy-usecase.sh tax --from <step>`
- Status / audit: `scripts/usecase/status-usecase.sh tax`, `scripts/usecase/audit-usecase.sh`
- Open items: `TODO.md`
- Agent architecture (Agent Manager, Devant MCP, IS, AI Gateway): [docs/architecture-agents.png](docs/architecture-agents.png)

**Status (2026-11-24): LIVE** — first deployed 2026-11-23 with `switch-usecase.sh tax` (energy → tax), 37/37 deploy
steps (two resumes, see "Fixed on the way" below), status 87/87 (the lab's unused `taxguardrailproxy5` dropped from the manifest),
AI-GW smoke 13/13, Agent Manager tracing confirmed for the 3 k8s agents. 2026-11-24/25: Standard and Agent refund flows verified
end to end (auto €300 + €2,400 via ICP); OpenAI credits ran out and were topped up the same day (smoke 13/13 again). Round trip done 2026-11-24:
tax → insurance ~36 min (insurance images rebuilt; one resume), insurance → tax **16 min** with `--reuse-images`.

## URLs and logins

| What | URL | Login |
|---|---|---|
| Taxpayer portal (+ chat, Refunds Standard / Agent) | https://tax-customer.demo.choreolabs.com | `sam@gmail.com`, `pam@gmail.com` (or Personal Wallet) |
| Employee portal (+ internal agent) | https://tax-employee.demo.choreolabs.com | `emp@ctax.demo.choreolabs.com` (tax officer), `manager@ctax.demo.choreolabs.com` (supervisor) |
| Guardrail lab | https://tax-guardrail.demo.choreolabs.com | — |
| B2B partner portal | https://tax-b2b.demo.choreolabs.com | `ana@`/`luis@ledgerline.demo.choreolabs.com`, `carmen@`/`diego@paybridge.demo.choreolabs.com` |
| ICP human tasks (TaxOfficer / RevenueFinance) | ICP Console, SSO | `emp@ctax…` / `manager@ctax…` |

Password for all demo users: `Test@123` (playbook Phase H); TOTP after the password (not for wallet logins).
Admin and product passwords are in `credentials.json`. Hosts: `scripts/usecase/print-hosts.sh tax`.

## Agents — where they run and what to ask

| Agent | Runs | Where to see it |
|---|---|---|
| Customer agent (`customer-agent-deployment`) | k8s `ballerina` | taxpayer portal chat; traces in Agent Manager (Cloud) |
| Internal agent (`internal-agent-deployment`) | k8s `ballerina` | employee portal chat; traces in Agent Manager |
| Refund workflow agent (`tax_refund_workflow`, `tax-refund-work-deployment`) | k8s `ballerina` (Temporal) | taxpayer portal → Refunds → Agent tab; tasks in ICP |
| Guardrailed agent (`tax-ai-guardrai-deployment`) | k8s `ballerina` | guardrail lab |
| **TaxAgent** (Python, LangGraph) | Agent Manager Cloud, platform-hosted | AMP console → Try It. Code: [`ramindu90/amp-python-agents`](https://github.com/ramindu90/amp-python-agents) folder `tax` (= Project Path); runbook in its `tax/README.md` |
| `taxmcp` MCP server (14 tools) | Devant (Integration Platform SaaS) | GitHub `ramindu90/iPaaSMocks`, folder `taxmcp`; reached via an AMP MCP proxy |
| A2A agent pair `civica-taxpayer-assistant` (WSO2 Integrator) → `civica-refund-agent` (Python A2A) | Choreo Agent Manager, platform-hosted | [runbook](../../features/agent-manager/integrator-a2a/runbooks/tax.md); scenario `features/agent-manager/integrator-a2a/scenarios/tax.json` |

The k8s agents reuse the insurance Agent Manager registrations' OTel endpoint/key
(`credentials.json → agentManagerCredentials.tax_*`, copied from `insurance_*`); registration stays manual.

Example prompts (Sam, taxpayer portal chat):
- **Normal** (agent's own token, `tax_agent_ops`, read-only): *"Why do I owe €1,200 for 2024?"* ·
  *"Which deductions can I claim?"* · *"When is the deadline to amend my 2025 return?"*
- **OBO** (consent screen, Sam's `user_action` token): *"I forgot €2,000 of medical expenses on my 2025 return —
  amend it"* (→ €300 less tax) · *"Request that €300 refund"* · *"Split my 2024 balance into 6 payments"*
- **Refund workflow, Agent tab** (not the chat): *"I forgot €8,000 of home office costs on my 2025 return, please
  refund the €2,400"* → TaxOfficer task in ICP; the agent asks for the receipts and checks their amount
  (the €8,000 expenses or the €2,400 refund both match).
- Employee portal as `manager@ctax…`: *"Show the pending refunds"* · *"Approve REF-1002"* (supervisor OBO).
- AMP TaxAgent Try It: *"What deductions can I claim for home office costs?"* · *"Show sam@gmail.com's returns"*.
  Its prompt decorator must be **Text** with JSON path `$.messages[-1].content` (Text on `$.messages` → HTTP 500
  "use promptDecoratorConfig.messages when jsonPath resolves to an array").

## Demo script (short)

1. **Sam** (`sam@gmail.com`) in the taxpayer portal → chat: *"I forgot €2,000 of medical expenses on my 2025
   return"* → consent (OBO) → the return is amended, €300 less tax → *"request it"* → refund.
2. Refunds (Standard): return TR-2025-1001, MISSED_DEDUCTION, €300 → paid automatically; €2,400 ("€8,000 of
   home-office costs") → ICP task for **TaxOfficer** (emp), may ask for receipts (sample document button) →
   **RevenueFinance** (manager) releases it.
3. Chat: *"Why do I owe €1,200 for 2024?"* → correction AS-2024-0877 → *"split it into 6 payments"* → plan 6 × €200.
4. Employee portal as `manager@ctax…`: approve Pam's REF-1002 (€180) through the internal agent (supervisor OBO);
   the agent checks it against what the return says is owed back.
5. B2B portal: Ledgerline user `ana@ledgerline.demo.choreolabs.com` → their clients (Sam's authorisation REQUESTED).

## Testing the refund flows (verified 2026-11-24 — Standard tab)

Sam signs in to the taxpayer portal (`Test@123` + TOTP). ICP tasks are **role-scoped**: always sign in to ICP with
**Sign in with SSO** as the pack's staff user — the local `admin` sees no tasks. Sign out between the two ICP users
(or use a private window if IS signs you straight back in). The finance step expires after **30 min**
(`payoutTimeoutMinutes`).

**A. Refunds (Standard)** — no LLM involved
1. Return `TR-2025-1001`, Missed deduction, `300`, "I forgot €2,000 of medical expenses" → Return check → **Paid**
   in seconds (≤ €500 limit).
2. Same return, `2400`, "€8,000 of home office costs" → "€2400.0 exceeds the automatic refund limit of €500.0 — tax
   officer review required" → status **Tax officer review**.
3. ICP → SSO as `emp@ctax.demo.choreolabs.com` → Human Tasks → approve (optionally ask for documents → Sam clicks
   **Use a sample document**).
4. ICP → sign out → SSO as `manager@ctax.demo.choreolabs.com` → release the **RevenueFinance** task → Sam's refund
   **Awaiting payout → Paid**.

**B. Refunds (Agent)** — durable AI agent (needs OpenAI credits; not yet verified, see `TODO.md`)
1. `TR-2025-1001`, Missed deduction, `2400`, "I forgot my home-office deduction" (no amount on purpose) →
   **Needs your answer** → reply "€8,000 of home office costs in 2025".
2. **Document needed** → **Use a sample document** → the agent says the receipt **matches the expenses stated**.
3. **With a reviewer** → ICP (SSO `emp@ctax…`) → task "Refund escalated by the AI agent" → `approve = true`.
4. ICP (SSO `manager@ctax…`) → approve **"Approve AI-agent refund"** (payRefund approval policy, 30 min) →
   **Awaiting payment → Paid** + the agent's closing message. Agent replies are asynchronous (5–20 s).

## Troubleshooting (seen 2026-11-24)

| Symptom | Cause | Do |
|---|---|---|
| Every portal API call → **503** | the Platform GW runtime restarted (Mac sleep, crash) → `cluster_not_found` | `scripts/deployment/fix-platform-gw-after-restart.sh` (skill `platform-gw-restart-fix`); canary must say 200 |
| Refresh after login → login page; "Log In" does nothing | stale session from the old SDK build | close the tab or clear site data for `tax-customer.demo.choreolabs.com` (fixed build: SDK 0.13.0) |
| ICP Human Tasks empty, workflow Running | signed in as `admin` | SSO as `emp@ctax…` (TaxOfficer) / `manager@ctax…` (RevenueFinance) |
| ICP sign-out → "OAuth Processing Error" | ICP Console app lacked the `/login` post-logout callback | fixed (`setup-icp-sso-is.sh`); re-run it if IS was rebuilt |
| Refund **Expired** "No refund release within PT…" | finance didn't release in time | window is 30 min now; submit a new refund (an expired run can't be resumed) |
| Chat → **500** | model call failed — check `kubectl -n ballerina logs deploy/customer-agent-deployment`; 2026-11-24 it was OpenAI **429 insufficient_quota** (credits) | top up OpenAI; then `scripts/ai-gw-smoke-test.sh` |

## Fixed on the way (first deploy, 2026-11-23/24) — already in the repo

| Problem | Fix |
|---|---|
| `mock-backend` step failed: `kubectl patch hpa tax-backend` not found (c2c names it `tax-backend-hpa`; energy's was `energy-backend`) | every pack's `mock_*_backend/arm64-deploy.sh` reads the HPA name from the generated YAML |
| `ai-gw-relay` step: "No space left on device" (Mac had 3.7 GB free) | scratch builds removed; later `docker builder prune -af` + `colima ssh -- sudo fstrim -av` (→ 37 GB free). Playbook D.1 now has a disk pre-flight |
| Old packs' images (insurance, energy) filled the Colima disk | `scripts/usecase/remove-usecase-images.sh <id>`, run by `switch-usecase.sh` after the teardown (`KEEP_IMAGES=1` keeps them) |
| HPAs of torn-down packs stayed behind (8 orphans) | `teardown-usecase.sh` deletes the HPAs that scale each deleted deployment; the orphans were deleted 2026-11-24 |
| Untracked config not scaffolded (config-maps, `Config.toml`, workflow `Config.toml`) | `seed-local-config.py energy tax` after the `identity` step + a workflow `Config.toml` (playbook D.2 first-deploy order) |
| Ballerina: `returns`/`as` are reserved; decimals printed as `9.3E+3` | quoted/renamed identifiers; `eur()` formatter in the backend |
| Seeded amounts could drift from the tax rules | backend `init()` recomputes every return at start-up |
| Receipt check only compared the refund amount | `amountCheck` also matches the expenses stated in the request (€8,000 for a €2,400 refund); unit-tested 5/5 |
| Portal: refresh after login → back to the login page, "Log In" then does nothing (2026-11-24) | lockfiles are gitignored, so the first deploy's `npm install --package-lock-only` resolved `@asgardeo/react: "latest"` to 0.25.14 (energy too); insurance's tested build is 0.13.0. All 6 portals now pin `"@asgardeo/react": "0.13.0"`; tax UIs rebuilt |
| Employee portals had `imagePullPolicy: Always` (pulls the author's Docker Hub image on Colima) | `IfNotPresent` in all 3 packs |
| ICP Human Tasks empty while the refund waits for review | not a bug: the task is restricted to role TaxOfficer — sign in to ICP **with SSO** as `emp@ctax…` (RevenueFinance: `manager@ctax…`), not as `admin` |
| ICP SSO sign-out → IS "OAuth Processing Error" ("Post logout redirect URL does not match the registered callback url") | ICP logs out with `post_logout_redirect_uri=https://icp.demo.choreolabs.com/login`; the ICP Console app only registered `/sso/callback`. `setup-icp-sso-is.sh` now registers a regexp callback for both; applied live (platform fix, all packs) |
| Refund EXPIRED 5 min after the tax officer approved ("No refund release within PT5M") — too short for a live demo with SSO sign-out/in | `payoutTimeoutMinutes` 5 → **30** in all 3 packs (config.bal default, script 30's rendered config-map, local Config.toml); tax config-map applied live + workflow restarted |
| Portal API calls → 503 after the Platform GW runtime restarted by itself (09:40 UTC, 4th restart in 43 h) | `fix-platform-gw-after-restart.sh` (known gateway-controller 1.2.0 bug; re-PUTs one API, canary 200) |
| Chat → 500 ("Error while connecting to the model") | OpenAI account out of credits (429 `insufficient_quota`) — **open**, see `TODO.md` BLOCKER |
| Round trip: insurance `claims-workflow` step failed — `docker push` to Docker Hub errored (logged in, transient) and `pipefail` aborted the step | every pack deploy script's `docker push` now only warns (Colima runs the local image); resumed `--from claims-workflow` |
| After the switch, insurance smoke: semantic-prompt-guard 500 "Policy chain not found" | the chain needs OpenAI embeddings at build time; with no credits it was skipped. After a top-up restart `deploy/ai-gw-gateway-runtime` (ns `ai-gw`) |
| AMP TaxAgent HTTP 500 on the prompt decorator | Text + `$.messages[-1].content` (above) |
| Refunds (Agent) tab: **Send** did nothing (no request reached the gateway) | the floating OBO chat button (`position: fixed`, bottom-right) lay over the conversation's Send button. All 3 packs' customer portals now hide the chat widget on the workflow pages (hidden, not unmounted — chat + tokens kept); chat and workflow stay separate demos |
| Clicking "Use a sample document" twice listed `receipts.txt` twice | `insertDocument` (all 3 workflows) now replaces a document with the same file name on the same refund/claim; tax redeployed |
| Send still dead after the fix: the browser kept the old `index.html` (nginx sent no `Cache-Control`) | all 9 UI nginx configs: `index.html` `no-cache`, hashed `/assets/` immutable — a redeploy now reaches the browser on the next load |
| ICP SSO login "Error creating user record" for emp@ after the round trip (log: `User … already exists in main database`) | ICP keys SSO users by the IS user id but also wants unique usernames; the redeploy gave emp@/manager@ new ids. Fix: delete the stale record (`DELETE /auth/orgs/default/users/<id>`, admin token) — ICP recreates it on the next SSO login. `teardown-usecase.sh` now deletes all ICP SSO users in step 2 |
| Chat showed "Error: 500 —" when OpenAI was out of credits | customer agents used `check agent.run(...)`; now every customer + internal agent maps the error to a readable message (`agent_errors.bal`: quota/429, guardrail, timeout, auth, max iterations) and the chat shows the reply's `message` on any non-OK response (all 3 packs) |

Learnings for the next pack: `docs/INDUSTRY_USECASE_PLAYBOOK.md` section K.

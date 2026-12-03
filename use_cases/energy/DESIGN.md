# Solara Energía (energy) — design

Agreed with the user 2026-11-21 (skill `industry-usecase`, Phase A). Fictional Spanish home electricity-and-gas
retailer, inspired by retail energy suppliers such as Repsol EyG — **no real brand names, logos or domains**
(the login pages are public on ngrok). Same building blocks as insurance; this file is the source of truth for
the Phase C content rewrite (done 2026-11-22, layers 1-7; REVIEW.md deleted — its last rows were false positives:
health endpoints, gateway "policies", JWT "claims").

## Brand

| | |
|---|---|
| Name | Solara Energía (identifier `SolaraEnergia`, slug `solaraenergia`, short prefix `enrg`) |
| Palette | primary deep ocean blue `#0c4a6e`, accent solar amber `#f59e0b` (light/tint/onHero derived) |
| Language | English pages, Spanish flavour (CUPS supply-point ids, €, Spanish cities) |
| Hero | `branding/login-hero.{jpg,webp}` (kitchen, phone, solar roof + EV charger; WebP q38/1000 px, 27 KB) |
| Hosts | energy-customer / energy-employee / energy-guardrail / energy-b2b `.demo.choreolabs.com` |

## Personas

| User | Groups | Shows |
|---|---|---|
| sam@gmail.com (Sam Customer) | enrg_customer | customer portal, customer agent, OBO consent, VC wallet holder |
| jane@gmail.com, mark.taylor@example.com | wallet holders (gov person-identity) | wallet (VC) login → JIT customer |
| pam@gmail.com, `$googleDemoUser` | enrg_customer | extra customers (`$googleDemoUser` = the presenter's Gmail, credentials.json `demoUsers.googleUser`, for Google login) |
| emp@enrg.demo.choreolabs.com (Emp Employee) | enrg_employee | employee portal (customer-service agent view) |
| manager@enrg.demo.choreolabs.com (Mark Manager) | enrg_employee + enrg_manager + **enrg_customer** | supervisor view; **SSO showcase**: signed into the employee portal, opens the customer portal without logging in and sees only his own home's supply point and bills |

## Customer portal + customer agent (OBO + MCP + RAG)

Portal: supply points (CUPS, address, electricity/gas, tariff, contracted power), bills (period, kWh/m³, amount,
status), meter readings, tariff catalogue, add-ons (solar self-consumption, EV charger), refund requests.

MCP tools (mock energy backend MCP server, `mock_energy_backend/openapi-specs.md`) and the scope each needs — single
source for the gateways and the API Portal: `api_portal/customer-employee-mcp-tools.json` (the server's `tools/list` +
property descriptions) and `api_portal/mcp-tool-scopes.json` (02.1, 02.2 and 27 read them; 01 warns on drift):

| Tools | Scope | Holder | Flow |
|---|---|---|---|
| getAccount, getBills, getReadings, getRefunds, listTariffs, getOutages, getPartnerOrders | `energy_agent_ops` | the agent's own role | agent's own token |
| **submitMeterReading, changeTariff, requestRefund** | `user_action` | customers only | **OBO**: the agent asks, the user signs in + consents, IS issues a user token with the agent as actor (scope silently dropped for a user without the role → agent refuses, never a late 403) |
| listAllAccounts, getAllRefunds | `energy_agent_list_contracts` | internal agent | agent's own token |
| updateContractStatus, updateRefund | `update_contract` | managers only | manager OBO through the internal agent |

Agent questions to demo: "Why is my last bill higher?", "Submit a reading of 10 900 kWh" (Sam: shows the €42.05 overcharge from the estimated bill), "Switch me to the
Night Saver tariff" (OBO consent), "I was overcharged in October, refund it" (OBO → refund workflow),
"Is there an outage in my area?", "What does the social bonus cover?" (RAG).

## Employee portal + internal agent

Customer-service agent (emp) and supervisor (manager) views: customer lookup, contracts, open tickets, refund
requests and their workflow state, outage list. Internal agent: ticket triage, tariff simulation for a
customer, outage lookup, contract status updates (manager OBO, `update_contract`). Also the SSO showcase above.

## Durable workflow — bill refund (replaces insurance claims)

`energy_refund_workflow` (Integrator durable workflow on Temporal + a durable AI agent), started by
`request_refund` (customer agent, OBO) or the customer portal:

1. validate the bill belongs to the customer's supply point and the amount ≤ the bill amount;
2. assess: **amount ≤ `autoApproveLimit` (configurable, €50) → approved automatically**, refund issued,
   customer notified — no human;
3. above the limit → **human review task in ICP** (role `BillingReviewer`, group "Billing Reviewers", insurance's
   `ClaimsAdjuster`): approve / reject / ask the customer for details (timeout → escalate);
4. approved → refund released by `BillingFinance` ("Billing Finance", insurance's `ClaimsFinance`; timeout →
   EXPIRED) → refund paid → customer notified.

Insurance already has this shape (`autoApproveLimit`, adjuster review, finance release) — Phase C renames the
domain (claim → refund, policy → contract/bill) and the ICP roles; ICP SSO maps enrg_employee → BillingReviewer,
enrg_manager → BillingFinance.

## B2B partner organisations (sign into the customer portal via the B2B portal)

| Org | Who | Role |
|---|---|---|
| SolTech Instaladores | solar installer partner: sees the solar add-on orders of its customers | `soltech_role` |
| VoltCharge | EV-charging operator: sees EV-charger add-on contracts | `voltcharge_role` |

Each org gets its own palette on the login page.

## Verifiable credentials

Reuse the gov issuer's **person-identity** credential (nothing new in the shared `vc_issuers/` catalog): wallet
login on the customer portal = identity proof for contract signup; wallet-created users get `enrg_customer_role`
via the `citizen` group.

## RAG documents (as built, layer 5)

One document, `integration/vectordbingectionintegration/resources/SolaraEnergia-Customer-Handbook.md` (~20 KB,
16 sections): contract and CUPS, the 4 electricity + 2 gas tariffs, solar surplus compensation, EV Drive,
bill formula (VAT 21%, 1 m³ = 11 kWh), meter readings and estimated bills, refunds and billing disputes
(€50 automatic limit, BillingReviewer → BillingFinance, refund types and documents), bono social (35% / 50%),
switching/tariff change/termination, outages, partners (SolTech, VoltCharge), payments and suspension,
assistant consent. Every price, status and rule matches the mock backend and the refund workflow.

**Pinecone: same index, own namespace.** All packs share `pinecone.url`; energy writes and reads namespace
`energy` (`pineconeNamespace` configurable in both agents and the ingestion package; insurance stays in the
default namespace). No new index or key is needed. Loaded by `scripts/33-load-rag-documents-into-pinecone.sh`
(deploy step `rag-documents`): idempotent — skips when the namespace already has vectors, `--force` empties
only that namespace and reloads. Teardown keeps it.

The ingestion package lost its unused scaffolded TestAgent / `ai:getDefaultModelProvider()`: they made
`bal run` fail without a `[ballerina.ai.wso2ProviderConfig]` Config.toml (insurance only works thanks to an
untracked local Config.toml). Its leftover `/tariffAssistanceRAG` service keeps the program alive after a
successful upload — script 33 stops it; the live RAG API is served by the internal agent.

## Guardrail lab

Same policy chain as insurance; on-topic presets about bills, tariffs, readings, solar/EV; off-topic, PII,
prompt-injection and URL presets reworded for energy (layer 6b, as built). Gateway-side values changed in step
with the UI: script 18 templates (template1 = Refund Intake, template2 = Tariff Advisor) and decorator text,
script 24 allow-list (bill / refund / tariff / price / meter reading).

**Manual at Phase D (AI Workspace, like insurance):** the PII-masking custom entity on the guardrail proxy is
**`CUPS` = `ES[0-9]{16}[A-Z]{2}`** (insurance had `POLICY_NUMBER` = `HG-[0-9]{6}`); the UI's local preview in
`PiiMasking.jsx` uses the same regex. URL-guardrail presets use `iea.org` / `idae.es` (both answer HEAD with the
policy's `URLValidator/1.0` user agent — irena.org, ree.es 403 and energy.ec.europa.eu 429 would be false blocks).

## Renames still to do in Phase C (scaffold kept the insurance words)

| Now (after scaffold) | Becomes |
|---|---|
| ~~scopes `update_policy`, `list_policies`, `energy_agent_list_policies`~~ | `update_contract`, `list_contracts`, `energy_agent_list_contracts` — **done** (layer 2, whole pack) |
| ~~ICP roles/groups ClaimsAdjuster / ClaimsFinance~~ | BillingReviewer / BillingFinance — **done** (layer 4) |
| ~~`energy_claims_workflow` (+ DB tables, credentials key)~~ | `energy_refund_workflow` (DB `energy_refunds`, `credentials.json` `energyRefundWorkflow`, proxy `energy-refunds-agent-llmproxy`, API `PlatformEnergyRefundAPI` `/energy_refunds/refunds…`, k8s `energy-refund-w`) — **done** (layer 4) |
| ~~B2B orgs Best Car Mart / Acme Logistics (`carport_role`, `logistics_role`)~~ | SolTech Instaladores (`solTech`, `soltech_role`) / VoltCharge (`voltCharge`, `voltcharge_role`) — **done** (layer 3) |
| k8s services `customer-agent`, `internal-agent` | **kept** (layer 4): the generated names come from the package names (`customer_agent`, `internal_agent`), shared with insurance; only one use case is deployed at a time, and renaming the packages touches ICP/Agent Manager registrations |
| API names *Policy*/*Claims* | ~~`EnergyPolicyAssistanceRAGAPI`~~ → `EnergyTariffAssistanceRAGAPI` (`/tariffAssistanceRAG/query`) **done**; `PlatformEnergyClaimsAPI` → `PlatformEnergyRefundAPI` in layer 4 with the workflow it fronts |

## Phase C order (one commit per layer)

1. mock backend + MCP tools · 2. APIs (APIM artefacts, 02.x scripts, API Portal) · 3. identity.json (personas,
scopes, orgs, page texts) · 4. integrations (agents, refund workflow) · 5. RAG docs (+ Pinecone load) ·
6. UIs (customer, employee, guardrail, B2B) · 7. smoke test + guardrail topics. Offline checks after each.

## Refund workflow as built (layer 4)

`POST /energy_refunds/refunds/standard` (or `/refunds/ai` for the durable agent) with `{billId, refundType, amount,
reason}`; refundType ESTIMATED_READING / DOUBLE_CHARGE / WRONG_TARIFF / OTHER. Standard flow: validateBill (backend
bills of the caller; amount ≤ bill) → ≤ `autoApproveLimit` (50, config-map) paid at once, no human → else ICP
`ReviewRefund` (BillingReviewer; may ask for a document → `ReviewRefundDocuments`) → `ReleaseRefund` (BillingFinance,
timeout → EXPIRED) → PAID. Agent flow: same limit — `payRefundAutomatically` (no approval, refused above the limit) or,
above it, document + `BillingReview` task + finance-gated `payRefund` (refused without a document). The customer
agent's `requestRefund` MCP tool still records a PENDING refund in the mock backend only — wiring it to start this
workflow is open (the portal starts it through PlatformEnergyRefundAPI).

# Civica Tax Agency (tax) — design

Agreed with the user 2026-11-23 (skill `industry-usecase`, Phase A). Fictional national tax agency of a euro-area
European country — **no real agency names, logos, emblems or domains** (the login pages are public on ngrok).
Scaffolded **from energy** (`new-usecase.py tax --from energy`), because energy's bill-refund workflow, RAG namespace
step and guardrail-lab gap fixes (scripts 33-35) are the closest fit; this file is the source of truth for the
Phase C content rewrite (REVIEW.md lists the energy words still left per file).

## Brand

| | |
|---|---|
| Name | Civica Tax Agency (identifier `CivicaTaxAgency`, slug `civicataxagency`, short prefix `ctax`) |
| Palette | primary deep civic navy `#1e3a5f`, accent warm gold `#c9a227` (light/tint/onHero derived) |
| Language | English pages, European flavour, amounts in **€** |
| Taxpayer id | **TIN** `CT` + 9 digits (e.g. `CT418205736`) — also the guardrail lab's PII custom entity `TIN` = `CT[0-9]{9}` |
| Hero | `branding/login-hero.{jpg,webp}` (home-office desk, laptop, receipts, navy/gold holograms; WebP q38/1100 px, 25 KB) |
| Hosts | tax-customer / tax-employee / tax-guardrail / tax-b2b `.demo.choreolabs.com` |

## Personas

| User | Groups | Shows |
|---|---|---|
| sam@gmail.com (Sam Customer) | ctax_customer | taxpayer portal, customer agent, OBO consent, VC wallet holder; the workflow demo numbers |
| jane@gmail.com, mark.taylor@example.com | wallet holders (gov person-identity) | wallet (VC) login → JIT taxpayer |
| pam@gmail.com, `$googleDemoUser` | ctax_customer | extra taxpayers (Pam has a pending refund; `$googleDemoUser` = the presenter's Gmail, credentials.json `demoUsers.googleUser`, for Google login) |
| emp@ctax.demo.choreolabs.com (Emp Employee) | ctax_employee | employee portal (tax officer view) |
| manager@ctax.demo.choreolabs.com (Mark Manager) | ctax_employee + ctax_manager + **ctax_customer** | supervisor view; **SSO showcase**: signed into the employee portal, opens the taxpayer portal without logging in and sees only his own returns |

## Mapping (energy → tax)

| Building block | Energy (source) | Tax |
|---|---|---|
| Customer objects | account, supply points (CUPS), bills, meter readings, tariffs, refunds, outages, add-ons | taxpayer profile (TIN), **tax returns** per year (filed / assessed), **assessment notices**, balance + payments, refunds, payment plans, filing deadlines, authorised tax agents |
| MCP reads (agent's own token, `tax_agent_ops`) | getAccount, getBills, getReadings, getRefunds, listTariffs, getOutages, getPartnerOrders | getTaxpayer, getReturns, getAssessments, getRefunds, listDeductions, getDeadlines, getPartnerClients |
| MCP customer OBO (`user_action`) | submitMeterReading, changeTariff, requestRefund | **fileAmendment** (add a missed deduction to a return), **requestPaymentPlan**, **requestRefund** |
| MCP staff (`tax_agent_list_assessments`) | listAllAccounts, getAllRefunds | listAllTaxpayers, getAllRefunds |
| MCP supervisor OBO (`update_assessment`) | updateContractStatus, updateRefund | updateAssessmentStatus, updateRefund |
| Scopes | update_contract / list_contracts / energy_agent_list_contracts | `update_assessment` / `list_assessments` / `tax_agent_list_assessments` (+ shared `user_action`, `tax_agent_ops`) |
| Durable workflow | bill refund, ≤ €50 auto; BillingReviewer → BillingFinance | **tax refund**, ≤ **€500** auto; **TaxOfficer → RevenueFinance** in ICP |
| RAG document | Solara Customer Handbook | **Civica Taxpayer Guide**: income-tax bands, deductions (medical, home office, education, donations, pension), filing deadlines, late-filing penalties and interest, amendments, refunds (€500 automatic limit, documents), payment plans, authorised tax agents and payroll withholding, wallet identity check, assistant consent |
| Guardrail presets | bills, readings, tariffs, refunds, solar/EV; PII entity CUPS | returns, deductions, deadlines, refunds, payment plans; PII entity **TIN** `CT[0-9]{9}`; off-topic: tax evasion schemes, other people's tax data, investment tips |
| APIs | *Energy*API, PlatformEnergyRefundAPI, EnergyTariffAssistanceRAGAPI | *Tax*API, **PlatformTaxRefundAPI** (`/tax_refunds/refunds…`), **TaxGuidanceRAGAPI** (`/taxGuidanceRAG/query`) |

Agent questions to demo: "Why do I suddenly owe €1,200 for 2024?" (correction AS-2024-0877), "I forgot €2,000 of medical
expenses on my 2025 return — add them" (OBO consent → fileAmendment → €300 less tax), "Can I pay the €1,200 from my 2024 correction in instalments?"
(OBO → requestPaymentPlan), "When is the deadline for my 2026 return?", "Can I deduct my home office?" (RAG).

## Durable workflow — tax refund (customer's words, agreed 2026-11-23)

- *"I forgot to claim €2,000 of medical expenses on my 2025 return, please refund me."* → 15% = **€300** → under the limit →
  **approved and paid automatically**, no human.
- *"I forgot my home-office deduction — €8,000 of costs, so I'm owed €2,400."* → 30% = **€2,400** → above the limit → a **Tax Officer** reviews it
  and may ask for the receipts → **Revenue Finance** releases the payment.

| Item | Tax |
|---|---|
| Triggers | portal tab *Refunds (Standard)* (form) and *Refunds (Agent)* (chat with the durable AI agent) |
| Request fields | return (tax year), refund type, amount, reason |
| Refund types → document asked for | MISSED_DEDUCTION → receipts · OVERPAYMENT → payment proof · DUPLICATE_PAYMENT → bank statement · OTHER → supporting letter |
| Validation activity | the return belongs to the caller, is ASSESSED, and amount ≤ the tax paid on that return (backend call) |
| Auto-approve rule | ≤ **€500** (`autoApproveLimit`, config-map, enforced in code) → paid at once |
| Human tasks + ICP roles | review `TaxOfficer` (← ctax_employee) → payout release `RevenueFinance` (← ctax_manager) |
| Timeouts | as energy (review hours, documents minutes, payout minutes; countdown in the UI) |
| Agent behaviour | code computes `missingDetails` (return, type, amount) and the agent asks for them in chat; pays only within the rules |
| Names | package `tax_refund_workflow`, DB `tax_refunds`, `credentials.json` `taxRefundWorkflow`, proxy `tax-refunds-agent-llmproxy`, k8s `tax-refund-work` |

## Demo numbers designed into the mock data

- Sam (TIN `CT418205736`): 2025 return **TR-2025-1001**, ASSESSED, €50,000 gross, €9,600 tax − €300 pension = **€9,300
  due = paid** → MEDICAL €2,000 gives €300 (auto), HOME_OFFICE €8,000 gives €2,400 (review). 2024 return TR-2024-0877
  CLOSED; its correction **AS-2024-0877** (undeclared rent) has **€1,200** to pay by 15 Dec 2026 (payment-plan demo, 6 × €200).
- Tax rules (bands, deduction rates/caps, amendment window, plan limit €5,000): `mock_tax_backend/openapi-specs.md`.
- Pam: pending €180 DUPLICATE_PAYMENT refund **REF-1002**.
- Current notice/deadline: 2026 return filing deadline **30 June 2027**; service notice `NOT-2611-301` (online filing maintenance window).

## B2B partner organisations (sign into the taxpayer portal via the B2B portal)

| Org | Who | Key / role |
|---|---|---|
| Ledgerline Accountants | registered tax-agent firm: sees and files the returns of the taxpayers who authorised it | `ledgerline` / `ledgerline_role` |
| PayBridge Payroll | payroll provider: submits employees' withholding, sees the withholding records of its employer clients | `payBridge` / `paybridge_role` |

Each org gets its own palette on the login page.

## Verifiable credentials

Reuse the gov issuer's **person-identity** credential (nothing new in `vc_issuers/`): wallet login on the taxpayer
portal = identity proof; wallet-created users get `ctax_customer_role` via the `citizen` group.

## RAG

Same Pinecone index (`pinecone.url`), own namespace **`tax`**; loaded by `scripts/33-load-rag-documents-into-pinecone.sh`
(deploy step `rag-documents`). Every rate, limit and deadline in the guide must match the mock backend and the workflow.

## Phase C order (one commit per layer)

1. mock backend + MCP tools · 2. APIs (APIM artefacts, 02.x scripts, API Portal) · 3. identity.json (personas,
scopes, orgs, page texts) · 4. integrations (agents, refund workflow) · 5. RAG guide (+ Pinecone load) ·
6. UIs (taxpayer, employee, guardrail lab, B2B) · 7. smoke test + guardrail topics. Offline checks after each.

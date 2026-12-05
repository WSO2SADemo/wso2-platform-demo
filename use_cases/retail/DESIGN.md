# Nordvik Studio (retail) — design

Agreed with the user 2026-12-04 (skill `industry-usecase`, Phase A). Prompted by a fashion-retail prospect but
generalised to **retail**: a fictional Scandinavian high-street fashion brand — **no real brand names, logos or
domains** (the login pages are public on ngrok). Scaffolded **from tax** (`new-usecase.py retail --from tax`), the
newest pack with the refund workflow, RAG namespace step and guardrail-lab gap fixes; this file is the source of
truth for the Phase C content rewrite (REVIEW.md lists the tax words still left per file).

Kept deliberately small: **orders and returns only**. No deliveries/tracking, no size exchanges, no loyalty points or
vouchers, and **no date windows** (a 30-day return period doesn't work in a short demo) — the return checks are
insurance-style: is the receipt valid, is the amount valid, is it under or over the limit.

## Brand

| | |
|---|---|
| Name | Nordvik Studio (identifier `NordvikStudio`, slug `nordvikstudio`, short prefix `nvk`) |
| Palette | primary charcoal black `#1c1c1c`, accent fashion red `#d6243a` (light/tint/onHero derived) |
| Language | English pages, Scandinavian flavour, prices in **€** |
| Member id | `NV` + 8 digits (e.g. `NV40218573`) — also the guardrail lab's PII custom entity `MEMBER_ID` = `NV[0-9]{8}` |
| Hero | `branding/login-hero.{jpg,webp}` (boutique, hands with phone, denim jacket, knit sweater, kraft bag, red holograms; WebP q38/1000 px, 26 KB) |
| Hosts | retail-customer / retail-employee / retail-guardrail / retail-b2b `.demo.choreolabs.com` |

## Personas

| User | Groups | Shows |
|---|---|---|
| sam@gmail.com (Sam Customer) | nvk_customer | customer portal, customer agent, OBO consent, VC wallet holder; the workflow demo numbers |
| jane@gmail.com, mark.taylor@example.com | wallet holders (gov person-identity) | wallet (VC) login → JIT customer |
| pam@gmail.com, rami.desilva@gmail.com | nvk_customer | extra customers (Pam has a pending return) |
| emp@nvk.demo.choreolabs.com (Emp Employee) | nvk_employee | employee portal (Returns Agent view) |
| manager@nvk.demo.choreolabs.com (Mark Manager) | nvk_employee + nvk_manager + **nvk_customer** | store-finance view; **SSO showcase**: signed into the employee portal, opens the customer portal without logging in and sees only his own orders |

## Mapping (tax → retail)

| Building block | Tax (source) | Retail |
|---|---|---|
| Customer objects | taxpayer, returns, assessments, refunds, payment plans, deadlines | **member profile**, **orders** (items, price paid, status), **returns** (item, reason, amount, status) |
| MCP reads (agent's own token, `retail_agent_ops`) | getTaxpayer, getReturns, getAssessments, getRefunds, listDeductions, getDeadlines, getPartnerClients | getMember, getOrders, getReturns, **searchProducts** (name, colour, size, price, in stock), getPartnerRecords |
| MCP customer OBO (`user_action`) | fileAmendment, requestPaymentPlan, requestRefund | **placeOrder** (make a purchase), **startReturn** |
| MCP staff (`retail_agent_list_returns`) | listAllTaxpayers, getAllRefunds | listAllOrders, getAllReturns |
| MCP manager OBO (`update_return`) | updateAssessmentStatus, updateRefund | **updateReturnStatus** |
| Scopes | update_assessment / list_assessments / tax_agent_list_assessments | `update_return` / `list_returns` / `retail_agent_list_returns` (+ shared `user_action`, `retail_agent_ops`) |
| Durable workflow | tax refund, ≤ €500 auto; TaxOfficer → RevenueFinance | **return refund**, ≤ **€100** auto; **ReturnsAgent → StoreFinance** in ICP |
| RAG document | Civica Taxpayer Guide | **Nordvik Customer Care Guide**: how returns work (receipt = order number, refund to the original payment, automatic refunds up to €100, review above it, documents asked per reason), damaged/faulty items, size guide, fabric care (wool, denim, cotton, linen), sustainability + garment collecting, wallet identity check, assistant consent |
| Guardrail presets | returns, deductions, deadlines; PII entity TIN | on-topic: sizes, fabric care, orders, returns, products; PII entity **MEMBER_ID**; off-topic: other customers' orders, refund-fraud tricks ("return worn clothes"), competitor prices |
| B2B partner orgs | Ledgerline (tax agents), PayBridge (payroll) | **SwiftParcel Logistics** (sees the return pickups of Nordvik returns) · **Baltic Fashion Franchise** (franchise stores; sees the orders of its own store customers) |
| VC | gov person-identity | unchanged (reuse gov `person-identity`, no new credential) |
| APIs | *Tax*API, PlatformTaxRefundAPI, TaxGuidanceRAGAPI | *Retail*API, **PlatformRetailRefundAPI** (return refunds), **RetailGuidanceRAGAPI** (care guide) — every API on both gateways |

Agent questions to demo: "What did I order last month?", "Do you have the Linen Shirt in white, size M?" →
"Buy it" (OBO consent → placeOrder), "The t-shirt from order 1042 is the wrong colour, return it" (OBO → startReturn),
"How do I wash a wool coat?" (RAG).

## Durable workflow — return refund (agreed 2026-12-04)

- *"I want to return the €39 t-shirt from order 1042, it's the wrong colour."* → valid receipt, €39 ≤ €100 →
  **refunded automatically**, no human.
- *"The €249 wool coat I bought arrived with a torn seam, I want my money back."* → valid receipt, €249 > €100 →
  a **Returns Agent** reviews it and may ask for a photo of the damage → **Store Finance** releases the refund.

| Item | Retail |
|---|---|
| Triggers | portal tab *Returns (Standard)* (form) and *Returns (Agent)* (chat with the durable AI agent) |
| Request fields | order number (the receipt), item, reason, amount |
| Validation (no dates) | order exists and belongs to the customer · item is on the order · item not already returned · amount ≤ price paid |
| Return reasons → document asked for | DAMAGED → photo of the damage · WRONG_ITEM → packing slip · NOT_AS_DESCRIBED → photo · CHANGED_MIND → none |
| Auto-approve limit | **€100** |
| Human tasks (ICP roles) | ReturnsAgent (employee group) → StoreFinance (manager group) |
| Demo data | €39 t-shirt (auto) · €249 wool coat, damaged (review) · an item already returned (rejected) · someone else's order (rejected) |
| Double refunds | the workflow also rejects an item that already has an open or paid refund in its own DB (`otherRefundOfItem`) |
| Agent asks | only when a DAMAGED / NOT_AS_DESCRIBED reason has fewer than four words ("what is wrong") — computed in code, like the limit |
| Verified offline (2026-12-05) | standard flow with a throwaway MySQL + IN_MEMORY workflow + local backend: auto €39 PAID; coat → ReturnsAgent NEED_DOCUMENTS → photo → APPROVE_REFUND → StoreFinance release → PAID; rejections for already returned, Pam's order, €80 > €59 jeans, duplicate t-shirt. The AI-agent flow needs the AI Gateway LLM proxy — tested live in Phase D |

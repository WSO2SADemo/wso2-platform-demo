# Solara Energía (energy) — open items

## Phase D (live switch) — manual steps

- **AI Workspace, guardrail proxy:** set the PII-masking custom entity to `CUPS` = `ES[0-9]{16}[A-Z]{2}`
  (insurance had `POLICY_NUMBER` = `HG-[0-9]{6}`). The guardrail UI's local preview already uses this regex.
- **Agent Manager:** register `energy_customer_agent`, `energy_internal_agent` and the guardrail agent by hand,
  paste OTel endpoint + key into `credentials.json → agentManagerCredentials.<agent>`, then tell Claude to sync.
- **Pinecone:** nothing to do — namespace `energy` loaded 2026-11-22 (141 vectors); the `rag-documents` deploy
  step skips it.
- **After the switch:** run `use_cases/energy/scripts/ai-gw-smoke-test.sh` (wait ~60 s between runs: the
  semantic-guard proxy's token budget), then walk the demos: sam@gmail.com estimated bill → reading 10900
  (≈ €42, auto-paid) / 10840 (≈ €52, BillingReviewer → BillingFinance in ICP).

## Curity add-on — ENABLED (2026-11-25)

`features/curity/portal-login/enable.sh energy`: Curity client `energy-employee-portal-curity`, scopes `list_contracts`
(employee, manager) / `update_contract` (manager), CORS, role→scope rules. The employee portal's "Login to workspace
via Curity" (built with `VITE_CURITY_ENABLED=true`) calls PlatformEnergyInternalAPI with the Curity token. Users
`emp@insu.com` / `manager@insu.com` (`credentials.json` Curity.demoUsers). Check: `features/curity/portal-login/test.sh
energy` (6/6 on 2026-11-25). Interactive browser login not yet tried by the user.

## Gateway toggle — LIVE (2026-11-25)

Customer and employee portals: sidebar switch **Platform** (default) / **Classic**. Classic twins EnergyRefundAPI and
EnergyInternalAgentChatAPI added (with EnergyCustomerAPI, EnergyInternalAPI and EnergyAgentChatAPI), subscribed in
script 09. Platform* APIs are now *Created* in APIM (not in the Dev Portal; API Portal only). Curity login works on
both gateways (`features/curity/portal-login/test.sh energy` 7/7). **Still to try in a browser on Classic:** customer
data, OBO chat, refunds (form + agent; uses X-Forwarded-Authorization), employee data and chat.

## Open (not blocking)

- The customer agent's `requestRefund` tool only records a PENDING refund in the mock backend; it does not start
  the durable refund workflow (the portal's Refunds tabs do). Same behaviour as insurance's `submitClaim`.

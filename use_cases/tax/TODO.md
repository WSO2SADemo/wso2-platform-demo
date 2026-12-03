# Civica Tax Agency (tax) — open items

Offline (Phase C) done 2026-11-23: all 7 layers, every Ballerina package compiles, the 3 UIs build, JSON/YAML
valid, scope maps cover every operation, check-identity OK.

**LIVE since 2026-11-23:** status 87/88 (taxguardrailproxy5, dropped from the manifest 2026-11-24 → 87/87), AI-GW smoke 13/13, hosts added,
Agent Manager tracing confirmed (tax agents reuse the insurance AMP registrations' credentials), AMP Cloud Python
agent (amp-python-agents/tax) + Devant taxmcp working.


## Gateway toggle — code done 2026-11-25, NOT deployed yet

Same change as energy (see use_cases/energy/TODO.md): classic twins TaxRefundAPI + TaxInternalAgentChatAPI
(02.1, 09, usecase.json), Platform* artefacts Created + demote step in 02.3, portal toggle. Portals build offline. Goes
live with this pack's next switch/deploy; then test both gateways in a browser.

## DONE (2026-11-24 ~17:15 UTC): OpenAI credits topped up — was a BLOCKER

- [x] **Add credits** at https://platform.openai.com/settings/organization/billing/ (the user will do it later).
      Found 2026-11-24 16:05 UTC: the taxpayer chat returned **500**; `customer-agent` logged the model's **429**,
      and a direct call through the AI Gateway proxy returned `insufficient_quota` / `credit_balance_exhausted`.
      Until then EVERY LLM feature fails: customer + internal chat agents, the refund workflow's **Agent** tab,
      guardrail lab, Claude Code proxy, RAG embeddings, AMP Cloud TaxAgent / evaluators (same key).
      Refunds (Standard) do not use the LLM and keep working.
- [x] After the top-up: AI-GW smoke **13/13** (tax, 17:24 UTC). Agent-tab walk-through: see "Still open" below.
- Lesson: while credits are out, any AI-GW runtime start **skips the semantic-prompt-guard chain** ("Failed to build
  policy chain … error ensuring embeddings … 429") → that proxy returns 500 "Policy chain not found" even after the
  top-up. Fix: `kubectl -n ai-gw rollout restart deploy/ai-gw-gateway-runtime` once credits are back.
- [x] Readable chat errors (2026-11-25, all 3 packs): `agent_errors.bal` `friendlyAgentError()` in every customer + internal
      agent maps a failed run (quota/429, guardrail 4xx, timeout, auth, max iterations) to a chat message instead of HTTP 500;
      the portals' chat shows the response `message` on any non-OK reply. Tax redeployed; energy/insurance on their next switch.

## Before / at the first deploy (Phase D — ask first: the active demo is offline ~25-30 min)

- [x] `scripts/usecase/switch-usecase.sh tax --yes`; after the `identity` step run
      `scripts/usecase/seed-local-config.py energy tax` (untracked config-maps / Config.toml are not scaffolded),
      and create a local `integration/tax_refund_workflow/Config.toml` (copy energy's, names changed).
- [x] `npm install --package-lock-only` in each `sample_ui_apps/*` if the ui-apps step asks for a lockfile.
- [x] Hosts: `scripts/usecase/print-hosts.sh tax` → /etc/hosts (tax-customer / -employee / -guardrail / -b2b).
- [x] Smoke (`scripts/ai-gw-smoke-test.sh`): on-topic phrases are exact script-24 allow-list entries.
- [x] Agent Manager: register the agents by hand, paste OTel endpoint/key, then sync (stays manual).
- [x] Refund amount check: `amountCheck`/`findMissingDetails` unit-tested 2026-11-23 with the portal's exact texts (5/5:
      €8,000 receipt for a €2,400 refund → "MATCHES the expenses stated", refund amount, mismatch, `8.000,00 €`,
      missing expenses); workflow health 200 via the Platform GW. Still worth one portal walk-through (needs TOTP).

## Still open for tax

- [x] Round trip 2026-11-24: tax → insurance (`KEEP_IMAGES=1`, insurance images rebuilt) 16:28–16:58 + resume
      ~6 min after a failed `docker push` (now non-fatal in every pack script) → insurance 88/88, canary 200;
      insurance → tax (`--reuse-images`) 17:06–17:22 (**16 min**) → 87/87, smoke 13/13, canary 200, 10 insurance
      images removed, insurance's 6 HPAs deleted by the new teardown.
- [x] Refund walk-through, **Standard** tab (2026-11-24, Sam with TOTP): €300 → PAID automatically; €2,400 →
      TaxOfficer approved in ICP (emp, SSO) → RevenueFinance released (manager, SSO) → **PAID**. Fixes found on the
      way: portal login SDK pin, ICP SSO sign-out, release window 5 → 30 min (README "Fixed on the way").
- [x] Refund walk-through, **Agent** tab (2026-11-25, Sam): €2,400 "I forgot my home-office deduction" → agent asked →
      "€8,000 of home office costs in 2025" → sample receipt → TaxOfficer (emp@, ICP SSO) → RevenueFinance (manager@) → **PAID**.
      Fixes on the way: chat button hid Send, cached index.html, duplicate documents, stale ICP SSO users (README "Fixed on the way").
- [x] ~~Separate tax registrations in Agent Manager~~ — not needed (2026-11-25): the packs reuse the AMP registrations and
      their OTel endpoints (tracing confirmed); only cosmetic (agent names, insurance-tuned evaluators).
- [x] Teardown left the old packs' HPAs behind — `teardown-usecase.sh` now deletes them (2026-11-24); 8 orphans removed.

## Known gaps carried over from energy (not tax-specific)

- Guardrail lab **Time Routing**: not a gap — the page is hidden on purpose in every pack (Sidebar.jsx, since
  2026-10-21: time-based-model-routing doesn't start on this gateway, requestModel isn't supplied for App LLM
  proxies). `taxguardrailproxy5` was removed from `usecase.json` 2026-11-24, so status is 87/87. Re-add the proxy
  only if the page comes back.
- Prompt Injection / Azure Content Safety pages use the never-deployed DUMMY proxy (placeholders, as in insurance).
- `requestRefund` (MCP) only records a PENDING refund in the mock backend; the workflow starts from the portal.
- Curity is an add-on (`features/curity/`), not enabled for tax: the employee portal hides the "Login via Curity" button
  (`VITE_CURITY_ENABLED=false`) from tax's next UI deploy on. To enable: add `features/curity/portal-login/usecases/tax.json`
  (scopes list_assessments/update_assessment, as in the portal config), `enable.sh tax`, then `--only ui-apps`.
- Scaffolder: a bare brand word ("Solara") is not renamed by `new-usecase.py` (only the full brand forms) —
  `scaffold.review` lists "Civica" so a pack copied from tax gets it reported.

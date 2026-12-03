---
name: wso2-product-docs
description: Look up WSO2 product behavior (APIM, AI Gateway/API Platform, APK, Identity Server, Integrator, BI, Agent Manager, Security/Compliance) from the local doc/source clones under /Users/ramindu/wso2/libs/rfp-tool/docs before answering from general knowledge or the web. Use whenever a question is about how a WSO2 product actually works, its APIs, its config, or its docs content.
---

# WSO2 product docs lookup

When a question is about WSO2 product behavior — APIM, the AI Gateway / API
Platform Gateway, APK, Identity Server (Asgardeo/IS), Integrator, BI, Agent
Manager, or Security & Compliance — treat the local clones under
`/Users/ramindu/wso2/libs/rfp-tool/docs/` as the primary source of truth,
ahead of general model knowledge. These are full clones of the real product
doc/source repos, so they're authoritative and can be grepped directly.

## Lookup order

1. **Grep/read the local docs first.** Map the question to the right
   subdirectory (table below), then `grep -ri` for the relevant terms before
   reading full files — these repos are large.
2. **If the answer isn't there** (topic genuinely missing, or the product
   version in question predates/postdates what's cloned), say so explicitly,
   then fall back to `WebFetch`/`WebSearch` against the product's public docs
   site. Don't silently guess from general training knowledge as if it were
   verified against these docs — call out which source (local docs vs. web
   vs. general knowledge) an answer actually came from.
3. **Prefer the newest/most specific doc.** Several of these repos version
   docs under `en/docs/<product>/next/` (unreleased) vs. `en/docs/<product>/<version>/`
   (released) — check which applies. `docs-api-platform` and `bijira` are two
   separate clones of the same underlying API Platform docs (self-hosted vs.
   SaaS naming) — check both if one comes up empty.

## Subdirectory map

| Directory | Covers | Notes |
|---|---|---|
| `apim/` | WSO2 API Manager (classic APIM — Publisher/DevPortal, Applications, Subscriptions, classic Key Managers) | mkdocs site under `en/docs/` |
| `docs-api-platform/`, `bijira/` | The newer "API Platform" product line: API Platform Gateway, **AI Gateway** (LLM providers/proxies, MCP proxies, `mcp-auth`/`mcp-authz` policies), Policy Hub, API Portal | `en/docs/api-gateway/next/gateway-controller-management-api/*.md` has the actual Management API reference (llm-provider, llm-proxy, mcp-proxy, rest-api). **Confirmed by grep:** `Subscription`/`SubscriptionPlan` objects exist only in `rest-api-management.md` (a quota/billing construct — `throttleLimitCount`/billing IDs; `applicationId` is optional and sourced from an external DevPortal/STS, not owned by this control plane) — zero hits in `llm-proxy-management.md`/`mcp-proxy-management.md`. LLM proxies/providers use a static `api-key-auth` policy instead; MCP proxies use `mcp-auth`+`mcp-authz` (OAuth2/OIDC + per-tool scopes, `mcp-auth` policy must precede `mcp-authz`). Rate limiting itself is a general Policy attachable to any resource, decoupled from Subscriptions — so don't assume classic APIM's Application/Subscription/DevPortal model carries over to LLM or MCP proxies. |
| `apk/` | WSO2 API Platform for Kubernetes (APK) — the K8s-native gateway/agent | |
| `is/` | WSO2 Identity Server / Identity Platform (Asgardeo is IS-as-a-service; concepts mostly transfer) | |
| `agent-manager/` | WSO2 Agent Manager — agent registration, evaluation, observability for AI agents; also has full **source** (`agent-manager-service` Go control plane, `console`, `cli`), not just docs | Has its own `.claude/skills/` with implementation-level skills (add-api-resource, add-evaluator, etc.) — relevant if actually modifying agent-manager source, not just answering product questions |
| `integrator/` | WSO2 Integrator (Ballerina-based integration runtime/tooling) | Docusaurus site |
| `bi/` | WSO2 Integrator: BI (business intelligence / analytics component) | |
| `security/` | WSO2 Security & Compliance documentation | |
| `updates/` | WSO2 Updates (patching/update tooling) docs | |

## Why this exists

These are working clones checked out locally specifically so product
questions can be answered against real, current doc/source content instead
of relying on the model's (possibly stale or generic) training knowledge —
e.g. `docs-api-platform`'s Management API reference is what grounded the
AI Gateway application/subscription/API-key answer given alongside this
skill's creation. Re-derive answers from these files rather than repeating
memorized generalities about "WSO2 APIM" that may not apply to the newer
API Platform / AI Gateway product line.

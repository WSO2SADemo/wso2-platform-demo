# Insurance Use Case — Deployment Log & Reference

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.

> **2026-11-24 — insurance is one of three industry packs** (`insurance`, `energy`, `tax`); one is deployed at a
> time with `scripts/usecase/switch-usecase.sh <id>`. **Not deployed right now** (tax is active since
> 2026-11-23); its images were removed by the switch, so the next `switch-usecase.sh insurance` rebuilds them.
> Its Agent Manager Cloud Python agent moved to [`ramindu90/amp-python-agents`](https://github.com/ramindu90/amp-python-agents)
> folder `insurance` (Project Path), the Devant MCP server is `iPaaSMocks/insurancemcp`, and the agent architecture
> diagram is [`docs/architecture-agents.png`](docs/architecture-agents.png). Deploy fixes since: the backend's
> HPA name is read from the generated YAML; teardown deletes HPAs. Playbook: `docs/INDUSTRY_USECASE_PLAYBOOK.md`.
> A2A agent pair on Choreo Agent Manager (HealthGuard: `healthguard-member-assistant` WSO2 Integrator chat agent → `healthguard-claims-agent` Python A2A agent, OAuth scopes/roles on `insurance-mcp`): [runbook](../../features/agent-manager/integrator-a2a/runbooks/insurance.md), scenario `features/agent-manager/integrator-a2a/scenarios/insurance.json`.

End-to-end insurance demo: a mock backend, an AI chat agent with RAG (policy
Q&A) and OBO (on-behalf-of, delegated claims submission) flows, and two React
UI apps (customer + employee portals) — fronted by APIM AIO (employee portal,
agent chat's classic path) and, for the customer portal, the API Platform
Gateway (`platform-gw`) as of Step 17 — both backed by Asgardeo for identity.

This is a **working log, not a spec written in advance**: each step below was
actually run against a live cluster and its real result recorded (including
bugs hit and how they were fixed), and it doubles as the architecture/
reference doc (folder layout, Config.toml shape, how each piece deploys).
Keep this ONE file updated as work continues — it used to be split across
this file and a separate `README_insurance_usecase.md`; merged together here
so there's a single source of truth to build the rest of the use case from.

## Folder layout

```
use_cases/insurance/
  sample_ui_apps/
    insurance-customer-portal/     React app, port 3002
    insurance-employee-portal/     React app, port 3003
    ai_ui_guardrail_app_insurance/ React app — AI Gateway guardrail-policy playground + "Guardrail Agent
                                    Chat" tab (moved from use_cases/sample_ui_apps/ai_ui_app_insurance,
                                    see Step 19), port 3003 dev / insurance-guardrail.demo.choreolabs.com deployed
    setup_customer_app.sh
    setup_employee_app.sh
  mock_insurance_backend/          Ballerina mock backend — Customer API (8082) + Agent API (8083) + MCP server (8084)
  apim_artefacts/                  apictl-scaffolded projects: InsuranceCustomerAPI, InsuranceInternalAPI
                                    (renamed from InsuranceAgentAPI, see Step 8), InsuranceAgentChatAPI,
                                    InsurancePolicyAssistanceRAGAPI (direct RAG query, see Known issues) —
                                    all on APIM AIO — plus their Platform Gateway counterparts,
                                    PlatformInsuranceCustomerAPI/PlatformInsuranceInternalAPI/
                                    PlatformInsuranceAgentChatAPI/PlatformInsuranceInternalAgentChatAPI/
                                    PlatformInsuranceGuardrailChatAPI (see Step 16/17/19)
  scripts/                         01-18+, run in order — see "Step-by-step deployment log" below
  integration/
    insurance_agent-retired/       RETIRED 2026-09-09 (renamed from insurance_agent) — the original combined
                                    customer+internal chat/OBO package, no longer deployed. Superseded by the
                                    two packages below; kept as deployment history, not meant to be run.
    insurance_customer_agent/      Ballerina AI chat agent, customer flow — chat + OBO, port 9090 (scripts/12)
    insurance_internal_agent/      Ballerina AI chat agent, internal/employee-manager flow — chat + OBO +
                                    direct RAG query (/policyAssistanceRAG), port 9090 (scripts/13)
    insurance_ai_guardrailed_agent/    Plain HTTP passthrough to a dedicated OpenAI LLM proxy
                                    (InsuranceGuardrailProxy) for AI Gateway guardrail-policy testing —
                                    no agent, no MCP, no RAG (simplified 2026-09-13), port 9090
                                    (scripts/15-17, see Step 25)
    vectordbingectionintegration/  Standalone Pinecone-backed RAG *ingestion* script — relationship to the
                                    chat agents' own RAG usage not confirmed (see "Known issues")
    insurance_agent.zip            Stale build artifact (zip of an older insurance_agent) — gitignored, kept alongside for reference
```

The shared `generic_keystores_secrets/integration/` folder (Ballerina
keystores used across *every* integration in this repo, not
insurance-specific) is a separate, repo-root-level folder — don't confuse it
with `use_cases/insurance/integration/` above.

## Current status (2026-09-07)

**Update 2026-09-09**: a third agent flow, the "evaluation agent"
(`insurance_ai_guardrailed_agent`), is now live — see Step 19 below. It's
additive (its own Asgardeo app/role/identity, its own LLM proxy, its own
Platform Gateway API) and doesn't change anything described in this
section.

**Update 2026-10-03/04**: a third identity backend, **WSO2 IS 7.4.0-SNAPSHOT** (`https://is740.demo.choreolabs.com`), whose
databases are a copy of IS 7.3.0's (same users, apps, secrets, agents, orgs). Switch with
`switch-identity-provider.sh asgardeo|is|is740`. **Only one on-prem IS runs at a time.** **The live cluster
currently runs on is740** (7.3.0 scaled to 0). On IS, the customer portal now has its own app with Google
login; the employee/guardrail portals' app has no Google. See Step 34.

**Update 2026-09-26**: the whole demo can run on either **Asgardeo** or an on-prem **WSO2 IS 7.3.0**
(`https://is.demo.choreolabs.com`), chosen by ONE setting: `credentials.json` → `identityProvider.active`.
`scripts/wso2_component_configurations/switch-identity-provider.sh asgardeo|is` flips it and redeploys
the AI Workspace, API Portal, sample UIs and agents. **The live cluster currently runs on IS**; the switch
has been verified in both directions. See Step 32.

**Update 2026-09-10**: `InsuranceGuardrailProxy` (created empty in Step
19) now has 5 real AI Gateway policies attached and behaviorally
confirmed live — prompt template, prompt decorator, content-length
guardrail, URL guardrail, token-based rate limit — see Step 20 below.

The customer/employee/manager authorization model (replacing the earlier
two-tier ordinary/privilege one) is live and fully scripted end to end —
see `scripts/asgardeo-authz-model.md` for the diagram of who gets which
scope, and where each scope is actually enforced.

The org also moved to Asgardeo's Growth tier, lifting the 5-app quota that
previously forced `insurance_agent` and both UI portals to share one
Asgardeo app. `insuranceServiceApp` was renamed `InsuranceAgentServiceApp`
(same clientId/clientSecret, no rotation — see Step 8) and now serves only
`insurance_agent`'s own identity; the two portals moved to a new, dedicated
`InsurancePortalApp` (public client, `pkce.mandatory:true`, no client
secret at all) created by `scripts/06-deploy-sample-ui-apps.sh` — see
Step 12.

**Live scope model, fully automated:**
- **Asgardeo** (`scripts/04-...sh` for the agent's own identity/role,
  `scripts/06-...sh` for the customer/employee/manager roles — see below
  for why they're split across two scripts): API Resources
  `insurance-combined-api` (`user_action`/`list_policies`/`update_policy`)
  and `insurance-mcp` (`insurance_agent_ops`); groups `insu_customer`/
  `insu_employee`/`insu_manager` (users `sam@gmail.com`/`emp@insu.demo.choreolabs.com`/
  `manager@insu.demo.choreolabs.com`, pw `Test@123`) each bound to a matching role granting
  one scope. `manager@insu.demo.choreolabs.com` is in BOTH `insu_employee` and
  `insu_manager` (2026-09-08 — a manager should still see everything an
  employee sees on top of their own manager-only actions, so they pick up
  `list_policies` via `insu_employee_role` in addition to `update_policy`
  via `insu_manager_role`); `04-...sh`'s `ensure_group_member()` self-heals
  this membership on re-run. A fourth role `organisation_insurance_agent_role` holds
  `insurance_agent_ops` and is bound directly to the `insurance-agent`
  SCIM2 Agent identity (via the Role's `users` attribute, which also
  accepts Agent ids). **Every role's audience is `"application"`**,
  scoped to the specific app whose tokens need the scope
  (`InsurancePortalApp` for the first three, `InsuranceAgentServiceApp`
  for the agent's) — **not** `"organization"`, which was the original,
  incorrect design: an organization-audience role's permission never
  showed up in a real end-user/Agent token's scope claim at all, found
  live 2026-09-06 (see `scripts/asgardeo-authz-model.md`'s notes for the
  full account). This is *why* the customer/employee/manager roles live in
  `scripts/06-...sh` instead of `scripts/04-...sh`: their audience
  (`InsurancePortalApp`) is an app that script doesn't create.
- **APIM AIO** (`scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh`,
  fully automated including MCP proxy creation — see below):
  `InsuranceCustomerAPI` (`getClaims`/`getPolicy`/`submitClaim` →
  `user_action`), `InsuranceInternalAPI` (renamed from `InsuranceAgentAPI`
  — APIM doesn't support renaming an API in place, so this was a
  delete+recreate; `listPolicies` → `list_policies`, `updatePolicyStatus`
  → `update_policy`), and `InsuranceMcp` (an MCP proxy of the same 5 tools:
  `getClaims`/`getPolicy`/`listAllPolicies` → `insurance_agent_ops`,
  `submitClaim` → `user_action`, `updatePolicyStatus` → `update_policy`).
  The old single `"privilege"` Shared Scope this all used to run on is
  retired and deleted.
- **API Platform Gateway** (`scripts/02.3-deploy-apis-to-platform-gw.sh`):
  `PlatformInsuranceCustomerAPI`/`PlatformInsuranceInternalAPI`/
  `PlatformInsuranceAgentChatAPI` — separate API objects (same backends) deployed
  only to the `platform-gw` gateway environment, with the same scope mapping
  as their AIO counterparts, enforced via the gateway-native `jwt-auth`
  policy (this gateway type does **not** honor APIM's classic
  `securityScheme`/`scopes` fields at all — see that script's header for
  the non-obvious gotchas: the exact `policyId`/`policyVersion` string
  format for both `jwt-auth` and `cors`, why policies must be attached
  per-operation not API-wide, and why a synthesized `OPTIONS` operation is
  needed per path for browser CORS preflight to route at all). **Actually
  in active use, not just deployed**: the customer portal's
  `customerApiBase`/`oboChatApiBase` are switched to call through this
  gateway (`platform.gw.demo.choreolabs.com:8443`, a real hostname/cert now, not the
  raw LoadBalancer IP) instead of AIO — see Step 17 for the full
  cert/CORS/stale-cluster saga that got this actually working end-to-end,
  confirmed live with a real customer login and real backend data
  returned.
- **AI Gateway** (`scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`):
  `CustomerEmployeeMcpServer` MCP proxy, same 5-tool scope mapping as
  `InsuranceMcp`, secured with `mcp-auth` (Asgardeo issuer) then
  `mcp-authz`.
- **`InsurancePolicyAssistanceRAGAPI` — DONE 2026-09-09**, added to
  `scripts/02.1-...sh`: a direct RAG query contract
  (`POST /policyAssistanceRAG/query`, scope `insurance_agent_ops`) backed
  by `insurance_internal_agent`'s new `policy_assistance_rag_service.bal`,
  which just puts an HTTP service in front of the RAG lookup
  (`aiVectorknowledgebase`/`mistralModelprovider`) that package's chat
  toolkit already used internally as the `getPolicyInfoFromVectorDB` tool
  — no new connections or config needed. See Known issues for how this
  relates to `vectordbingectionintegration`.
- **`insurance_agent` (the original combined package) RETIRED 2026-09-09**
  — renamed to `integration/insurance_agent-retired`, no longer deployed.
  Its own deploy scripts, `05-deploy-insurance-agent.sh` and
  `08-deploy-integration-insurance-agent.sh`, were renamed alongside it
  (`...sh-retired`). `insurance_customer_agent`/`insurance_internal_agent`
  (deployed via `scripts/12`/`13`) have been the live packages since the
  2026-09-08 split — this just makes the already-de-facto retirement
  explicit in the filesystem rather than leaving the old package looking
  live. **Not fully migrated**: `scripts/04`/`07`/`10`/`10.1`/`11`
  (identity provisioning, chat/OBO API publishing, Agent Manager
  enable/disable) still read/write `integration/insurance_agent-retired`
  specifically — they were repointed at the renamed path so they don't
  break, but they do NOT provision/publish/toggle anything for
  `insurance_customer_agent`/`insurance_internal_agent`. In particular,
  re-running `04`/`11` today refreshes credentials into the retired
  folder's Config.toml/config-map/secrets, not the live packages' — those
  currently only ever got their Asgardeo credentials via a one-time manual
  copy after `04`/`11` last ran. Scripting that properly (provisioning
  scripts that target the live split packages directly) is a follow-up,
  not done here.
- **Model/embedding provider toggle added 2026-09-09, then switched to
  OpenAI the same day** — see "Model/embedding provider toggle" above.
  `connections.bal` in both `insurance_customer_agent`/
  `insurance_internal_agent` now has `openaiModelprovider` ACTIVE
  (`mistralModelprovider` + its `import ballerinax/ai.mistral` are the
  commented-out alternative, since a valid OpenAI key is confirmed
  available in `credentials.json`), alongside the already-default-OpenAI
  `openaiEmbeddingprovider`. `functions.bal`'s `queryVectorDBInformation()`
  and `obo_service.bal`'s agent `model` field were updated to match
  (`openaiModelprovider`, not `mistralModelprovider`).
  `mistralAccessToken` was renamed to `llmProxyAccessToken` (generic,
  backs whichever model provider is active); `scripts/12`/`13` now ask at
  Step 0 whether a valid OpenAI key is available and push matching
  credentials (`mistral.*` vs `openAI.*`) accordingly — answer "yes" to
  match this current code state. credentials.json gained a new top-level
  `wso2ModelProvider.aiKey` field for the WSO2-fallback path (ships as the
  placeholder `"xxx"` — must be set to a real access token before
  answering "no" to that prompt). Deployed live via `scripts/12`/`13`
  (answering "yes") — both pods came up 0-restart-healthy, but a real
  positive-path chat call (the `getPolicyInfoFromVectorDB`
  tool/`InsurancePolicyAssistanceRAGAPI`'s underlying
  `queryVectorDBInformation()`) still returned only a generic
  non-answer — the exact "0 restarts ≠ working calls" gap this repo has
  hit before (see the `insurance-llm-proxy-key-sync` skill). Root-caused
  by calling `insurance_internal_agent`'s new `/policyAssistanceRAG/query`
  directly (bypasses the chat agent's tool layer, which otherwise
  swallows tool errors into a generic LLM non-answer with nothing logged
  at ERROR level) — two real bugs found and fixed:
  1. **`openaiEmbeddingprovider`'s default HTTP/2 client fails every call
     straight to `api.openai.com`** (Cloudflare-fronted) with `"Remote
     host closed the connection before initiating inbound response"` —
     confirmed NOT network/DNS/key-related: a plain `curl` (also HTTP/2)
     and a `wget` from inside the exact same pod both succeed against the
     same endpoint with the same key. An HTTP/2 client-implementation
     incompatibility specific to Ballerina's stack. **Fixed** by pinning
     `httpVersion = http:HTTP_1_1` on the `openai:EmbeddingProvider`
     constructor call in both packages' `connections.bal` — confirmed
     live, the embedding call now succeeds.
  2. **`scripts/12`/`13`'s `wso2aigw_llmInsuranceProxyURL` rewrite falsely
     failed with `"line not found"` on a second run** — its idempotency
     check compared before/after file content (`re.sub` + `==`), so a
     rewrite that produces byte-identical output (the value was already
     correct from the prior run) was indistinguishable from "the line
     doesn't exist at all." **Fixed** by switching to `re.subn` and
     checking the match count instead of comparing content.
  - **New, separate, pre-existing issue found while root-causing the
    above (not caused by this work, not yet fixed)**: with the embedding
    fix in place, the RAG chain gets one step further and now fails at
    Pinecone itself — `ballerinax/ai.pinecone`'s `VectorStore.query()`
    returns a genuine `401 Unauthorized`, `"Wrong API key"`, direct from
    Pinecone's own edge (`x-pinecone-auth-rejected-reason: Wrong API
    key`). `pineConeKey` in both packages' checked-in Config.toml/secrets
    is stale/wrong. This means `getPolicyInfoFromVectorDB`/the RAG tool
    has likely never actually returned a real answer in this environment
    — the chat agent's generic-fallback behavior on tool error just
    always made that invisible. Needs a real, current Pinecone API key
    for the configured index before RAG answers will work end-to-end.

**MCP proxy creation is now fully automated** (previously required a
manual Publisher-UI step — APIM AIO's `generate-from-mcp-server` REST
endpoint reproducibly 500'd against every request shape originally tried;
root-caused via a HAR capture of the UI doing it successfully — the
working shape needs a nested `backendOperationMapping` per operation plus
`appendMCPPath: true`, neither of which is in the endpoint's own schema
docs — see `scripts/02.1-...sh`'s header for the full account).

**Other confirmed-live pieces, carried over from earlier:**
- Mock backend (`insurance_backend`) deployed — Customer API (8082),
  Internal/Agent API (8083), MCP server (8084) all reachable in-cluster —
  `scripts/01-deploy-mock-backend.sh`.
- AI API: `fullflow-ai-api` Mistral LLM provider created and deployed to
  the self-hosted AI Gateway (`onprem-ai-gw`) — `scripts/02-create-and-deploy-ai-api.sh`.
- Asgardeo registered as a third-party Key Manager in APIM AIO (`AsgardeoKM`,
  `enabled=True`) — via `scripts/wso2_component_configurations/configure-asgardeo-key-manager.sh`
  (generic script, shared across use cases).
- `"privilege"` scope propagated into Asgardeo under `APIM_GLOBAL_SCOPES`
  and `InsuranceAgentServiceApp` (renamed from `insuranceServiceApp` — see
  Step 8) authorized for it — done by hand, not yet
  scripted (see Step 9's "Completed the remaining wiring by hand"). This
  is a *different* `"privilege"` from the retired APIM Shared Scope above
  — this one lives only in Asgardeo's `APIM_GLOBAL_SCOPES` resource and
  `insurance_agent/obo_flow.bal`'s OBO scope request; not part of the
  customer/employee/manager model, not yet migrated off.
- `Config.toml` exists and is populated for `insurance_agent` (Asgardeo
  client IDs/secrets, agent identity, keystore paths).
- **`insurance_agent` deployed and healthy** (`insurance-agent-deployment`,
  pod `Running`, 0 restarts, `/insurance_agent/health` returns `200`) —
  `scripts/05-deploy-insurance-agent.sh`. Chased a real chain of bugs to get
  a clean startup, all fixed — see Step 11 below for the full detail:
  a genuinely empty (0-byte) `is-ingress.crt` that no longer needs importing
  at all (IS is retired for this use case), a stale gateway TLS cert (AIO's
  cert had rotated since it was last fetched), two `Cloud.toml` secret-env
  entries (`privilegedAgentSecret`, `mistralKey`) referencing keys that don't
  exist in the Secret or don't correspond to any real configurable, a
  module-init call to an unused WSO2-hosted embedding provider with an
  expired credential, **two separate places** where two MCP toolkits
  combined into one `ai:Agent` exposed the same tool names ("Duplicated
  tools" — fixed by dropping the redundant toolkit in each case), an
  overly-broad custom TLS truststore override breaking the SSL handshake to
  the public, real-CA-signed `api.asgardeo.io`, and **two** OBO
  `redirect_uri` values that used the wrong configurable
  (`oboCallbackUrl` instead of `redirectUri`) and didn't match Asgardeo's
  actual registered callback.
- **Both UI portals deployed to Kubernetes and reachable** —
  `insurance-customer.demo.choreolabs.com` / `insurance-employee.demo.choreolabs.com`, in the new
  shared `sample-ui-apps` namespace — `scripts/06-deploy-sample-ui-apps.sh`.
  Login works via the dedicated `InsurancePortalApp` (public/PKCE-only, no
  client secret — see Step 12 for the full detail, including a real
  hardcoded-wrong-secret bug and a scopes-that-don't-exist bug that were
  already sitting in both portals' code before this deploy work even
  started).
- **`insurance_agent`'s own chat/OBO API published in APIM AIO** —
  `InsuranceAgentChatAPI` at `/insuranceagentchatapi/1.0.0`, `PUBLISHED` —
  `scripts/07-publish-insurance-agent-chat-api.sh`. Confirmed live:
  `POST /insurance_agent/chat` and `POST /insurance_obo/obo_chat` both
  return `401` (missing credentials) through the gateway, not `404` —
  proof the route actually reaches `insurance_agent`, not just that the API
  exists in Publisher. See Step 13 below.
- **DevPortal Applications created and subscribed** —
  `scripts/09-create-and-subscribe-devportal-applications.sh`. Without
  this, every API call was rejected with `403`/`900908` "API Subscription
  validation failed" regardless of token validity — a separate check from
  scope validation, for third-party Key Managers like `AsgardeoKM`.
  `InsuranceAgentServiceApp` and `InsurancePortalApp` (both DevPortal apps,
  mapped to their real Asgardeo OAuth credentials, not freshly generated
  ones) are now subscribed to the APIs each identity actually calls. See
  Step 15.
- **Non-OBO "AI Insurance Assistant" chat removed 2026-09-06** — both the
  UI icon (`ChatAgent.jsx`, both portals) and its backend
  (`POST /insurance_agent/chat`, `AiInsuranceMcpToolkit` in `agents.bal`,
  the `aiInsuranceMcpToolkit` instance in `connections.bal`) are gone. The
  OBO-delegated chat ("Authorize Agent to Act on My Behalf") is the only
  chat flow left, kept and confirmed still working end-to-end
  (`getClaims` returns real data through it) after the removal. See Known
  issues for a stale-AI-Gateway-deployment bug found while comparing the
  two flows' tokens before deciding what to remove.
- **OBO delegated chat ("Authorize Agent to Act on My Behalf") now
  actually authorizes `submitClaim`/`updatePolicyStatus`** —
  `scripts/04-...sh` provisions two more roles,
  `insu_customer_obo_role`/`insu_manager_obo_role` (audience
  `InsuranceAgentServiceApp` — the app the OBO exchange actually issues
  its token under, distinct from `InsurancePortalApp` that regular portal
  login uses), on top of `obo_flow.bal` requesting the current model's
  `user_action`/`update_policy` scopes instead of the retired
  `ordinary_customer_agent_scope`/`privilege`. Confirmed live: a real OBO
  consent now returns a token with `"scope": "openid user_action"`. Also
  wired the same OBO consent UI into the employee portal
  (`EmployeeDashboard.jsx`) — it existed as dead code there, imported by
  nothing, so a manager had no way to trigger it at all. See Known issues
  and `scripts/asgardeo-authz-model.md`.
- **Even with the right scope, `submitClaim` via OBO still 403'd — the
  actual bug was a stale AI Gateway deployment, not scopes.** The correctly
  `user_action`-scoped OBO token above still got rejected; the gateway's
  own `WWW-Authenticate` response header revealed why:
  `scope="privilege"` — the running `mcp-authz` policy was still enforcing
  the *retired* two-tier scope, a full two days after the proxy's declared
  config had been updated to `user_action`. Root cause:
  `scripts/02.2-...sh`'s idempotency check only verified "does *some*
  deployment already exist for this gateway" and skipped redeploying if
  so — every `PUT` that updated the policy config since then silently
  never reached the running gateway. Same class of bug as `apictl` wiping
  REST API scopes on re-import and `imagePullPolicy: IfNotPresent` not
  picking up a rebuilt portal image — a control-plane update that doesn't
  reach the data plane without an explicit redeploy. Fixed by pushing a
  fresh deployment directly (confirmed: `submitClaim` now returns `200`
  with real data) and by removing the skip-if-already-deployed check in
  `scripts/02.2-...sh` so every run redeploys unconditionally, matching
  the same "always converge" pattern used elsewhere in this repo.
  **Not a pod restart** — confirmed live that `ai-gw-gateway-runtime`'s
  own `restartCount` stayed at `0` and `startTime` unchanged throughout;
  `POST .../mcp-proxies/{id}/deployments` is a dynamic control-plane push
  to the already-running gateway's policy engine (the same category as
  Envoy's xDS — this gateway is Envoy + an `ext_proc` policy sidecar, per
  its own debug logs), not anything Kubernetes-level. See
  `scripts/02.2-...sh`'s header for the fuller account. **Re-testing after
  the fix also retracted the separate `getPolicy`/`getClaims`/
  `listAllPolicies` "under-enforcement" entry below** — it was the exact
  same stale-deployment bug, not a distinct policy-engine gap; see Known
  issues.

**Not yet done — this is what's blocking a fully running demo:**
- A chat message right after an OBO-consent-gated action (`updateClaim`/
  `submitClaim`/`updatePolicyStatus`) in the same session can 500 —
  `ballerina/ai`'s history-trimming isn't tool-call-pair-aware, and
  OpenAI validates that strictly where Mistral didn't. Tracking with the
  product team, not fixed yet — see Known issues for the full root cause
  and the fix that's ready to implement if needed before then.
- RAG ingestion (Pinecone) not confirmed run — `rag/update_pinecone.py`
  needs a real policy PDF at a path that doesn't exist in this repo (see
  Known issues).
- End-to-end OBO flow (real browser consent → `privilege`-scoped delegated
  token → gateway actually authorizing `submitClaim`/`updatePolicyStatus`)
  not yet exercised live — the agent's own OBO token *acquisition* is now
  confirmed working (see above), but the full user-consent round-trip isn't.
- `insurance-agent-api-spec.yaml` documents `POST /insurance_agent/privilege_chat`
  with its own `privilege`-scope requirement, but `main.bal` only actually
  implements `chat` and `health` — no `privilege_chat` resource exists in
  the current code. Left as-is in the spec (a product decision, not
  something to silently delete) — now actually published (Step 13), so
  calling it through the gateway reaches `insurance_agent` and 404s there,
  confirmed. No scope was attached to any operation on this API either
  (unlike `InsuranceInternalAPI`/`InsuranceCustomerAPI`/`InsuranceMcp` —
  see "Current status" above) — deliberately deferred alongside the
  `privilege_chat` decision, since securing a path that doesn't exist at
  the backend secures nothing real.
- The 3 manual Asgardeo wiring steps from Step 9 (the `APIM_GLOBAL_SCOPES`
  `"privilege"` propagation) aren't idempotent-scripted yet — fine for
  now, but worth turning into a real script eventually.
- `vectordbingectionintegration`'s relationship to `insurance_agent` is
  still unclear (see Known issues) — not blocking, just unresolved. (Its
  ingestion role is unaffected by the new `InsurancePolicyAssistanceRAGAPI`
  — that's served from `insurance_internal_agent`, not from
  `vectordbingectionintegration` itself.)
- **`InsurancePolicyAssistanceRAGAPI` isn't wired into
  `scripts/09-create-and-subscribe-devportal-applications.sh` yet** — that
  script's `ensure_subscription` calls are hardcoded per API name (see
  Step 15), so a real Asgardeo-issued token will still get
  `403`/`900908` "API Subscription validation failed" against this new API
  until a DevPortal Application (`InsuranceAgentServiceApp`, matching the
  pattern used for `InsuranceInternalAPI`) is actually subscribed to it.
  `scripts/02.1-...sh`'s own smoke test only checks for `401` (routing
  reaches the backend at all), so it won't catch this.
- ~~The `jwt-auth` policy on the Platform Gateway APIs has only been
  confirmed on the negative path...~~ **RESOLVED 2026-09-07** — see Step 17.
  The positive path (a real Asgardeo user token, via the customer portal's
  actual browser login, not a scriptable grant) was spot-checked and found
  a real bug the negative-path-only testing had been completely blind to:
  an unauthenticated/garbage-token request is rejected by `jwt-auth`
  *before* ever reaching backend-cluster routing, so it can never surface a
  broken/missing upstream cluster — which is exactly what had gone stale
  after a gateway-runtime pod restart. Confirmed fixed: a real token
  (`sam@gmail.com`, scope `user_action`) now gets a genuine `201` with real
  policy data back through `PlatformInsuranceCustomerAPI`. Takeaway worth
  keeping in mind for any *future* auth-policy verification on this
  gateway: a negative-path-only test proves the policy engine rejects bad
  auth, never that a real request actually reaches the backend — always
  spot-check the positive path too, especially after any gateway or
  controller restart.

## Prerequisites

- APIM AIO (or CP+GW) deployed and reachable — see `docs/README.md`
- `apictl` v4.6.0 installed locally; Ballerina `2201.13.4` on PATH
- Asgardeo org set up with a management M2M app in `credentials.json`'s
  `Asgardeo` block (see any `scripts/wso2_component_configurations/setup_*_asgardeo_app.sh`
  header comment for the exact shape)
- Ballerina keystores generated
  (`generic_keystores_secrets/apim/new_keys/key_gen.sh`) and the `ballerina`
  namespace's `ballerina-integration-secret` in place — same prerequisite
  every other Ballerina integration in this repo has
- A Pinecone index and API key, a Mistral API key, and an OpenAI API key
  (for `insurance_agent`'s RAG + LLM calls)

## credentials.json layout — `mistral` / `openAI` objects

The insurance use case's LLM-provider/proxy secrets live in the repo-root
`credentials.json`, grouped by connection instead of as flat top-level
keys (restructured 2026-09-09 — they used to be flat, e.g. `mistral_key`,
`fullflow_ai_api_llm_provider_key`). Every script that reads or writes one
of these uses a dot-path (`read_cred`/`save_cred` helpers split on `.` and,
for `save_cred`, auto-vivify the intermediate object), so `mistral.mistral_key`
means `credentials.json["mistral"]["mistral_key"]`:

```json
{
  "mistral": {
    "mistral_key": "<raw Mistral account API key>",
    "fullflow_ai_api_llm_provider_key": "<fullflow-ai-api LLM provider's own key>",
    "insurnce_app_customer_llm_proxy": "<insurance-llmproxy proxy-scoped key>",
    "insurnce_app_customer_llm_proxy_url": "<insurance-llmproxy's full gateway URL>",
    "insurnce_app_employee_llm_proxy": "<insurance-llmproxy-internal proxy-scoped key>",
    "insurnce_app_employee_llm_proxy_url": "<insurance-llmproxy-internal's full gateway URL>"
  },
  "openAI": {
    "wso2openAIKey": "<raw OpenAI account API key>",
    "fullflow_ai_api_llm_provider_key": "<fullflow-ai-api-openai LLM provider's own key>",
    "insurnce_app_customer_llm_proxy": "<insurance-llmproxy-openai proxy-scoped key>",
    "insurnce_app_customer_llm_proxy_url": "<insurance-llmproxy-openai's full gateway URL>",
    "insurnce_app_employee_llm_proxy": "<insurance-llmproxy-openai-internal proxy-scoped key>",
    "insurnce_app_employee_llm_proxy_url": "<insurance-llmproxy-openai-internal's full gateway URL>"
  }
}
```

Both objects have the identical shape — `openAI` was deliberately made a
mirror of `mistral`, not a separately-shaped block. Who populates what:

- `scripts/02-create-and-deploy-ai-api.sh` — `mistral.mistral_key` (input,
  not written) and `mistral.fullflow_ai_api_llm_provider_key` (written,
  freshly minted every run).
- `scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh` — the four
  `mistral.insurnce_app_{customer,employee}_llm_proxy` /
  `..._llm_proxy_url` fields. The `_url` fields are derived
  (`https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:<port><context>/v1`)
  and re-saved on every run; the keys themselves are secrets and are only
  ever minted once (re-run leaves an existing key as-is with a warning —
  the Platform API never returns a key's plain value again after
  creation).
- `scripts/02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh` — the
  same six fields under `openAI`, same policy.

`insurnce_app_customer_llm_proxy` / `insurnce_app_employee_llm_proxy`,
under EITHER `mistral` or `openAI` depending on which one
`scripts/12`/`13` are told to use (see "Model/embedding provider toggle"
below), are what actually feeds running pods'
`llmProxyAccessToken`/`wso2aigw_llmInsuranceProxyURL` (renamed from
`mistralAccessToken` 2026-09-09, since it's generic now) — see the
`insurance-llm-proxy-key-sync` skill for why editing these does NOT
auto-sync to the live cluster on their own; `scripts/12`/`13` are what
actually push a fresh value on every run.

A third, standalone top-level field, `wso2ModelProvider.aiKey`, holds the
access token for the `ai:Wso2EmbeddingProvider`/`mistral:ModelProvider`
fallback path (used when no valid OpenAI key is available) — see
"Model/embedding provider toggle" below. Unlike `mistral`/`openAI`, this
isn't populated by any script; set it by hand to a real WSO2 intelligence
access token before answering "no" to `scripts/12`/`13`'s OpenAI prompt.

A fourth top-level object, `pinecone` (`{"url", "APIKey"}`, added
2026-09-09), holds the Pinecone index/key both packages' RAG lookup
(`aiVectorknowledgebase`, `connections.bal`) actually reads from —
`pineconeURL`/`pineConeKey` in both packages' Config.toml/config-map/
secrets. Like `mistral`/`openAI`'s proxy fields, `scripts/12`/`13` now
refresh both from here on every run (URL rewritten in-place in the
checked-in config-map, matching `wso2aigw_llmInsuranceProxyURL`'s
treatment; key live-patched onto the Secret). This index must be
dimensioned for whichever embedding model is actually active —
currently `text-embedding-3-small` (1536-dim), matching
`openaiEmbeddingprovider` — a dimension-mismatched or wrong-account index
manifests as a genuine `401`/`"Wrong API key"` straight from Pinecone's
edge, not a dimension error, so don't assume a clean auth-looking failure
rules out an index/embedding mismatch. See Known Issues for the real
incident this fixed.

## Model/embedding provider toggle — `connections.bal` (customer + internal)

Added 2026-09-09: `insurance_customer_agent`/`insurance_internal_agent`'s
`connections.bal` each carry a commented-out alternative for both the
model provider and the embedding provider. This is a source-level toggle
(comment/uncomment before `bal build`), not a runtime branch —
`scripts/12`/`13` cannot flip it for you, only push the credentials that
match whichever side you've made active.

- **Model provider**: `openaiModelprovider` (**ACTIVE as of 2026-09-09**
  — a real OpenAI key is available in `credentials.json`, via
  `insurance-llmproxy-openai`/`insurance-llmproxy-openai-internal`,
  `scripts/02.4-...sh`) vs. the commented-out `mistralModelprovider` (the
  original default, via
  `insurance-llmproxy`/`insurance-llmproxy-internal`). Both go through the
  AI Gateway using the same two configurables,
  `llmProxyAccessToken`/`wso2aigw_llmInsuranceProxyURL` — only which
  `credentials.json` object (`mistral.*` vs `openAI.*`) backs them
  changes. Switching this one also means updating its two other usage
  sites, `functions.bal`'s `queryVectorDBInformation()` and
  `obo_service.bal`'s `self.obo_insurance_agent`'s `model` field — both
  now reference `openaiModelprovider`; flip them back to
  `mistralModelprovider` too if you switch back. The `import
  ballerinax/ai.mistral` at the top of `connections.bal` is also
  commented out while unused (an unused import is a hard build error, not
  just a warning) — uncomment it together with the `mistralModelprovider`
  block.
- **Embedding provider** (RAG, `aiVectorknowledgebase`):
  `openaiEmbeddingprovider` (active, direct to OpenAI, not gateway-routed)
  vs. the commented-out `ai:Wso2EmbeddingProvider` (Choreo-backed,
  `wso2ProviderConfigServiceUrl`/`wso2ProviderConfigAccessToken`) — this
  one was already the default before 2026-09-09 and is unchanged.

The two toggles are meant to move together, not independently — see each
`connections.bal`'s own header comments for the exact lines to
comment/uncomment. `scripts/12`/`13` ask a single question at Step 0 ("do
you have a valid OpenAI key?") that decides both:

- **yes** → `openaiEmbeddingprovider` + `openaiModelprovider` — **this is
  the current state of both packages as of 2026-09-09**, no code change
  needed. Credentials pushed: `openAI.insurnce_app_{customer,employee}_llm_proxy(_url)`
  as `llmProxyAccessToken`/`wso2aigw_llmInsuranceProxyURL`,
  `openAI.wso2openAIKey` as `openAIKey`.
- **no** → `ai:Wso2EmbeddingProvider` (must be uncommented, the OpenAI
  embedding lines commented out) + `mistralModelprovider` (must be
  uncommented — along with `import ballerinax/ai.mistral` and the two
  `functions.bal`/`obo_service.bal` usage sites — `openaiModelprovider`
  commented out). Credentials pushed:
  `mistral.insurnce_app_{customer,employee}_llm_proxy(_url)` as
  `llmProxyAccessToken`/`wso2aigw_llmInsuranceProxyURL`,
  `wso2ModelProvider.aiKey` as `wso2ProviderConfigAccessToken` — the
  script refuses to proceed on "no" until you confirm this is a real,
  non-placeholder access token (`credentials.json` ships it as the
  literal placeholder `"xxx"`).

Either way, `wso2aigw_llmInsuranceProxyURL` is rewritten directly in the
checked-in `config-map-insurance_{customer,internal}_agent.yaml` (it
lives inside that ConfigMap's embedded `BAL_CONFIG_DATA` TOML blob, not a
separate key, so a targeted in-place text rewrite is simpler and more
robust than JSON-merge-patching a substring of a multi-line string), and
`llmProxyAccessToken`/`openAIKey`/`wso2ProviderConfigAccessToken` are
refreshed on the live Secret via `kubectl patch`, same pattern as the
pre-existing `mistralAccessToken` refresh this replaced.

## apim_artefacts/ — apictl project layout

Each API gets its own `apictl init --oas <spec>`-scaffolded project under
`use_cases/insurance/apim_artefacts/<APIName>/`, same format as the existing
CI/CD-deployed APIs in `apim-integration-artefacts-for-cicd-pipeline/apim/`
(confirmed against `PharmacyServiceAPI-1.0.0` and `ProductAPI` as reference —
`type: api` / `version: v4.6.0` schema, `Definitions/swagger.yaml` +
`api.yaml`). Two fields always need hand-editing after scaffolding —
`apictl init` doesn't know either:

- `data.context` — scaffold defaults to the API name as-is
  (`/InsuranceCustomerAPI`); changed to the lowercase context the UI apps'
  `.env` files actually expect (`/insurancecustomerapi`, etc.).
- `data.endpointConfig.*.url` — scaffold defaults to
  `http://localhost:8080`; changed to the real in-cluster Service.

## Step-by-step deployment log

### Step 1: apictl login to AIO — hit a real gap, fixed it

`apictl login aio -u admin -p admin --insecure` failed with:
```
Getting ClientID, ClientSecret: Status - 404 Not Found
```

Root cause: apictl's login does dynamic client registration via `POST
/client-registration/v0.17/register`, and `aio-ingress` (from
`scripts/deployment/03-deploy-apim-aio.sh`) never had a path rule for
`/client-registration` — falls through to the catch-all `/` rule (port 8243,
the gateway), which doesn't serve that path, hence 404.

**Fixed**: added a `/client-registration` → port 9443 rule to `aio-ingress`,
both live (`kubectl patch ingress aio-ingress -n apim-aio ...`) and in
`scripts/deployment/03-deploy-apim-aio.sh` itself, so a fresh AIO deploy has
it from the start. Login succeeded immediately after.

```bash
apictl add env aio --apim https://aio.demo.choreolabs.com
apictl login aio -u admin -p admin --insecure
```

### Steps 2–4: mock backend + APIs — DONE, originally `scripts/01-deploy-mock-backend-mcp-and-publish-apis-and-proxymcp.sh`

**Split 2026-09-05** into `scripts/01-deploy-mock-backend.sh` (backend
build/deploy + MCP validation only) and
`scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh` (API
publishing + MCP proxy — now also creates the 4 APIM Shared Scopes this
whole use case runs on, re-attaches them after every `apictl import`
since a re-import silently wipes them, and fully automates `InsuranceMcp`
creation — see Step 5's resolution below and "Current status"). The
narrative below describes the original combined script; the API name is
also now `InsuranceInternalAPI`, not `InsuranceAgentAPI` (APIM doesn't
support renaming an API in place, so this was a delete+recreate — see
"Current status").

Builds/deploys `insurance_backend` (Customer API 8082, Agent/Internal API
8083, MCP server 8084 — see `mock_insurance_backend/mcp_server.bal`), then
publishes `InsuranceCustomerAPI` and `InsuranceAgentAPI` (now
`InsuranceInternalAPI`) from `apim_artefacts/` into APIM AIO via apictl,
then validates the MCP server is proxy-able.

Confirmed idempotent — re-ran back to back, second run produced identical
`PUBLISHED`/`401` results with no manual intervention. Two real gaps
surfaced turning the manual steps into a script, both fixed:

- **`arm64-deploy.sh`'s `docker login` hard-fails when run non-interactively**
  (`cannot perform an interactive login from a non-TTY device`). Fixed: it
  now checks `~/.docker/config.json` for any configured registry
  credentials and skips login/build/push entirely when there are none,
  falling back to the image `bal build` already produced locally (Colima's
  Kubernetes runs on the same local Docker daemon that just built the
  image, and the generated Deployment's `imagePullPolicy` defaults to
  `IfNotPresent`, so the pod picks up the local image directly — no
  registry involved at all on this machine).
- **Gateway artifact sync lag** — a curl immediately after `apictl import`
  can see a stale `404` for a few seconds before the Publisher's change
  propagates to the gateway runtime; added a `sleep 8` before the
  verification curls.

> `mock_insurance_backend/deploy.sh` (the non-arm64 variant) references
> `insurance_backend-k8s.yaml`, which doesn't exist in this folder — use
> `arm64-deploy.sh` instead. Pre-existing gap.

### Step 5: MCP server proxy — RESOLVED 2026-09-05, fully automated (was: creation had to be manual)

`mock_insurance_backend/mcp_server.bal` adds a `ballerina/mcp`
`StreamableHttpListener` on port 8084 (path `/mcp`), exposing 5 tools:
`getPolicy`, `getClaims`, `submitClaim`, `listAllPolicies`,
`updatePolicyStatus`.

**First attempt to add it via the Publisher UI failed**: "MCP Server
validation failed. Please check the URL and security credentials." Root
cause, found by calling APIM's own `POST
/api/am/publisher/v4/mcp-servers/validate-mcp-server` directly — the URL
tried included the trailing `/mcp`, and **APIM's validator appends its own
`/mcp` suffix**, so the actual probe hit `.../8084/mcp/mcp` and 404'd.
**Use the base URL, not the `/mcp` path**:
`http://insurance-backend-svc.ballerina.svc.cluster.local:8084`.

**Automating the actual MCP server *creation* (not just validation) hit a
real wall.** APIM's `POST /mcp-servers/generate-from-mcp-server` (what
"Proxy Existing MCP Server" calls) reproducibly returned `500` — server
log: `"Failed to generate MCP features: no URI templates were produced"` —
against this exact URL, despite `validate-mcp-server` against the *same*
URL succeeding every time. Ruled out, all still `500`: full `toolInfo`
shape, the schema's minimal `operations` shape, omitting `operations`
entirely, `sessionMode` STATELESS vs STATEFUL, a manual two-call MCP
handshake straight against the server (all succeed independently). Genuine
APIM-side issue specific to that one endpoint's internal tool-discovery
path — at the time, the script automated everything up to and including
validation, then printed the manual Publisher-UI steps.

**RESOLVED 2026-09-05**: root-caused by capturing a HAR of the Publisher
UI actually doing this successfully by hand. The working request shape
needs a *nested* `backendOperationMapping: {backendId: "", backendOperation:
{target, verb: "TOOL"}}` per operation (not the flat `{target, feature,
authType, throttlingPolicy}` shape tried above), **and** the top-level
`additionalProperties` needs `"appendMCPPath": true` — neither of which
appears in the endpoint's own schema docs or was in any combination tried
originally. With both present, the call succeeds (`201`) and behaves
identically to a UI-created MCP server. Now fully automated in
`scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh`,
creating an MCP proxy named `InsuranceMcp` with its scopes attached at
creation time — no manual step remains.

### Step 6: AI API (Mistral LLM provider) — DONE, `scripts/02-create-and-deploy-ai-api.sh`

Creates the `fullflow-ai-api` Mistral LLM provider via the AI Workspace
Platform API, deploys it to the self-hosted AI Gateway (`onprem-ai-gw`),
generates a fresh LLM provider API key every run, and saves it into
`credentials.json` (`mistral.fullflow_ai_api_llm_provider_key` — see
"credentials.json layout" below). Along the way this
also surfaced and fixed a real infrastructure bug:
`scripts/deployment/ai-gw-min.yaml` was missing
`gateway.config.router.listener_port`/`https_port`, so Envoy was silently
listening on the chart's default 8080/8443 while the Service advertised
18080/18443 — every data-plane call 404'd with "connection refused" until
that was added.

Since then, hardened against a real multi-use-case collision: this
environment also has a *different* Mistral provider (`mistralprovider`,
created by something other than this script) — the script now checks for
that before creating a new one, and if found, interactively asks whether to
still create a separate, distinctly-named provider (prompting for a use
case name + its own Mistral key, saved under `<name>_mistral_key` /
`<name>_ai_api_llm_provider_key` in `credentials.json` instead of
overwriting/reusing the `fullflow_ai_api_*` keys).

### Step 7: "privilege" scope on sensitive operations — RETIRED 2026-09-04/05, replaced by the customer/employee/manager scope model

Originally: `scripts/03-create-privilege-scope-and-secure-resources.sh`
created a single `privilege` Shared Scope in APIM AIO (bound to a role
that deliberately doesn't exist in AIO's own user store — needed
`-DdisableRoleValidationAtScopeCreation=true`, see
`k8_deployments/am-all-in-one/aio-min.yaml`) and attached it to
`InsuranceAgentAPI POST /insurance/agent/policy/update`,
`InsuranceCustomerAPI POST /insurance/customer/claims/submit`, and the
`insurancemcp` MCP proxy's `submitClaim`/`updatePolicyStatus` tools —
one coarse yes/no gate covering every sensitive operation.

A second scope, `privilege_agent`, was briefly added to the two MCP tools
and then reverted — it didn't close any real gap on its own.

**Retired**: replaced by 4 granular scopes (`user_action`, `list_policies`,
`update_policy`, `insurance_agent_ops`) that actually distinguish
customer/employee/manager/agent tiers — a single coarse scope couldn't
express that matrix. The old `privilege` Shared Scope was deleted; script
`03` itself was deleted (superseded by
`scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh`, which
now creates the 4 scopes and attaches them to `InsuranceCustomerAPI`/
`InsuranceInternalAPI`/`InsuranceMcp` directly). See "Current status"
above and `scripts/asgardeo-authz-model.md` for the live model.

### Step 8: agent identity + Asgardeo IAM — DONE, `scripts/04-provision-users-agent-identity-and-map-in-asgardeo-iam.sh`

> **The users/groups/role/API-Resource-scope details below describe the
> original ordinary/privilege model**, retired 2026-09-04 and deleted live
> from Asgardeo. **`04-...sh` was rewritten 2026-09-05** to provision the
> current customer/employee/manager model instead (API Resources
> `insurance-combined-api`/`insurance-mcp`; users `sam@gmail.com`/
> `emp@insu.demo.choreolabs.com`/`manager@insu.demo.choreolabs.com`; groups `insu_customer`/
> `insu_employee`/`insu_manager`; roles `insu_customer_role`/
> `insu_employee_role`/`insu_manager_role`/
> `organisation_insurance_agent_role`) — see "Current status" above and
> `scripts/asgardeo-authz-model.md` for the diagram. Re-run and confirmed
> idempotent against the already-live tenant (every phase correctly
> reported "already exists", no changes made). The SCIM2 Agent identity
> and `insuranceServiceApp` mechanics described below are otherwise
> unaffected by either scope-model change and are still accurate — those
> two were deliberately kept through the 2026-09-04 wipe (Asgardeo never
> returns a secret via GET, so deleting either would lose
> `agentSecret`/`serviceAppClientSecret` permanently). One further change:
> **`insuranceServiceApp` was renamed `InsuranceAgentServiceApp` on
> 2026-09-05** (same clientId/clientSecret, no rotation) once the two UI
> portals got their own dedicated `InsurancePortalApp` instead of reusing
> this one (Growth-tier quota lift — see Step 12 and
> `organisation_insurance_agent_role`'s binding, both also done that day).
> **A second, more significant change (2026-09-06): every role's audience
> is now `"application"` (bound to the specific consuming app), not
> `"organization"`** — the original organization-audience design never
> actually surfaced a role's permission in a real end-user/Agent token's
> scope claim (see "Current status" and
> `scripts/asgardeo-authz-model.md`'s notes for the full account).
> `insu_customer_role`/`insu_employee_role`/`insu_manager_role` moved to
> `scripts/06-...sh` as part of this fix (their audience, `InsurancePortalApp`,
> is an app this script doesn't create) — `04-...sh` now only provisions
> `organisation_insurance_agent_role` (audience `InsuranceAgentServiceApp`,
> which it does own).

Migrates `insurance_agent`'s entire identity backend onto Asgardeo (org
`fullfloworg`) — confirmed live that Asgardeo implements the exact
`draft-oauth-ai-agents-on-behalf-of-user` spec `obo_flow.bal` was already
written against. Provisions:

- Two API Resources + their scopes: `insurance-combined-api` (direct REST API
  access — renamed from `insurance-agent-api`; identifier stays
  `insurance-agent-api` since Asgardeo doesn't allow changing it after
  creation, only the display name) and `insurance-mcp` (all 4 MCP toolkit
  scopes — one resource for both toolkits, since there's only one physical
  MCP server backing them).
  **`insurance-mcp` is registered as a real MCP Server resource**
  (`resourceType: "MCP"`, `identifier: "mcp://insurance-mcp"` — the request
  field `resourceType` gets echoed back under a *different* response field,
  `"type"`; confirmed via a HAR capture of the Console doing this for real).
- `insuranceServiceApp` — the MCP toolkits' own OAuth client
  (`agentAppClientId`/`Secret`), with API-based/app-native auth enabled and
  Email/Groups/Profile/Roles claims configured.
- The insurance agent's own identity via the SCIM2 Agents API (`agentID`/
  `agentSecret`) — NOT a regular User. Verified live end-to-end: the full
  3-step direct-mode flow (authorize → authn → token) returns a genuine
  access token with `"aut":"AGENT"`.
- Users `sam`, `pri_sam`, `emp_jack`, `man_jack` (now `@insu.demo.choreolabs.com` — see
  below); groups `ordinary_group` (sam, emp_jack) and `privilege_group` (pri_sam,
  man_jack); an org-audience role `privilege_insurance_role` (renamed from
  `privilage_insurance_role` — fixed the typo) bound to the `privilege_group`
  group, granting `privilege_insurance_scope` + `privilege_insurance_agent_scope`
  (on `insurance-combined-api`, replacing the retired
  `insurance_agent_privilege_api_scope`/`insurance_agent_ordinary_api_scope`
  pair — no ordinary/read-only scope on this resource anymore) +
  `privilege_customer_agent_scope`.

**Login for all 4 demo users is the fixed password `Test@123`** — not a
randomly generated one. `04-...sh`'s `gen_pw()` used to generate a random
12-character password per user (fine for a script-only flow, but painful
for a live demo where someone has to actually type it into a login form);
deliberately simplified to a fixed, easy-to-type password instead, since
these are throwaway demo accounts where predictability is worth more than
per-account uniqueness. Applied live via `PATCH /scim2/Users/{id}` with
`{"password": "Test@123"}` for the 4 already-existing accounts, and
`credentials.json`'s saved passwords updated to match.

| Username | Password |
|---|---|
| `sam@insu.demo.choreolabs.com` | `Test@123` |
| `pri_sam@insu.demo.choreolabs.com` | `Test@123` |
| `emp_jack@insu.demo.choreolabs.com` | `Test@123` |
| `man_jack@insu.demo.choreolabs.com` | `Test@123` |

**Since renamed to `@insu.demo.choreolabs.com`** (from the old `@insurancedemo` WSO2-domain addresses, for
shorter typing during manual testing/login). Asgardeo rejects in-place
`userName` edits (`mutability` error) — done via delete + recreate of all 4
users, then manually re-adding them to their groups (group membership is
tied to user id, which changes on recreate). Also fixed a latent bug hit
along the way: Asgardeo's SCIM API omits the `Resources` key entirely (not
an empty array) when a query returns 0 results, which crashed the script's
existence checks the first time they actually hit that path (previously
masked because the users already existed from the first-ever run).

Known gap (not addressed): nothing binds the `ordinary_*` scopes to any
role, so under this tenant's RBAC policy sam/emp_jack's tokens won't
actually carry them yet.

### Step 9: Asgardeo as a third-party Key Manager in APIM AIO — DONE

`scripts/wso2_component_configurations/configure-asgardeo-key-manager.sh`
(generic across use cases — moved out of this folder since it's not
insurance-specific; see
`docs/README_apim_deployment_with_selfhosted_gw.md`'s "Asgardeo as a
Third-Party Key Manager" section for what it provisions and how to run it,
including the invalid-AES-encryption-key-length bug it hit and how that was
fixed) registers Asgardeo as a Key Manager in APIM AIO, closing the gap
flagged repeatedly above: APIM didn't trust any Asgardeo-issued token, so no
scope carried by one (agent's own or OBO-delegated) could ever authorize
`submitClaim`/`updatePolicyStatus` regardless of scope name. Confirmed:
`AsgardeoKM`, `enabled=True`.

#### Scope propagation to Asgardeo needed a direct push, not just a re-save

The doc states that saving a scope on an API/MCP Server in Publisher
propagates it into Asgardeo under the `APIM_GLOBAL_SCOPES` API Resource,
once a Key Manager is registered. Re-saving (no-op PUT, then a full
undeploy/redeploy cycle) `InsuranceAgentAPI`, `InsuranceCustomerAPI`, and
`insurancemcp` did **not** trigger this — no Asgardeo-related log line at
all, because APIM core only calls a Key Manager's `attachResourceScopes`/
`updateResourceScopes` when it detects an actual URI-template diff between
old and new API definitions; a byte-identical re-save has no diff to
detect.

Re-saving the shared scope object itself (`PUT
/api/am/publisher/v4/scopes/{id}`) did reach the connector — but hit a
different wall: `APIProviderImpl.updateSharedScope` always calls the Key
Manager's `updateScope()` (PATCH-existing) path, never `registerScope()`
(create) — confirmed via pod logs showing a `404 API-RESOURCE-60005
"Invalid scope name provided"` from Asgardeo's `PATCH
.../api-resources/{id}/scopes/privilege`. Since `privilege` was created in
APIM *before* `AsgardeoKM` existed, `registerScope()` — the only path that
would have created it in Asgardeo in the first place — was never invoked
for it, and nothing after the fact calls it again for an already-existing
APIM scope.

**Fix**: called Asgardeo's own "add scopes" endpoint for the
`APIM_GLOBAL_SCOPES` resource directly — the same call
`AsgardeoOAuthClient.createScopesInAsgardeoResource()` would have made
(confirmed via `javap` on `asgardeo.key.manager_1.0.0.jar`'s
`AsgardeoAPIResourceClient` interface: `PATCH
/api/server/v1/api-resources/{id}` with `Content-Type: application/json`,
body `{"addedScopes":[{"name":...,"displayName":...,"description":...}]}`)
— additive-only, so no risk to the 8 existing usages of the `privilege`
shared scope across the 3 resources:

```bash
curl -X PATCH -H "Authorization: Bearer $MGMT_TOKEN" -H "Content-Type: application/json" \
  -d '{"addedScopes":[{"name":"privilege","displayName":"privilege","description":"..."}]}' \
  "https://api.asgardeo.io/t/$ORG/api/server/v1/api-resources/$GLOBAL_SCOPES_ID"
```

Confirmed live: `GET` on that resource afterward shows `privilege` under
`scopes[]`.

#### Completed the remaining wiring by hand (not yet folded back into a script)

1. `insuranceServiceApp` authorized for the `APIM_GLOBAL_SCOPES` resource's
   `privilege` scope (`POST /applications/{id}/authorized-apis`) — needed
   the fuller `MGMT_SCOPES` set from script 04 (specifically
   `internal_application_business_api_update`/
   `internal_application_internal_api_update`); the narrower scope set
   tried first got a `403 APP-60520`.
2. `privilege` added as a permission on `privilege_insurance_role`
   (`PATCH /scim2/v2/Roles/{id}`, `add` on `permissions`) — same mechanism
   as script 04's existing self-heal logic.
3. `insurance_agent/obo_flow.bal`'s `generateOBOAuthUrl` now requests
   `privilege` instead of `privilege_customer_agent_scope` — the latter was
   an Asgardeo-native scope APIM's gateway never checked, so an OBO token
   carrying it could never actually authorize `submitClaim`/
   `updatePolicyStatus` at the API layer regardless of consent.

None of steps 1–3 are idempotent-scripted yet (done via one-off `curl`
calls against the live Asgardeo management API, same credentials as script
04) — worth folding into a new insurance-specific script later; they don't
belong in `configure-asgardeo-key-manager.sh` now that it's shared across
use cases.

### Step 10: configure secrets — `insurance_agent/Config.toml` — DONE (already populated)

Not committed (gitignored). Already exists and is populated for this
environment. Shape (values redacted):

```toml
mcpServerTokenURL = "https://api.asgardeo.io/t/fullfloworg/oauth2"
oboIsBaseUrl = "https://api.asgardeo.io/t/fullfloworg"
oboCallbackUrl = "http://localhost:9090/insurance_obo/obo_callback"

agentAppClientId = "<insuranceServiceApp client ID>"
agentAppClientSecret = "<...>"
redirectUri = "https://gw.demo.choreolabs.com/insuraceagentmcp/1.0.0"

insurancecustomermcpURL = "https://aio.demo.choreolabs.com/insurancemcp/1.0.0/mcp"
insuranceagentmcpURL = "https://aio.demo.choreolabs.com/insurancemcp/1.0.0/mcp"

agentID = "<SCIM2 Agent identity id>"
agentSecret = "<...>"

keystorePath = "<repo-root>/generic_keystores_secrets/integration/keystore.p12"
keystorePassword = "ballerina"
truststorePath = "<repo-root>/generic_keystores_secrets/integration/truststore.p12"
truststorePassword = "ballerina"

mistralAccessToken = "<mistral.fullflow_ai_api_llm_provider_key from credentials.json>"
wso2gwURL = "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/mistralaiapi/v1"

pineconeURL = "<your Pinecone index URL>"
pineConeKey = "<Pinecone API key>"
openAIKey = "<OpenAI API key>"
```

Both `insurancecustomermcpURL`/`insuranceagentmcpURL` point at the SAME
physical MCP proxy (`insurancemcp`, all 5 tools together) — there is no
separate customer/agent MCP server.

### Step 11: deploy the AI agent — DONE

```bash
bash scripts/05-deploy-insurance-agent.sh
```

> **Superseded for redeploys** by `scripts/08-deploy-integration-insurance-agent.sh`
> (see Step 14) — same build/push/deploy flow, plus the AI Gateway cert
> import and the `mistralAccessToken` refresh-on-every-run fix. This
> section is left as-is as the original deployment history; use `08` for
> any redeploy from here on.

(Moved here from `insurance_agent/arm64-deploy.sh`, renumbered to match
scripts 01-04.) Builds, pushes, imports the gateway ingress cert into the
shared Ballerina truststore, recreates `ballerina-integration-secret`, and
deploys. Exposes on port 9090:

| Path | Purpose |
|---|---|
| `GET /insurance_agent/health` | Health check |
| `/insurance_obo/*` | OBO (on-behalf-of) delegated claims submission flow — the only chat flow left (see below) |

**`POST /insurance_agent/chat`** (the non-OBO "AI Insurance Assistant"
chat, backed by an `ai:Agent` with `AiInsuranceMcpToolkit`) **was removed
2026-09-06**, along with its icon in both `sample_ui_apps` portals — the
OBO-delegated chat was kept as the only chat experience going forward.
`404`s at the backend now; `insurance-agent-api-spec.yaml` (the published
`InsuranceAgentChatAPI` spec) still documents it and hasn't been
republished — same treatment as `POST /insurance_agent/privilege_chat`
below, which was *never* implemented in the first place.

(`POST /insurance_agent/privilege_chat`, documented in
`insurance-agent-api-spec.yaml`, is not actually implemented in `main.bal`
— see "Current status".)

After deploying, publish this through APIM under context
`/insuranceagentchatapi/1.0.0` (per `insurance-agent-api-spec.yaml`'s
`x-wso2-basePath`) — matches what both UI apps' `VITE_CHAT_API_BASE`/
`VITE_OBO_CHAT_API_BASE` expect.

#### Bugs hit getting a clean, healthy startup — all fixed

The pod crash-looped or logged real errors through several distinct causes,
fixed one at a time (each confirmed by redeploying and checking
`kubectl logs`/`--previous`):

1. **Empty `is-ingress.crt` (0 bytes)** — the deploy script's own IS-cert
   import step failed with `keytool error: Input not an X.509 certificate`.
   IS is fully retired for this use case (Asgardeo replaced it — see Step
   8), so nothing in the agent's config points at `is.demo.choreolabs.com` anymore
   either. **Fixed**: removed the import step entirely rather than
   generating a cert for a system nothing calls.
2. **Stale gateway TLS cert** — `CreateContainerConfigError` was avoided,
   but the pod still hit `SSLHandshakeException` connecting to
   `aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:8243`.
   `generic_keystores_secrets/apim/new_keys/wso2carbon-gw.crt`'s SHA-256
   fingerprint didn't match what AIO was actually serving (AIO's TLS
   keypair had changed since this file was last generated, across this
   session's earlier image/config rebuilds). **Fixed**: fetched the live
   cert directly (`openssl s_client -connect ...:8243 -showcerts`),
   overwrote the file with it — the deploy script re-imports it into the
   shared truststore on every run, so this fix applies cluster-wide, not
   just to this one component.
3. **`Cloud.toml` referencing two nonexistent/dead secret keys** —
   `CreateContainerConfigError: couldn't find key privilegedAgentSecret in
   Secret`. `privilegedAgentSecret` has no corresponding `configurable` in
   `config.bal` at all (fully orphaned); `mistralKey` does exist as a
   `configurable` but is genuinely unused by any code path (dead — matches
   a pre-existing comment to that effect in `Config.toml`). **Fixed**:
   removed both `[[cloud.secret.envs]]` entries from `Cloud.toml`.
4. **Module-init call to an unused, dead-credentialed embedding provider**
   — `error: The ballerina.ai.wso2ProviderConfig is not configured
   correctly`. `connections.bal` had `final ai:Wso2EmbeddingProvider
   aiWso2embeddingprovider = check ai:getDefaultEmbeddingProvider();` — a
   module-level `final` var, so the `check` runs unconditionally at
   startup regardless of whether anything reads the variable afterward
   (nothing did — genuinely unused). The credential it would have needed
   (`[ballerina.ai.wso2ProviderConfig]` in `Config.toml`, a WSO2-internal
   "Ballerina Copilot" org token) had also expired back in March 2026.
   **Fixed**: removed the unused declaration rather than chase down a
   replacement credential for a provider nothing calls.
5. **Duplicate tool names when combining MCP toolkits into one agent** —
   `error: Duplicated tools. Tool name should be unique. {"toolName":
   "submitClaim"}`, hit in **two separate places**:
   - `main.bal`'s primary `/insurance_agent/chat` agent combined
     `aiInsuraceCustomerMcpbasetoolkit` (a `submitClaim`/`getPolicy`/
     `getClaims`-scoped subset) with `aiInsuranceAgentMcpbasetoolkit`
     (unscoped, already covers all 5 tools on the same physical
     `insurancemcp` server — per-tool scope enforcement was deliberately
     moved to the gateway/OBO layer, per that toolkit's own code comment).
     **Fixed**: dropped the redundant `aiInsuraceCustomerMcpbasetoolkit`
     from the combined tool list — nothing else in the codebase uses it.
   - `obo_service.bal`'s OBO agent combined its own
     `oboCustomerToolkit` (whose `submitClaim` is consent-gated on a
     delegated OBO token — the entire point of this endpoint) with the
     same unscoped `aiInsuranceAgentMcpbasetoolkit`. **Fixed the opposite
     way**: dropped `aiInsuranceAgentMcpbasetoolkit` here instead, since
     it's the toolkit whose `submitClaim` would bypass OBO consent
     entirely, and its extra tools (`updatePolicyStatus`/`listAllPolicies`)
     are employee/manager-only operations with no place on a customer OBO
     flow.
6. **Overly-broad custom TLS truststore breaking a real public host** —
   `SSLHandshakeException` connecting to `api.asgardeo.io:443` during OBO
   agent-token pre-acquisition, even though plain `curl`/`openssl` from the
   same namespace validated that exact host fine with default trust.
   `obo_flow.bal`'s `getIsClient()` forced every request through the
   custom `truststore.p12` (built only for this deployment's own
   self-signed WSO2 certs), which doesn't carry the real public CA chain
   Asgardeo's cert is actually signed by. **Fixed**: stopped overriding
   `secureSocket` for this one client — `oboIsBaseUrl` is always a public,
   properly-signed host now, so the JVM's default trust store is correct
   and simpler than trying to keep re-importing a rotating public CA chain
   into a bespoke truststore.
7. **Two `redirect_uri` values that didn't match what's registered** —
   `acquireAgentToken()`'s `/oauth2/authorize` call and its subsequent
   `/oauth2/token` exchange both used `oboCallbackUrl` (the *separate*
   user-facing OBO consent callback), not `redirectUri` (the agent's own
   direct-mode self-auth callback — same one `connections.bal`'s MCP
   toolkit `AgentIdAuth` config correctly uses, and the only one actually
   registered on `insuranceServiceApp` in Asgardeo). First symptom:
   `ABA-60001 invalid_callback - callback.not.match` from `/authorize`.
   After fixing that call, the *token exchange* step still used
   `oboCallbackUrl` and got a response with no `access_token` (OAuth2
   requires the token endpoint's `redirect_uri` to match the one used at
   authorize time). **Fixed both call sites** to use `redirectUri`.
   Confirmed live end-to-end afterward: `Insurance OBO: agent token
   acquired successfully` with a genuine `"aut":"AGENT"` JWT from Asgardeo.

#### RAG data ingestion — NOT YET DONE

`integration/insurance_agent/rag/update_pinecone.py` reads a policy PDF,
chunks it, and upserts embeddings into Pinecone for the agent's RAG queries:

```bash
cd use_cases/insurance/integration/insurance_agent/rag
pip install pinecone mistralai python-dotenv pypdf
# create a .env with MISTRAL_API_KEY / PINECONE_API_KEY
python update_pinecone.py
```

> **Known gap:** the script points at
> `rag/Principal-Sample-Life-Insurance-Policy.pdf`, which isn't present in
> this folder (only `insurance_policy.md` and the script itself are) —
> supply your own policy PDF at that path, or point the script at one,
> before running it.

### Step 12: deploy the UI portals to Kubernetes — DONE

> **The login/quota narrative below describes the original state**, when
> the org's app quota forced both portals to reuse `insuranceServiceApp`.
> **RESOLVED 2026-09-05**: the org moved to the Growth tier, lifting that
> cap. `insuranceServiceApp` was renamed to `InsuranceAgentServiceApp`
> (same clientId/clientSecret — no rotation) and now serves only
> `insurance_agent`'s own identity; `06-...sh` was rewritten to create a
> dedicated `InsurancePortalApp` (public client, `pkce.mandatory:true`, no
> client secret at all) for both portals instead. Re-run and confirmed
> idempotent, including a full rebuild/redeploy of both portal images with
> the new clientId. See "Current status" above and
> `scripts/asgardeo-authz-model.md`.
>
> **2026-09-06: this script also now provisions
> `insu_customer_role`/`insu_employee_role`/`insu_manager_role`** (moved
> from `scripts/04-...sh` — their audience must be `InsurancePortalApp`,
> which this script owns; see Step 8's note and
> `scripts/asgardeo-authz-model.md` for why). Also fixed in the same pass:
> both portals now request `user_action`/`list_policies`/`update_policy`
> in `main.jsx` (were requesting only `openid profile email`, so no
> logged-in user's token ever carried a usable scope); the frontend was
> sending Asgardeo's `sub` claim instead of email as the backend lookup
> key; and `data_mappings.bal` only had entries for the old two-tier
> model's retired users. See "Current status" and the Known issues/Next up
> entries for the full account.

```bash
bash scripts/06-deploy-sample-ui-apps.sh
```

Both portals are containerized (multi-stage: `npm ci` + `vite build`, then
`nginx:alpine` serving the static output — see each portal's own
`Dockerfile`/`nginx.conf`, generic enough to reuse for any future Vite/React
sample UI app in this repo) and deployed to Kubernetes, replacing the
`npm run dev`-only setup this section used to describe.

**Exposure pattern — generic across future use cases, not just insurance:**
- One shared namespace, `sample-ui-apps`, meant to hold *every* use case's
  sample UI apps, not just insurance's.
- **Per-app subdomain**, not a shared host with path prefixes:
  `insurance-customer.demo.choreolabs.com`, `insurance-employee.demo.choreolabs.com` — matches
  this repo's existing convention (`aio.demo.choreolabs.com`, `gw.demo.choreolabs.com`,
  `aiworkspace.demo.choreolabs.com`, ...). A future use case just picks its own
  `<name>.demo.choreolabs.com` hostname; no Vite base-path rewriting or path-prefix
  coordination needed against other use cases' apps.
- **One shared wildcard TLS secret** (`sample-ui-apps-tls`, self-signed,
  CN/SAN `*.demo.choreolabs.com`) for the whole namespace, generated once — any
  future app's Ingress in that namespace reuses it rather than minting its
  own cert. Deliberately a *separate* cert from APIM/IS/CP's own product
  certs (`generic_keystores_secrets/apim/new_keys/wso2carbon.jks`) — much
  smaller blast radius if it's ever regenerated.
- **Every app's container serves on port 80** (nginx, static content only)
  and its Service always exposes `80 -> 80` — apps are told apart purely
  by hostname, never by port. This is what lets any number of apps sit
  side by side without picking a distinct port for each one.

**Login: hit the Asgardeo app quota, worked around by reusing
`insuranceServiceApp`.** The org (`fullfloworg`) was already at its cap of
5 user-created apps (`apimManagementApp`, `insuranceServiceApp`,
`API-Portal`, `AI-Workspace`, `fullflowManagementApp` — `Console`/
`My Account` also count toward the quota via the REST API but are Asgardeo
system apps the Console UI hides from its own application list, which is
why a human check there shows only 5) with nothing safe to delete. Rather
than create 2 new dedicated login apps, this script adds both portals'
origins to `insuranceServiceApp`'s existing callback URL and reuses its
`clientId`/`clientSecret` for login on both.

Three things confirmed live along the way:
- **Asgardeo only accepts ONE combined callback-URL regex per app, not
  multiple array entries** — adding a second array entry 501s with
  `"Multiple callbacks for OAuth2 are not supported yet. Please use regex
  to define multiple callbacks."` The script always rewrites the single
  entry to the union of whatever's already there plus both portal origins.
- **`allowedOrigins` (CORS) is a separate field from `callbackURLs`,
  defaulting to an empty list** — login itself succeeded fine without it
  (the OAuth endpoints aren't subject to browser CORS the same way), but
  right after a successful login the browser console showed: `Access to
  fetch at '.../api/server/v1/branding-preference/resolve' ... has been
  blocked by CORS policy: ... No 'Access-Control-Allow-Origin' header`.
  `@asgardeo/react` itself calls that endpoint post-login to fetch
  branding. **Fixed**: the script now sets `allowedOrigins` to include both
  portal origins in the same PUT call that fixes `callbackURLs`.
- **`insuranceServiceApp` is confidential (`publicClient:false`,
  `pkce.mandatory:true`), and its `/oauth2/authorize` rejects a secret-less
  request outright** (`401 "Unsupported client authentication mechanism"`)
  even when PKCE is used — confirmed by driving the full 3-step
  authorize→authenticate→token flow by hand as a real user (`sam@insu.demo.choreolabs.com`)
  first without a secret (401), then with one (all three steps 200,
  genuine access token returned). This means the app's real `clientSecret`
  — the same one `insurance_agent` itself uses for its own MCP/OBO auth —
  has to ship inside both portals' public JS bundles for login to work at
  all. **This is a real, consciously-accepted credential exposure for demo
  scope**, not a shortcut hidden from view — see `main.jsx`/`config.js` in
  each portal. The right long-term fix is a dedicated public/PKCE-only app
  per portal (no secret needed at all) once quota allows; not done here.

Also fixed along the way (pre-existing issues in the portals' own code,
unrelated to needing a new deploy path):
- **A hardcoded, wrong client secret literal was already sitting in both
  `main.jsx` files** (`clientSecret="qHJy4bqtYkaw..."` — identical in both,
  clearly copy-pasted from elsewhere and never matching either portal's
  actual `VITE_IS_CLIENT_ID`). Replaced with `config.isClientSecret`,
  sourced from `.env`'s `VITE_IS_CLIENT_SECRET` (written by the script),
  and flipped `enablePKCE` from `false` to `true` to match how
  `insuranceServiceApp` is actually configured.
- **Requested scopes didn't match anything real** — customer portal asked
  for `ordinary_external_api_scope`/`privilege_external_api_scope`
  (banking use case's scope names), employee portal asked for
  `privileged_api_scope`/`ordinary_api_scope` (neither exists either).
  Both now request only `openid profile email` — safe baseline scopes any
  Asgardeo app can get. `insuranceServiceApp` is already authorized for
  `privilege_insurance_scope`/`privilege_insurance_agent_scope`
  (script 04), so expanding the scopes list would let a logged-in user's
  token actually authorize calls to the real insurance APIs — not done
  here since it wasn't asked for (see "Next up").
- **`package-lock.json`'s own recorded dependency tree already conflicted
  with itself**: `@asgardeo/react: "latest"` resolves to a version whose
  `peerDependencies` require React 19 (`react`/`@types/react` `>=19.x`),
  while both portals are on React 18 throughout. `npm ci` normally just
  replays the lockfile instead of re-resolving, but still hit the same
  `ERESOLVE` error here since the conflict is baked into the lockfile's
  own recorded peer graph — fixed with `--legacy-peer-deps` in each
  Dockerfile (documented there, not hidden).

Confirmed live after deploying: both pods `Running`, both reachable
through their Ingress hostname (`200` from inside the cluster hitting
`ingress-nginx-controller` with the right `Host` header) and directly via
their Service.

**Features:**
- Customer portal (`insurance-customer.demo.choreolabs.com`): policy details, claims
  history, AI chat agent, OBO agent (delegated claims submission), token
  inspector panel.
- Employee portal (`insurance-employee.demo.choreolabs.com`): equivalent
  employee-facing views plus the agent/privileged operations.

> Add the Ingress controller's external IP to `/etc/hosts` to reach these
> from a browser — printed by the script on every run, e.g.:
> `<ingress-ip> insurance-customer.demo.choreolabs.com insurance-employee.demo.choreolabs.com`

### Step 13: publish insurance_agent's own chat/OBO API — DONE, `scripts/07-publish-insurance-agent-chat-api.sh`

Closes the gap this file has flagged since Step 11: `insurance_agent` was
deployed and healthy, but nothing in APIM routed to it, so both portals
could log in but not chat. This is a **separate publish from the AI
Gateway/Mistral LLM provider work in Step 6** — worth being explicit about,
since the two are easy to conflate: Step 6's `fullflow-ai-api` is the
*internal* LLM connection `insurance_agent`'s own Ballerina backend uses to
call Mistral (via `wso2gwURL`/`mistralAccessToken` in `Config.toml`); this
step instead publishes `insurance_agent`'s *own* REST surface
(`/insurance_agent/chat`, `/insurance_obo/*`) as a regular API in APIM AIO's
classic gateway, the same way `InsuranceCustomerAPI`/`InsuranceAgentAPI`
were published in Steps 2–4 — that's the thing the portals actually call.
An "App LLM Proxy" (a distinct, optional AI Workspace feature for adding
guardrails/auth on top of an LLM provider — see
`docs/README_ai-platform-deployment.md`'s "Manual steps not automated by
the script") isn't involved anywhere in this chain and wasn't needed.

Scaffolds `apim_artefacts/InsuranceAgentChatAPI/` from
`integration/insurance_agent/insurance-agent-api-spec.yaml` via
`apictl init --oas ... --initial-state=PUBLISHED`, then imports it — same
pattern as `InsuranceCustomerAPI`/`InsuranceAgentAPI`. **Unlike those two,
no hand-editing of `api.yaml`'s `context`/`endpointConfig` was needed**:
`insurance-agent-api-spec.yaml` already carries `x-wso2-basePath`
(`/insuranceagentchatapi/1.0.0`) and `x-wso2-production-endpoints`/
`x-wso2-sandbox-endpoints`
(`http://insurance-agent.ballerina.svc.cluster.local:9090/`, confirmed live
against the actual Service `scripts/05-deploy-insurance-agent.sh` creates),
and `apictl init` reads both straight from the OAS — confirmed by a real
scaffold dry-run in a scratch dir before writing the script, then again for
real. (The other two APIs' source specs didn't carry those `x-wso2-*`
extensions, which is why the README's "apim_artefacts/" section documents
always having to hand-edit them — that's specific to specs without the
extensions, not a general apictl limitation.)

Confirmed live after publishing: `apictl get apis` shows
`InsuranceAgentChatAPI 1.0.0 /insuranceagentchatapi PUBLISHED`, and both
`POST https://aio.demo.choreolabs.com/insuranceagentchatapi/1.0.0/insurance_agent/chat`
and `.../insurance_obo/obo_chat` return `401` (missing credentials) rather
than `404` — proof the gateway actually routes to `insurance_agent`, not
just that the API object exists in Publisher.

**Deliberately not done in this step** (same reasoning as the
`privilege_chat` gap already documented above): no `privilege` shared scope
was attached to any operation on this API. `InsuranceAgentAPI`/
`InsuranceCustomerAPI`/`insurancemcp` all got the `privilege` scope in Step
7 for their sensitive write operations; this API doesn't have an equivalent
call to secure yet — `/insurance_agent/privilege_chat` is speced but not
implemented, and `/insurance_agent/chat`/`/insurance_obo/obo_chat` are
meant to be reachable by any authenticated user (`ordinary` or `privilege`
per the spec's own security description), so there's nothing here that
specifically needs the `privilege` scope the way `submitClaim`/
`updatePolicyStatus` did. Revisit alongside the `privilege_chat`
implement-or-drop decision.

#### Both portals' `.env` had the wrong gateway host baked in — found live, fixed

Publishing the chat API surfaced a real, pre-existing bug: logging into
`insurance-customer.demo.choreolabs.com` and exercising the customer-policy call threw
`net::ERR_CERT_AUTHORITY_INVALID` for
`https://gw.demo.choreolabs.com/insurancecustomerapi/1.0.0/insurance/customer/policy`,
and after manually trusting `gw.demo.choreolabs.com`'s self-signed cert in the browser
(`thisisunsafe`), the *same* call then failed with a CORS error instead.

Root cause: both portals' `.env` files (`VITE_CUSTOMER_API_BASE`/
`VITE_AGENT_API_BASE`/`VITE_CHAT_API_BASE`/`VITE_OBO_CHAT_API_BASE`) were
hardcoded to `gw.demo.choreolabs.com` — a separate CP+GW deployment (`apictl` envs
`k8cp`/`prod`, pointed at `cp.demo.choreolabs.com`) that never had any of these APIs
imported into it (confirmed live: `apictl login` against both envs 404s,
and they're not even reachable). Every insurance API in this use case —
`InsuranceCustomerAPI`/`InsuranceAgentAPI` (scripts 01–04) and
`InsuranceAgentChatAPI` (Step 13 above) — was always published only on
APIM AIO, `aio.demo.choreolabs.com`. `scripts/06-deploy-sample-ui-apps.sh` only ever
rewrites the `VITE_IS_*` (Asgardeo) lines in each `.env` by design — every
other `VITE_*` line, including the API base URLs, was deliberately left
alone (see the script's own Phase 4 comment) — so these two lines were
simply never corrected after being copy-pasted from an earlier draft that
assumed the separate CP+GW topology instead of AIO.

The CORS error was a downstream symptom, not a second bug: confirmed live
that `OPTIONS https://gw.demo.choreolabs.com/insurancecustomerapi/1.0.0/insurance/customer/policy`
returns a bare `404` with no `Access-Control-Allow-Origin` header at all
(nothing is listening for that path on that host), which is exactly what
makes Chrome report a generic CORS failure instead of surfacing the 404.
The correct host's CORS behavior was separately confirmed fine: the same
preflight against `https://aio.demo.choreolabs.com/insurancecustomerapi/1.0.0/...`
with `Origin: https://insurance-customer.demo.choreolabs.com` returns `200` with
`access-control-allow-origin: *` — no CORS config change was needed on the
API side at all, only the portal's target host.

**Fixed**: both `.env` files, both portals' `src/config.js` fallback
defaults, and both `vite.config.js` dev-proxy fallback defaults (all four
`gw.demo.choreolabs.com` → `aio.demo.choreolabs.com`) — Docker images rebuilt (same tag,
`ramilu90/insurance-{customer,employee}-portal:1.0.0`) since Vite bakes
`VITE_*` env vars into the static bundle at build time, `.env` edits alone
have no effect on an already-built image — then both deployments restarted
(`kubectl rollout restart`, required even with the same image tag under
`imagePullPolicy: IfNotPresent`, since neither the Deployment spec nor the
image reference changes on `kubectl apply` alone). Confirmed live
afterward: the served bundle's JS only references `aio.demo.choreolabs.com`, zero
remaining `gw.demo.choreolabs.com` references.

#### `aio.demo.choreolabs.com`'s ingress had no real TLS cert at all — found and fixed at the platform level

Following up on the `ERR_CERT_AUTHORITY_INVALID` above: it wasn't just an
untrusted-but-otherwise-correct self-signed cert needing a one-time browser
trust step. `apim-aio/aio-ingress` (`scripts/deployment/03-deploy-apim-aio.sh`)
declares `tls: secretName: aio-wso2am-all-in-one-am-tls-secret`, but nothing
in the repo ever created that secret — confirmed live
(`kubectl get secret -n apim-aio` never had it). nginx-ingress silently
falls back to its own generic default cert when a referenced TLS secret is
missing, so `aio.demo.choreolabs.com` was actually serving
`CN=Kubernetes Ingress Controller Fake Certificate` / `SAN:DNS:ingress.local`
— a cert that doesn't even claim to be for `aio.demo.choreolabs.com`, not something a
one-time browser trust exception meaningfully fixes.

Every other product ingress in this repo already gets this right via
cert-manager: `aiworkspace.demo.choreolabs.com`/`apiportal.demo.choreolabs.com` each have their
own self-signed `Issuer`+`Certificate` (see
`scripts/deployment/12-deploy-ai-workspace.sh`/`14-deploy-api-portal.sh`) —
`apim-aio` was the one namespace that never got this wired up. **Fixed**:
added the same cert-manager self-signed `Issuer`+`Certificate` (installing
cert-manager first if missing, same guarded check used elsewhere) to
`scripts/deployment/03-deploy-apim-aio.sh`, applied live to the running
cluster too. Confirmed live afterward:
`openssl s_client -connect aio.demo.choreolabs.com:443 -servername aio.demo.choreolabs.com` now
shows `SAN: critical DNS:aio.demo.choreolabs.com` — a real cert for the actual
hostname. The browser will still show a trust warning the first time (it's
self-signed, not CA-signed — expected for this demo cluster, matching every
other `*.demo.choreolabs.com` host here), but it's now a correct, hostname-matching
cert, and `thisisunsafe`/manually trusting it means what it's supposed to.

`gw.demo.choreolabs.com` has the identical generic-fallback-cert issue (same
`CN=Kubernetes Ingress Controller Fake Certificate`) and wasn't fixed here —
out of scope for this use case, since none of the insurance APIs are
actually published there (see above), and its own `apictl` environments
(`k8cp`/`prod`, pointed at `cp.demo.choreolabs.com`) aren't even reachable in this
cluster right now.

#### `gw.demo.choreolabs.com` is actually retired, not just uncertified — investigated, then cleaned up stale references

Looking closer at fixing `gw.demo.choreolabs.com`'s cert turned up something bigger:
**there's no Ingress for `gw.demo.choreolabs.com` at all**, and `apim-cp`/`apim-gw`
(the namespaces for the separate classic CP+GW deployment) both show
`No resources found` — no pods running. `scripts/deployment/05-deploy-gateways.sh`
confirms this is intentional, not a partial deploy: its internal-gateway
section (what would have been `gw.demo.choreolabs.com`) is commented out with
*"Internal gateway (gw) is skipped — covered by the AIO deployment"*. This
repo moved from a separate CP+GW topology to APIM AIO at some point, and
`gw.demo.choreolabs.com` was simply never re-deployed after that switch — the earlier
`404`/fake-cert was ingress-nginx's catch-all default for a host nothing
claims, not a misconfigured-but-real backend. Deploying it for real (a
substantial action — `03-deploy-cp.sh` + `05-deploy-gateways.sh`, new Helm
releases, interactive prompts) was decided against; instead, stale
`gw.demo.choreolabs.com` references still lingering in insurance's own config were
cleaned up so they don't cause confusion later, **after checking each one
against Asgardeo's actual live registration** (`GET .../applications/{id}/inbound-protocols/oidc`
for `insuranceServiceApp`) rather than assuming they were all equally safe
to change:

- **`insurance-agent-api-spec.yaml`'s `servers` entry** (purely
  informational — a DevPortal/Swagger "try it" server suggestion, not used
  for actual routing) — updated to `aio.demo.choreolabs.com`. Re-scaffolded
  `apim_artefacts/InsuranceAgentChatAPI/` from the corrected spec and
  re-imported (script 07) so its generated `Definitions/swagger.yaml` copy
  matches; confirmed live afterward: still `PUBLISHED`, still `401` (not
  `404`) on both chat and OBO paths.
- **`config-map-insurance_agent.yaml`'s `oboCallbackUrl`** — updated to
  `aio.demo.choreolabs.com`, since `/insurance_obo/obo_callback` actually lives there
  now (script 07). **But this alone doesn't make the OBO consent flow
  work**: confirmed live that this exact URL was never registered on
  `insuranceServiceApp`'s `callbackURLs` in Asgardeo under *either* host —
  a distinct, separate, pre-existing gap from the hostname question,
  consistent with README's own "Next up" note that the full browser-based
  OBO consent round-trip has never been exercised live. Applied the
  ConfigMap live and restarted `insurance-agent-deployment` for
  consistency; confirmed clean restart with no config errors.
- **`config-map-insurance_agent.yaml`'s `redirectUri` (and
  `scripts/04-...sh`'s matching `REDIRECT_URI`) — deliberately LEFT
  unchanged.** Unlike `oboCallbackUrl`, this exact `gw.demo.choreolabs.com` string
  **is** registered live on `insuranceServiceApp`'s `callbackURLs` regex in
  Asgardeo (confirmed via the Management API), and Asgardeo only ever
  string-matches it during `acquireAgentToken()`'s direct-mode
  authorize/token calls — it's never dereferenced over the network, so
  `gw.demo.choreolabs.com` not resolving to anything real doesn't matter here.
  Confirmed live after the ConfigMap/restart above: agent startup logs show
  `"Insurance OBO: agent token acquired successfully"` with this exact
  unchanged value — still working end-to-end. Changing it would mean also
  PATCHing the live Asgardeo registration and redeploying, real risk to an
  already-working flow for no functional gain (the value is opaque either
  way). Left in place with an inline comment in the ConfigMap explaining
  why, so a future pass doesn't "fix" it by accident.

### MCP Server resources ARE creatable via the REST API — corrected a wrong earlier conclusion

Earlier in this session, `insurance-mcp` was registered as a generic API
Resource with a comment claiming Asgardeo's dedicated MCP Server resource
type was root-organization-only and unavailable here. **That was wrong on
two counts**, corrected after being handed a HAR capture of the Console
actually registering an MCP server against this exact org:

1. `fullfloworg` is itself a root organization (a shared tenant) — not a
   child org. The earlier read of its own `GET .../organizations/self`
   response's non-null `"parent"` field as proof of child-org status was a
   misinterpretation of that field.
2. Even setting that aside, MCP Server registration isn't gated by org
   level at all — it's the same `POST /api/server/v1/api-resources`
   endpoint already used for every other API Resource in these scripts,
   just with one extra field and a differently-shaped identifier:

   ```json
   {
     "name": "insurance-mcp",
     "identifier": "mcp://insurance-mcp",
     "requiresAuthorization": true,
     "resourceType": "MCP",
     "scopes": [ ... ]
   }
   ```

   Two things aren't obvious from the REST schema docs and only came from
   the HAR:
   - The request field is `resourceType` (e.g. `"MCP"`); the response then
     echoes it back under a **different** field name, `"type"`. POSTing
     `"type"` directly (a reasonable-looking guess, and what the earlier,
     wrong attempt did) 400s with a generic "not in the expected format"
     and gives no hint that `resourceType` was the field it actually
     wanted.
   - `identifier` needs a URI with a scheme, e.g. `mcp://insurance-mcp` —
     a plain string like `insurance-mcp` (fine for a regular API Resource)
     isn't rejected outright but doesn't get treated as MCP.

   Confirmed live: scopes can be populated in the same `POST` call.

`scripts/04-provision-users-agent-identity-and-map-in-asgardeo-iam.sh`'s
`create_api_resource_if_missing()` takes an optional `resourceType`
parameter for exactly this.

### Step 14: move insurance_agent's MCP + LLM calls onto the AI Gateway — DONE; was blocked on an Asgardeo scope-binding gap for actual tool results, now RESOLVED

> **The scope-binding gap this step was blocked on is RESOLVED 2026-09-05**
> (see Step 8): `organisation_insurance_agent_role` is now bound to the
> `insurance-agent` SCIM2 Agent identity. This section's narrative below
> still describes the investigation as it happened; the tool-*result* gap
> it identifies (`getPolicy`/`getClaims`/`listAllPolicies` via
> `insurance_agent_ops`) should no longer reproduce, but hasn't been
> re-verified live against a redeployed `insurance_agent` — that's a
> separate follow-up from what fixed the binding itself.

`scripts/02.1-deploy-mcp-and-llm-proxies-in-ai-gw.sh` (AI Gateway resource
setup — project, LLM proxy, MCP proxy) and
`scripts/08-deploy-integration-insurance-agent.sh` (build + redeploy
`insurance_agent` itself) together migrate `insurance_agent`'s MCP tool
calls and Mistral LLM calls from apim-aio/the direct `fullflow-ai-api`
provider onto proper, policy-secured proxies on the AI Gateway, in a
dedicated "insurance" Platform API project. These were originally one
combined script and were split so the AI Gateway setup and the agent
build/deploy can be re-run independently. **Current state (2026-09-04):
both the LLM side (`insurance-llmproxy`) and the MCP side
(`CustomerEmployeeMcpServer`) are migrated, and `insurance_agent` connects
to both without crashing or SSL/routing errors — real chat completions and
real MCP tool *invocation* both work.** What doesn't yet work is a
successful tool *result* for `getPolicy`/`getClaims`/`listAllPolicies`,
because of an unrelated, already-documented Asgardeo scope-binding gap
(see below) — not a gateway or Ballerina-library issue. Long investigation
below, since almost everything in it turned out to be a real, fixable bug
rather than the dead end it first looked like — including a genuine
`ballerina/ai` library gap that took most of the effort to root-cause.

**Created, in a new "insurance" Platform API project** (script creates the
project too if it doesn't exist):
- LLM proxy `insurance-llmproxy` (context `/insurance/llmproxy`), fronting
  the existing `fullflow-ai-api` Mistral provider. **In active use.**
- MCP proxy `CustomerEmployeeMcpServer` (id `customer-employee-mcp-server`,
  context `/insurance/customer-employee-mcp-server`), same upstream as
  apim-aio's own `insurancemcp` (`insurance-backend-svc.ballerina.svc.cluster.local:8084/mcp`)
  — a separate proxy registration on a different gateway, not the same
  physical route. Secured with `mcp-auth` (issuers: `["Asgardeo"]`) **then**
  `mcp-authz` (`submitClaim`/`updatePolicyStatus` require `privilege`; the
  other three tools are deliberately unscoped). **Deployed, and now
  genuinely reachable by insurance_agent's own built-in toolkit too — see
  below for the fix and the one remaining (unrelated) blocker.**

**Four real bugs found and fixed:**

1. **`wso2aigw_llmInsuranceProxyURL` and `insuranceMcpServerURL` had
   briefly been set to the identical URL** — a copy-paste slip while
   fixing an unrelated port number meant every chat completion was
   actually calling the MCP endpoint. `connections.bal` confirms
   `wso2aigw_llmInsuranceProxyURL` is genuinely the Mistral
   `ModelProvider`'s base URL — this would have broken every single chat
   response, not just MCP tool calls, had it shipped.
2. **`ai-gw-gateway-runtime` presents a self-signed cert**
   (`CN=ai-gw-gateway-runtime.ai-gw.svc.cluster.local`) that was never
   imported into the shared `truststore.p12` insurance_agent's HTTP
   clients use (`aiInsuranceMcpToolkit`/`mistralModelprovider` both set
   `secureSocket.cert.path` to that truststore) — every call to
   `ai-gw-gateway-runtime` would have failed with `SSLHandshakeException`.
   Fixed: cert imported (alias `ai-gw-cert`), and the script re-fetches +
   re-imports it fresh on every run (cert-manager's self-signed cert here
   has a ~90-day lifetime and will rotate). **Confirmed working live** — no
   SSL errors calling `ai-gw-gateway-runtime` after this fix.
3. **`ballerina-insurance-agent-secrets.yaml`'s `mistralAccessToken` was
   never actually base64-encoded** — the raw 64-character hex API key was
   pasted directly into the Secret's `data` field. `kubectl` accepted it
   (hex digits are a subset of the base64 alphabet, so it superficially
   looked valid) but then base64-*decoded* that hex string as if it really
   were base64, producing 48 bytes of random binary garbage instead of the
   real key. Injected as a pod env var, this caused a hard
   `CreateContainerError` at the **container-runtime** level (`grpc: error
   while marshaling: string field contains invalid UTF-8`) — not an
   application error, and confirmed live via `journalctl -u k3s` on the
   Colima VM that this is exactly where it originated (kubelet's
   `CreateContainerRequest` to containerd, not anything in Ballerina).
   Gave no useful diagnostic beyond that one generic gRPC message — traced
   by base64-decoding every secret value individually and checking each
   for valid UTF-8. Fixed both the checked-in file (properly base64-encoded
   now) and made the deploy script always refresh this specific value from
   `credentials.json`'s `mistral.fullflow_ai_api_llm_provider_key` at deploy time.
4. **`mcp-auth` rejecting every token turned out to be a policy-order bug,
   not a key-manager problem.** First diagnosed (wrongly) as the key
   manager registration not being consumed at runtime — every static check
   passed (TOML syntax, exact key/table names confirmed present in the
   deployed policy-engine binary via `grep`) while a freshly-minted,
   genuinely valid Asgardeo token still got `{"error":"Unauthorized",
   "message":"Authentication failed"}`, identical to a garbage string.
   **Root-caused by enabling the policy engine's `/config_dump` admin
   route and debug logging** (`gateway.config.policy_engine.admin.
   config_dump.enabled` / `.logging.level`, temporarily, via
   `kubectl port-forward` — never exposed via the Service) and watching a
   real request live: the config dump showed the key manager resolving
   *correctly* (`keyManagers: [{"name":"Asgardeo","issuer":"https://api.
   asgardeo.io/t/fullfloworg/oauth2/token",...}]`, exactly as registered)
   — so that theory was wrong. The debug log then showed the actual cause:
   `"JWT Auth Policy: Failed to extract token from authorization header"`,
   with the header's reported length being *7 characters* — exactly the
   length of the string `Bearer ` with nothing after it. **`mcp-authz` was
   listed *before* `mcp-auth`** in the policies array (the order given in
   the original test spec this was built from), and running authz first
   was corrupting/consuming the real ~1000-character token before
   mcp-auth ever got to see it. The docs had said this outright the whole
   time: *"The MCP Authorization policy requires the MCP Authentication
   policy to be applied first."* Swapping the order (`mcp-auth` first,
   `mcp-authz` second) fixed it immediately. **Confirmed live** with a
   hand-rolled HTTP client requesting the exact same scopes
   `insurance_agent`'s own toolkit does: `tools/list` → `200` with the
   full tool list; `submitClaim` *without* the `privilege` scope → `403`
   (both `mcp-auth` and `mcp-authz` now genuinely enforcing, not just
   present). `scripts/02.1-deploy-mcp-and-llm-proxies-in-ai-gw.sh` now
   creates `CustomerEmployeeMcpServer` with the correct order baked in.

**RESOLVED (2026-09-04) — the "missing authorization header" was a real
`ballerina/ai` library gap, not a gateway-side or spec-discovery issue.**
The earlier theory above (MCP-spec `WWW-Authenticate` challenge triggering
some alternate discovery path in `ballerina/mcp`) was wrong — pulled the
actual installed `ballerina/ai` 1.12.0 source
(`toolkit.bal:538-549`, `getPermittedMcpToolConfigs`) and found the real
cause: when its `auth` parameter is an `AgentIdAuthConfig` (exactly what
both `aiInsuranceMcpToolkit` in `connections.bal` and
`AiInsuranceOboMcpToolkit`/`oboMcpToolkit` in `obo_service.bal` use), that
function's own internal `mcpClient->listTools()` discovery call — made
once, during toolkit `init()`, *before* any of the explicit per-tool
`callTool()` functions with their own `ctx.getAccessToken()`-derived
Bearer headers ever run — sends **zero** Authorization header,
unconditionally. `auth` is used there only for a log message, never
attached to the request. This works fine against apim-aio (whose classic
Key Manager doesn't enforce auth on `tools/list`), but 401s hard against
this gateway's `mcp-auth` policy (`methods.enabled: true`, enforced
uniformly across every JSON-RPC method including `tools/list`) — and
because that call is wrapped in `check`, the 401 propagated out of
`init()` and crashed the *entire* `insurance_agent` module at startup
(confirmed live: reproducible 401 on every single restart, `"JWT Auth
Policy: Missing authorization header"` in the gateway's debug logs, exact
stack trace `listTools → getPermittedMcpToolConfigs → agents.bal:31` /
`obo_service.bal:47`).

**Fix**: both `AiInsuranceMcpToolkit.init()` (`agents.bal`) and
`AiInsuranceOboMcpToolkit.init()` (`obo_service.bal`) no longer call
`ai:getPermittedMcpToolConfigs()` at all. Instead they acquire a one-off
bootstrap agent token (`acquireMcpDiscoveryToken()` in `agents.bal` — the
same 3-step direct-mode PKCE flow `obo_flow.bal`'s `acquireAgentToken()`
already uses elsewhere, but deliberately self-contained/uncached so it's
callable from an `isolated` context and doesn't need the shared module
state that flow relies on), call `listTools()` themselves with that token
attached as a real Bearer header, then build `ai:ToolConfig[]` by hand —
replicating the ~15 lines `getPermittedMcpToolConfigs`/`addScopeInConfig`
do internally (filter by the permitted-tools map, attach the
`AgentIdAuthConfig`/`Scopes` each tool's `@ai:AgentTool` annotation calls
for — hardcoded per-tool in `agents.bal` since it's a small, fixed set of
5 tools, rather than replicated via reflection). Confirmed live: both
toolkits now initialize cleanly every time (`"AiInsuranceMcpToolkit
initialized with tools"` / `"AiInsuranceOboMcpToolkit initialized"`), 0
pod restarts, and a real chat request now reaches actual tool-invocation
code — no more crash loop.

**Two more bugs surfaced once the crash was gone and a real end-to-end chat
request could finally be attempted** (both pre-existing, unrelated to the
bug above, just never reachable before it was fixed):
1. **`wso2aigw_llmInsuranceProxyURL` was missing a `/v1` segment.** The
   `ballerinax/ai.mistral` connector's `ModelProvider` appends only
   `/chat/completions` to whatever `serviceUrl` it's given (its own
   default, `https://api.mistral.ai/v1`, already includes `/v1` — pulled
   from the installed connector source, `model-provider.bal`). Without it,
   `insurance_agent`'s real chat calls hit `.../insurance/llmproxy/chat/
   completions` (no `/v1`) and got a genuine Mistral/Kong-edge 404 ("no
   Route matched with those values") — a much more specific failure than
   the raw curl test that had "confirmed" this URL earlier, since that
   test's URL happened to include `/v1` explicitly. Fixed:
   `config-map-insurance_agent.yaml` now sets
   `.../insurance/llmproxy/v1`. Also switched the hardcoded model in
   `connections.bal` from `mistral-large-latest` (403, tier-restricted on
   this API key — confirmed via direct curl) to `mistral-small-latest`
   (confirmed 200, genuine completions). **Since changed again —
   `mistral-small-latest` stopped working for whatever key/account is
   currently in `credentials.json` (429, `x-ratelimit-limit-req-minute: 0`
   — a hard "not in this plan" gate, not an actual rate limit);
   `connections.bal` now hardcodes `mistral:MINISTRAL_8B_LATEST` instead
   (what the legacy `mistral-tiny` alias resolves to server-side — the
   connector's `ModelProvider` takes a `MISTRAL_AI_MODEL_NAMES` enum, not
   an arbitrary string, and `"mistral-tiny"` isn't one of its defined
   literals even though Mistral's own API accepts it fine). See Step 14's
   "Known issues" for the full account.**
2. **The AgentIdAuthConfig's `secureSocket` forced the custom
   `truststore.p12` onto calls to Asgardeo.** Once toolkit init stopped
   crashing, a *real* tool invocation for the first time actually reached
   `ballerina/ai`'s own `getFreshToken()` (the internal per-tool dynamic
   token acquisition behind `ctx.getAccessToken()`) — which builds its own
   `http:Client` to `agentIdAuthConfig.baseAuthUrl` (`mcpServerTokenURL`,
   i.e. Asgardeo) using `agentIdAuthConfig.secureSocket`. Both
   `connections.bal` and `obo_service.bal` had set that to the custom
   WSO2-only `truststore.p12`, which doesn't carry a public CA chain —
   `SSLHandshakeException: General OpenSslEngine problem
   api.asgardeo.io/...`. Same root cause `obo_flow.bal`'s `getIsClient()`
   already documented for the identical reason; this code path just never
   got exercised end-to-end until the crash above was fixed. Fixed:
   removed `secureSocket` from both `auth = {...}` blocks (kept it on the
   toolkit's own top-level `secureSocket` for the actual MCP-server
   connection, which does need the custom truststore).

**Current, live blocker** (confirmed 2026-09-04, genuinely separate from
everything above): a real chat request now reaches `validateToolScope`
and fails there — `"Requested OAuth scope is not permitted or does not
match the existing token scopes: ordinary_customer_agent_scope"`. This is
the *already-documented* Step 8 gap — **"nothing binds the `ordinary_*`
scopes to any role"** — now confirmed to also block the agent's own
identity token (not just user tokens like `sam@insu.demo.choreolabs.com`'s, as originally
found). Not an MCP, gateway, or Ballerina-library issue at all — a
missing Asgardeo RBAC/role-to-scope binding, out of scope for this
migration. `insurance_agent` is left live and pointed at
`CustomerEmployeeMcpServer` (not apim-aio, per explicit preference) —
it's stable (0 restarts) and fails this specific tool call gracefully
(a friendly in-chat message, not a 500), rather than reverted, while this
gap remains open.

**SUPERSEDED 2026-09-09 — see below.** ~~`insurance-llmproxy` is a thin
routing layer with *no auth policy of its own*... A proxy-scoped API key
does **not** work here ("failed to resolve API key via the policy
engine")~~ — this conclusion was wrong; root-caused for real below.

**Root cause of the proxy-scoped-key failure, found 2026-09-09**: it
wasn't that proxy-scoped keys don't work at all — it's that an LLM proxy
created with just `provider: {id: "fullflow-ai-api"}` (a bare reference)
does NOT inherit the provider's own stored credential. Confirmed via a HAR
capture of the AI Workspace UI actually doing this (`workspace.har`, repo
root) and the policy engine's own `/config_dump` (`kubectl port-forward`
to the `ai-gw-gateway-runtime` pod's `pe-admin` port `9002`, same
technique as the mcp-auth/mcp-authz ordering bug elsewhere in this doc):
the proxy's `provider` field must carry the credential directly —
`provider: {id: "fullflow-ai-api", auth: {type: "api-key", header:
"Authorization", value: "<the RAW fullflow_ai_api_llm_provider_key, no
"Bearer " prefix>"}}`. That last detail mattered live: the gateway
prepends `Bearer ` itself before forwarding upstream, so an earlier
attempt that included the prefix in `value` produced a literal
`"Bearer Bearer <key>"` outbound header (visible in `/config_dump`'s
`set-headers` policy for the route) — which is what actually broke it,
not the key-minting call. With the raw key set,
`POST /llm-proxies/{id}/api-keys` mints a working proxy-scoped key, and a
real chat completion through it returns `200` — confirmed for both
`insurance-llmproxy` and `insurance-llmproxy-internal`.
`scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`'s `ensure_llm_proxy()`
now sends this correctly (and, since a stale proxy might already exist
without it, converges an *existing* proxy's config too on every run rather
than skipping — the previous "create if missing, else leave as-is" logic
would never have self-healed this).

**Second root cause, found immediately after the first**: with
`provider.auth` fixed, a plain `curl -H "Authorization: <raw key>"` (no
`Bearer `) worked — but the real caller, `ballerinax/ai.mistral`'s
`ModelProvider` (both agents' `mistralModelprovider`), always sends
`Authorization: Bearer <token>`, and got the same `401` every time even
with a correct key. The proxy's `security.apiKey` had no `valuePrefix`, so
it compared the incoming header literally — `"Bearer <key>"` never equals
the stored raw key. Fixed by adding `valuePrefix: "Bearer"` (matching the
underlying provider's own security config, which already had it) — the
raw-key-only curl form stops working once this is set; that's expected,
every real caller needs the `Bearer`-prefixed form. Confirmed live: both
`insurance_customer_agent`'s and `insurance_internal_agent`'s real
`obo_chat` endpoints returned genuine LLM answers (not the earlier
`"Unable to obtain valid answer from the agent"` 500) after
`scripts/12`/`13` repushed the proxy key into each agent's
`mistralAccessToken` secret and restarted.

**Operating rule going forward**: `mistral.insurnce_app_customer_llm_proxy` /
`mistral.insurnce_app_employee_llm_proxy` in `credentials.json` do NOT
auto-sync to the live cluster — whenever either changes, ask before propagating, and if
yes, re-run both `scripts/12`/`13` (not just one) and verify with a real
chat call, not just pod health. See the `insurance-llm-proxy-key-sync`
skill (`.claude/skills/insurance-llm-proxy-key-sync/SKILL.md`) for the full
rule and a copy-pasteable verification snippet — found live 2026-09-09
that this exact gap (correct `credentials.json`, stale Secret) left both
agents 0-restart-healthy while every real chat call silently 500'd.

**Both sides are now actually on the AI Gateway** —
`config-map-insurance_agent.yaml` sets `wso2aigw_llmInsuranceProxyURL` to
`insurance-llmproxy` (with the required `/v1` suffix — see above) and
`insuranceMcpServerURL` to `CustomerEmployeeMcpServer`, not apim-aio. The
remaining blocker is the Asgardeo scope-binding gap described above, not
which gateway either URL points at.

### Step 15: DevPortal Applications + Subscriptions — DONE, `scripts/09-create-and-subscribe-devportal-applications.sh`

Every insurance API call was reproducibly failing with `403` `"Resource
forbidden ... API Subscription validation failed"` (code `900908`) —
**regardless of how valid or correctly-scoped the caller's Asgardeo access
token was.** Confirmed live before this script existed:
```
curl .../insurancecustomerapi/1.0.0/insurance/customer/policy \
  -H "Authorization: Bearer <real Asgardeo token>"
-> 403 900908
```
Root cause: for a third-party Key Manager (`AsgardeoKM` here — tokens are
issued by Asgardeo, not APIM's own Resident Key Manager), the classic
`wso2/synapse` gateway still requires the token's own client (`azp`/`aud`
claim) to match a DevPortal Application with an active subscription to the
API being called. A valid signature + correct scope alone isn't enough —
this is a genuinely separate check from the per-operation scope validation
(`scripts/02.1-...sh`'s `operations[].scopes`), and this use case never had
any Applications/Subscriptions provisioned at all until now (the two
DevPortal apps originally planned, `internalInsuranceApp`/
`ExternalInsuranceApp`, were deferred and never built — see the old "Known
issues" entry, now resolved by this step instead).

**Provisions two DevPortal Applications, each mapped to a real, already-in-
use Asgardeo OAuth app** (not freshly DCR-generated ones — see the
script's header comment for why that distinction matters: a fresh
Dynamic-Client-Registration app would get a *different* clientId than any
real Asgardeo token actually carries, so the Application/Subscription
lookup would never match):
- **`InsuranceAgentServiceApp`** (DevPortal) ← Asgardeo
  `InsuranceAgentServiceApp`'s real clientId/secret — subscribed to
  `InsuranceCustomerAPI`, `InsuranceInternalAPI`, `InsuranceMcp`
  (`insurance_agent`'s own direct, non-delegated calls).
- **`InsurancePortalApp`** (DevPortal) ← Asgardeo `InsurancePortalApp`'s
  real clientId/secret (fetched live via the Asgardeo Management API's
  `internal_application_mgt_client_secret_view` scope, since its secret is
  deliberately not stored in `credentials.json` — see Step 12) —
  subscribed to `InsuranceCustomerAPI`, `InsuranceInternalAPI`,
  `InsuranceAgentChatAPI` (what both portals actually call today).

Mapping uses DevPortal's "map existing keys" BYOK endpoint
(`POST .../map-keys`), confirmed live to work even though the DevPortal
`/settings` endpoint reports `"mapExistingAuthApps": false` for this
tenant — whatever that flag actually gates, it isn't this REST call.

`PlatformInsuranceCustomerAPI`/`PlatformInsuranceInternalAPI` (platform-gw)
are deliberately NOT subscribed — that gateway is enforced purely by the
gateway-native `jwt-auth` policy, which validates the JWT directly and
never consults DevPortal Applications/Subscriptions at all.

**Testing:** a real, signature-valid Asgardeo agent token (acquired via the
same `response_mode=direct` 3-step flow `obo_flow.bal`'s
`acquireAgentToken()` uses) went from `403`/`900908` (before subscribing)
to `403`/`900910` `"Scope validation failed"` (after) — proving the
subscription gap is closed while per-operation scope enforcement
independently, correctly, still rejects a scopeless token. **Full
positive-path (`200`) access with a real, correctly-scoped token was not
verified** — tried live, and getting one turned out to be its own gap:
Asgardeo's `response_mode=direct` API-based self-auth flow authenticates
fine (a genuine signed JWT comes back, `"aut":"AGENT"`, correct `aud`/
`azp`) but its `scope` claim is always empty, regardless of what's
requested or what the agent/app is authorized/role-bound for (tried
`openid`, tried `insurance_agent_ops`, tried with
`advancedConfigurations.skipLoginConsent` toggled both ways — no
difference each time). Best-guess theory: this flow only ever grants
default OIDC scopes; real API-resource scopes need either an interactive
consent screen (a real portal login) or the token-exchange (OBO) grant
`obo_flow.bal` actually uses these agent tokens for as an `actor_token` —
neither safely scriptable here (the former needs a browser; repeatedly
guessing a real user's password to test the latter risks locking their
account, so that wasn't attempted beyond confirming the username format).
This is the same category of gap as the Platform Gateway's `jwt-auth`
positive-path check (see "Known issues") — both need a real interactive
login to close out.

**Update 2026-09-05 — closed via a real interactive login.** A real
browser-based customer-portal login came back with scopes `email
internal_login openid profile` — no custom scope at all — and
`/insurance/customer/policy` 403'd with the exact `900910` `"Scope
validation failed"` this section predicted, confirming the subscription
fix above was working correctly and the remaining gap was purely the
portals never requesting `user_action`/`list_policies`/`update_policy` in
the first place (`main.jsx`'s `AsgardeoProvider scopes` prop was still
`"openid profile email"`). Fixed — see "Next up" item 2 — and also
surfaced two more real bugs in the same login/data path, fixed alongside
it: the frontend was sending Asgardeo's opaque `sub` claim instead of the
user's email as the backend lookup key (`data_mappings.bal` keys
`policyDatabase`/`claimsDatabase` by email), and `data_mappings.bal` itself
still only had entries for the old two-tier model's retired users, not
`sam@gmail.com`/`emp@insu.demo.choreolabs.com`/`manager@insu.demo.choreolabs.com`.

**Update 2026-09-06 — the scope-request fix above wasn't the whole story.**
After redeploying with `user_action` requested, a manual PKCE
authorize/token round-trip *still* came back with `scope: "email
internal_login openid profile"` — no `user_action` — ruling out browser
session/consent caching as the cause (tried in a fresh incognito window
too) and pointing at Asgardeo itself never granting it. Root cause: **every
role's audience must be `"application"` (bound to the specific consuming
app), not `"organization"`** — org-audience roles (what
`scripts/04-...sh` originally built for all 4 roles) never surface their
permission in a real end-user/Agent token's scope claim, no matter how
correctly the user is bound to it. This also explains why the agent's own
token (Step 8/`organisation_insurance_agent_role`) never carried
`insurance_agent_ops` either, even after that binding was confirmed
correct via `GET /scim2/Agents/{id}`. Fixed live and confirmed via the same
manual PKCE round-trip (`scope` came back including `user_action` once the
role's audience was switched) — see `scripts/asgardeo-authz-model.md`'s
notes for the full account. `insu_customer_role`/`insu_employee_role`/
`insu_manager_role` moved from `scripts/04-...sh` to `scripts/06-...sh` as
part of this fix, since their audience (`InsurancePortalApp`) is an app
`scripts/06-...sh` owns, not `scripts/04-...sh`.

### Step 16: PlatformInsuranceAgentChatAPI — DONE 2026-09-07, `scripts/02.3-deploy-apis-to-platform-gw.sh`

`InsuranceAgentChatAPI` (script 07) was, until now, only ever published to
APIM AIO — the Platform Gateway side (`scripts/02.3-...sh`) had a Platform
equivalent for `InsuranceCustomerAPI`/`InsuranceInternalAPI` only. Added a
third artefact, `apim_artefacts/PlatformInsuranceAgentChatAPI/` (same
backend as `InsuranceAgentChatAPI` — `insurance-agent.ballerina.svc.cluster.local:9090`
— just a distinct APIM object deployed to `platform-gw`), and a matching
`deploy_platform_api` call in `scripts/02.3-...sh`.

Unlike the other two Platform APIs (which have real per-operation scopes),
every operation here except `/insurance_obo/obo_callback` is **auth-only,
no scope required** — matching `InsuranceAgentChatAPI`'s own swagger,
where the actual authorization happens one layer down (Asgardeo
agent/OBO tokens enforced by the AI Gateway's `mcp-auth`/`mcp-authz`
policies on `CustomerEmployeeMcpServer` — see the OBO flow diagrams
earlier in this doc), not at this REST layer. This is a new configuration
`deploy_platform_api`'s Python helper didn't support before: passing `''`
as an operation's scope now attaches the `jwt-auth` policy with **empty**
`parameters` (auth required, no scope check) instead of always requiring
`parameters.scopes.anyOf`. `/insurance_obo/obo_callback` is deliberately
left out of the scope map entirely (not mapped to `''`) so it stays fully
unauthenticated — Asgardeo redirects the user's browser there directly
with no Bearer token available at all.

Verified live via an in-cluster `curlimages/curl` pod (`kubectl run --rm -i
--restart=Never --image=curlimages/curl:8.10.1 -n selfhosted-gw`, the
`platform-gw` Service isn't otherwise reachable from outside the cluster's
network — see script 02's own AI-gateway smoketest for the same pattern):
unauthenticated `POST` to `/insurance_agent/chat`, `/insurance_agent/
privilege_chat`, `/insurance_obo/obo_chat`, and `GET /insurance_agent/
health` all correctly returned `401`; `/insurance_obo/obo_callback`
returned `400` `"Missing code or state parameter"` — i.e. it reached the
Ballerina backend with **no** gateway-level auth challenge at all,
confirming it stayed open as required.

Also added a `mcpServerUrl` field to the customer portal's `config.js`
(only that portal has `TokenInfoPanel.jsx`) —
`https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/insurance/customer-employee-mcp-server/mcp`,
the same `CustomerEmployeeMcpServer` proxy from Step 14/`scripts/02.2-...sh`
— and wired it into `TokenInfoPanel.jsx`'s "Agent's Own Identity" and "OBO
Agent" sections' `url` field — previously these showed
`oboChatApiBase`-derived strings (the REST endpoint the browser calls),
which was misleading since neither the agent's own token nor the OBO token
is actually enforced at that REST layer; the MCP server URL is where
real enforcement happens. Rebuilt/redeployed via `scripts/06-...sh`,
confirmed the new string is present in the built JS bundle
(`index-*.js`) served by the running pod.

### Step 17: customer portal cut over to the Platform Gateway, given a real hostname — DONE 2026-09-07

`insurance-customer-portal`'s `config.js` `customerApiBase` toggle (added in
an earlier pass — see the block comment at the top of that file) was
flipped from APIM AIO's `InsuranceCustomerAPI` to the Platform Gateway's
`PlatformInsuranceCustomerAPI`. Confirmed auth is enforced end-to-end
before touching the UI: unauthenticated `POST` to all three operations
(`/insurance/customer/policy`, `/insurance/customer/claims`,
`/insurance/customer/claims/submit`) returned `401`, and a garbage
`Authorization: Bearer` token also returned `401` (not a silent
pass-through) — matches Step 16's `jwt-auth` setup
(`scripts/02.3-deploy-apis-to-platform-gw.sh`), just for the customer API
instead of the agent-chat one.

Initially pointed `customerApiBase` at the gateway-runtime Service's raw
LoadBalancer IP (`192.168.5.1:8443`, colima-specific, re-check with
`kubectl get svc -n selfhosted-gw apim-selfhosted-gw-gateway-runtime` if it
ever changes). Replaced with a real hostname, `platform.gw.demo.choreolabs.com`,
same pattern as every other `*.demo.choreolabs.com` name in this repo:
- Added `10.43.8.58 platform.gw.demo.choreolabs.com` (the Service's ClusterIP, not the
  shared LoadBalancer EXTERNAL-IP) to `scripts/deployment/coredns-custom.yaml`
  — same "own dedicated ClusterIP" treatment as `ai.gw.demo.choreolabs.com`, since this
  Service isn't fronted by ingress-nginx. Applied + `kubectl rollout
  restart deployment coredns -n kube-system`; verified with an in-cluster
  `nslookup`.
- Added the same hostname to the client machine's `/etc/hosts` (`127.0.0.1
  ... platform.gw.demo.choreolabs.com`, alongside the existing entries).
- Rebuilt/redeployed the portal via the same manual steps `06-deploy-
  sample-ui-apps.sh`'s `build_and_deploy_app` uses (`docker build` +
  `kubectl apply` + `kubectl rollout restart` — full script not re-run
  since only `config.js` changed, not Asgardeo config).

**Tried, reverted, then actually fixed two incidents later: adding
`platform.gw.demo.choreolabs.com` to the gateway's TLS cert SAN.**
`platform-gw-min.yaml`'s `gateway.controller.tls.certManager.dnsNames`
looks like the right place but isn't — confirmed by pulling the chart
(`helm pull oci://ghcr.io/wso2/api-platform/helm-charts/gateway --version
1.2.2 --untar`) and checking its templates: that whole `tls` block is
scoped to the **controller's** own listener (REST/xDS, port 9090), and
there is exactly one `Certificate` template in the entire chart
(`templates/gateway/controller/certificate.yaml`) — nothing under
`gatewayRuntime`. At the time this was written, the conclusion was that the
gateway-runtime's client-facing cert (port 8443) had no chart-exposed
override at all. **That conclusion turned out to be wrong** — see the
second follow-up below ("`ERR_CERT_AUTHORITY_INVALID` came back"), which
found `gateway.config.router.downstream_tls.cert_path`/`key_path` and used
it to fix this properly, SAN included. Left here for the record of how the
investigation actually went, not as still-current guidance.

**Two networking gotchas hit getting this working, worth knowing for any
future `*.demo.choreolabs.com` hostname work on this colima setup:**

1. **The LoadBalancer EXTERNAL-IP (`192.168.5.1`) is not reachable from the
   host machine at all** — confirmed live (`curl`/`ping` to it both hang/
   time out from the Mac, even to ingress-nginx's own 443, which
   demonstrably *does* work via `aio.demo.choreolabs.com`). Every `*.demo.choreolabs.com` hostname
   that works from the host actually works via **Lima's automatic guest
   port forwarding** (colima runs on Lima): any TCP port a process inside
   the colima VM listens on gets transparently forwarded to
   `127.0.0.1:<same port>` on the Mac, over an SSH multiplexed session
   (`ssh: .../colima/ssh.sock [mux]` in `ps aux`) — that's the actual
   mechanism `/etc/hosts`'s `127.0.0.1 aio.demo.choreolabs.com ...` entries rely on,
   not a route to `192.168.5.1`. Confirmed by checking `lsof -nP -iTCP:443
   -sTCP:LISTEN` and seeing that `ssh` process, not anything Docker/colima-
   specific, bound to it.
2. **A manual `kubectl port-forward` on a host port that Lima already
   auto-forwards silently shadows it.** While debugging this, an earlier
   `kubectl port-forward svc/apim-selfhosted-gw-gateway-runtime 8443:8443`
   (left running from testing `PlatformInsuranceCustomerAPI` directly, see
   Step 16-adjacent testing above) was still bound to `127.0.0.1:8443`
   *at the same time* as Lima's own forward (`ssh ... *:8443`) — macOS
   allows both sockets to coexist (one bound to the specific address, one
   to the wildcard), and the more specific one wins, so every request to
   `platform.gw.demo.choreolabs.com:8443` was silently going through the leftover
   manual tunnel instead of the real path. Harmless here since both
   pointed at the same Service, but if a stray port-forward like this
   targets a *different* namespace/Service/port sharing that number, it
   would silently misroute every request with no error — just the wrong
   backend answering. **Always kill background `kubectl port-forward`
   processes (`lsof -nP -iTCP:<port> -sTCP:LISTEN`, then `kill <pid>`) once
   done debugging, especially on any port a `*.demo.choreolabs.com` hostname also
   uses (443, 8443, 9443, 18443, ...).** See
   `docs/README_apim_deployment_with_selfhosted_gw.md`'s "Network
   configuration" and "Troubleshooting" sections for the general writeup.

#### Follow-up: `thisisunsafe`-ing past the cert warning surfaced a CORS error — RESOLVED 2026-09-07

Same day, next layer: after manually trusting `platform.gw.demo.choreolabs.com`'s
self-signed cert in Chrome (`thisisunsafe`) and pointing the customer
portal's `customerApiBase` at it, the actual call from the portal failed
with a CORS error. **This is the same "CORS error is a downstream symptom,
not the real bug" pattern as Step 12's `gw.demo.choreolabs.com`/`aio.demo.choreolabs.com` incident
above** — different root cause this time, same misleading browser symptom.

Confirmed live with a manual preflight (`curl -X OPTIONS` with `Origin` +
`Access-Control-Request-Method` headers) against the Platform Gateway
directly: a bare `404 {"error":"Not Found"}`, **zero** CORS headers —
compared with the same preflight against AIO's classic gateway, which
auto-handles it (`200`, full `access-control-allow-*` headers, no config
needed). Root cause: `apictl import` only ever creates operations for the
HTTP verbs present in the source swagger (`POST` only, here) — there was no
`OPTIONS` route on these resources **at all**, so the router 404s a
preflight before any policy chain even runs; unrelated to auth or to
`jwt-auth`'s per-operation attachment.

The Platform Gateway does have a built-in `cors` policy (confirmed via
`docs-api-platform`'s Policy Hub overview, then the actual bundled version
via `kubectl exec deploy/apim-selfhosted-gw-controller -- ls
/app/default-policies/` — `cors-v1.0.2.yaml`, same "docs list a policy but
the deployed version differs" gap as `jwt-auth`'s own `1.3` vs. the docs'
`v1`). Confirmed the `cors::1.0` / `1.0` `policyId`/`policyVersion` pair by
PUTting it and reading the API back: APIM resolved it into a real
registered policy (a genuine UUID in the stored `operationHubPolicies`),
the same "did this actually resolve" tell used for `jwt-auth` originally.
But attaching `cors` to the existing `POST` operation alone did **not**
fix the preflight — still a `404`, because there was still no `OPTIONS`
route to attach *anything* to. The actual fix needed **both**: the `cors`
policy attached to the real operation, **and** a synthesized sibling
`OPTIONS` operation (same target path, `authType: "None"`, `cors` policy
only, no `jwt-auth` — preflight requests never carry a Bearer token) so
the router has something to dispatch a preflight to.

**Fixed in `scripts/02.3-deploy-apis-to-platform-gw.sh`**: `deploy_platform_api`
now attaches a `cors` policy (allowed origins = both portals'
`k8s-ingress.yaml` hostnames) alongside `jwt-auth` on every operation
already in the scope map, and synthesizes the missing `OPTIONS` sibling
operation for each. Re-ran the full script — idempotent, all 3 Platform
APIs (`PlatformInsuranceCustomerAPI`/`PlatformInsuranceInternalAPI`/
`PlatformInsuranceAgentChatAPI`) now get this uniformly, not just the one
being tested. Verified live: preflight now returns `204` with correct
`access-control-allow-*` headers on all three.

**KNOWN LIMITATION, confirmed live, not fixed**: an auth-rejected request
(`jwt-auth`'s `401`) does **not** carry the `cors` policy's response
headers — confirmed with both policy orderings (`cors` before `jwt-auth`
and after; no difference either way). So a genuine auth failure (missing,
expired, or wrong-scope token) on a real operation still shows the browser
a generic CORS error instead of a readable `401` — only the **preflight**
(the synthesized `OPTIONS` operation, nothing to reject) and an actual
**successful** response get correct CORS headers. This looks like a
policy-engine behavior (a policy's local-reply/rejection short-circuits
the chain before the `cors` policy's response-phase header injection runs),
not a config mistake — no known workaround at chart/policy version 1.2.2 /
`cors-v1.0.2`. If a future Policy Hub version fixes this, re-test before
assuming this note still applies.

#### Second follow-up: `ERR_CERT_AUTHORITY_INVALID` came back — the chart's default listener cert is unstable AND unfixable-in-place; fixed with a real cert-manager cert — RESOLVED 2026-09-07

Same day, third layer: after the CORS fix above, the browser started
throwing `ERR_CERT_AUTHORITY_INVALID` on `platform.gw.demo.choreolabs.com:8443` again,
despite already having clicked through `thisisunsafe` for that exact
origin earlier the same session. This turned out to be real, not browser
flakiness or a stale exception expiring:

**The chart's bundled default listener cert regenerates on its own, even
without a pod restart.** Confirmed live: the served cert's `notBefore`
(`20:36:29`) didn't match the gateway-runtime pod's own
`creationTimestamp` (`20:15:11`) — 21 minutes apart, zero restarts in
between (`kubectl get pods` showed `RESTARTS: 0`). Whatever generates
`./listener-certs/default-listener.crt` inside the running container does
so on some internal schedule/trigger unrelated to pod lifecycle, silently
invalidating any already-granted browser trust exception. This is *worse*
than the earlier documented "no SAN override" limitation — even accepting
the hostname mismatch forever via a manual override wouldn't have been
stable.

**Real fix, this time actually reaching the client-facing listener** (the
earlier attempt at `gateway.controller.tls.certManager.dnsNames`, reverted
in the first cert follow-up above, was a dead end — that Certificate is
for the controller's own port-9090 listener only):

1. `gateway.config.router.downstream_tls.cert_path`/`key_path` — a real,
   structured chart config key for exactly this (found via `helm pull
   oci://.../gateway --version 1.2.2 --untar` and grepping its
   `gateway-config.yaml` template, not the values.yaml comments this time —
   the router's own TOML rendering block is what surfaced it).
2. A standalone `Certificate` (`scripts/deployment/platform-gw-runtime-cert.yaml`),
   reusing the existing `apim-selfhosted-gw-selfsigned-issuer` cert-manager
   Issuer the chart's own `controller.tls.certManager.createIssuer: true`
   already creates — SAN covers both the internal FQDN and
   `platform.gw.demo.choreolabs.com` (finally fixing the earlier documented SAN
   limitation too, as a side effect). Applied by
   `05.1-deploy-platform-gateways.sh` (with a graceful skip + re-run note
   for a genuinely fresh cluster, where the Issuer doesn't exist until the
   chart's own first `helm upgrade` creates it).
3. **The non-obvious part, found by reading the controller's own logs
   after step 1+2 alone didn't change the served cert at all**: it's the
   **controller**, not gateway-runtime, that actually reads this cert file
   — it builds the HTTPS listener's TLS context and pushes it to
   gateway-runtime's Envoy via xDS. Mounting the Secret into
   `gatewayRuntime.deployment.extraVolumes` alone left the controller
   logging `"Failed to create HTTPS listener: ... failed to read
   certificate file: open /etc/gateway-runtime-tls/tls.crt: no such file or
   directory"` and silently failing its entire xDS snapshot generation —
   gateway-runtime kept serving the old cert with **zero** visible error on
   its own side, which is what made this take three iterations to actually
   fix rather than one. The Secret needs mounting into **both**
   `controller.deployment.extraVolumes` (so the controller can read/embed
   it) **and** `gatewayRuntime.deployment.extraVolumes` (so Envoy itself
   can open it locally at handshake time).

Confirmed live at every layer: controller logs now show `"HTTPS listener
created successfully"`; a throwaway `alpine/openssl` pod hitting the
Service's ClusterIP directly (bypassing Lima/host networking entirely)
shows `subject=CN=apim-selfhosted-gw-runtime`,
`SAN: DNS:...svc.cluster.local, DNS:platform.gw.demo.choreolabs.com`; same fingerprint
checked again 5 seconds later (stable, unlike the old default); CORS
preflight through the actual `platform.gw.demo.choreolabs.com` hostname still returns
`204` with correct headers. Since this is a genuine cert-manager
`Certificate`, it should renew normally near expiry (default ~90 days)
without silently changing mid-session the way the old bundled default did.

#### Third follow-up: `503 cluster_not_found` — negative-path-only testing (this whole thread's own testing included) was blind to a real backend-routing bug — RESOLVED 2026-09-07

Same day, fourth layer, and the most consequential one: after the TLS fix
above, the browser started getting `503 Service Unavailable` instead of
the expected success. Every diagnostic curl run up to this point — dozens
of them, across the whole cert/CORS saga above — had used no token or a
garbage one, and every single one came back `401`. That 401 was itself the
blind spot: `jwt-auth` rejects a request **before** it ever reaches
backend-cluster routing, so a negative-path test can *only* ever prove the
auth policy rejects bad credentials — it can never prove a real request
actually reaches the backend, and 20 consecutive clean negative-path
results (run live, in this exact investigation) gave false confidence that
the gateway was fully healthy.

Root-caused by capturing the browser's actual failing request via Chrome
DevTools' "Copy as cURL" (with a real, valid customer login token,
`scope: user_action`) and replaying it directly: **reproduced the exact
`503` immediately**, with `access-control-allow-origin` present (so CORS
itself was fine) but the gateway's own router logs showing
`respCdDtl:"cluster_not_found"` — Envoy-speak for "the route matched, but
the upstream cluster it points to doesn't exist in the current config".
The negative-path (401) tests never reached this code path at all, which
is exactly why 20/20 clean results and a genuinely broken backend route
coexisted the whole time.

This is the **same underlying pattern** as the "AI Gateway kept enforcing
a retired scope" entry in Known Issues below (also found/fixed
2026-09-07): on this gateway family (Envoy + a dynamic policy/config-push
control plane, whether that's the AI Workspace's `deployments` endpoint or
this Platform Gateway's controller-to-Envoy xDS push), **a declared config
state does not automatically mean the currently-running gateway process
has it** — especially true across a controller/gateway-runtime restart,
which is exactly what preceded this (the TLS-cert-fix redeploys just
above). Fixed the same way that entry was: re-ran
`scripts/02.3-deploy-apis-to-platform-gw.sh` in full (idempotent,
undeploys+recreates each API's revision, forcing the controller to
regenerate and re-push cluster/route config fresh) — confirmed immediately
after: the exact same captured browser request now returns a genuine
`201` with real policy data for `sam@gmail.com`.

**Lesson for any future verification on this gateway family, not just this
incident**: a negative-path-only test (no token / garbage token → 401) is
necessary but never sufficient. Always also spot-check the positive path
— a real, validly-scoped token actually reaching the backend and getting
real data back — especially after any gateway/controller restart, since
that's precisely when declared-vs-running config can silently diverge.

**RECURRED 2026-09-08 — same exact symptom, unrelated trigger.** Adding a
Moesif analytics config to `platform-gw-min.yaml` (see "Manual steps"/
Moesif entries elsewhere in this doc) and applying it via `helm upgrade`
restarted both `apim-selfhosted-gw-gateway-runtime` and
`apim-selfhosted-gw-controller` — a restart with nothing to do with any
API's own config. The employee portal immediately started getting `503`
on `PlatformInsuranceInternalAPI`'s `/insurance/agent/policies` and
`/insurance/agent/claims`; a curl with a real, correctly-scoped token
reproduced it directly, and the router logs showed the identical
`"respCdDtl":"cluster_not_found"`. **Confirms this is a property of ANY
restart of this gateway family, not something specific to the TLS-cert
redeploys that triggered the original 2026-09-07 incident** — the trigger
this time (an analytics config change, nothing API/route-related at all)
makes that clear. Fixed the same way, again: re-ran
`scripts/02.3-deploy-apis-to-platform-gw.sh`; confirmed both endpoints
back to `200` with real data.

**Operating rule, now standing (see also `.claude/skills/
project-status/SKILL.md`'s "Reusable gotcha")**: treat
`scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh` (after any `ai-gw`
restart) and `scripts/02.3-deploy-apis-to-platform-gw.sh` (after any
`platform-gw` restart) as a **mandatory post-restart step**, not something
to reach for only after a bug report — `helm upgrade` for ANY reason
(Moesif config, a values tweak, a chart bump), `kubectl rollout restart`,
a node/cluster restart, or an OOM kill all qualify. Both scripts are
idempotent and cheap to re-run even when nothing was actually stale.
Checking the router's own access log for `"respCdDtl":"cluster_not_found"`
(`kubectl logs <gateway-runtime-pod> | grep '^\[rtr\]'`) is the fastest
way to confirm this is the cause if a 503 shows up despite that.

### Step 18: WSO2 Agent Manager (AMP) tracing — one Externally-Hosted Agent per integration, synced automatically on every deploy

> **Changed 2026-10-18: the agents now use `ballerina/otel`, not
> `ballerinax/amp`.** They moved to Ballerina 2201.14.1 for the ICP 2.1.0
> runtime bridge (2.0.0). On 2201.14, `ballerinax/amp` 1.1.0 (the latest
> release, built for 2201.13 with OpenTelemetry 1.14 / OkHttp 4) crashes at
> startup with `NoClassDefFoundError:
> io/opentelemetry/exporter/internal/okhttp/OkHttpExporterBuilder`.
> `connections.bal` therefore has `import ballerina/otel as _;`, and
> `configure-agent-manager-integration.sh` writes `tracingProvider = "otel"`
> plus:
> ```toml
> [ballerina.otel]
> tracesProtocol = "http/protobuf"
> tracesEndpoint = "<AMP_OTEL_ENDPOINT without /v1/traces>/v1/traces"
> tracesExporterHeaders = "x-amp-api-key=<AMP_AGENT_API_KEY>"
> [ballerina.otel.tracesResourceAttributes]
> "service.name" = "<agent-name with - for _>"
> ```
> That matches what `ballerinax/amp` sent (read from its bytecode): OTLP/HTTP
> to `<endpoint>/v1/traces`, header `x-amp-api-key`, resource attribute
> `service.name`. The pods log `started publishing traces to Otel on ...
> (with 1 custom header(s))`. The text below describes the old
> `ballerinax/amp` wiring and is otherwise still accurate.

Tracing is wired in via `ballerinax/amp` — a side-effect import
(`import ballerinax/amp as _;` in `connections.bal`) that hooks into
Ballerina's built-in OpenTelemetry tracing (`observabilityIncluded = true` in
`Ballerina.toml`) and exports every `gen_ai.*` span `ballerina/ai` already
emits natively (for the `ModelProvider`/`EmbeddingProvider`/
`VectorKnowledgeBase` calls in `connections.bal`) to AMP's OTLP endpoint,
authenticated with an `x-amp-api-key` header. No manual span-emitting code —
activation is entirely `[ballerina.observe]`/`[ballerinax.amp]` tables in
`Config.toml` (local) and each agent's `config-map-*.yaml`'s
`BAL_CONFIG_DATA` (cluster). Docs for this connector live under
`docs/agent-manager` isn't where you'd expect — it's
`/Users/ramindu/wso2/libs/rfp-tool/docs/integrator/en/docs/connectors/catalog/developer-tools/amp/`.

**All three insurance integrations are registered as their own
Externally-Hosted Agent** in WSO2 Agent Manager SaaS
(`https://console.agent-manager.cloud.wso2.com/org/wc-01a00fd9-5a217da2`,
project **`insurance`**) — `insurance_customer_agent`,
`insurance_internal_agent`, and `insurance_guardrail_agent` (the console
name for `insurance_ai_guardrailed_agent`'s integration — its credentials.json
key/agent-name deliberately does NOT match the repo's directory-name
convention; see the guardrail section below), each with its own distinct
tracing identity (own `component_uid`, own API key). The first two replaced
an earlier single shared `insuranceagent` registration (both integrations
publishing traces under one identity, distinguished only by `serviceName`)
that was deleted on 2026-09-09 in favor of separate ones — check each
agent's own trace list in the console rather than one shared list.

**Registration itself is a manual, one-time console step** — Agent Manager
Cloud requires an interactive OAuth login that can't run unattended from a
script, and the tracing API key it hands you is a one-time-reveal value the
console never shows again. What *is* automated is the mechanical part that
used to be manual copy-paste into `Config.toml`/`config-map-*.yaml`:

```bash
scripts/wso2_component_configurations/configure-agent-manager-integration.sh \
  <bal-project-dir> <agent-name> [config-map-yaml-path]
```

This reads `credentials.json`'s `agentManagerCredentials.<agent-name>`
(`AMP_OTEL_ENDPOINT` + `AMP_AGENT_API_KEY`) and writes the
`[ballerinax.amp]` block into both files — stripping the trailing
`/v1/traces` the console gives you (the connector appends that itself;
leaving it in doubles the path and traces never arrive) and deriving
`serviceName` from the agent name (`insurance_customer_agent` ->
`insurance-customer-agent`). It fails loudly, without creating or reusing
anything, if `credentials.json` has no entry for that agent name yet.

It's now called automatically as **Step 2b** of both
`12-deploy-integration-insurance-customer-agent.sh` and
`13-deploy-integration-insurance-internal-agent.sh`, right before the
`bal build` step — so every build/deploy re-syncs `Config.toml`/
`config-map-*.yaml` from whatever is currently in `credentials.json`, rather
than trusting a possibly-stale hand-copied value already sitting in the
yaml.

**Before running any of the three deploy scripts, confirm
`credentials.json`'s `agentManagerCredentials` block is current:**

```json
"agentManagerCredentials": {
  "insurance_customer_agent": {
    "AMP_OTEL_ENDPOINT": "https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces",
    "AMP_AGENT_API_KEY": "<JWT from the console's Setup Agent panel>"
  },
  "insurance_internal_agent": {
    "AMP_OTEL_ENDPOINT": "https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces",
    "AMP_AGENT_API_KEY": "<JWT from the console's Setup Agent panel>"
  },
  "insurance_guardrail_agent": {
    "AMP_OTEL_ENDPOINT": "https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces",
    "AMP_AGENT_API_KEY": "<JWT from the console's Setup Agent panel>"
  }
}
```

If any agent doesn't exist yet in the console, or its key was rotated or
deleted (as happened 2026-09-09), register/regenerate it first:

1. Console -> Projects -> **insurance** -> **+ Add Agent** -> Externally-Hosted Agent, name it exactly `insurance_customer_agent`, `insurance_internal_agent`, or `insurance_guardrail_agent`.
2. In the **Setup Agent** panel, pick a Token Duration and click **Generate** — copy `AMP_OTEL_ENDPOINT` and `AMP_AGENT_API_KEY` immediately, the console will not show the key again.
3. Paste both into `credentials.json` under `agentManagerCredentials.<agent-name>` as shown above.
4. Re-run `12-...sh`/`13-...sh`/`17-...sh` (or the sync script directly) to push the new values into `Config.toml`/`config-map-*.yaml` and redeploy.

Each of the three deploy scripts' Step 2b calls the sync script with the
credentials-key above as `<agent-name>` — for the guardrail integration
that's `insurance_guardrail_agent`, even though its own directory/package
is `insurance_ai_guardrailed_agent` (the sync script's `<agent-name>` arg is
only ever used as the credentials.json lookup key + OTel `serviceName`
source, it doesn't need to match the directory name).

After any credentials/tracing config change, confirm tracing actually
started by checking the pod logs rather than trusting a clean
`kubectl rollout` (a Ballerina config error can still crash the container
on its next restart after a "successfully rolled out" message):

```bash
kubectl logs -n ballerina <pod> | grep -i amp
# expect: ballerina: started publishing traces to Amp on https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces
```

**Still open:** an actual end-to-end check that spans from all three agents
land in their respective AM console trace views after a real chat call —
confirmed as of 2026-09-11 that all three pods start the AMP exporter
(the log line above), but not yet verified that spans are actually visible
in the console per-agent.

**Legacy note:** `scripts/10-disable-agent-manager-integration.sh` /
`10.1-enable-agent-manager-integration.sh` and their `*_no_agent`/
`*_agent_compatible` file sets only apply to the original, retired combined
`insurance_agent` package (kept running/untouched as a fallback reference —
see `08-deploy-integration-insurance-agent.sh`). The split
`insurance_customer_agent`/`insurance_internal_agent` packages have no
no-agent toggle today; AMP tracing is effectively always-on for them.

**Trusting Asgardeo as an identity provider on the AM gateway — decided NOT
needed, 2026-09-07.** Originally scoped as a step here, then dropped after
checking what it's actually for. AM provisions its own API Platform Gateway
instance per environment (`environment-management.mdx`, version-cloud) —
completely separate from `ai-gw`/`platform-gw` in this cluster; it has no
knowledge of APIM AIO's Asgardeo Key Manager or `ai-gw`'s `jwt-auth` policy.
Gateway identity providers exist specifically to validate JWTs on
**Platform-Hosted** API agent endpoints (`secure-agents-with-jwt-
authentication.mdx`) — these agents are **Externally-Hosted**, so that
mechanism doesn't apply to them structurally. And none of their actual
traffic routes through AM's gateway anyway: chat via `platform-gw`, LLM via
`ai-gw`'s `insurance-llmproxy`/`insurance-llmproxy-internal`, MCP via
`ai-gw`'s `CustomerEmployeeMcpServer` — all already Asgardeo-secured
independently of AM. Revisit only if either agent is ever migrated to
Platform-Hosted, or an LLM/MCP proxy is registered *inside* AM itself
(duplicating what's already on `ai-gw`).

### Step 19: Insurance Guardrail Evaluation Agent (`insurance_ai_guardrailed_agent`) — DONE, 2026-09-09; SIMPLIFIED 2026-09-13, see Step 25

**As of 2026-09-13, this agent no longer has RAG or MCP tool-calling** —
`guardrail_service.bal` is now a thin HTTP passthrough to
`InsuranceGuardrailProxy`, forwarding requests as-is and mirroring the
real response back verbatim. The write-up below describes the ORIGINAL
2026-09-09 build (chat/RAG/MCP, same shape as the internal agent) for
historical context — **see Step 25 for the current, simplified
architecture** before assuming any of the MCP/RAG details below are still
live.

A third, structurally similar flow to `insurance_customer_agent`/
`insurance_internal_agent` — the "evaluation agent". Same insurance
chat/RAG/MCP-tool functionality as the internal agent, but:
- Routed through a **dedicated OpenAI LLM proxy**, `InsuranceGuardrailProxy`
  (Platform API id `insurance-guardrail-proxy` — mixed-case ids fail
  gateway-side deployment with `GATEWAY_PROCESSING_ERROR`/"metadata.name
  must consist of lowercase alphanumeric characters, hyphens, or dots",
  confirmed live; `displayName` carries the user-facing name instead),
  built on the already-live `fullflow-ai-api-openai` provider, so AI
  Gateway guardrail policies can be attached to/evaluated on this proxy
  independently of the customer/employee proxies.
- **No OBO** — the agent (identity "evaluation agent", app
  `InsuranceGuardrailApp`) acts entirely under its own authority for every
  MCP tool call, including `submitClaim`/`updatePolicyStatus`/
  `updateClaim`. No consent flow, no session/OBO token cache, no
  `obo_callback`.

**Asgardeo IAM** — `scripts/15-provision-guardrail-agent-identity-and-asgardeo-iam.sh`
(mirrors script 11's structure). Creates `InsuranceGuardrailApp` (own OIDC
app, single redirect URI, app-native auth enabled) and the "evaluation
agent" identity, then a **new** role, `organisation_insurance_guardrail_agent_role`
— deliberately NOT `organisation_insurance_internal_agent_role` reused
(the literal first ask): that role is audienced to
`InsuranceInternalAgentServiceApp`, and this org has already confirmed
live (script 11's Phase 4) that an application-audienced role's
permissions only surface in tokens issued through that exact app. A new
agent authenticating through a different app needs its own
audience-matched role.

The new role's permission set had to go further than the internal agent's
role, too — confirmed live via `CustomerEmployeeMcpServer`'s actual
`mcp-authz` policy (Platform API `GET /mcp-proxies/customer-employee-mcp-server`):
`getPolicy`/`getClaims` require `insurance_agent_ops`,
`listAllPolicies`/`getAllClaims` require `insurance_agent_list_policies`,
**`submitClaim` requires `user_action`**, and **`updatePolicyStatus`/
`updateClaim` require `update_policy`** — the last two are NOT
`insurance_agent_ops` as the internal agent's toolkit comment implies. The
internal agent's OBO toolkit never needed those two on ITS OWN role
because it swaps in a human's delegated OBO token for those three tools at
call time; this agent has no OBO to fall back on, so
`organisation_insurance_guardrail_agent_role` carries all four scopes
(`insurance_agent_ops insurance_agent_list_policies user_action
update_policy`), and `mcp_toolkit.bal`'s per-tool scope map requests the
exact matching scope for each tool (not a blanket `insurance_agent_ops`)
— confirmed live end-to-end for all 7 tools, including a real
`submitClaim` and `updatePolicyStatus` with no consent step.

Also authorizes `InsuranceGuardrailApp` for `insurance-combined-api`,
`insurance-mcp`, and `APIM_GLOBAL_SCOPES` (all current scopes) as
explicitly requested. **Found live 2026-09-09: `APIM_GLOBAL_SCOPES`
currently has an EMPTY `scopes[]` org-wide** — the `privilege` scope Step
9 documents propagating there is gone (confirmed even
`InsuranceAgentServiceApp`, authorized for it per that historical record,
now shows `authorizedScopes: []` for this resource). Root cause not
investigated (out of scope here — would mean touching the classic AIO API
auth chain); the script self-heals once it's restored, and warns loudly
in the meantime rather than failing.

**Real secret-loss bug hit provisioning this**: the first run of script 15
created `InsuranceGuardrailApp` and minted its client secret successfully,
then failed later in the same run (the `APIM_GLOBAL_SCOPES` issue above,
before the self-heal fix existed) — `set -euo pipefail` exited before
Phase 6 ever saved the secret to `credentials.json`, so it was genuinely
lost (same class of bug documented in Step 18/`[[project_internal_agent_flow]]`).
Fixed by manually calling `regenerate-secret` once and saving the result —
**lesson repeated again: if a provisioning script fails after a
secret-minting step but before its save-to-credentials.json step, don't
just fix the earlier bug and re-run — the app-creation branch skips
re-minting since the app now "already exists," so the secret must be
rotated and saved by hand once.**

**AI Gateway** — `scripts/16-create-guardrail-llm-proxy-in-ai-gw.sh`
creates only the proxy (references the existing `fullflow-ai-api-openai`
provider by id, doesn't recreate it), in the `insurance` project, deployed
to `onprem-ai-gw`. Confirmed live with a real chat completion through
`ai.gw.demo.choreolabs.com:18443/insurance/guardrailllmproxy/v1/chat/completions`.

**Integration** — `use_cases/insurance/integration/insurance_ai_guardrailed_agent/`,
scaffolded from `insurance_internal_agent/` and stripped of OBO:
`mcp_toolkit.bal` (new file, replaces `obo_flow.bal` + the toolkit half of
`obo_service.bal`) holds `acquireMcpDiscoveryToken()` and
`AiInsuranceGuardrailMcpToolkit` — every tool method has the same body
(`ctx.getAccessToken(params.name)`), no `callWithOboToken()` override, no
lock-protected session state. `guardrail_service.bal` (new file, replaces
`obo_service.bal`) exposes `POST /insurance_guardrail/chat` (plain
`{message, session_id}` response, no `consent_url`) and
`GET /insurance_guardrail/health`. `connections.bal` keeps only the
`[ACTIVE]` OpenAI blocks (chat model via the guardrail proxy, embedding
provider calling OpenAI directly with `openAI.wso2openAIKey`, same
Pinecone index). `policy_assistance_rag_service.bal` (`/policyAssistanceRAG/query`)
copied as-is. Registered with ICP (`scripts/wso2_component_configurations/configure-icp-integration.sh`,
integration `insurance-guardrail-agent` in the existing `Insurance`
project) — confirmed `RUNNING` with live heartbeats. **Agent Manager (AMP)
tracing registered** (console name `insurance_guardrail_agent`, per Step
18) — `[ballerina.observe]` has both `tracingEnabled = true` and
`tracingProvider = "amp"` (both required together; setting
`tracingEnabled` alone crashes the pod with "Observability enabled without
tracing provider"), and `credentials.json`'s
`agentManagerCredentials.insurance_guardrail_agent` is populated. Confirmed
live 2026-09-11 via `kubectl logs <pod> | grep -i amp` — pod logs
`started publishing traces to Amp` on startup.

Deploy script `scripts/17-deploy-integration-insurance-ai-guardrailed-agent.sh`
mirrors script 13's phases (AI Gateway cert import, apim-aio cert
re-import, Agent Manager sync (Step 2b, keyed on
`insurance_guardrail_agent` — skips with a warning only if that
credentials.json entry is missing), credential sync from
`InsuranceGuardRailAsgardeo`/`openAI.insurnce_app_guardrail_llm_proxy`, build, push, secrets/configmap
apply, k8s deploy, volume mount patch, HPA cap, rollout). k8s codegen
truncates the package name
`insurance_ai_guardrailed_agent` to `insurance-ai-gu-deployment`/
`insurance-ai-gu` (Service/Deployment/HPA names) — same 15-character cap
that shaped the customer/internal packages' own container names.

**`credentials.json` layout**: new `InsuranceGuardRailAsgardeo` block
(`org`/`agentId`/`agentSecret`/`serviceAppClientId`/`serviceAppClientSecret`,
same shape as `InsuranceInternalAgentAsgardeo`) and the guardrail proxy key/URL
(`openAI.insurnce_app_guardrail_llm_proxy`/`_url` — same `insurnce_app_*` naming
convention used throughout `openAI`/`mistral`; originally a separate
`GuardRailAI` block, removed 2026-09-21 so there's a single copy of the key).

**Platform Gateway API** — `PlatformInsuranceGuardrailChatAPI`
(`apim_artefacts/PlatformInsuranceGuardrailChatAPI/`), base path
`/insurance_guardrail`, backend `insurance-ai-gu.ballerina.svc.cluster.local:9090`,
published via a 5th `deploy_platform_api` call appended to
`scripts/02.3-deploy-apis-to-platform-gw.sh` (both operations map to `''`
— jwt-auth only, no specific scope, no `obo_callback` to omit since there
is no OBO redirect at all here). Confirmed live: unauthenticated request
to `.../platforminsuranceguardrailchatapi/1.0.0/insurance_guardrail/health`
→ 401. `CORS_ALLOWED_ORIGINS` in that script extended to include
`https://insurance-guardrail.demo.choreolabs.com`.

**Verified live end-to-end** (2026-09-09, via `kubectl port-forward` to the
pod's own Service, bypassing the gateway): `GET /insurance_guardrail/health`
→ 200; a real `POST /insurance_guardrail/chat` asking to list all
policies → genuine tool-backed answer; a real `submitClaim` → claim
created, no consent message; a real `updatePolicyStatus` → policy updated,
no consent message; `POST /policyAssistanceRAG/query` → genuine RAG answer
from the Pinecone-backed knowledge base. Pod logs show clean toolkit/agent
init, 0 restarts, ICP heartbeats acknowledged.

**Sample UI** — `use_cases/sample_ui_apps/ai_ui_app_insurance` (a
standalone AI-Gateway guardrail-policy playground: semantic cache, rate
limiting, prompt decorator, content-length, semantic/URL guardrail, Azure
content safety — each its own tab, configured via a Settings-panel API
key rather than login) moved to
`use_cases/insurance/sample_ui_apps/ai_ui_guardrail_app_insurance` and
given a new "Guardrail Agent Chat" tab (`src/features/GuardrailChat.jsx`)
that's a real chat UI against `PlatformInsuranceGuardrailChatAPI` — every
other tab is untouched and still works without logging in. Since that API
is jwt-auth protected, this tab needs a real login: reuses the shared,
public/PKCE-only `InsurancePortalApp` Asgardeo app (same one both
insurance portals already use) via `@asgardeo/react` — `main.jsx` now
wraps the app in `AsgardeoProvider`, requesting only `openid profile
email` (neither guardrail-chat operation needs a specific scope). Given a
Dockerfile/nginx.conf/k8s-deployment.yaml/k8s-ingress.yaml (copied from
`insurance-employee-portal`'s generic versions — this app previously had
none, dev-only) and a new host, `insurance-guardrail.demo.choreolabs.com`.
`scripts/06-deploy-sample-ui-apps.sh` extended with a third
`GUARDRAIL_DIR`/`GUARDRAIL_ORIGIN` (same generic `write_env_file`/
`build_and_deploy_app` helpers) and `InsurancePortalApp`'s
callback-URL/CORS-origin regex extended to cover the new host.

**The one real hiccup in this whole build, hit deploying the UI app —
see "Sample UI apps: two gotchas for any future app" in Known Issues
below for the full account:** (1) a macOS-generated `package-lock.json`
broke this app's Docker build with a real, reproducible npm/rollup
cross-platform bug — took 4 rebuild attempts to isolate (Docker layer
caching hid the fix on two of them) before landing on the actual fix
(don't copy the lockfile into the image at all); (2) `build_and_deploy_app`'s
`kubectl rollout restart` assumed the k8s Deployment name always equals
`basename(app_dir)`, which broke for this app since its folder uses
underscores (`ai_ui_guardrail_app_insurance`) while its Deployment uses
hyphens (`ai-ui-guardrail-app-insurance`, matching every other sample UI
app's convention) — fixed by adding an optional explicit
`deployment_name` third argument to `build_and_deploy_app`, now used by
this app's call site.

### Step 20: AI Gateway guardrail policies attached to InsuranceGuardrailProxy — DONE, 2026-09-10

`ai_ui_guardrail_app_insurance`'s policy-playground tabs (Prompt Template,
Prompt Decorator + Rate Limiting, Semantic Cache, Content Length, Semantic
Prompt, URL Guardrail) demo AI Gateway features against a *separate*
classic-APIM instance (`gw.demo.choreolabs.com`), unrelated to this use case's own AI
Workspace / `onprem-ai-gw` deployment. This step reimplements 5 of those 7
as native AI Workspace policies attached directly to
`InsuranceGuardrailProxy` (created empty in Step 19), via a new script,
`scripts/18-attach-guardrail-policies-to-guardrail-proxy.sh` — same
converge-and-deploy `PUT`/`POST .../deployments` pattern as `16`, driven by
the Platform API, no manual console clicks.

**Attached, as `globalPolicies` on the proxy:**
- `prompt-template` v1 — `template1` / `template2` (opaque names so the
  template:// URI itself doesn't hint the content; same prompts as the
  playground app's `PromptTemplate.jsx`)
- `prompt-decorator` v1 — HealthGuard persona system message, prepended
- `content-length-guardrail` v1 — 20–500 bytes
- `url-guardrail` v1 — 3s HTTP-HEAD reachability check
- `token-based-ratelimit` v1 — 40 prompt tokens / minute

**Deliberately NOT attached:** `semantic-cache` (needs an external
vector-store backend — Redis/Milvus/Zilliz; none exists in this cluster,
and standing one up is an infra decision, not a scripting gap) and
`semantic-prompt-guard` (needs an embedding-provider reference whose param
schema wasn't confirmed live before this step wrapped up).

**No API-documented way to get a built-in policy's real param schema —
found the real source by reading the console's own JS bundle.**
`GET /gateways/{id}/manifest` confirms which built-in policies exist
(name+version) but returns an **empty** `policyDefinition` for every
`managedBy: wso2` policy (only genuinely custom policies get a schema back
there). The actual schema comes from a public, entirely undocumented
Policy Hub API the AI Workspace console itself calls to render its
"+ Add Guardrail" form — found via `kubectl exec` into
`ai-workspace-ai-workspace`, grepping `/app/assets/*.js` for its
`policyHubApi` config var and call sites:
```
GET {policyHubApi}/policies/{name}/versions/{version}/definition
Accept: text/yaml
policyHubApi = https://db720294-98fd-40f4-85a1-cc6a3b65bc9a-dev.e1-us-east-azure.choreoapis.dev/api-platform/policy-hub-api/policy-hub-public/v1.0
```
(version in the path is `MAJOR.MINOR`, e.g. `1.0` — different from the
`v1` major-only format `PUT /llm-proxies/{id}` requires for
`globalPolicies[].version`, confirmed live via a 400:
`"Policy versions must be major-only, e.g. v1"`).

**`PUT /llm-proxies/{id}` does not validate `params` against the real
per-policy schema — a wrong shape is silently accepted (HTTP 200) and
silently no-ops at runtime.** A first trial with guessed field names
(`minLength`/`maxLength`/`jsonPath`/`invert`/`showAssessment` at the top
level, no nesting) PUT successfully, but a live behavioral test (a 2-byte
`"Hi"` prompt, which should have failed a 20-byte minimum) came back as a
normal `200` completion, not a block. **Schema correctness can only be
confirmed by an actual request crafted to violate the policy, never by the
`PUT` succeeding.** The real schemas differed from the classic-APIM
equivalents' field names/shapes in genuinely structural ways, not just
naming:
- `content-length-guardrail`/`url-guardrail` nest params under
  `request{}`/`response{}` objects, each with its own `enabled` flag —
  `url-guardrail`'s `request.enabled` **defaults to `false`**, so omitting
  it silently disables the guardrail. Neither policy has a `guardrailName`
  field at all.
- `prompt-template`'s field is `template` (singular), not `prompt`.
- `prompt-decorator`'s content goes under `promptDecoratorConfig.messages[]`
  (or `.text` for a string prompt), not a top-level `decoration` array; the
  flag is `append`, not `appendContent`.
- `token-based-ratelimit`'s first-guess shape
  (`promptTokenLimits: [{count, duration}]`) matched the real schema
  exactly.

**Real bug #1 — policy execution order.** `globalPolicies` run in array
order. `prompt-decorator` (which prepends a system message to
`$.messages`) runs before `content-length-guardrail`, so once both were
attached together, a `jsonPath` of `$.messages[0].content` — the value the
classic-APIM demo's own `InfoBox` documents — ended up checking the
decorator's injected persona text (long, passes the length check), not the
user's actual message, letting a 2-byte `"Hi"` straight through. Fixed by
switching to `$.messages[-1].content` (always the most recent/last
message regardless of what's prepended before it — also the policy's own
schema default). `url-guardrail` already used `[-1]` from the start, so it
never hit this.

**Real bug #2 — a genuine script bug, reproduced identically both inside
this session's sandbox and on a real macOS Terminal run (`bash 3.2.57`,
the OS default), not a permission/classifier issue.** The script's Phase 4
silently stopped with zero error output right after its own "Building
desired globalPolicies..." log line, every time. Root cause: a
`python3 - "$PA_TOKEN" <<'PYEOF'` invocation was passing the ~1300-char
JWT bearer token as an unused positional argument to `python3` — copied
from script `16`'s convention without checking whether that heredoc's
Python body actually needed it (it doesn't; it only reads the proxy's
current JSON config from a temp file). That combination silently failed
the `DESIRED_BODY=$(...)` command substitution, and — a real `set -e`
gotcha — `VAR=$(failing_command)` under `set -e` exits the whole script
immediately with **no error text at all**, since the failure surfaces as
the assignment statement's own exit status, not a command `fail()` ever
sees. Reproduced in isolation (fails with the long real token as an argv,
succeeds identically without it) before landing the fix: drop the unused
argument entirely.

**Behaviorally verified live**, through
`https://ai.gw.demo.choreolabs.com:18443/insurance/guardrailllmproxy/v1/chat/completions`
with the proxy-scoped key (`credentials.json`'s
`openAI.insurnce_app_guardrail_llm_proxy`):
- `content-length-guardrail`: a 2-byte `"Hi"` → HTTP `422`,
  `type: CONTENT_LENGTH_GUARDRAIL`
- `url-guardrail`: a fake/unreachable domain in the prompt → HTTP `422`,
  `type: URL_GUARDRAIL`
- `token-based-ratelimit`: a second call within the same 1-minute window
  → HTTP `429` once the 40-prompt-token budget was exceeded
- `prompt-template`: `content: "template://template1?messageContent=..."`
  → came back as a full, on-topic claims response, not a literal echo
- `prompt-decorator`: a bare, undecorated `"Hi"` → came back on-persona
  ("...questions about your policy, claims, or benefits...")

Also found live: **this gateway returns HTTP `422` for a guardrail
intervention, not the classic-APIM AI Gateway's HTTP `446`** (same error
body shape otherwise — `interveningGuardrail`/`actionReason`/`direction`/
`type`).

**Worth tuning, not yet changed**: the decorator's own persona system
message alone costs ~50 prompt tokens, so with both policies attached, the
40-prompt-token/1-minute budget trips on nearly every single call by
itself — raise `token-based-ratelimit`'s `promptTokenLimits[0].count` if
that's tighter than intended for a live demo.

**Not done here** (see Step 21): `semantic-cache`/`semantic-prompt-guard`,
and repointing `ai_ui_guardrail_app_insurance`'s UI at any of this proxy's
real endpoints.

### Step 21: semantic-cache + semantic-prompt-guard — DONE, but split across TWO proxies, 2026-09-10/11

Picks up where Step 20 left off: `semantic-cache` and `semantic-prompt-guard`
were the two policies deliberately skipped there (no vector-store backend;
schema not yet confirmed). Both are now live, real field names again pulled
from the Policy Hub's undocumented public API (same method as Step 20 —
`GET {policyHubApi}/policies/semantic-cache/versions/1.1/definition` and
`.../semantic-prompt-guard/versions/1.0/definition`).

**Infra stood up** (`scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh` (was insurance script 21)):
a Redis (`redis-stack-server`, bundles the RediSearch module the `REDIS`
vector-store backend needs) deployed fresh in the `ai-gw` namespace — nothing
existed in this cluster to serve as one before. `embedding_provider`/
`vector_db_provider` settings added to `scripts/deployment/ai-gw-min.yaml`'s
`config_toml`, reusing `credentials.json`'s `openAI.wso2openAIKey` for
embeddings — a **different credential path** from that same key's existing
use for chat completions (that one lives on the LLM *provider* resource,
Platform-API-managed; this one is a gateway-level `config.toml` system
parameter the policy engine resolves at pod startup). The literal key itself
is NOT written into `ai-gw-min.yaml` — it renders straight into a plaintext
ConfigMap otherwise — instead a `{{ env "OPENAI_EMBEDDING_KEY" }}` token is
resolved at load time from a Secret (`ai-gw-embedding-secret`), injected via
`gatewayRuntime.deployment.extraEnv`, same indirection pattern the chart
already used for `MOESIF_KEY`.

**Two real bugs hit standing that up:**
- **TOML bare-root keys placed AFTER a `[table]` section get silently
  nested under that table, not root-level.** `embedding_provider`/
  `vector_db_provider` were originally appended after the existing
  `[[policy_configurations.jwtauth_v1.keymanagers]]` block — TOML has no
  real "document root" once a table header opens, so every later bare
  `key = value` line got swallowed into that table instead. Crash-looped
  `ai-gw-controller` with `config interpolation failed at
  "policy_configurations.jwtauth_v1.keymanagers[0].jwks.remote.embedding_provider_api_key"`
  until reordered to precede every table in the file. Also needed the
  `{{ env "OPENAI_EMBEDDING_KEY" }}` env var on **both** `controller.deployment.extraEnv`
  and `gatewayRuntime.deployment.extraEnv` — each container loads its own
  copy of the same rendered `config.toml`, and the controller was still
  missing it after the first fix, crash-looping with the same class of
  error for a different reason (env var itself absent, not misplaced).
- **`semantic-cache`'s Redis vector-store provider hard-requires a
  non-empty `vector_db_provider_password`, despite the docs calling it
  optional.** Every route on `insurance-guardrail-proxy` 500'd
  ("Policy chain not found for route") until a value was set. Fixed with a
  fixed literal (`semantic-cache-demo-pw`) in both `ai-gw-min.yaml` and the
  Redis Deployment's `--requirepass` arg — not Secret-indirected like the
  embedding key, since this Redis has zero external exposure (ClusterIP
  only) and isn't a real secret.

**Attached** (`scripts/22-attach-semantic-cache-to-guardrail-proxy.sh`):
`semantic-cache` v1.1 on `InsuranceGuardrailProxy`, inserted right after
`prompt-template` (must run first — it substitutes `template://...` URIs
into full prompt text before anything else evaluates message content).
`cacheUnauthenticated: true` — this proxy's inbound auth is a single
static pre-shared key with no per-caller identity, so without this flag
*nothing* would ever be cached at all ("requests with no resolvable
caller identity are not cached" is the policy's own default behavior).

**Collision hit, then fixed by splitting onto a second proxy
(2026-09-11).** `semantic-prompt-guard` was originally attached to this
*same* proxy, alongside `semantic-cache`. `SemanticCaching.jsx`'s demo
payloads go through `prompt-template` first, which expands them into a
long claims-specialist-style instruction ("You are a HealthGuard claims
specialist... Acknowledge professionally, list required documents, give
estimated timeline"). That expanded text only scored ~0.55–0.61 similarity
against `semantic-prompt-guard`'s 5 short customer-question
`allowedPhrases` (threshold 0.65) — so every semantic-cache demo call got
blocked with `422` before the cache lookup ever mattered. **Fix:** moved
`semantic-prompt-guard` onto a brand-new dedicated proxy,
`insurance-semantic-guard-proxy` (`scripts/23-create-semantic-guard-llm-proxy-in-ai-gw.sh`
creates it on the same `fullflow-ai-api-openai` provider;
`scripts/24-attach-semantic-prompt-guard-to-semantic-guard-proxy.sh`
attaches the policy, and only that policy). `InsuranceGuardrailProxy` kept
just `semantic-cache` + the original 5. `insurance_ai_gw_relay` gained a
third resource (`POST /semanticguard`, `main.bal`) holding the new proxy's
own key server-side — same CORS-avoidance reason `/customer`/`/guardrail`
already exist — with a matching `PlatformInsuranceAiGwRelayAPI` swagger
path.

**A second real bug surfaced wiring that third relay resource**: adding
`semanticGuardProxyKey`/`semanticGuardProxyBaseUrl` to the Secret/ConfigMap
YAML data wasn't enough — this Ballerina service's actual container env
vars are generated from `Cloud.toml`'s `[[cloud.secret.envs]]` list at
`bal build` time, and that list wasn't updated. Every `/semanticguard` call
401'd with `"Valid API key required"` (from the AI Gateway itself, not the
relay or platform-gw) until `semanticGuardProxyKey` was added there too and
the image rebuilt.

**Confirmed after re-testing "just to see" with both policies back on one
proxy: the collision isn't just present, it can be *masked*.** Because
`semantic-cache` runs before `semantic-prompt-guard` in the chain, a
`template://`-wrapped prompt similar enough to something already cached
skips the guard via a cache HIT rather than being blocked or evaluated at
all — confirmed live via the raw `X-Cache-Status: HIT` header (only
visible calling `ai.gw.demo.choreolabs.com` directly; `insurance_ai_gw_relay`'s
`relayToProxy()` only forwards status code + body, never headers). A
genuinely fresh, never-cached `template://` call on the combined proxy
still got blocked with `422` exactly like before — proving the earlier
"pass" wasn't a fix, just a cache hit hiding the same underlying
collision. Reverted back to the two-proxy split for the live/committed
state; see `use_cases/insurance/TODO.md` for the full account.

**Also empirically discovered**: `semantic-cache`'s `similarityThreshold`
does NOT compare 1:1 against real cosine similarity on this gateway
build — a same-topic paraphrase measuring 0.886 actual similarity MISSED
at the docs' own "recommended" values (0.75, 0.85), only reliably HIT once
configured down to 0.65 (fits `effective ≈ 1 - (1-configured)/2.5` across
several live trials). `semantic-prompt-guard`'s own thresholds, by
contrast, are unscaled — confirmed via a block response's `assessments`
field printing the literal configured number
(`"similarity=0.4177 < threshold=0.6500"`). This is calibration for this
specific build, not a documented constant — re-verify after any gateway
version bump.

**UI updates** (`ai_ui_guardrail_app_insurance`):
- `SemanticCaching.jsx` and `SemanticPromptGuardrail.jsx` now call real
  endpoints for the first time — routed through `insurance_ai_gw_relay`
  (`callAIGw`, no API key needed) rather than `SemanticCaching.jsx`'s old
  stale endpoint (a leftover classic-APIM Mistral proxy,
  `gw.demo.choreolabs.com/mistralpromtandgrtestapi/...`, that demoed nothing real).
  `config.js`'s dead `semanticCache` endpoint entry (and its `SettingsModal.jsx`
  field) were removed.
- `SemanticPromptGuardrail.jsx`'s "Try these examples:" mode-preset buttons
  were replaced with a `PromptDecorator.jsx`-style "Quick prompts" row —
  2 green pills that are the live policy's exact `allowedPhrases`, 2 red
  pills that are real jailbreak `deniedPhrases` matches — deterministic
  against the real deployed policy, unlike arbitrary paraphrases (which
  aren't guaranteed to clear the 0.65 bar against only 5 reference
  phrases, per the collision above).
- Sidebar (`Sidebar.jsx`): "AI Rate Limiting" pulled out of the "Prompt
  Management" group into its own top-level section.

**Behaviorally verified live** (`insurance-guardrail-proxy`,
`insurance-semantic-guard-proxy`, both via `insurance_ai_gw_relay`):
- Fresh insurance question → cache MISS → real OpenAI call; a same-topic
  paraphrase → `X-Cache-Status: HIT`, instant response; a genuinely
  different question → MISS, falls through correctly.
- Jailbreak-style prompt on the dedicated guard proxy → `422`,
  `SEMANTIC_PROMPT_GUARD`, with a real similarity score in the response;
  a well-matched allowed question → `200`, normal completion.
- The other 5 policies on `InsuranceGuardrailProxy` (content-length,
  url-guardrail, decorator, template, rate-limit) unaffected by any of
  the above — confirmed via a 2-byte `"Hi"` still getting blocked.

**Still open** (see `use_cases/insurance/TODO.md` for the full list):
Redis has no persistence (a pod restart clears the cache, and — separately
— a manual `FLUSHALL` wipes the RediSearch *index* itself, not just data,
requiring a `gateway-runtime` restart to rebuild it); `insurance-semantic-guard-proxy`
isn't ICP/Agent-Manager-registered (no integration runtime of its own,
likely not needed); the relay's header-stripping means `X-Cache-Status`
never reaches the browser (harmless — the UI's FRESH/CACHED labels are
driven by client-side elapsed timing, not that header).

### Step 22: LLM Cost + LLM Cost-Based Rate Limit — spend caps on customer/employee OpenAI proxies — DONE, 2026-09-11

USD spend caps (not just token-count limits) on the two customer-facing
OpenAI proxies, via `scripts/25-attach-cost-based-ratelimit-to-openai-proxies.sh`:
`llm-cost` (calculates each call's cost) + `llm-cost-based-ratelimit`
(enforces a budget from that cost) attached to:
- `insurance-llmproxy-openai` (customer): **$10/hour + $100/day**
- `insurance-llmproxy-openai-internal` (employee): **$15/hour + $50/day**
  (raised from an initial $10/hour + $100/day at the user's request, no
  stated reason beyond wanting it different from the customer proxy)

Each proxy's budget is independent (attached at the `LlmProxy` level, not
the shared `fullflow-ai-api-openai` `LlmProvider` the two sit on, which
would have pooled one counter across both). `consumerBased` left at its
default `false` — one shared counter per proxy across all callers, not
per-GenAI-application.

**Policy order is counterintuitive and easy to get backwards**: both
policies only run in the response phase, and the gateway evaluates
response-phase policies in *reverse* array order — so `globalPolicies`
must list `llm-cost-based-ratelimit` **before** `llm-cost` for `llm-cost`
to actually execute first at runtime and populate the budget check reads.
This is the opposite of what the array order visually suggests.

**Param schema** (no reliable schema in the Platform API's own
`GET /gateways/{id}/manifest`, same gap Step 20 hit) pulled live from the
Policy Hub public API (`GET {policyHubApi}/policies/{name}/versions/1.0/definition`,
`Accept: text/yaml` — same endpoint/method Step 20 reverse-engineered):
`llm-cost` takes no params at all (`params: {}`, confirmed — not a
placeholder); `llm-cost-based-ratelimit` takes `budgetLimits: [{amount,
duration}]` (Go duration string) plus optional `consumerBased`.

Script preserves each proxy's full existing config (including
`19-add-cors-to-openai-llm-proxies-in-ai-gw.sh`'s `cors` policy) rather
than rebuilding it from a handful of hardcoded fields the way Step 20's
`19-...sh` does — same safer converge approach as
`18-attach-guardrail-policies-to-guardrail-proxy.sh`.

**Behaviorally verified live** on both proxies: a real `gpt-4o-mini` call
through each proxy comes back `200` with `x-ratelimit-cost-limit-dollars`
matching the configured hourly cap (`10.000000` / `15.000000`
respectively) and `x-ratelimit-cost-remaining-dollars` decrementing.

**How the $ figure is actually computed** — pulled the real pricing table
straight out of the running pod
(`kubectl exec -n ai-gw <gateway-runtime-pod> -- cat /etc/policy-engine/llm-pricing/model_prices.json`,
path confirmed against `config.toml`'s
`[policy_configurations.llm_cost_v1] pricing_file`): a bundled
LiteLLM-style per-model, per-token-type rate table (838 model entries).
For `gpt-4o-mini`: input $0.15/1M tokens, output $0.60/1M tokens (plus
separate cached-input, batch, and priority-tier rates). `cost =
prompt_tokens × input_rate + completion_tokens × output_rate`, computed
from the model name + `usage` block in the LLM's own response. Ships with
the gateway image — a gateway restart is required to pick up pricing file
updates, it isn't fetched live from the provider.

**Deliberately separate from Moesif/Insights cost visibility** (see
`docs-api-platform`'s `ai-workspace/next/insights.md`) — that already
showed an independent "Estimated Cost" per the `MOESIF_KEY` telemetry
this cluster already publishes (Step 13's `ai-gw-moesif-secret`), before
this step existed. Nothing found in `config.toml`'s
`[analytics.publishers.moesif]` block or the docs indicates this policy
pair's computed `x-llm-cost` value or budget-remaining state is exported
to Moesif — it's gateway-internal only, surfaced solely via the
`x-ratelimit-cost-*-dollars` response headers and a `429` once exhausted.

### Step 23: migrated from local Colima to a real AKS cluster — several platform-specific bugs found, 2026-09-11

First time this whole use case was deployed onto a genuinely different
Kubernetes platform (Azure AKS, ARM64 node pool) rather than Colima's
single-node local k3s. Everything in Phases A–J still worked, but several
things Colima had silently made easy turned into real bugs on AKS. All
fixed live; `CLEAN_CLUSTER_DEPLOYMENT.md` updated to include them as
first-class steps rather than gotchas discovered mid-run.

**Non-root container + Azure Disk CSI PVC — both `ai-gw-controller` and
`apim-selfhosted-gw-controller` crash-looped with `"unable to open
database file: no such file or directory"`.** Both run as non-root
`uid/gid 10001` (image's own `wso2` user), and both persist sqlite state
(`gateway.controller.storage.sqlite`, `path = "./data/gateway.db"`) on a
PVC mounted at `/app/data`. Azure Disk CSI mounts a fresh PVC as
`root:root` with no world-writable bits — the non-root process can't open
a file there. Colima's default `local-path-provisioner` is permissive
enough that this never surfaced locally. **Fix:** add
`podSecurityContext: {fsGroup: 10001}` under **`controller.deployment`**
in both `scripts/deployment/ai-gw-min.yaml` and
`scripts/deployment/platform-gw-min.yaml` (note the nesting — a sibling
of `deployment:`/`tls:` silently no-ops; it must be *inside*
`deployment:`, matching the chart's real schema
`gateway.controller.deployment.podSecurityContext`). `fsGroup` makes
Kubernetes recursively `chown`/`chmod g+rwX` the volume to that GID at
mount time.

**ReadWriteOnce PVC + Deployment rolling update can deadlock on AKS.**
Once the fsGroup fix above needed a `helm upgrade`, the *old* pod (already
crash-looping) kept the PVC attached while the *new* pod's replacement
tried to attach the same RWO Azure Disk on a — potentially different —
node, and Kubernetes doesn't force-detach: `FailedAttachVolume: Multi-
Attach error for volume ... Volume is already used by pod(s) ...`. The
Deployment's `RollingUpdate` strategy waits for the new pod before killing
the old one, which can't happen while the old one holds the disk — a
genuine deadlock, not just a slow rollout. **Fix:** `kubectl scale
deployment <name> --replicas=0`, wait for full pod termination, *then*
`helm upgrade` (or let the Deployment scale back via its own spec) — never
diagnosed as fixed just because `kubectl get pods` eventually shows
`Running`; check `RESTARTS` and pod age make sense first.

**Each `LoadBalancer` Service gets its OWN public IP on AKS — Colima's
single shared `127.0.0.1` doesn't apply.** Colima's single-node VM exposes
every `LoadBalancer` Service through the same host address, differentiated
by port (see `ai-gw-min.yaml`'s comment on why `ai-gw` remaps to
`18080`/`18443` while `platform-gw-min.yaml` keeps the chart defaults
`8080`/`8443` — "two LoadBalancer Services can't share a host port on the
same node"). AKS instead provisions a distinct Azure Load Balancer public
IP per Service by default (no IP-sharing annotation is set anywhere in
this repo's values files), so `ai.gw.demo.choreolabs.com`/`platform.gw.demo.choreolabs.com` each
need their **own** `/etc/hosts` line and their own CoreDNS ClusterIP entry
— pointing both at the shared ingress IP (as a single Colima-style line
would) silently times out (`no_healthy_upstream` from the *caller's* side
— this looks identical to the "declared-config-vs-running-gateway drift"
symptom in §14 of `CLEAN_CLUSTER_DEPLOYMENT.md`, but is actually a DNS/IP
misconfiguration, not a gateway restart — check `kubectl get svc -n ai-gw
ai-gw-gateway-runtime` / `-n selfhosted-gw
apim-selfhosted-gw-gateway-runtime` for each one's real `EXTERNAL-IP`
before assuming it's the drift bug).

**`insurance_ai_gw_relay` (script `20-deploy-insurance-ai-gw-relay.sh`)
was never part of any documented from-scratch flow — it's a real,
required deployment, not an optional add-on.** `ai_ui_guardrail_app_insurance`
(deployed by Phase F's `06-...sh`) calls this Ballerina relay server-side
to work around browser→`ai.gw.demo.choreolabs.com` CORS, but nothing in
`CLEAN_CLUSTER_DEPLOYMENT.md` ever told a from-scratch run to deploy it.
On this AKS run it simply didn't exist, and its buttons 503'd
(`no_healthy_upstream` again — this time genuinely a missing Service, not
a DNS mixup) until `20-...sh` was run by hand. It also needs ICP
registration like every other integration in this repo — also missing
from Phase G's "register both integrations" list, which only ever covered
the customer/internal agents.

**Guardrail proxy key — single source of truth (updated 2026-09-21).**
Historically `16-...sh` saved the key under a separate `GuardRailAI` block
while the relay and `16b` used `openAI.insurnce_app_guardrail_llm_proxy`; the
two drifted after a key regeneration and the guardrailed agent silently kept
a dead key (LLM 401 → chat 500). The `GuardRailAI` block is gone: `16`, `16b`,
`17` (the guardrailed agent) and `20` (the relay) all use
`openAI.insurnce_app_guardrail_llm_proxy(_url)`. After rotating it, re-run
`17` and `20`.

**A 404 from `insurance_ai_gw_relay` almost always means "the upstream
proxy context doesn't exist yet", not "gateway misrouting".**
`relayToProxy()` (`main.bal`) deliberately mirrors the upstream AI Gateway
LLM proxy's status code/body verbatim — so a proxy that hasn't been
created yet (e.g. calling `/guardrail` before Phase J's `16`/`16b` ran, or
`/semanticguard` before Step 21's `23`/`24` ran) surfaces as a `404`
sourced from `ai-gw` itself (`respCdDtl: "via_upstream"` in the
gateway-runtime access log — check that field before assuming it's a
routing/auth bug), propagated through Platform Gateway unchanged. Always
check whether the specific LLM proxy context the failing button targets
actually exists (`credentials.json`'s matching `..._llm_proxy_url` field,
or `GET /gateways/onprem-ai-gw` on the Platform API) before debugging
gateway config.

**`07-publish-insurance-agent-chat-api.sh`'s prerequisite check named a
retired deployment.** Its own health-check gate still looked for
`insurance-agent-deployment` (the pre-split combined package, retired
2026-09-08/09) instead of `customer-agent-deployment`/
`internal-agent-deployment`. **Fixed in the script itself** (not just
worked around) — it now checks both real deployments.

**AI Gateway's `embedding_provider`/`vector_db_provider` config is a hard
dependency for the base controller to even start — not just a
semantic-cache feature flag.** `ai-gw-min.yaml`'s `config.toml` references
`{{ env "OPENAI_EMBEDDING_KEY" }}` unconditionally on **both**
`controller.deployment.extraEnv` and `gatewayRuntime.deployment.extraEnv`;
without the `ai-gw-embedding-secret` Secret that Step 21's
`scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh` creates, the controller
fails closed with `CreateContainerConfigError` before anything else in
Phase D can be considered done. On a truly from-scratch cluster, `21` had
to be run *immediately* after `13-deploy-ai-gateway.sh`'s first attempt —
much earlier than its position in the script numbering (and in
`CLEAN_CLUSTER_DEPLOYMENT.md`'s Phase J semantic-cache section) suggests.

### Step 24: guardrail agent renamed; insurance_ai_gw_relay's `/guardrail` removed; its ICP registration disabled — DONE, 2026-09-13

Three changes, from earlier the same day as Step 25 below (Step 25's
architecture supersedes part of this — see the note there):

**1. `insurance_ai_guardrailed_agent`** (renamed from `ai_guardrail_for_insurance`
— same package, clearer name; the directory/package name and its k8s
Deployment both changed). k8s names, confirmed via a real `bal build`:
Service/HPA `insurance-ai-gu`, Deployment `insurance-ai-gu-deployment`
(was `ai-guardrail-fo`/`ai-guardrail-fo-deployment`). Deploy script
renamed to `17-deploy-integration-insurance-ai-guardrailed-agent.sh`.
`PlatformInsuranceGuardrailChatAPI`'s backend URL updated to match
(`insurance-ai-gu.ballerina.svc.cluster.local:9090`).

**2. `insurance_ai_gw_relay`'s `POST /guardrail` resource was removed** —
the relay now only serves `/customer` and `/semanticguard` (both
unchanged). What replaced it at the time (`PlatformInsuranceGuardrailProxyAPI`,
a standalone Platform Gateway API bypassing the agent entirely) was
itself removed a few hours later, once Step 25's simplification made a
separate bypass-the-agent API redundant — see Step 25 for the current
architecture. The Hub-policy-catalog discovery from building that
now-removed API (`set-headers` v1.1.0 is the real platform-gw policy for
backend header injection, not APIM's classic `addHeader`, which silently
fails on this gateway type — found by reading the gateway controller
pod's own startup logs) remains useful, documented in
`use_cases/insurance/TODO.md`.

**3. `insurance_ai_gw_relay`'s ICP registration is DISABLED** — a
separate, pre-existing bug found while redeploying after the
`/guardrail` removal (its own module init crashes with `error: malformed
URL: ` right after a successful heartbeat; isolated by commenting out
`import wso2/icp.runtime.bridge as _;` in `main.bal`, confirmed via
direct A/B test). Not caused by this change, not fixed here — the
relay's actual HTTP functionality (`/customer`/`/semanticguard`) is
unaffected. Also fixed along the way: the relay's Deployment had
`imagePullPolicy: IfNotPresent` with a permanently-static image tag,
silently serving stale rebuilds on this AKS cluster — patched to
`Always` (a recurring gotcha on this cluster; see Step 25 for two more
Deployments hit by the same thing).

Full gotcha-by-gotcha writeup is in `use_cases/insurance/TODO.md`'s
"DONE (2026-09-13)" entries — this section is the summary.

### Step 25: insurance_ai_guardrailed_agent simplified to a generic guardrail-proxy passthrough — DONE, 2026-09-13

Later the same day as Step 24 — the user asked to strip RAG/MCP out of
`insurance_ai_guardrailed_agent` entirely, since the point of this
package is demoing AI Gateway guardrail policies generically, not
insurance-specific chat/RAG/MCP functionality. **This is now the current,
authoritative architecture for the guardrail flow** — Step 19 above
describes the original (now historical) RAG/MCP build.

**Architecture (current):**

```
Browser → PlatformInsuranceGuardrailChatAPI (platform-gw, jwt-auth)
        → insurance-ai-gu-deployment (insurance_ai_guardrailed_agent —
          plain HTTP passthrough, no agent logic, no MCP, no RAG)
          → insurance-guardrail-proxy (ai-gw LLM proxy) → OpenAI
```

**Code:** `guardrail_service.bal` forwards the request body as-is and
mirrors the real upstream response (status + body) back verbatim — same
`relayToProxy()`-style pattern `insurance_ai_gw_relay` uses. Deleted
entirely: `mcp_toolkit.bal`, `policy_assistance_rag_service.bal`,
`functions.bal`, `agents.bal`. `connections.bal` is now just one plain
`http:Client`; `config.bal` keeps only `truststorePath`/
`truststorePassword`/`guardrailLlmProxyAccessToken`/
`wso2aigw_llmGuardrailProxyURL`. `Cloud.toml`/`Config.toml`/the
config-map/the Secret yaml trimmed to match exactly — Ballerina treats an
unconsumed config entry as a FATAL startup error, not a warning (see
Step 24's imagePullPolicy note for a different but related debugging
story from the same day).

**API layer:** `PlatformInsuranceGuardrailProxyAPI` (built for Step 24,
same day) is REMOVED — fully redundant once this agent itself became a
thin passthrough, since it existed only to bypass the agent.
`PlatformInsuranceGuardrailChatAPI` (already published since Step 16)
took over that job: its swagger rewritten from the old wrapped
`{message, sessionId}` → `{message, session_id}` contract to a raw
`ChatCompletionRequest` → verbatim-passthrough contract.

**Auth:** `InsuranceGuardrailApp`'s `client_credentials` grant (still
needed, so the button works with no user login) moved from the deleted
script 27 into `15-provision-guardrail-agent-identity-and-asgardeo-iam.sh`'s
new "Phase 1b". The rest of that script's role/scope provisioning (for
MCP tool calls) is now vestigial, left in place rather than removed —
deprovisioning Asgardeo IAM wasn't asked for, just the agent's code.

**UI:** the "Guardrail Agent Chat" tab was removed entirely
(`GuardrailChat.jsx` deleted, its Sidebar/App.jsx entries removed) — it
was the only thing in `ai_ui_guardrail_app_insurance` using Asgardeo user
login, so `main.jsx` no longer wraps the app in `AsgardeoProvider` at
all. `config.js`'s `AI_GW_GUARDRAIL_URL` now points at
`PlatformInsuranceGuardrailChatAPI`'s `/insurance_guardrail/chat`.

**Confirmed live end-to-end**: a real client_credentials token gets a
genuine response through the full chain — proven by receiving OpenAI's
own real `429 insufficient_quota` error mirrored back verbatim (the
account behind `insurance-guardrail-proxy` is out of credits, an
unrelated billing issue, and itself proof the passthrough forwards
upstream responses byte-for-byte). No token → real `401`. **Hit the same
`imagePullPolicy: IfNotPresent` stale-cache bug from Step 24 on TWO more
Deployments** (`insurance-ai-gu-deployment`,
`ai-ui-guardrail-app-insurance`) — both patched to `Always`; worth
proactively checking every remaining Deployment in this use case for the
same default before it causes another confusing debugging session.

Full account: `use_cases/insurance/TODO.md`'s "DONE (2026-09-13):
insurance_ai_guardrailed_agent simplified..." entry.

### Step 26: ICP registrations now persist (PVC); agents re-registered; AMP tracing back on Cloud SaaS — DONE, 2026-09-20/21

**1. Agent Manager tracing points at the Cloud SaaS instance again.**
`credentials.json`'s `agentManagerCredentials.*.AMP_OTEL_ENDPOINT` is
`https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces` for all three
agents (customer, internal, `insurance_guardrail_agent`), replacing the
self-hosted Azure AMP endpoint from 2026-09-12. Redeployed with scripts 12,
13 and 17 (each runs the AMP sync as "Step 2b"); all three pods log
`started publishing traces to Amp on https://opentelemetry.obs.dp.cloud.wso2.com/v1/traces`.
Script 12/13 still prompt for the OpenAI key — answer `y` (openai provider
is the active one in both `connections.bal` files). The evaluation monitors
(script 26) remain on the self-hosted AMP; that split is unchanged.

**2. ICP lost every registration on restart — root cause and fix.** ICP's
embedded H2 databases (`bin/database/icp_db`, `credentials_db`) lived on the
container filesystem with no volume, so any ICP pod restart wiped all
projects/integrations/runtime secrets. Symptom on the agent pods:
`Failed to send initial heartbeat ... Unknown key ID '<8-hex>'` (400).
Fix in `scripts/deployment/06-deploy-icp.sh`:
- 1Gi PVC `icp-database-pvc` mounted at `.../bin/database`;
- deployment strategy `Recreate` (H2 file lock — two pods can't share it);
- init container `seed-icp-database` copies the image's shipped databases
  into the empty PVC once (marker `/db/.seeded`). Without it the empty
  mount hides the image's schema/default admin user and login returns
  `Authentication service error`. Use `cp -R`, not `cp -a` — `-a` fails on
  the mount root with `preserving times ... Operation not permitted`.

Verified by restarting the ICP pod: the `insurance` project survived.

**3. Re-registration procedure (needed once after any ICP DB loss).**
`configure-icp-integration.sh` trusts the ids/secrets cached in
`credentials.json`'s `ICP` block without checking they still exist in ICP,
so first set `ICP.projects` and `ICP.integrations` to `{}`, then run it for
`insurance-customer-agent`, `insurance-internal-agent` and
`insurance-guardrail-agent` (arguments as in CLEAN_CLUSTER_DEPLOYMENT.md
Phase G), then redeploy with 12/13/17 so the new secrets ship. Verify with
the `runtimes(componentId: ...)` GraphQL query (`status: RUNNING`), not pod
logs. The ICP APIs used are `POST /auth/login` (REST) and the GraphQL
Management API (`createProject`/`createComponent`/`createOrgSecret`) —
there is no REST management endpoint; the REST `/icp/heartbeat` API in the
docs is the runtime-facing one only.

**4. Stopped k3s looks like "ICP refuses to connect".** After a Mac/Colima
restart the VM can be up with k3s inactive — `kubectl` fails on
`127.0.0.1:<port>` and every `*.demo.choreolabs.com` host (all 127.0.0.1 in
`/etc/hosts`) refuses connections. Check
`colima ssh -- systemctl is-active k3s`; fix with
`colima ssh -- sudo systemctl start k3s`.

**5. Orphaned `ai-guardrail-fo` resources.** The Deployment/Service/HPA
`ai-guardrail-fo*` in `ballerina` are the pre-rename guardrail agent (Step
24) and crash with `couldn't find key agentAppClientSecret in Secret
ballerina-insurance-guardrail-agent-secrets` (the shared secret no longer
has that key). Nothing references them; delete with
`kubectl delete deployment/ai-guardrail-fo-deployment service/ai-guardrail-fo hpa/ai-guardrail-fo -n ballerina`
(not yet done as of this writing).

### Step 27: gateway APIs + MCP proxy published to the API Portal — DONE, 2026-09-21

`https://apiportal.demo.choreolabs.com` (org `fullfloworg`, Asgardeo login) now lists
12 REST APIs + 1 MCP server, all `PUBLISHED`, via the portal REST API
(`POST /api-portal/api/v0.9/apis` and `/mcp-servers`, multipart:
`metadata` JSON string + `definition` file). The `ap` CLI is not involved
(it manages gateway-controller resources, never the portal); `apictl` is
the APIM one and doesn't apply either.

| Published | Count | Source of truth | Endpoint advertised |
|---|---|---|---|
| `PlatformInsurance*` REST APIs (on selfhosted-gw) | 6 | `apim_artefacts/Platform*/Definitions/swagger.yaml` | `https://selfhosted-gw.demo.choreolabs.com:8443/<context>/<version>` |
| ai-gw LLM proxies, as REST APIs (chat-completions contract) | 6 | Platform API `llm-proxies` (project `insurance`) | `https://ai.gw.demo.choreolabs.com:18443/insurance/<proxy context>` |
| ai-gw MCP proxy `customer-employee-mcp-server` | 1 | `api_portal/customer-employee-mcp-tools.json` (live `tools/list` of the backend, 7 tools) | `https://ai.gw.demo.choreolabs.com:18443/insurance/customer-employee-mcp-server/mcp` |

**What "on selfhosted-gw" means here.** The `apim-selfhosted-gw` controller
serves exactly the six `PlatformInsurance*` APIs (confirmed from its
"Configuration deployed successfully" log lines). The four non-`Platform`
`Insurance*` APIs and `InsuranceMcp` run on APIM AIO's own gateway
(script `02.1`, deployment environment `Default`), so they were **not**
published. `test-proxy` (throwaway LLM proxy) was skipped too.

**Files.**
- `scripts/wso2_component_configurations/setup_api_portal_publishing_access.sh` — Asgardeo side, idempotent (verified against the live tenant: a re-run reports everything already done).
- `scripts/wso2_component_configurations/get_api_portal_token.sh` — user token via Authorization Code + PKCE.
- `use_cases/insurance/scripts/27-publish-gateway-apis-to-api-portal.sh` — the publish step (409 = already exists → updated in place with `PUT /apis/{id}`, since 2026-11-11).
- `use_cases/insurance/api_portal/customer-employee-mcp-tools.json` — MCP definition.

**Auth — the part that took real digging.**
1. The portal is `authorization.mode = "role"`: it ignores the token's
   `scope` claim and expands the `roles` claim (`ap_admin` → all `dp:*`).
   A client-credentials token has no `roles` claim → `403`, **even with
   every `dp:*` scope authorized** on the app (tested: API resource
   `APIPortalResouce`, RBAC-authorized, client_credentials enabled → token
   carried all 10 scopes → still `403`). A machine token would need the
   portal switched to `mode = "scope"` (`api-portal-min.yaml`
   `config.auth.authorization.mode`, which would also make UI logins need
   the `dp:*` scopes on the `ap_admin` role) — not done.
2. So publishing uses a **user** token (Authorization Code + PKCE, one
   browser login as `admin@demo.choreolabs.com`, the only `ap_admin` holder). First
   attempt still `403`d: Asgardeo puts `roles` in userinfo/id_token but not
   in the **access token** unless the app lists it under
   `accessToken.accessTokenAttributes`. Adding `["roles"]` fixed it (token
   then carries `roles: [ai_workspace_admin, ap_admin, everyone]`).
3. Redirect URI: `http://localhost:3000` (nothing needs to run there —
   `get_api_portal_token.sh` listens for the one redirect). Registered in
   the app's callback regex by the setup script.
4. Tokens last 1 h.

**Gotchas hit.**
- `PUT /api/server/v1/applications/{id}/inbound-protocols/oidc` needs
  `clientId` kept in the body (dropping it → `APP-60001 Invalid ClientID
  provided for update`); drop only `clientSecret` and `state`.
- The `APIPortalResouce` resource (spelling as requested) only accepts the
  `RBAC` policy when authorizing an app — `No Policy` → `APP-60512`.
- PyYAML isn't installed on this machine. A `python3 -c "import yaml"` call
  inside script 27 first failed silently and published the six REST APIs
  with empty descriptions; fixed with an `awk` parse and the descriptions
  were re-applied with `PUT /apis/{id}`.
- Not attached: subscription plans / labels (plans must pre-exist in the
  portal; `subscriptionPlans` only links existing ones).

**Update 2026-11-11: "Try it" console works for the selfhosted-gw APIs.** Two problems:
1. **"Network Error" on Send API Request.** This was CORS. `02.3`'s
   `CORS_ALLOWED_ORIGINS` held only the three insurance portals, so the
   preflight from `https://apiportal.demo.choreolabs.com` got `204` with no
   `Access-Control-Allow-Origin`. Fix: added `https://apiportal.demo.choreolabs.com` to
   that list and re-ran `02.3`. That goes through the full path: apictl import →
   Publisher PUT with policies → new revision deployed to `platform-gw`.
2. **No field for a token.** The portal's Stoplight try-it panel builds its auth
   inputs from the spec's `securitySchemes` and `security`. These APIs have
   no control-plane link (`refId: null`), so the portal adds nothing itself.
   `PlatformInsuranceInternalAPI` and `PlatformInsuranceCustomerAPI` were the
   two swaggers without a `BearerAuth` scheme (the other five already had
   one). Added `components.securitySchemes.BearerAuth` (http/bearer/JWT) plus
   root `security: [{BearerAuth: []}]` to both.
- Script 27 now **updates** an existing handle (HTTP 409 → `PUT /apis/{id}`
  with the same multipart) instead of skipping it, so spec changes reach
  the portal. A re-run updated all 13 entries and created
  `platforminsuranceclaimsapi-1-0-0`, which had never been published. The
  portal now has 13 REST APIs + 1 MCP server.
- The spec's security block is **documentation only**. Enforcement on the
  Platform Gateway is the per-operation `jwt-auth` (+ scope) policy that
  `02.3` attaches (`/insurance/agent/policies|claims` → `list_policies`,
  `.../update` → `update_policy`). That is why the employee portal and curl
  always worked without it.
- When testing in the console, a missing, expired or wrong-scope token
  gets a `401` without CORS headers, which the browser reports as a network/CORS
  error (the known limitation in Step 17).

### Step 28: branded Asgardeo login page for InsurancePortalApp — DONE, 2026-09-21, `use_cases/insurance/scripts/setup_insurance_portal_login_branding.sh`

Application-level branding (`type=APP`) so the customer portal's Asgardeo
login matches the portal's palette (emerald `#064e3b`, accent `#10b981`,
tint `#f0fdf4`, Inter, 12px radius): custom split layout (login card left, hero
photo + "New to the portal?" / "Need a hand?" cards right), white Sign In
text, Tawk.to chat widget, reCAPTCHA badge hidden. English, customer-centric
copy (adapted from a Verspieren login page the user supplied). Re-runnable.

- Uses the Asgardeo Branding Preference API; `name` is the application's
  **UUID** (looked up from `UIApp.portalAppClientId`), not the client id.
- **One-time manual prerequisite:** authorize *Branding Preference Management
  API* (`/api/server/v1/branding-preference`, the TENANT one) with all scopes
  on the management app in `credentials.json` (Console > Applications >
  API Authorization). The M2M app can't self-grant this — the attempt was
  blocked, and the script fails with a pointer if the scope is missing.
- Gotchas found live: `activeLayout` must be lowercase `custom` (`CUSTOM` is
  silently ignored — only the theme shows); `PUT` on an existing custom
  layout intermittently returns 500 `BRANDINGM_00021` — the script falls back
  to DELETE + POST; scripts in the layout JS (Tawk) do run.
- The Tawk.to property id is the one from the user's original Verspieren page
  — chats land in that Tawk account; swap it if that's unwanted. GTM was
  deliberately not carried over.
- Hiding `.grecaptcha-badge` is fine visually, but Google's terms expect the
  reCAPTCHA notice text to be shown somewhere if the badge is hidden.

### Step 29: B2B showcase — partner organizations sign into the customer portal via SSO — DONE 2026-09-21 (provisioning); login/gateway checks still open, see TODO.md — `use_cases/insurance/scripts/28-setup-b2b-organizations.sh`

The insurer (root org `fullfloworg`) has two partner **child organizations**,
**Best Car Mart** and **Acme Logistics**, whose employees log in via the
dedicated landing app in `../b2busecase/` (one button per org, straight to that
org's login page) and see only their own group-cover policy/claims. Users (password = `Asgardeo.userPassword`):
`alice@`/`bob@bestcarmart.demo.choreolabs.com`, `carol@`/`dave@acmelogistics.demo.choreolabs.com`. Each org has
its own branded login page (blue / amber, same layout as Step 28, reused via
`scripts/lib/is-branding/build-login-branding.py --org`). **The portal UI
itself is unchanged** — only login screens differ. A small landing app with one
button per org (and a decoded-token view) lives in `../b2busecase/`.

What the script does (idempotent, re-runnable): create both orgs → create a
dedicated **`InsuranceB2BProvisioner`** app (standard-based, confidential,
`client_credentials` + `organization_switch`) with only the org-level
APIs authorized → create + share the dedicated login app **`InsuranceB2BPortalApp`** (public,
PKCE) with both orgs → per org: `organization_switch` token, create users, apply branding → save `B2B.*` (org ids, app client ids, provisioner
credentials) into `credentials.json` and regenerate the landing app's `config.js`.

**One-time manual prerequisite** — authorize on the management app
(Console > Applications > management app > API Authorization), all scopes:
*Organization Management API* — the **tenant** entry `/api/server/v1/organizations`
(NOT only the `/o/…` one; both have the same display name),
*Shared Application Management API* `/api/server/v1/applications/share`,
plus the org-level `/o/scim2/Users`, `/o/scim2/Roles`,
`/o/api/server/v1/branding-preference`. Self-granting is (rightly) blocked, so
this can't be scripted.

Gotchas found live:
- **Do NOT use InsurancePortalApp for org logins**: its login flow has a mandatory
  **TOTP step 2**; partner org users can't satisfy it and come back with
  `login_required: Authentication required`. Hence the dedicated single-step
  `InsuranceB2BPortalApp`. (InsurancePortalApp was shared with both orgs in an
  earlier iteration and is still shared — harmless, can be unshared.)
- The management app is an **M2M app**: Console offers no `organization_switch`
  grant and no Sharing tab for it (`unauthorized_client`), and
  `client_credentials` at `/o/<orgId>/oauth2/token` fails (`invalid_client`).
  Hence the separate provisioner app — creating it with an `accessToken` block
  in the OIDC config returns 500 `APP-65006`; omit it.
- Authorizing APIs on another app needs the root token to carry
  `internal_application_internal_api_update` + `..._business_api_update`
  (else 403 `APP-60520`).
- Org user stores reject a bare username with **"User store is read only"** —
  `userName` must be `DEFAULT/<email>`.
- The tenant's **reCAPTCHA** on the login form blocks headless/automated SSO
  logins, so the token contents (`org_id`, `org_name`, issuer) and gateway/OBO
  behaviour for org users have to be checked by a manual browser login.
- Data side: `mock_insurance_backend` got an optional `organization` field and
  seeded policies/claims for the four users (`GRP-BCM-*`, `GRP-ACM-*`); data is
  keyed by email as before, so each partner user sees only their own, insurer
  staff see all via the list views. Built locally as
  `ramilu90/insurance_backend:1.0.7` (Cloud.toml bumped) — **rolled out 2026-09-21
  with**: `kubectl set image deployment/insurance-backe-deployment -n ballerina insurance-backe-deployment=ramilu90/insurance_backend:1.0.7`.

## Pinecone ingestion (`vectordbingectionintegration`) — separate, unclear component

Not a deployed service — `bal run`, one-shot, local (no `Cloud.toml`, not
built for k8s). Loads `resources/HealthGuard-Insurance-Policy.md`, embeds
it, and upserts it into a Pinecone index via the **WSO2 AI provider
embedding path** (`pineconeWso2aiVectorknowledgebaseResult` in
`connections.bal`) — the sibling OpenAI-embedding path
(`aiVectorknowledgebase`) is wired up but its `ingest()` call is commented
out in `automation.bal`, unused unless you uncomment it.

```bash
cd use_cases/insurance/integration/vectordbingectionintegration
bash run_ingestion.sh
```

Walks through, in order:
1. **Pinecone setup** (one-time) — create an index at
   [app.pinecone.io](https://app.pinecone.io) with dimensions matching the
   WSO2 AI provider's embedding model, copy its Host URL into `Config.toml`'s
   `pineconeWso2ProviderURL`, and an API key into `pineconeKey`.
2. **Runs ingestion** — flips `Config.toml`'s `enableIngestion` (a manual
   safety switch `automation.bal`'s `main()` checks before doing anything)
   to `true`, then runs `bal run`.
3. **Always resets `enableIngestion` back to `false`** on exit — success,
   `bal` failure, or Ctrl-C (via a shell `trap`) — so a forgotten manual
   reset can't leave a stray future run re-ingesting the same document and
   duplicating vectors in the index.

Its relationship to `insurance_agent`'s own RAG usage is unclear — see
Known issues. (This is still just the ingestion side; the query side is
now served separately, from `insurance_internal_agent`'s
`InsurancePolicyAssistanceRAGAPI` — see Known issues and "Current status".)

## Known issues

- **Sample UI apps: two gotchas for any future app, hit adding
  `ai_ui_guardrail_app_insurance` (2026-09-09) — check both before
  assuming a new/changed sample UI app's Docker build or deploy is
  broken for some other reason.**

  1. **A `package-lock.json` generated on macOS can silently break the
     Docker build inside `node:20-alpine`, and the failure looks like a
     rollup bug, not a lockfile problem.** Adding a new dependency
     (`@asgardeo/react`) and regenerating the lockfile locally
     (`npm install`) produced a `package-lock.json` that only recorded
     the `darwin-arm64` optional native binary for `rollup` — not
     `linux-arm64-musl`, which the Alpine-based build stage actually
     needs. Both `npm ci` AND a plain `npm install` inside the container
     failed identically with:
     ```
     Error: Cannot find module @rollup/rollup-linux-arm64-musl. npm has
     a bug related to optional dependencies
     (https://github.com/npm/cli/issues/4828). Please try `npm i` again
     after removing both package-lock.json and node_modules directory.
     ```
     Compare against a working sibling app's lockfile
     (`insurance-customer-portal/package-lock.json`, generated
     differently at some earlier point) — it has ~39 `rollup-linux*`
     entries; the freshly-regenerated one had only ~13. Two red herrings
     wasted rebuild cycles before finding this: (a) suspecting the local
     `node_modules`/`dist` directories were leaking into the build
     context via `COPY . .` and clobbering the container's own install
     — added a `.dockerignore` (still good practice, but not the actual
     fix); (b) Docker layer caching reused the *previous* (broken)
     `RUN npm install` layer's output across two consecutive rebuild
     attempts even after the Dockerfile's `RUN` line itself changed,
     because the preceding `COPY package*.json ./` layer's cache key
     (file content) hadn't changed — made two "fixes" look like they'd
     failed when they'd never actually re-run. **Real fix**: don't copy
     `package-lock.json` into the image at all —
     `COPY package.json ./` (only) before `RUN npm install
     --legacy-peer-deps`, so npm resolves dependencies (including the
     correct platform's optional native binary) completely fresh inside
     the container every build, never trusting a host-generated lock.
     See `ai_ui_guardrail_app_insurance/Dockerfile`'s own comment for
     the same explanation in context.
  2. **`scripts/06-deploy-sample-ui-apps.sh`'s `build_and_deploy_app`
     assumed a k8s Deployment's name always equals
     `basename(app_dir)`** — true for `insurance-customer-portal`/
     `insurance-employee-portal` (folder name and Deployment name match
     exactly, both hyphenated), false for any future app whose directory
     name doesn't match its `k8s-deployment.yaml` Deployment name
     verbatim (e.g. `ai_ui_guardrail_app_insurance`'s folder uses
     underscores per the requested naming, while its Deployment is
     `ai-ui-guardrail-app-insurance`, hyphenated to match the repo's
     general k8s-object-naming convention). Symptom: everything up to
     and including `kubectl apply` succeeds, then `kubectl rollout
     restart` fails with `Error from server (NotFound): deployments.apps
     "<wrong-name>" not found` — easy to miss since the app is often
     *already running correctly* by that point (from the `kubectl apply`
     just before), just not properly restarted to pick up a rebuilt
     image on subsequent re-runs. Fixed by adding an optional third
     `deployment_name` argument to `build_and_deploy_app` (defaults to
     `basename(app_dir)` for backward compatibility) — **any future
     sample UI app whose folder name and Deployment name differ must
     pass this explicitly.**

- **A script's `VAR=$(python3 ... <<'EOF' ...)` heredoc can fail SILENTLY
  under `set -e` — no error text at all — if an unused, unnecessarily-long
  argument (e.g. a ~1300-char JWT) is passed to the interpreter, hit
  building `scripts/18-attach-guardrail-policies-to-guardrail-proxy.sh`
  (2026-09-10).** `python3 - "$PA_TOKEN" <<'PYEOF'` was copied from script
  `16`'s convention without checking whether that heredoc's Python body
  actually used `$PA_TOKEN` (it didn't). The script's Phase 4 silently
  stopped with no output right after its own log line, reproduced
  identically on a real macOS Terminal (`bash 3.2.57`, the OS default) and
  inside this session's own execution — ruling out a permission/classifier
  issue. Root cause: `VAR=$(failing_command)` under `set -e` exits the
  whole script immediately on the assignment's own exit status — a
  `fail()` call never runs because the failure never reaches one.
  **Lesson: don't pass an unused argument to a heredoc'd interpreter,
  especially not a long credential — if a future script copies this
  `python3 - "$TOKEN" <<'EOF'` pattern from `16`, drop the token argument
  unless the heredoc body genuinely reads `sys.argv`.** Full account:
  Step 20.

- **500 `"Unable to obtain valid answer from the agent"` on a chat message
  that follows an OBO-consent-gated action (`updateClaim`/`submitClaim`/
  `updatePolicyStatus`) in the same session — NOT FIXED, tracking with
  the product team, left as-is for now (2026-09-09).** Reproduced live:
  employee portal, asking "what are the policy tiers available at our
  insurance company?" right after an `updateClaim` consent round-trip in
  the same conversation. **Confirmed NOT a bug in this repo's own code**
  — `functions.bal`'s `queryVectorDBInformation()` (the RAG lookup the
  question would need) is working correctly and isn't even reached; the
  failure happens one step earlier, in the agent's own reasoning call to
  the model, before any tool is selected. Pod logs show the real cause:
  ```
  OpenAI 400: "Invalid parameter: messages with role 'tool' must be a
  response to a preceding message with 'tool_calls'." (at messages.[1])
  ```
  Root cause: `ballerina/ai` 1.15.0's built-in `ShortTermMemory` conversation
  store auto-trims history once it grows past a size limit, and that
  trimming is NOT tool-call-pair-aware — it can (and did, live) cut away
  an assistant `tool_calls` message while leaving its paired `tool`-role
  response behind, producing an invalid message sequence. OpenAI's Chat
  Completions API validates this strictly and rejects it; Mistral
  apparently did not (or was more lenient), which is why this exact class
  of bug never surfaced before the 2026-09-09
  `mistralModelprovider` → `openaiModelprovider` switch — it's a
  pre-existing gap in the `ballerina/ai` library itself, only now visible.
  Confirmed NOT systemic: a fresh session, and even a normal
  tool-call-then-RAG-question sequence in one session, both work fine
  (real tool-call → real RAG answer, verified live for both flows) — it
  specifically needs the OBO-consent-interrupt flow's extra turns to grow
  history enough to trigger a trim.

  A real fix is possible without waiting on upstream: `ai:ShortTermMemory`
  exposes a public `delete(sessionId)`. Both packages' `obo_service.bal`
  could construct an explicit memory instance, pass it into
  `self.obo_insurance_agent`'s `memory` field, catch this specific failure
  in `obo_chat`, delete that session's history, and retry once (losing
  that session's older context on the rare turn this fires, in exchange
  for not 500ing). **Deliberately not implemented yet** — held pending
  word back from the product team on the underlying `ballerina/ai`
  trimming behavior, in case there's a config knob (larger window,
  pair-aware trimming) rather than a workaround. Revisit this note before
  building the retry-and-reset fix if this recurs and blocks a demo.
- ~~`pineConeKey` (both `insurance_customer_agent`/`insurance_internal_agent`)
  is stale/wrong — Pinecone rejects it with a genuine `401 Unauthorized`,
  `"Wrong API key"`~~ — **RESOLVED 2026-09-09.** Found while root-causing
  the RAG chain after switching to
  `openaiModelprovider`/`openaiEmbeddingprovider` (see "Current status"'s
  provider-toggle entry): calling `insurance_internal_agent`'s
  `/policyAssistanceRAG/query` directly (bypasses the chat agent's tool
  layer, which silently swallows the error into a generic LLM non-answer)
  surfaced `ballerinax/ai.pinecone`'s `VectorStore.query()` failing with
  `x-pinecone-auth-rejected-reason: Wrong API key` straight from
  Pinecone's own edge — not a network, DNS, or embedding problem (both
  confirmed working separately). This almost certainly predated the
  2026-09-09 work — the chat agent's `getPolicyInfoFromVectorDB` tool had
  probably never actually returned a real RAG answer in this environment;
  its failure just always looked like an ordinary "I don't have that
  information" response. Fixed with a new Pinecone index + key dimensioned
  for OpenAI's `text-embedding-3-small` (1536-dim) — `credentials.json`'s
  new `pinecone.url`/`pinecone.APIKey` (see "credentials.json layout"
  above) — checked into both packages' Config.toml/config-map/secrets and,
  going forward, refreshed live by `scripts/12`/`13` on every run (same
  pattern as `llmProxyAccessToken`/`openAIKey`). **Confirmed live**: a
  direct call to `/policyAssistanceRAG/query` now returns a real, correct
  answer ("The deductible for the Premier plan is **$2,000**"), and both
  agents' `obo_chat` now give real RAG-grounded answers instead of the
  generic fallback (confirmed for both the customer and internal flows).
- ~~The AI Gateway kept enforcing a retired scope (`privilege`) for
  `submitClaim` on `CustomerEmployeeMcpServer`, two days after its
  declared config was updated to `user_action`~~ — **RESOLVED
  2026-09-07.** `scripts/02.2-...sh`'s `PUT .../mcp-proxies/{id}` call
  correctly updates the AI Workspace's *declared* policy config, but that
  update never reaches the *running* gateway on its own — only a separate
  `POST .../mcp-proxies/{id}/deployments` call actually pushes it. The
  script's idempotency check skipped that push whenever *any* prior
  deployment already existed for the gateway, so every policy-config
  update since the 2026-09-04/05 scope-model migration silently never
  took effect at runtime. Confirmed via the gateway's own debug logs: a
  request with a genuinely `user_action`-scoped token still got `403`,
  with the `WWW-Authenticate` header's `scope="privilege"` revealing the
  stale value actually being enforced. **Not a Kubernetes pod restart** —
  confirmed `ai-gw-gateway-runtime`'s `restartCount` stayed `0` and
  `startTime` unchanged throughout; the `deployments` endpoint is a
  dynamic control-plane push to the already-running gateway's policy
  engine (the same category as Envoy's xDS — this gateway is Envoy + an
  `ext_proc` policy sidecar, per its own debug logs), not anything
  Kubernetes-level. Fixed by pushing a fresh deployment directly (confirmed
  `submitClaim` returns `200` with real data) and removing the
  skip-if-already-deployed check in `scripts/02.2-...sh` so every run
  redeploys unconditionally — see that script's own header comment for
  the fuller account. **Same day, same underlying pattern hit again on a
  different gateway**: Step 17's third follow-up found the identical
  "declared config ≠ what the running gateway actually has, especially
  after a restart" issue on the Platform Gateway (`cluster_not_found`
  instead of a stale scope, fixed by re-running `02.3-...sh` instead of
  `02.2-...sh`, but the same root shape) — worth treating as a general
  gotcha for this whole gateway family, not a one-off. **Hit a fourth time on 2026-09-23**: restarting the Platform Gateway
  controller/runtime for the mkcert cert swap (Step 31) left every auth-passing request at `503
  cluster_not_found` until `02.3` was re-run; `15-setup-trusted-ingress-tls.sh` now re-runs it
  automatically.
- ~~The AI Gateway's `mcp-authz` policy doesn't actually enforce scope on
  `getPolicy`/`getClaims`/`listAllPolicies` on `CustomerEmployeeMcpServer`,
  regardless of what scope is configured for them~~ — **RETRACTED
  2026-09-07: this was never a real policy-engine bug.** It was a
  misdiagnosis of the exact same stale-deployment issue in the entry
  right above.
  At the time this was written, `getPolicy`/`getClaims`/`listAllPolicies`
  all appeared to let a scopeless token through regardless of the
  configured scope (even a one-off, unique `test_scope` value set on
  `getPolicy` alone), which looked like read-tool-specific
  under-enforcement. Once the stale-deployment bug below was found and a
  fresh deployment was pushed, **all three tools immediately started
  correctly enforcing scope** — confirmed live: a genuinely empty-scope
  token now gets `403` on `getPolicy`/`getClaims`/`listAllPolicies` (each
  tested individually, including with the `test_scope` value still
  active), and a correctly-scoped agent token still gets `200` with real
  data. There is no tool-specific gap; the policy engine enforces
  correctly once it's actually running the current config. Left this
  entry in place (rather than deleting it) as a reminder of how convincing
  a stale-deployment symptom can look like a completely different bug —
  the `test_scope` live-drift note is also now moot for the same reason
  (a normal `scripts/02.2-...sh` run resets and correctly redeploys it).
- ~~`obo_flow.bal`'s OBO consent request still asks for the retired
  two-tier model's scopes~~ (`openid ordinary_customer_agent_scope
  privilege`) — **RESOLVED 2026-09-06/07**, in two parts. First,
  `obo_flow.bal:177` was updated to request `openid user_action
  update_policy` instead. That alone wasn't enough: a real OBO consent
  round-trip still came back with `scope: "openid"` only, because
  `insu_customer_role`/`insu_manager_role` (which grant `user_action`/
  `update_policy` to `sam@gmail.com`/`manager@insu.demo.choreolabs.com`) have audience
  `InsurancePortalApp`, but the OBO exchange issues its token under
  `InsuranceAgentServiceApp` (`client_id=agentAppClientId`) — a different
  app, so those roles don't apply to it (same audience-matching
  requirement as everywhere else in this model). Fixed with two more
  roles, `insu_customer_obo_role`/`insu_manager_obo_role`, same groups and
  permissions but audience `InsuranceAgentServiceApp` — confirmed live: a
  real OBO consent now returns `"scope": "openid user_action"`. See
  `scripts/asgardeo-authz-model.md`'s notes for the full account.
- **Chat requests were 500ing with a Mistral rate-limit error, and it
  wasn't actually a rate limit.** `insurance_agent`'s chat/tool calls
  hit `mistral-small-latest`, which returned `429` with
  `x-ratelimit-limit-req-minute: 0` — that reads like ordinary throttling
  but a limit of exactly `0` on an account with an unused Free-plan
  allowance is actually a **model-access gate**: the account's plan simply
  doesn't include that model at all. Confirmed with a raw curl straight to
  `api.mistral.ai` (bypassing `insurance-llmproxy` entirely) across 3
  different API keys and 2 different Mistral accounts — all identical,
  ruling out a bad/exhausted key. Also ruled out an IP-level block on this
  environment's egress (the same theory that looked likely at first): the
  *same key, same environment* returns a real, non-zero
  `x-ratelimit-limit-req-minute: 188` for `mistral-tiny`/`ministral-8b-latest`
  — so it's genuinely per-model, not per-key, per-account, or per-IP.
  **Fixed** — `connections.bal` now hardcodes `mistral:MINISTRAL_8B_LATEST`
  instead of `mistral-small-latest` (NOT the `"mistral-tiny"` alias string
  it resolves to — `ballerinax/ai.mistral`'s `ModelProvider` takes a
  `MISTRAL_AI_MODEL_NAMES` enum, not an arbitrary string, and
  `"mistral-tiny"` isn't one of its defined literals even though Mistral's
  own API accepts it fine — a real build error if tried:
  `incompatible types: expected '...:MISTRAL_AI_MODEL_NAMES', found
  'string'`). If this recurs after a Mistral account/key change, the fast
  diagnostic
  is the same raw curl, checking the `x-ratelimit-limit-req-minute` header
  specifically — `0` means "not in this plan" for that model, not "you're
  sending too many requests":
  ```
  curl -sk -i -X POST "https://api.mistral.ai/v1/chat/completions" \
    -H "Authorization: Bearer <mistral_key>" -H "Content-Type: application/json" \
    -d '{"model":"<model>","messages":[{"role":"user","content":"hi"}]}'
  ```
- **`mock_insurance_backend/deploy.sh` references a missing file**
  (`insurance_backend-k8s.yaml`) — use `arm64-deploy.sh` instead.
- **RAG ingestion script points at a PDF that doesn't exist** — see "RAG
  data ingestion" above.
- **`vectordbingectionintegration`'s relationship to `insurance_agent` is
  unclear.** It's a separate standalone service (`/policyAssistanceRAG`,
  default listener) that itself queries the same kind of Pinecone-backed
  vector knowledge base `insurance_agent` uses internally for its own RAG —
  whether one is meant to call the other, whether they're two independent
  proof-of-concept paths to the same feature, or whether this is a
  to-be-consolidated duplicate wasn't determinable from the code alone. Its
  *ingestion* side is scripted (see above). ~~The `/policyAssistanceRAG`
  query service itself still has no deploy script~~ — **RESOLVED
  2026-09-09**: the same `/policyAssistanceRAG` contract (`POST .../query`)
  is now exposed for real, not from `vectordbingectionintegration` itself
  (still one-shot/local, ingestion-only), but from
  `insurance_internal_agent`, which already had the equivalent RAG lookup
  wired up as an internal agent tool
  (`getPolicyInfoFromVectorDB`/`queryVectorDBInformation`, agents.bal/
  functions.bal) — see "RAG data ingestion" and Step 13 below for the two
  services this parallels. New file
  `policy_assistance_rag_service.bal` just adds the HTTP contract on top
  of that already-working lookup (no new connections/config), published on
  APIM AIO as `InsurancePolicyAssistanceRAGAPI`
  (`/insurancepolicyassistanceragapi/1.0.0/policyAssistanceRAG/query`,
  scope `insurance_agent_ops`) by
  `scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh`.
- ~~Both UI portals reuse `insuranceServiceApp` for login, shipping its
  real `clientSecret` into public JS bundles~~ — **RESOLVED 2026-09-05**:
  the org moved to the Growth tier, lifting the app-quota cap that forced
  this reuse. `insuranceServiceApp` was renamed to `InsuranceAgentServiceApp`
  (same clientId/clientSecret, no rotation) and now serves only
  `insurance_agent`'s own identity; both portals now log in through a new,
  dedicated `InsurancePortalApp` (public client, `pkce.mandatory:true`, no
  client secret at all) created by `scripts/06-deploy-sample-ui-apps.sh`.
  See Step 12.
- ~~Nothing binds the `ordinary_*` Asgardeo scopes to any role~~ —
  **RESOLVED** by the 2026-09-04/05 scope-model rewrite: every scope in
  the current model (`user_action`/`list_policies`/`update_policy`/
  `insurance_agent_ops`) is bound to exactly one role, see "Current
  status" and `scripts/asgardeo-authz-model.md`. ~~The one remaining gap in
  the same spirit: `organisation_insurance_agent_role` isn't bound to
  `insurance-agent`~~ — **RESOLVED 2026-09-05**: bound via the Role's
  `users` SCIM attribute (see `scripts/asgardeo-authz-model.md`'s notes).
- ~~`oboCallbackUrl` (`config-map-insurance_agent.yaml`) is not registered
  on `InsuranceAgentServiceApp`'s `callbackURLs` in Asgardeo at all~~ —
  **RESOLVED 2026-09-06**: hit this for real, live — clicking "authorize
  agent to act on my behalf" in the customer portal 400'd at
  `/oauth2/authorize` with *"Your application's callback URL does not
  match with the registered redirect URLs"*, exactly as this entry
  predicted. `scripts/04-...sh` now registers `OBO_CALLBACK_URL` alongside
  `REDIRECT_URI` at creation time, and self-heals it on re-run against an
  already-existing app (like this one) that predates the fix.
- `gw.demo.choreolabs.com` is retired (no Ingress, no CP/GW pods) but still shows up
  in a few places as historical documentation or in generic
  `*.demo.choreolabs.com`-convention comments (e.g. `scripts/06-...sh`,
  `k8s-ingress.yaml`) — left alone deliberately, since those aren't
  pointing anyone at a broken URL, just describing the naming convention in
  general.
- **`insurance_agent`'s own MCP toolkit (`ballerina/mcp`'s built-in
  AgentIdAuth) can't reach `CustomerEmployeeMcpServer` on the AI Gateway**
  — sends no Authorization header at all against this gateway specifically
  (identical config works fine against apim-aio's `InsuranceMcp`); a
  hand-rolled HTTP client with the same scopes works perfectly against the
  same proxy. `insurance_agent` stays on apim-aio's `InsuranceMcp` until
  this is resolved — see Step 14 for the full investigation, including the
  gateway-side `mcp-auth`/`mcp-authz` policy-order bug that WAS found and
  fixed along the way (that part is done; this toolkit-specific gap is
  what remains). The LLM side of this same migration (`insurance-llmproxy`)
  is fully done and in active use.
- **Every insurance API call was rejected with `403`/`900908` "API
  Subscription validation failed", regardless of token validity** —
  **RESOLVED 2026-09-05**: no DevPortal Application had ever been
  subscribed to any of these APIs. Fixed by `scripts/09-...sh` — see
  Step 15 for the full mechanism and its own remaining gap (positive-path
  testing with a real scoped token).
- **`semantic-cache` and `semantic-prompt-guard` cannot share one AI
  Gateway proxy for this use case's demo payloads — RESOLVED 2026-09-11 by
  splitting them onto two proxies, not by tuning either policy's config.**
  `SemanticCaching.jsx`'s prompts go through `prompt-template` first, which
  expands them into a long claims-specialist-style instruction; that
  expanded text only scored ~0.55–0.61 similarity against
  `semantic-prompt-guard`'s 5 short customer-question `allowedPhrases`
  (threshold 0.65), so every cache-demo call got blocked with `422` before
  the cache lookup ever ran. Confirmed this isn't fixable by just raising
  the allow-list's tolerance in place: re-testing with both policies back
  on one proxy "just to see" showed the collision can additionally be
  **masked**, not just present — because `semantic-cache` runs before
  `semantic-prompt-guard` in the chain, a prompt similar enough to
  something already cached skips the guard entirely via a cache `HIT`
  rather than being evaluated, which can look like "it's fine now" right
  up until a genuinely fresh, never-cached call proves it isn't. Fixed by
  giving `semantic-prompt-guard` its own dedicated proxy
  (`insurance-semantic-guard-proxy`), so the two policies never share a
  request pipeline at all. Full account, including the exact similarity
  scores and the second Cloud.toml env-var bug hit wiring the new proxy's
  relay route: Step 21.

## Next up

1. ~~Root-cause why `insurance_agent`'s own `ballerina/mcp` toolkit sends
   no Authorization header against `CustomerEmployeeMcpServer`~~ — **MOOT
   2026-09-06**: the non-OBO chat/toolkit this applied to
   (`AiInsuranceMcpToolkit`, the "AI Insurance Assistant" icon) was
   removed entirely. The remaining chat flow, OBO's
   `AiInsuranceOboMcpToolkit`, already targets `CustomerEmployeeMcpServer`
   (`insuranceMcpServerURL`) and is confirmed working live (`getClaims`
   returns real data through it) — so this migration is effectively done
   for the flow that's left, just not for the reason originally
   investigated. See the new `mcp-authz` under-enforcement finding in
   Known issues, surfaced while confirming this.
2. ~~Expand both portals' requested scopes (currently just
   `openid profile email`) to include `user_action`/`list_policies`/
   `update_policy`/`insurance_agent_ops`~~ — **DONE 2026-09-05**: hit this
   for real via a live login (token came back with just `email
   internal_login openid profile`, no custom scope at all) — every
   `/insurance/customer/*` and `/insurance/agent/*` call 403'd with
   `900910` `"Scope validation failed"` regardless of a correct role
   binding. Customer portal now requests `openid profile email
   user_action`; employee portal requests `openid profile email
   list_policies update_policy` (both scopes requested regardless of
   which role the signed-in user actually has — Asgardeo silently drops
   whichever one they aren't bound to, rather than erroring). **Turned out
   this fix alone wasn't enough** — see item 2a below.
2a. ~~Every role's audience was `"organization"`~~ — **DONE 2026-09-06**:
    switched to `"application"` (bound to the specific consuming app) for
    all 4 roles — organization audience never actually worked for
    surfacing a permission in a real end-user/Agent token's scope claim.
    See "Current status" and `scripts/asgardeo-authz-model.md`'s notes for
    the full account, including how this was root-caused via a manual PKCE
    authorize/token round-trip rather than guessing from browser behavior.
3. ~~Free up an Asgardeo app-quota slot and give each portal its own
   dedicated public/PKCE-only login app~~ — **DONE 2026-09-05**: both
   portals now share `InsurancePortalApp` (public/PKCE-only, no client
   secret) instead of reusing `InsuranceAgentServiceApp`
   (`scripts/06-deploy-sample-ui-apps.sh`).
4. Run RAG ingestion with a real policy PDF.
5. Exercise the full OBO chain live (real browser consent → delegated
   token → gateway actually authorizing `submitClaim`). The agent's own
   OBO token acquisition is confirmed working now (Step 11), and the
   `/oauth2/authorize` callback-mismatch blocker is now fixed (see "Known
   issues" — `oboCallbackUrl` is registered on `InsuranceAgentServiceApp`
   as of 2026-09-06) — but the full consent-through-to-authorized-API-call
   round-trip still hasn't been exercised end-to-end.
6. Decide on `/insurance_agent/privilege_chat`: implement it for real, or
   drop it from `insurance-agent-api-spec.yaml` — currently documented,
   published (Step 13), and confirmed to 404 at the backend, but not
   implemented in `main.bal`.
7. Fold the Step 9 manual wiring steps into a real script.
8. ~~`internalInsuranceApp`/`ExternalInsuranceApp` (APIM DevPortal
   subscription apps) — deliberately deferred, not started~~ — **DONE
   2026-09-05**, under different names: `InsuranceAgentServiceApp`/
   `InsurancePortalApp` DevPortal Applications, mapped to the real Asgardeo
   apps and subscribed to the APIs each one actually calls
   (`scripts/09-...sh`). See Step 15.
9. Verify full positive-path (`200`) API access with a real, correctly-
   scoped token — Step 15's testing confirmed the subscription check now
   passes, but getting a token that's both genuinely scoped AND safely
   scriptable turned out to be its own gap (see Step 15's testing section).
   Needs either a real browser-based portal login or the OBO token-exchange
   path exercised live (same underlying gap as item 5 above).
10. ~~Update `obo_flow.bal:177`'s OBO consent scope request from the
    retired `openid ordinary_customer_agent_scope privilege` to
    `openid user_action`~~ — **DONE 2026-09-06/07**, along with the
    audience-mismatch fix needed to make it actually work
    (`insu_customer_obo_role`/`insu_manager_obo_role`) — see Known issues
    and `scripts/asgardeo-authz-model.md`.
11. ~~Report the `mcp-authz` under-enforcement on
    `CustomerEmployeeMcpServer` to the AI Gateway/policy-engine team~~ —
    **RETRACTED 2026-09-07**: not a real bug, see Known issues — it was
    the stale-deployment issue fixed alongside item 10.
    `getPolicy`'s `mcp-authz` scope has already been reset back to
    `insurance_agent_ops` (via a normal `scripts/02.2-...sh` run, which now
    correctly redeploys) and confirmed enforcing correctly in both
    directions — nothing left to do here.
12. ~~Trust Asgardeo (`fullfloworg`) as an identity provider on the WSO2
    Agent Manager gateway~~ — **DROPPED 2026-09-07**: not applicable.
    Gateway identity providers only secure Platform-Hosted agent endpoints;
    `insurance_agent` is Externally-Hosted and none of its traffic routes
    through AM's gateway anyway — see Step 18 for the full reasoning.
13. Confirm `insurance_customer_agent`/`insurance_internal_agent`/
    `insurance_guardrail_agent`'s AMP tracing actually lands spans in the
    Agent Manager console's trace view after a real chat call — see Step 18.
    As of 2026-09-11, all three pods confirmed starting the AMP exporter
    (`kubectl logs <pod> | grep -i amp`), but landing in the console itself
    still not verified end-to-end.

### Step 30: "Sign in with Google" on the customer portal — DONE 2026-09-21 (manual, console-only; not scripted)

Google is an **Asgardeo social connection** on `InsurancePortalApp`; the
portal code is untouched (Asgardeo's hosted login page just shows a Google
button). Done by hand in two consoles:

1. **Google Cloud Console** → project → OAuth consent screen (External;
   scopes `openid email profile`; add test users while in *Testing*) →
   Credentials → OAuth client ID, type **Web application**, authorized
   redirect URI `https://api.asgardeo.io/t/<Asgardeo.org>/commonauth`
   (no JavaScript origins needed). Copy the client ID/secret.
2. **Asgardeo Console** → Connections → New → **Google** (paste the ID/
   secret) → `InsurancePortalApp` → Login Flow → add Google.

**Gotcha — a JIT-provisioned Google user does NOT get `user_action`.** First
login with Google auto-created a local user (username = a UUID, e.g.
`DEFAULT/da30cdfa-…`) and putting *that* user in `insu_customer` did
nothing: the token's `scope` was `email internal_login openid profile`
(no `user_action`, no `groups` claim) even though SCIM showed the group
membership and `insu_customer_role` (audience `InsurancePortalApp`,
permission `user_action`, bound to the group) was correct. The same role
works for local users like `sam@gmail.com`, so the failure is specific to the
federated/JIT user; the exact Asgardeo-side cause was not pinned down.
**Fix that worked:** create a *local* user with the same email
(`rami.desilva@gmail.com`, password `Asgardeo.userPassword`), add it to
`insu_customer`, delete the JIT user, and (in the Google connection) turn
off JIT provisioning / link by email. After that the Google login carried
`user_action` and the portal worked.

**Gateway symptom.** The Platform Gateway's `jwt-auth::1.3` rejects a token
without the required scope with **`401 {"error":"Unauthorized","message":
"Authentication failed"}`** — the same generic body as a missing/invalid
token (not APIM AIO's `403 900910 Scope validation failed`), and nothing
identifying is logged at INFO (`respCd 401`, `bytesTx 58`). To diagnose,
decode the token's `scope` claim rather than reading gateway logs.
(`internal_login` in that scope is Asgardeo's own built-in login scope,
unrelated to the insurance APIs.)

**Backend data.** The mock backend keys policy/claims by the caller's email,
so a new login needs an entry in `mock_insurance_backend/data_mappings.bal`.
Added `rami.desilva@gmail.com` (POL-HEALTH-013, claims CLM-018/CLM-019) and
redeployed with `scripts/01-deploy-mock-backend.sh`. Repeat both steps
(local user in `insu_customer` + data_mappings entry) for any further
Google/real-email user.

**On on-prem IS (2026-09-26) this is scripted.** `scripts/wso2_component_configurations/setup-is-identity-resources.sh`
Phase 2b reads credentials.json `google.clientId`/`clientSecret` (a separate Google OAuth web client whose
authorized redirect URI is `https://is.demo.choreolabs.com/commonauth`), creates/converges IS's `Google` connection
(template `google-idp`, scopes `email openid profile`) and puts it next to BasicAuthenticator in
`InsurancePortalApp`'s step 1 (TOTP step 2 unchanged). JIT is `PROVISION_SILENTLY` with
**`associateLocalUser: true` + account lookup `email` → `http://wso2.org/claims/username`** (demo
usernames are emails; `emailaddress` isn't accepted there, the console shows it blank), and
`InsurancePortalApp` has **`useMappedLocalSubject: true`** (console: *Assign local user ID as the subject
identifier*). Both are needed: the account link alone still produced a token for the *federated* identity
(`sub` = a non-SCIM federated user id, scope `email internal_login openid profile`, no `user_action`),
which Platform GW's jwt-auth rejects with a bare 401 on `/insurance/customer/*`. With both, a Google login
gets the local user's `sub` and `insu_customer` roles: the JIT-user problem above is avoided by configuration. A new Google user still needs a local user +
`data_mappings.bal` entry. Without `google.*` the phase is skipped with a warning.

### Step 31: trusted browser TLS — no more `thisisunsafe` — DONE 2026-09-23, `scripts/deployment/15-setup-trusted-ingress-tls.sh`

**Problem.** Every ingress and the Platform Gateway served self-signed certs, so Chrome demanded
`thisisunsafe` on each `*.demo.choreolabs.com` host. Worse, the three UIs call
`https://platform.gw.demo.choreolabs.com:8443/...` straight from the browser (`fetch()` + the OAuth OBO
callback), and a subresource request can't be click-through-accepted — it just fails until that host
has been visited and accepted by hand.

**What it does.** One local mkcert CA (private key stays on the Mac) issues ONE leaf cert —
`*.demo.choreolabs.com`, `demo.choreolabs.com`, `*.gw.demo.choreolabs.com` (the wildcard is one label deep, so the two-label
`platform.gw`/`ai.gw` hosts need their own entry) and the Platform Gateway svc name — which the script
writes into:

| Secret | Owner | Host(s) |
|---|---|---|
| `sample-ui-apps/sample-ui-apps-tls` | manual openssl secret | the 4 UI hosts |
| `ai-workspace/ai-workspace-ingress-tls` | cert-manager `ai-workspace-ingress-cert` | aiworkspace.demo.choreolabs.com |
| `api-portal/api-portal-ingress-tls` | cert-manager `api-portal-ingress-cert` | apiportal.demo.choreolabs.com |
| `apim-aio/aio-wso2am-all-in-one-am-tls-secret` | cert-manager `aio-ingress-cert` | aio.demo.choreolabs.com |
| `icp/icp-tls` | cert-manager `icp-cert` | icp.demo.choreolabs.com |
| `iam/is-tls` | manual secret (`02-deploy-is.sh`), added 2026-09-26 | is.demo.choreolabs.com |
| `selfhosted-gw/apim-selfhosted-gw-runtime-tls` | cert-manager (same name) | platform.gw.demo.choreolabs.com:8443 |

```bash
brew install mkcert jq
mkcert -install        # ONE-TIME, admin password — cannot be scripted; then chrome://restart
./scripts/deployment/15-setup-trusted-ingress-tls.sh          # apply (idempotent)
./scripts/deployment/15-setup-trusted-ingress-tls.sh status   # CA-check / sys-trust per host
./scripts/deployment/15-setup-trusted-ingress-tls.sh revert   # back to the pre-change certs
```

**Verified (2026-09-23).** All 10 managed hosts chain to the mkcert CA with no `-k`
(`sys-trust yes`), all pods healthy, and a real browser call to
`.../platforminsuranceinternalapi/1.0.1/insurance/agent/policies` returned `200 via_upstream`.
Java/Ballerina truststores are unaffected — nothing they call was changed.

**Deliberately NOT covered — `ai.gw.demo.choreolabs.com:18443`.** Its cert (`ai-gw-controller-tls`) is pinned
as alias `ai-gw-cert` in `truststore.p12` / `new_keys/ai-gw-gateway-runtime.crt` by the agents and
relay, and its SAN is only `ai-gw-gateway-runtime.ai-gw.svc.cluster.local`. Covering it means a
truststore rebuild plus restarting the agents/relay. Also untouched: the controller certs and every
`*-platform-api-tls` / `*-ai-workspace-tls` (service-level, pinned e.g. by script 14). Tracked in `TODO.md`.

**Things that bit us (all fixed in the script):**

1. *`--default-ssl-certificate` is useless here* — every Ingress names its own `tls.secretName`. And
   four of the five secrets are owned by cert-manager `Certificate`s, which re-issue over a hand-written
   secret, so the script deletes the Certificate first (the secret survives that).
   ⇒ Re-running `03`/`06`/`12`/`14`/`05.1` re-creates the self-signed Certificate: **re-run step 15 afterwards.**
2. *Rolling-restarting the Platform Gateway controller left `platform_gw` INACTIVE in the APIM Admin
   portal* (`GET /api/am/admin/v4/gateways` → `isActive:false`) while the controller still logged
   "connected": old and new pods overlapped, APIM saw two websockets for one gatewayId and dropped the
   registration when one closed. The controller reaches APIM at `wss://aio.demo.choreolabs.com/...` (the ingress
   host, `insecure_skip_verify=true`, so the cert swap itself is harmless). Fix: scale the controller to
   0, wait, scale to 1 — step 15 now restarts `*controller*` Deployments that way.
3. *After the restart, every request that PASSED auth returned `503 cluster_not_found`* (reported from the
   employee portal's `.../insurance/agent/policies`). Envoy's clusters were named `cluster_http_<host>_<port>`
   while the policy engine's routes asked for `upstream_main_<host>_<port>`
   (`POST :9901/logging?router=debug` on the runtime pod showed `unknown cluster 'upstream_main_…'`).
   This is the same "declared config ≠ running gateway after a restart" drift as Step 17 / Known issues —
   fix = re-run `scripts/02.3-deploy-apis-to-platform-gw.sh`; step 15 now does that itself after restarting
   anything in `selfhosted-gw`. **Unauthenticated probes (401) can't see it**, which is exactly why it was
   missed at first — use a positive-path canary: `GET .../platforminsuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay/health`
   (no auth, live backend) must be `200`, not `503`.

**Revert / audit trail.** Branch `feature/mkcert-trusted-ingress-tls`, pre-change git tag
`pre-mkcert-tls-checkpoint`; originals of every secret/Certificate (private keys, `chmod 600`) are saved
outside the repo in `~/k8s-backups/ingress-tls-<timestamp>/` before each change. `mkcert -uninstall`
removes the CA from the macOS keychain.

## UI URLs

Confirmed live (`200`) as of 2026-09-10, via the Ingress hosts each app's
`k8s-ingress.yaml` registers in the `sample-ui-apps` namespace (see Step
12 and Step 19):

| App | URL | Notes |
|---|---|---|
| Customer portal | https://insurance-customer.demo.choreolabs.com | Policy details, claims history, AI chat agent, OBO agent, token inspector |
| Employee portal | https://insurance-employee.demo.choreolabs.com | Employee views + agent/privileged (manager) operations |
| Guardrail playground | https://insurance-guardrail.demo.choreolabs.com | AI Gateway guardrail-policy playground + "Guardrail Agent Chat" tab |

After Step 31 (`15-setup-trusted-ingress-tls.sh` + a one-time `mkcert -install`) these load
with a trusted cert — no `thisisunsafe`; without it, expect a self-signed-cert warning.

Logins for these and every other demo site (IS, APIM, AI Workspace, API Portal, ICP, B2B, gov ID): `site_passwords.json`
in the repo root (git-ignored), written by `scripts/usecase/generate-site-passwords.py` on every deploy/switch.

Requires the Ingress controller's external IP mapped to all three hosts in
`/etc/hosts` (see `print-hosts-after-deploy` skill / Step 12's note above)
— currently `127.0.0.1` on this machine.

### Step 32: on-prem WSO2 IS 7.3.0 as an IdP + APIM Key Manager, with a single Asgardeo↔IS switch — DONE 2026-09-26 (live on IS)

**Goal.** Run the insurance identity model on an on-prem IS 7.3.0 as well as on Asgardeo, so the demo
can use either. Asgardeo stays the default. Everything here is additive.

**Scripts, in order**

```bash
./scripts/deployment/02-deploy-is.sh                                           # IS + MySQL DBs/schema + DNS + TLS
./scripts/wso2_component_configurations/setup-is-identity-resources.sh         # Asgardeo mirror -> credentials.json "IdentityServer"
./scripts/wso2_component_configurations/configure-is-key-manager.sh            # APIM key manager "WSO2IS7" (enabled)
```

**What exists in IS** (read from the live Asgardeo org on 2026-09-26, not reconstructed):
- `fullflowManagementApp`: M2M, authorized for the same 17 management APIs as Asgardeo's.
- **8 apps:** InsurancePortalApp (username/password + TOTP login, branded), InsuranceAgentServiceApp,
  InsuranceInternalAgentServiceApp, InsuranceGuardrailApp, InsuranceB2BPortalApp, InsuranceB2BProvisioner,
  API-Portal, AI-Workspace.
- **Identities:** users sam / emp / manager / pam / rami (password = `Asgardeo.userPassword`), groups
  `insu_customer` / `insu_employee` / `insu_manager`, and 3 SCIM2 agents.
- **Roles:** 12, each scoped to its application.
- **Orgs:** Best Car Mart and Acme Logistics, with their partner users and branding.

All IDs and secrets are in `credentials.json` → `IdentityServer`. The authorization model is the same
as `scripts/asgardeo-authz-model.md`: a token-scope matrix per user and agent matched Asgardeo's model.

**Differences from Asgardeo, on purpose**
- **Scope layout.** APIM's four shared scopes (`user_action`, `update_policy`, `list_policies`,
  `insurance_agent_ops`) live in IS's **`User-defined-oauth2-resource`**. There is no
  `insurance-combined-api`, and `insurance-mcp` keeps only `insurance_agent_list_policies`. Reasons:
  - The WSO2-IS-7 connector looks shared scopes up in that resource. With the key manager enabled and a
    scope missing there, it threw a NullPointerException in `validateScopes` on every API publish, so
    02.3 got HTTP 500 for all APIs.
  - IS scope names are unique per tenant, so a scope can't be in two resources.
  - The setup script migrates older installs: it unbinds roles and apps, moves the scope, and re-binds.
    The token matrix was identical before and after the move.
- **Not mirrored:** Google login (needs your own OAuth client) and Asgardeo's leftover test resources.

**Networking and TLS** (the non-obvious part)
- **From the Mac:** `is.demo.choreolabs.com` goes through ingress-nginx with the mkcert cert (`iam/is-tls`, Step 31).
- **In-cluster:** `is.demo.choreolabs.com` resolves to the **IS Service ClusterIP**. `02-deploy-is.sh` patches the
  live `coredns-custom` and adds Service port 443 → 9443. IS serves the `wso2carbon` cert, which APIM and
  the Ballerina truststore (`gw-internal-cert`) already trust, so APIM's truststore needs no change and
  the issuer is the same everywhere: `https://is.demo.choreolabs.com/oauth2/token`.
- **Keystore secret:** `iam/wso2is-keystore-secret` had been created from an older keypair (APIM got
  verify=18). The deploy script now re-syncs it from `new_keys`.

**APIM key manager `WSO2IS7`**
- Registered per the APIM doc for an IS 7 key manager.
- APIM 4.7 **drops the `endpoints[]` array**, so the script also sends the top-level endpoint fields.
- A pre-flight check keeps the key manager disabled unless the shared scopes are in place.
- Verified: DevPortal key generation (DCR in IS) → IS token → AIO gateway **200**, and 02.3 publishes
  all 6 APIs with the key manager enabled.

**Gateways**
- **Platform Gateway:** trusts **both** issuers (a `WSO2IS` key manager in `platform-gw-min.yaml`,
  `skipTlsVerify` for the in-cluster JWKS fetch only). Verified: sam's IS token passes
  `PlatformInsuranceCustomerAPI`, and an IS token without `list_policies` is refused on the internal API.
- **AI Gateway:** `ai-gw-min.yaml` has the same `WSO2IS` block (helm-upgraded 2026-09-26), and 02.2's
  `mcp-auth` `issuers` is `['Asgardeo', 'WSO2IS']`. See "Agents + AI Gateway switched to IS" below.

**Lessons from the day** (kept here so they aren't repeated)
- **Stale registration token.** 05.1 read an out-of-date `platformGateway.registrationToken` from
  `credentials.json`. The controller was rejected with "Invalid or expired API key" and the gateway went
  INACTIVE. Fixed from Helm revision 12.
- **05.1 undoes step 15.** It re-creates the runtime cert-manager `Certificate`, so re-run step 15
  afterwards. Step 15 re-runs 02.3 itself.
- **AsgardeoKM endpoints.** Setting AsgardeoKM's endpoints turned on its scope sync, which hung inside
  APIM and leaked a registry lock that broke all publishing until an APIM restart. Reverted: AsgardeoKM
  stays endpoint-less (see `docs/README_apim_deployment_with_selfhosted_gw.md`).
- **App PATCH deletes roles.** An IS app PATCH with `associatedRoles.roles: []` **deletes every role**
  of that app.
- **Console app.** IS auto-authorizes MCP resources to its Console app, which can't be edited.


**UIs switched to IS (2026-09-26).** All four sample UIs now log in against IS:
- **Customer, employee and guardrail portals:**
  `IDP=is use_cases/insurance/scripts/06-deploy-sample-ui-apps.sh`. It writes IS's base URL, the
  InsurancePortalApp client ID and the guardrail app's `client_credentials` into each app's `.env`,
  then rebuilds. The guardrail token settings are no longer hard-coded.
- **B2B landing app:** `IDP=is use_cases/b2busecase/deploy.sh` regenerates `config.js`. On IS the org
  buttons send `orgId` only (no `fidp=OrganizationSSO` — enhanced organization authentication rejects it
  with "Domain cannot be identified!", fixed 2026-10-11). Scopes `openid email profile roles`; partner
  roles (`carport_role`/`logistics_role`), the B2B app's attributes and the admin's Console access to
  the orgs are set by `setup-is-identity-resources.sh` — see `use_cases/b2busecase/README.md`.
- **Switching back:** `IDP=asgardeo` (the default).

Verified:
- The served bundles contain only IS URLs.
- The guardrail button's IS token passes the Platform Gateway (the guardrail returns 422; with no token, 401).
- The portal login accepts sam's username and password, then moves on to the TOTP step. Users enrol
  TOTP on first login, as on Asgardeo.
- The portals' API calls work with IS tokens: the Platform Gateway accepts both issuers.

Mixed-mode caveat, until the agents move: the OBO chat still works, because the agents never read
the portal's token. Their consent popup, however, still asks for an **Asgardeo** login.


**Agents + AI Gateway switched to IS (2026-09-26), completing the switch-over.**
- **AI Gateway:** helm-upgraded with the `WSO2IS` key manager (`ai-gw-min.yaml`). 02.2's `mcp-auth`
  issuers are now `['Asgardeo', 'WSO2IS']`. The controller was restarted without overlap, then 02.2 re-run.
- **Agents:** `IDP=is` in `12-deploy-...customer-agent.sh` and `13-deploy-...internal-agent.sh`. It
  writes IS's URLs, the IS agent identity and the IS service-app credentials into `Config.toml` and the
  config map, plus a new setting, **`idpUseTruststore = true`**.
- **Code change:** both agents' IdP HTTP clients, including the `ballerina/ai` MCP toolkit's token calls
  (via `AgentIdAuthConfig.secureSocket`), go through `idpSecureSocket()`. With the setting on, they
  trust `truststore.p12` (which holds the wso2carbon cert that IS serves in-cluster). With it off, they
  keep the JVM's default CAs, which Asgardeo needs.
- **Switching back:** `IDP=asgardeo` on 12/13 (plus 06 and b2busecase for the UIs).

Verified end to end on IS:
- **Customer agent, read-only question:** answered from MCP. The agent's token came from IS for the IS
  agent identity.
- **Customer agent, claim:** the consent URL is on `https://is.demo.choreolabs.com`. sam logs in there and approves
  on IS's consent screen, the callback reports "Authorization Successful", and the claim is submitted.
  The delegated token has `iss`=IS, `sub`=sam, `scope`=`openid user_action`, and `act.sub`=the IS agent.
- **Internal agent:** its token has `insurance_agent_list_policies`, it lists policies, and the update
  consent URL is on IS.
- **MCP:** accepts both an Asgardeo and an IS agent token (200).
- **Regressions after the AI Gateway restart:** the LLM proxies return 200, and the guardrail proxy still
  intervenes (422).

The AI Gateway had the same stale `credentials.json` registration token as the Platform Gateway. It was
upgraded with the live one, and credentials.json was corrected.


### Switching the whole demo between Asgardeo and IS — ONE setting (2026-09-26)

**Where the choice lives:** `credentials.json` → `identityProvider.active` (`"asgardeo"` | `"is"`). Every
script reads it through **`scripts/lib/idp.sh`**, the single place that turns it into a base URL, an
issuer, JWKS, per-app client credentials, the API Platform org mapping, and the CA to trust.
`IDP=asgardeo|is` still overrides it for one run.

**To switch everything:**

```bash
./scripts/wso2_component_configurations/switch-identity-provider.sh is        # or: asgardeo
```

It sets `identityProvider.active`, then redeploys everything that logs in or gets tokens, in order:
1. IS setup (IS only)
2. AI Workspace (12)
3. API Portal (14)
4. `WSO2IS7` key manager (IS only) and DevPortal key mappings (09)
5. The sample UIs (06) and the B2B landing app
6. The customer and internal agents (12/13)
7. Step 15 (browser TLS)

Logs are in `$TMPDIR/idp-switch-<step>.log`. Last verified on IS, end to end, 2026-09-26.

**Not touched by the switch** (they permanently trust both IdPs): APIM key managers, Platform Gateway
`jwt-auth`, AI Gateway `mcp-auth`.

Asgardeo-only provisioning scripts (04, 11, 15, 28, `setup_*_asgardeo_app.sh`, portal publishing access,
login branding) exit cleanly with a pointer to the IS equivalent when IS is active.

**What made the AI Workspace and API Portal work on IS** (the non-obvious parts):
- **Same organization, no data migration.** Every Platform API table references the organization by
  its internal UUID. Only `organizations.idp_organization_ref_uuid` holds the IdP's `org_id`, and 12
  points it at the active IdP (`identityProvider.platformOrgIdpRef.<idp>`). Verified: an IS token sees the
  `insurance` project, all 7 LLM proxies, the MCP server, the 3 providers and the `onprem-ai-gw` gateway.
  The Platform API trusts one JWKS at a time, so after switching, the other IdP's tokens get 401.
- **Organization handle.** IS tokens say `org_handle: carbon.super` / `org_name: Super`. The API Portal
  requires a claim **equal** to its handle `fullfloworg`, which is also its URL path and its link to the
  Platform API. IS users therefore carry `http://wso2.org/claims/organization = fullfloworg`, exposed as the
  OIDC claim **`org_ref`** (in the `profile` scope). The portal maps its organization to `org_ref`, and the
  AI Workspace UI maps `orgHandle`/`orgName` to it, whenever IS is active.
- **The API Portal reads roles and organization from the ID token.** IS 7 shows an attribute-consent page
  and remembers a "no attributes" approval forever. The IS apps set `skipLoginConsent`, matching
  Asgardeo's behaviour; without it the portal login worked but the admin wasn't recognised as admin.
- **TLS from inside the cluster.** `is.demo.choreolabs.com` resolves to the IS Service, which serves the wso2carbon
  cert. The Go components (Platform API, AI Workspace UI/BFF) get `SSL_CERT_DIR` plus an `idp-ca`
  ConfigMap. The Node API Portal gets the cert appended to its `NODE_EXTRA_CA_CERTS` bundle. The cert must
  be **PEM**: `new_keys/wso2carbon.crt` is DER, which both runtimes silently ignore (symptom:
  `x509: certificate signed by unknown authority`). `idp_ca_cert_file` converts it.
- **Admin user.** `admin@demo.choreolabs.com` exists in IS, bound to `ap_admin` / `ai_workspace_admin`, with its
  password in `credentials.json` → `IdentityServer.users.adminwso2`.

**Still open** (tracked in `TODO.md`): nothing blocking. The API-Portal callback path needed no change:
it uses the Platform org handle (`fullfloworg`), not the IdP's org. The guardrail agent (17) never calls an IdP. The agents' IdP client must use the truststore for IS,
because it currently relies on the JVM's default CAs, which only works for Asgardeo. Also the API-Portal
callback path.

### Step 33: OBO consent retry, and the delegated user's `sub` — DONE 2026-09-26 (both agents, IS)

**Symptom.** After the consent popup ("✅ Authorization successful! Retrying your request with delegated
access..."), the agent answered in its own words, e.g. *"the claim CLM-BCM-02 requires user authorization to be
approved… please confirm"*, and never ran the tool. The pod log showed `OBO token ready for session …` but no
`calling updateClaim with OBO token`.

**Cause.** The first attempt's tool result ("User authorization is required. Awaiting user consent.") stays in
the agent's `ShortTermMemory` for that `sessionId`. The portal re-sends the same message in the same session,
and the system prompt says *"if a tool returns an error or authorization message, do not explain or retry"*.
So the model repeated its earlier answer from memory and never called the privileged tool with the new token.

**Fix** (`insurance_internal_agent` and `insurance_customer_agent`, `obo_service.bal` + `obo_flow.bal`).
`obo_chat` records each session it sends a `consent_url` to (`sessionsAwaitingConsent`). On that session's next
message, once the OBO token is present, it adds a one-time note before the user text: authorization is now
granted, the earlier "authorization required" results no longer apply, and the tool must be called again.
Nothing else changes: no prompt edits, no memory wipe. Redeployed via 12/13 (answer `y` to the OpenAI prompt).
After a pod restart, refresh the portal: the in-memory chat history is gone and the page keeps one session ID
per page load.

**`user: unknown` in `delegated token acquired …`.** An OAuth2 token response never carries `sub` (RFC 6749
§5.1), so reading `tokenJson.sub` was always empty. The user identifier is the ID token's `sub` (OIDC Core §2).
The consent URL asks for `openid`, so an `id_token` is returned. `delegatedUserSub()` decodes it with
`jwt:decode`, falling back to the JWT access token's `sub` (which also carries `act` for the agent). It doesn't
re-check the signature: the token came straight from the IdP's token endpoint over TLS, which OIDC Core §3.1.3.7
allows. On IS the value is the user's SCIM ID (UUID), not the email.


### Step 34: WSO2 IS 7.4.0-SNAPSHOT next to 7.3.0, one switch for both, and a separate customer-portal app — DONE 2026-10-03/04 (live on is740)

**Goal.** Run the demo on a local IS 7.4.0-SNAPSHOT build with **everything** from the 7.3.0
deployment, and keep 7.3.0 as a one-command fallback.

> **Since 2026-10-04 (Step 35), is740's hostname is the public ngrok domain**, not `is740.demo.choreolabs.com`, so the
> phone wallet can reach it. The commands below are the original setup. For the current order, see Step 35 and
> `docs/README_verifiable_credentials.md` §5a.

```bash
cd image_builders/is-arm-image-builder && docker build -f Dockerfile.is740 -t ramilu90/wso2is-arm:7.4.0-SNAPSHOT . && cd -
generic_keystores_secrets/is740/key_gen.sh
scripts/deployment/02.1-deploy-is740.sh                                   # RECOPY=1 to re-copy from 7.3.0
scripts/wso2_component_configurations/switch-identity-provider.sh is740    # back: ... is
```

**How the data carries over.**

- 02.1 dumps the `_720` DBs, rewrites `is.demo.choreolabs.com` → `is740.demo.choreolabs.com` in the data, and loads them
  into `*_is740`.
- It then applies the schema delta of the snapshot's `dbscripts`
  (`k8_deployments/kubernetes-is-7.4.0/migration/`) and checks the result against a fresh 7.4.0
  schema.
- The primary keystore and `encryption.key` are the same as 7.3.0's, so encrypted secrets and the
  token-signing key carry over. Only TLS has its own cert (SAN `is740.demo.choreolabs.com`), which APIM and the
  agents trust.

**How the components follow.**

- **IdP switch:** `identityProvider.active = "is740"`. `scripts/lib/idp.sh` treats `is` and `is740`
  alike, and credentials come from `IdentityServer740`.
- **APIM:** key manager `WSO2IS740`.
- **Gateways:** both have a `WSO2IS740` key manager. The AI Gateway `mcp-auth` issuers include it.
- **Switch behaviour:** the switch also scales the other IS to 0 and disables its APIM key manager
  (the node can't run both).

**Customer-portal app (2026-10-04, IS only).**

- `InsuranceCustomerPortalApp`: customer portal, password or Google, then TOTP, `insu_customer_role`.
  It has its own DevPortal app, subscribed to the customer and chat APIs.
- `InsurancePortalApp`: employee and guardrail portals, password then TOTP, no Google.
- Asgardeo is unchanged.

**Verified.**

- 7 users, 3 agents, 9 apps, 17 roles, 2 orgs and the Google IdP carried over.
- IS 7.4.0 starts with no errors.
- An is740 token passes the Platform Gateway.
- The UIs, AI Workspace, API Portal and agents all point at is740.
- Google appears only on the customer login page.

**After a switch:** clear the portals' site data in the browser. The SDK caches config per client ID,
which is the same on both IS servers, and fails with `JS-AUTH_HELPER-REE-NF01 Required endpoints
missing`.

Full runbook and gotchas: `docs/README_is740_deployment.md` (Claude skill `is740-deploy-and-switch`).
Open items: `TODO.md`.

### Step 35: Verifiable credentials: gov-issued ID in a phone wallet, wallet login + verification at the insurer — DONE 2026-10-04/06 (live on is740)

**Goal.** Show **decentralized identity**.
- A government (the root organization `gov` on the same IS, branded "National Digital ID Agency") **issues** a
  *Person Identity* credential (SD-JWT, OID4VCI) into the citizen's phone wallet (**Heidi**).
- The insurer (`carbon.super`) **verifies** it (OpenID4VP) without any integration with the issuer, only by
  trusting its signing key.

| Piece | Where |
|---|---|
| Public IS hostname for the wallet | ngrok tunnel `scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh` (pod `ngrok-is740`); is740 hostname = `credentials.json → ngrok.domain` |
| is740 extras | `[openid4vp]` on (chart); presentation tables `k8_deployments/kubernetes-is-7.4.0/migration/openid4vp-presentation.sql` (applied by 02.1); EC request-signing key `generic_keystores_secrets/is740/key_gen_ec.sh` |
| All IS VC config (gov + carbon.super) | `scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh` (idempotent) |
| Gov portal (citizen gets the credential QR) | `https://gov-id.demo.choreolabs.com`: `use_cases/sample_ui_apps/gov-id-portal/` |
| Standalone verifier (OpenID4VP, M2M) | `https://vc-verifier.demo.choreolabs.com`: `use_cases/sample_ui_apps/verifier-portal/` |
| Wallet login on the customer portal | Connection **Personal Wallet** on `InsuranceCustomerPortalApp`; the login script skips TOTP after a wallet login |

```bash
generic_keystores_secrets/is740/key_gen.sh && generic_keystores_secrets/is740/key_gen_ec.sh
scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh
scripts/deployment/02.1-deploy-is740.sh
SKIP=setup scripts/wso2_component_configurations/switch-identity-provider.sh is740
scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh
use_cases/sample_ui_apps/gov-id-portal/deploy.sh && use_cases/sample_ui_apps/verifier-portal/deploy.sh
# /etc/hosts: ngrok domain (127.0.0.1 AND ::1), gov-id.demo.choreolabs.com, vc-verifier.demo.choreolabs.com
```

**Demo flow.**
1. **Gov portal:** Sam signs in → scans *Add to wallet* → the card is issued by `…/t/gov/oid4vci`.
2. **Customer portal:** *Sign in with Personal Wallet* → scan → share → logged in with no password or TOTP, and the policy loads.
3. **Verifier:** *Generate request* → scan → **VERIFIED**, showing the disclosed claims and key binding.

**Gotchas found on 7.4.0-SNAPSHOT** (details in the guide):
- The MySQL dbscripts lack the presentation tables.
- The 7.3.0-era keystore has no EC key (`x509_san_dns`).
- The trusted issuer must be **PEM**: the SSRF check blocks a JWKS URI that resolves to a private IP.
- The Console stores VC claim names as full URLs: use the short-name workaround.
- VC RBAC can't be configured.
- Digital Wallet connections support no groups or provisioning defaults, so users created by a wallet login
  (`jane@gmail.com`, `mark.taylor@example.com`) need **admin activation** (`carbon.super` group `citizen` → `insu_customer_role`).
- A custom attribute created via the API must mirror the Console's settings, or the tenant's SCIM breaks.

Full guide: `docs/README_verifiable_credentials.md`. Open items: `TODO.md`. Claude skill: `verifiable-credentials`.

### Step 36: Moesif cost per GenAI application + guardrail proxy throttling that actually fires — DONE 2026-10-11

**Symptoms.** Moesif showed cost 0 for CustomerInsuranceApp / InternalInsuranceApp
traffic, and the `token-based-ratelimit` added in the AI Workspace console on
`insurance-guardrail-proxy` never returned 429 from the guardrail UI.

**Cause — cost.** Moesif's cost comes from the `llm-cost` policy (it prices each
call from the response's model + usage against the gateway's bundled
`model_prices.json` and stores it as `x-llm-cost` for the analytics publisher).
None of the four OpenAI proxies, nor the `fullflow-ai-api-openai` provider, had
it — script 25's copy had been wiped by a later `02.4` re-run (see TODO.md).
A GenAI application can't carry policies itself (it only groups API keys +
proxy associations); the application in Moesif comes from the API key used.

**Cause — throttling.** The limit itself worked (two distinct prompts of ~65
prompt tokens exhaust 100/min), but `semantic-cache` ran before it, and its
entries live 60s (`vector_db_provider_ttl = 60`) — the same as the rate-limit
window. Repeating one prompt (what the UI's page told you to do) meant one real
call, then free cache hits until both reset together: never a 429.

**Fix.** `scripts/29-attach-llm-cost-and-guardrail-throttling.sh` adds `llm-cost`
to the four proxies and moves `token-based-ratelimit` first on the guardrail
proxy (once spent, even cache hits get 429). The UI's "AI Rate Limiting" page is
un-hidden, describes the real policy, and advances to the next example prompt
on every send. Verified through the full UI path (Platform Gateway → agent →
proxy): 200, 200, 429, 429.


### Step 37: Durable insurance claims — Standard workflow + AI agent on Temporal, decisions in ICP — DONE 2026-10-19/21

**Full technical write-up (architecture, APIs, sequence diagrams, agent loop, human tasks, gotchas):
[`integration/insurance_claims_workflow/README.md`](integration/insurance_claims_workflow/README.md).**

What it is: one integration, `insurance_claims_workflow` (WSO2 Integrator 5.1, `ballerina/workflow` 1.0.1,
Ballerina 2201.14.1), that runs every claim as a **durable workflow on Temporal**. The workflow ID is the
claim ID; a pod restart or a wait of days never loses a claim. Human decisions are taken in the **ICP 2.1.0
task inbox** by is740 users signed in with SSO.

| | Standard | Agent |
|---|---|---|
| Portal section | ⏳ Claims (Standard) | 🤖 Claims (Agent) |
| Steps decided by | Code (`processClaim`) | gpt-4o-mini via AI Gateway proxy `insurance-claims-agent-llmproxy` (`claimsAgent`) |
| Missing info | Adjuster asks for a document upload | Agent asks the customer in a chat |
| Document | When the adjuster asks | Always, before any payment (amount checked in code) |
| Escalation | Amount > $1,000 → ReviewClaim | Over the limit, mismatched document or unusual → AdjusterReview |
| Payment | ReleasePayout task (Finance, 5 min → EXPIRED) | `payClaim` review (Finance, 5 min); refused in code without a document + valid policy |

Pieces deployed:
- Temporal (`scripts/deployment/16-deploy-temporal.sh`, on the existing wso2-mysql)
- ICP 2.1.0 with is740 SSO and the roles ClaimsAdjuster / ClaimsFinance (`06-deploy-icp.sh`,
  `setup-icp-sso-is.sh`, `configure-icp-access-control.sh`)
- The claims agent's LLM proxy (`scripts/31-…`)
- The integration (`scripts/30-…`, k8s `insurance-claim`)
- `PlatformInsuranceClaimsAPI` on the Platform Gateway (`02.3`, `ONLY_API=PlatformInsuranceClaimsAPI`)
- The two portal sections

Clean-cluster order: `CLEAN_CLUSTER_DEPLOYMENT.md` Phase Q.

How it hangs together (details in the component README):
- **Portal → workflow:** gateway → `/insurance_claims` → `workflow:runWithId` / `sendData` (the pod's Temporal client).
  Status is read from the MySQL projection `insurance_claims`, which the workflow's activities write. The portal
  polls `GET /claims/{id}` every 4 s and maps the status to the next step.
- **ICP → workflow:** never inbound. The pod's ICP runtime bridge heartbeats to ICP, ICP returns queued commands
  (complete task, proceed review) in the response, and the bridge executes them in-process against Temporal.
- **Human tasks** are durable child workflows (`parentWorkflowId` = claim ID). Standard tasks are raised by code;
  the agent's AdjusterReview is raised by the model (role, form and timeout fixed in code); the agent's payment
  approval is a code-declared gate on `payClaim`.

Demo:
1. Portal → **Claims (Standard)** → $4,500 claim.
2. ICP as `emp@insu.demo.choreolabs.com` → ReviewClaim → NEED_DOCUMENTS.
3. Portal → upload / sample document.
4. ICP → ReviewClaimDocuments → APPROVE_CLAIM.
5. ICP as `manager@insu.demo.choreolabs.com` → ReleasePayout → release (within 5 min, or let it EXPIRE).

Agent version: **Claims (Agent)** → `doctor visit`, $300 → answer the question → upload an invoice → ICP
(`manager@`) "Approve AI-agent payout" → Proceed. Keep the Mac awake during demos (`caffeinate -d`); a sleeping
Mac freezes Colima and every durable timer.

### Step 38: AI Gateway policy catalogue in the guardrail UI, custom gateway build, Claude Code through the gateway — DONE 2026-10-21

The guardrail UI (`sample_ui_apps/ai_ui_guardrail_app_insurance`, https://insurance-guardrail.demo.choreolabs.com) now
groups its pages as **Routing & Resilience / Cost & Performance / Safety / Prompt Management**, and every
page has an **LLM Proxy** row saying which proxy serves it. Policies go on the shared `InsuranceGuardrailProxy`
unless they conflict in the demo; conflicting ones get their own proxy. Open items and full gotchas: `TODO.md`.

**Gateway:** `onprem-ai-gw` runs a **custom 1.2.1 build** — the stock 1.2.1 policy set (each pinned to its 1.2.1
version) plus `semantic-model-routing`, `time-based-model-routing`, `cost-based-model-routing` and
`intelligent-model-routing`, which no published image contains. Built locally (`wso2demo/ai-gw-routing-gateway-
{controller,runtime}:1.2.1`, never pushed) by `scripts/deployment/13a-build-custom-ai-gateway-image.sh` from
`k8_deployments/ai-gw-custom-build/build.yaml`; `13-deploy-ai-gateway.sh` calls it. Details:
`docs/README_ai-platform-deployment.md` → "Custom gateway image".

**Live proxies and policies** (all on `onprem-ai-gw`, project `insurance`; `api-key-auth` omitted):

| LLM proxy · context | Provider | Policies, in execution order | UI pages |
|---|---|---|---|
| InsuranceGuardrailProxy · `/insurance/guardrailllmproxy` | OpenAI | prompt-template → **pii-masking-regex** → semantic-cache → prompt-decorator → content-length-guardrail → url-guardrail → **llm-cost-based-ratelimit** ($0.001/5m, GCRA) → llm-cost | Prompt Template, PII Masking, Semantic Caching, Prompt Decorator, Content Length, Link Check, LLM Spend Limit |
| InsuranceGuardrailProxy2 · `/insurance/guardrailllmproxy2` (id `insurance-semantic-guard-proxy`, renamed) | OpenAI | semantic-prompt-guard → llm-cost → **token-based-ratelimit** (100 prompt / 1000 total tok/1m, moved here from Proxy1) | Semantic Prompt (= Topic Guardrail), AI Rate Limiting |
| InsuranceGuardrailProxy3 · `/insurance/guardrailllmproxy3` (`scripts/32-create-prompt-compression-proxy-in-ai-gw.sh`) | OpenAI | **prompt-compressor** (≤50 est. tokens untouched, else keep 50%; `$.messages[-1].content`) → llm-cost | Prompt Compression |
| InsuranceGuardrailProxy4 · `/insurance/guardrailllmproxy4` (`scripts/35-create-model-rollout-proxy-in-ai-gw.sh`, was console) | OpenAI | **model-weighted-round-robin** (gpt-4o-mini ×4, gpt-4.1-mini ×1, suspend 30 s; `requestModel` workaround) → llm-cost | Model Weighted Round Robin |
| ClaudeCodeProxy · `/insurance/claudecodeproxy` (`scripts/usecase/claude-code-proxy.sh`, also creates the provider) | **Anthropic** (`full-flow-ai-api-anthropic`) | token-based-ratelimit (300,000 prompt tok/1m) → **regex-guardrail** (only `claude-code-demo` folder) → prompt-decorator (generic: web development only; shared definition `scripts/lib/claude-code/claudecodeproxy.json`) → llm-cost | — (Claude Code in VS Code) |

**Not deployed / not working, shown with disabled buttons:**

| Proxy | Policies | Why |
|---|---|---|
| **InsuranceDUMMYGuardrailProxy** · `/insurance/dummyguardrailllmproxy` (saved in AI Workspace by `scripts/36-create-dummy-guardrail-proxy-and-guardrail-app.sh`, **never deployed — keep it that way**) | granite-guardian-prompt-injection (jailbreak + prompt_injection, threshold 0.5, 422) → azure-content-safety-content-moderation (severity ≥ 2, request + response) → llm-cost; dummy provider key | Both need an external safety service whose endpoint is gateway-level config we don't have (Granite Guardian model; Azure Content Safety resource). Pages: **Prompt Injection**, **Azure Content Safety** (NOT CONFIGURED badge, sending disabled). |
| InsuranceGuardrailProxy5 · `/insurance/guardrailllmproxy5` | time-based-model-routing (gpt-4o weekdays 09–18 Asia/Colombo, else gpt-4.1-nano) → llm-cost | Returns 500: the 1.2.1 controller never supplies `requestModel` (see TODO.md). Page hidden in the sidebar (commented out), file kept. |

**Plumbing:**
- `insurance_ai_gw_relay` has a generic `POST /insurance_ai_gw_relay/lab/{name}` (also on
  `PlatformInsuranceAiGwRelayAPI`, public + CORS) for proxies that need their own route:
  `compression` → Proxy3, `rollout` → Proxy4. Registered in credentials.json `aiGatewayLabProxies.<name>` as
  `keyRef`/`urlRef` pointing at `openAI.insurnce_app_guardrailN_llm_proxy` (+`_url`); rendered by script 20.
- All four guardrail proxy keys are attached to GenAI application **GuardrailApp** (Moesif cost per app).
- `scripts/tools/ai-gw-smoke-test.sh`: 13 behavioural checks (guardrails block, cache hits, limits trip) —
  run after any gateway change.
- UI: `ResponsePanel` treats ai-gw's 422 as a guardrail block; `components/StackedResponses.jsx` (routing pages:
  stacked answers, model-switch markers, raw JSON); `components/NotConfigured.jsx` (disabled pages).

**Claude Code through the gateway** (WSO2 guide "Configure Claude Code with AI Gateway", API-key billing):
VS Code, folder `/Users/ramindu/wso2/general_demo/demo_resources/claude-code-demo`, project-scoped
`.claude/settings.local.json` (never `~/.claude/settings.json` — that would reroute every Claude Code session):
`ANTHROPIC_BASE_URL=http://ai.gw.demo.choreolabs.com:18080/insurance/claudecodeproxy` (plain HTTP — the gateway cert only
names the in-cluster host), `ANTHROPIC_AUTH_TOKEN=dummy-value`, `ANTHROPIC_CUSTOM_HEADERS="X-API-Key: <key>"`,
`ANTHROPIC_MODEL=claude-haiku-4-5`. `ANTHROPIC_API_KEY` does **not** work in the extension (it needs an approval it
never asks for → claude.ai login → 401, endless "loading"). Demo: web-development answers (GitHub MCP tools work),
unrelated requests politely declined; the same settings in any other folder → 422.

**Gotchas worth knowing (details in TODO.md):**
- Policy order matters: PII masking must run **before** semantic-cache (otherwise raw PII goes to the embedding
  API and the cache stores restored real values); `llm-cost-based-ratelimit` must be listed before `llm-cost`
  (response phase runs in reverse). The console appends new guardrails at the end.
- **LLM Spend Limit settings (keep in sync):** gateway `budgetLimits: [{amount: 0.001, duration: "5m"}]`,
  `consumerBased: false`; UI `features/SpendLimit.jsx` `BUDGET_USD = 0.001`, `BUDGET_WINDOW = '5m'`. Demo result
  (2026-10-22): $0.000454 → cache $0 → cache $0 → $0.000557 → $0.000592 → **429** "blocked, back in ~118s".
- `llm-cost-based-ratelimit` uses **GCRA**: the budget refills continuously, it is not reset per window. With
  $0.001/1m, ~$0.0005 answers sent 20-30 s apart never tripped it; now $0.001/5m → 3 answers (even with pauses),
  4th → 429, recovers after ~2 min (verified 2026-10-22).
- **Rate-limit policies check before every body-inspecting policy**, whatever their array position: while a
  budget/quota is spent, guardrail checks and cache hits get 429 too.
- `model-weighted-round-robin`/`model-round-robin` v1.1.1 require `requestModel` but don't declare it: add
  `requestModel: {location: payload, identifier: $.model}` via the Platform API (the console can't show it, and
  re-submitting that guardrail in the console may drop it). The 0.9.x routing policies reject it as a param —
  hence Proxy5.
- Console "Generate API Key" in the Create-Proxy form = the proxy's **upstream** key on the provider; the
  **client** key is "Generate API Key" in the proxy's Get Started panel.
- A provider rename in the console can also change the proxy **context** (Proxy2 → `/insurance/guardrailllmproxy2`).
- Pre-existing issues fixed on the way: Proxy2 sent a stale provider key (on-topic 401s); semantic cache was
  silently off after a Redis restart (gateway restart recreates the index).

**Parked (TODO.md):** time/cost/semantic/intelligent routing (`requestModel`), Model Failover (needs a 429/5xx to
show), Customer Tier Routing on Anthropic (header router + `additionalProviders` reach Anthropic, but the request
arrives without a model). Clean-cluster order: `CLEAN_CLUSTER_DEPLOYMENT.md` Phase R.

### Step 39: Repo ready to share, clean-install prompt and deployment diagrams — DONE 2026-11-18/19

**Secrets out of git.**
- `credentials_local.json` was removed, and `credentials.json_example` now has every key that `credentials.json` has.
- The APIM AIO Moesif key comes from `credentials.json` `APIMAIOMoesif.key`. Script 03 creates Secret
  `apim-aio/apim-moesif-secret` from it. The vendored chart's new `wso2.deployment.secretEnvs` injects it as
  `APIM_MOESIF_KEY`, which `deployment.toml` reads as `$env{APIM_MOESIF_KEY}`.
- The is740 ngrok host is the placeholder `__IS740_HOST__` in `platform-gw-min.yaml`, `ai-gw-min.yaml` and
  `kubernetes-is-7.4.0/values.yaml`. `scripts/lib/render-values.sh` fills it from `ngrok.domain`; scripts 02.1, 05.1, 13
  and 21 use it.
- The unpushed history was rewritten with `git filter-repo` to drop the domain. Older `origin/main` history still holds
  the leaked keys, so those keys were rotated: Moesif (AI GW + Platform GW share one app, APIM AIO has its own),
  Pinecone and the Docker PAT. See TODO.md for the old keys that still need revoking.

**Clean install for someone else.**
- [`prompt.txt`](../../prompt.txt) is the first prompt; the runbook's "Start here" holds the same text. The skill's
  §-0.5 pre-flight has the user create their own accounts and keys, and Claude writes them into `credentials.json`.
- Claude loads the policy document into Pinecone (`vectordbingectionintegration`, `enableIngestion` on once, then off).
- `/etc/hosts` is a manual copy of `scripts/deployment/etc-hosts.wso2-demo`.
- is740 is the default IdP. Its image `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` is public on Docker Hub.
- [`docs/DEPLOYMENT_DIAGRAMS.md`](../../docs/DEPLOYMENT_DIAGRAMS.md) has a use-case inventory, a Level 0 diagram and a
  Level 1 diagram per use case.

**Ops lessons.**
- Running Colima `tuition` next to `default` (17 GiB of guest RAM on a 16 GB host) caused a cluster-wide probe-timeout
  restart storm.
- Stopping one Colima profile can cut the other VM's internet, because the profiles share the lima usernet; `colima restart`
  fixes it.
- APIM can lose a startup race with MySQL on a CPU-starved VM; delete the pod once MySQL is up.

**First fresh-clone run by a colleague (2026-11-19).**
- Results:
  - Phases A–K2, P and Q deployed on is740, with all automated smoke tests passing.
  - In Phase Q, a too-high claim filed as sam@gmail.com showed up as a human approval task in ICP for manager@insu.demo.choreolabs.com.
- The run hit 13 gaps, which the colleague fixed in their working tree; they are not merged yet:
  - missing gitignored files (keystores, secret YAMLs, `wso2am-conf-secret-conf.yaml`, the integrations'
    ConfigMaps/Config.toml, the UIs' package-lock.json);
  - `imagePullPolicy: Always` running `ramilu90/*` builds instead of local ones (employee portal, script 30);
  - ICP registration needed before deploying the backend, guardrail agent and relay;
  - the AI Workspace org had to be created through the Platform API;
  - APIM shared scopes clashed with is740 scopes during 02.1;
  - script bugs: `configure-asgardeo-key-manager.sh` quoting, the adaptive script needing the IS admin, script 13 on IS,
    the is740 migration missing `IDN_OAUTH2_REFRESH_TOKEN_BINDING`, a hard-coded Asgardeo org, the `ballerina/mcp`
    1.0.6 pin;
  - script 04 assumes distributed APIM.
- `prompt.txt` now lists all of them under "Known gaps on a fresh clone", asks for every optional phase instead of
  skipping, and ends with the Phase Q end-to-end check.

### Step 40: Asgardeo and IS 7.3.0 removed — is740 is the only identity provider — DONE 2026-11-19

First step of the industry use-case work: each industry (insurance today, others later) will be described by a
manifest, torn down through the products' REST APIs and switched with one script. Doing that across three IdPs
would triple every teardown/deploy path, so the demo now has exactly one: WSO2 IS 7.4.0-SNAPSHOT (is740).

**Code.**
- `scripts/lib/idp.sh` keeps its function names; `idp_active` always answers `is740`, `idp_is_section` →
  `IdentityServer740`.
- Deleted: `switch-identity-provider.sh`, `02-deploy-is.sh`, chart `k8_deployments/kubernetes-is-7.3.0.1`,
  `configure-asgardeo-key-manager.sh`, `setup_ai_workspace_asgardeo_app.sh`, `setup_api_portal_asgardeo_app.sh`,
  `setup_api_portal_publishing_access.sh`, insurance `04`/`11`/`15`/`28`, the 7.3.0 → 7.4.0 migration deltas.
- `02.1-deploy-is740.sh`: on a fresh cluster it creates an empty 7.4.0 schema from the pack's dbscripts
  (`RECREATE=1` drops and recreates); the live DBs are kept. `setup-is-identity-resources.sh` then creates every
  identity resource and is now the only identity provisioning script.
- Asgardeo branches removed from 06, 09, 12, 13, 02/02.x and every AI Gateway script, 12/13/14 platform deploys,
  `b2busecase/deploy.sh`, the UI configs; `setup_insurance_portal_login_branding.sh` is now a payload builder only (replaced 2026-11-20 by the shared template `scripts/lib/is-branding/build-login-branding.py`).
- credentials.json: Asgardeo / IS 7.3.0 sections removed, `demoUsers.password` added.
- Runbook, `prompt.txt`, the clean-install and is740 skills rewritten for one IdP (Phase C = is740).

**Live cluster.**
- APIM: key managers `AsgardeoKM` and `WSO2IS7` deleted. APIM refused first with 412 "Key Manager is already used
  by an API or an Application": the DevPortal apps still had key mappings for them. Cleaned up with
  `POST /devportal/v3/applications/{app}/oauth-keys/{keyMappingId}/clean-up`; a disabled KM hides its mappings
  from the listing, so the WSO2IS7 mapping ids came from `AM_APPLICATION_KEY_MAPPING`.
- AI Gateway: MCP proxy `customer-employee-mcp-server` `mcp-auth` issuers `['WSO2IS740']` (PUT + new deployment);
  helm upgrade without the `Asgardeo`/`WSO2IS` key managers (controller scaled to 0 first). Smoke test 13/13 before
  and after; an IS client-credentials token initializes the MCP proxy (200).
- Platform Gateway: same helm upgrade (key managers `WSO2IS740` + `Curity`), then `fix-platform-gw-after-restart.sh`.
  IS token through `PlatformInsuranceGuardrailChatAPI` 200, no token 401.
- IS 7.3.0: helm release `wso2is`, its secrets, the `*_720` DBs and the in-cluster `is.demo.choreolabs.com` CoreDNS entry removed.
- Backups: `~/k8s-backups/asgardeo-is730-removal-<ts>/` (KM JSON, helm values, DB dumps, MCP proxy, CoreDNS) and
  `~/k8s-backups/is730-removed-<date>/` (the 7.3.0 chart incl. its gitignored secrets).

**Open** (TODO.md): `setup-is-identity-resources.sh` stops with 403 `APP-60520` when it PATCHes
`InsuranceCustomerPortalApp` (adaptive script needs `internal_application_script_update`, which the management app
doesn't get) — pre-existing; the fresh-cluster schema path of 02.1 is untested.

### Step 41: Insurance as a use-case pack — manifest, REST teardown, redeploy round trip — DONE 2026-11-19

Phase 0 of the industry use-case work. `use_cases/insurance/usecase.json` lists everything insurance owns on each
product plus its 31 ordered deploy steps; `scripts/usecase/` (README there) has `status`, `teardown`, `deploy`,
`switch`, `snapshot-ai-workspace` and `restore-ai-workspace`.

**Round trip on the local Colima cluster (2026-11-19).**
- Teardown (REST APIs only): 73/73 artefacts removed with no errors — 7 IS apps + their roles, 3 agents, 3 groups,
  5 users, 2 B2B orgs, the MCP API resource and 4 scopes; 3 DevPortal apps, 10 APIs (Platform GW ones undeployed
  with them), the APIM MCP server, 4 shared scopes; 14 AI Workspace proxies (the Claude Code proxy was kept then; since 2026-11-20 it belongs to the use case and is removed and recreated by the `claude-code-proxy` step);
  12 Kubernetes workloads/services/ingresses plus configmaps/secrets; the `insurance_claims` DB. The shared platform
  (IS platform apps, APIM test APIs, LLM providers, VC issuer side) was untouched. Gateways answered 404 on every
  removed route right after.
- Deploy: all 31 steps, `status-usecase.sh` → all 73 present, AI Gateway smoke test green (see below), portals 200,
  guardrail chat through the Platform Gateway 200 with an IS token, unauthenticated customer API 401.
- Hand-made AI Workspace config came back through the export: proxies 4/5 and the dummy proxy recreated (new keys
  written to credentials.json), UI-added policies re-applied on the guardrail and OpenAI proxies.

**Fresh-path bugs the round trip found and fixed.**
- `01-deploy-mock-backend.sh`: MCP validation ran before the Ballerina listener was up → retries for ~2 min.
- `02.1-…`: APIM shared scopes failed with 409 because IS already had them (setup-is-identity-resources.sh creates
  them for its roles) → on 409 the script creates them with the WSO2-IS-7 key manager(s) disabled for ~15 s and
  re-enables them (also on exit). This was one of the colleague's fresh-clone gaps.
- `configure-icp-integration.sh`: offline mode — when ICP is down but credentials.json caches the project,
  integration and secret, it only writes the runtime-bridge config. `30-…` skips its ICP runtime check then.
- `deploy-usecase.sh`: piped answers lost their trailing newline (`$(...)`), so `read` hit EOF and script 12
  exited silently → `jq -j`.

**Not covered / kept:** ICP project and access control (ICP scaled to 0 — cached registrations reused), Agent
Manager (Cloud SaaS tracing registrations and the self-hosted AMP evaluation monitors — managed by hand, see
below), TOTP enrolments of the recreated users (they re-enrol on first login).

**API Portal (added after the round trip):** the `API-Portal` IS app now allows the password grant, so
`get_api_portal_token.sh` gets an `ap_admin` user token as the IS admin without a browser (`--browser` keeps the
old PKCE login). Teardown step 3b DELETEs the manifest's `apiPortal` entries; deploy step `api-portal` runs
script 27, which fetches its own token. Verified: delete → 404 → republish → created.

**Agent Manager stays manual by decision.** The user registers each agent in the Agent Manager console, pastes
the OTel endpoint and agent API key into `credentials.json → agentManagerCredentials.<agent>`, and tells Claude
it is updated; Claude then runs `configure-agent-manager-integration.sh` for that agent (or its deploy step) and
restarts the pod. Teardown and deploy never call Agent Manager.

### Step 42: Full clean-cluster run, Phase R scripted, fresh-install gaps closed — DONE 2026-12-01

First full run of `CLEAN_CLUSTER_DEPLOYMENT.md` on a fresh Colima cluster with only the user's own accounts (OpenAI
only, no Mistral): every phase except Curity. Browser-verified by the user: portal chat (customer + employee), agent
claim, both claims workflows with the ICP human task, wallet login; Claude Code through ClaudeCodeProxy.
Commits `6a5f1a0`, `1dea906` and the follow-up docs/scripts commit.

- **Phase R has no console steps any more** (all through the AI Workspace API, the AI Gateway's control plane):
  `34` (PII masking with `POLICY_NUMBER` + $0.001/5 m spend limit) and `35` (Proxy4) ported from the energy pack;
  new `36` (InsuranceDUMMYGuardrailProxy + GenAI app GuardrailApp with the keys of Proxy1–4), also in energy/tax;
  `claude-code-proxy.sh` creates the Anthropic provider. All are `usecase.json` deploy steps.
- **Fresh-install fixes:** backend ICP registration before `01` (all five integrations import the ICP bridge);
  relay `20` after Phase K's `23`; `02.2` works without Mistral (still creates the MCP proxy the agents need);
  `13` creates `ai-gw-embedding-secret` and mints its own token; `05.1`/`13` update CoreDNS for `platform.gw`/`ai.gw`
  (`scripts/lib/coredns-host.sh`); `01` keeps 02.1's IS CoreDNS entries; `02.1` generates the IS admin password;
  gov tenant admin defaults to `govadmin`; APIM ingress cert gets a commonName (keytool); `14` waits 15 min for
  its image. Platform Gateway registration form values are in the runbook (Phase B).
- **Environment, not repo:** `ghcr.io` blob pulls at 20–180 KB/s (Docker Hub ~9 MB/s) made each gateway image
  build take up to ~2 h; a corrupt Ballerina BIR cache broke `30`. Both are in runbook §13c.
- **Platform Gateway moved to 1.2.1** (same release as the AI Gateway, shared base images). Checked first: both
  builders' policy engine needs sdk/core v0.3.3, both stock policy sets top out at v0.3.4, so `opa-policy` v0.1.0
  stays; only 4 stock policies changed. Verified: relay health/lab routes 200, semantic guard 422, authenticated
  guardrail chat 200, `platform-gw` active in APIM.
- **Open:** `02.2`'s closing check still
  probes the skipped Mistral proxies; `36` not yet run live for energy/tax.

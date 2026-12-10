# Insurance use case — open workarounds / TODOs

Tracks anything currently broken, worked around, or left unfinished in the
insurance use case that isn't captured as a resolved "Known issue" in
`README.md`. Check this file whenever asked "what's left" / "what's a
workaround right now" for this use case — don't rely on conversation memory
alone, since fixes here land across multiple sessions.

---

## OPEN (2026-12-11): "Issue management" page (governed GitHub issue agent) only in retail — add to the other packs

Retail's employee portal has a Workspace item **Issue management**: GitHub issues and commits of
`ramindu90/ai-governance-demo` plus an issue chat agent, all through the AI Gateway (GitHub via the `githubmcp`
MCP proxy with its 17-tool allowlist, Claude via the generic `/<pack>/claudecodeproxy`). It shows the Claude Code
demo's four behaviours in the portal: a project question answered, an unrelated one declined, "list the branches"
fails (no tool), "list the latest commits" works.

Retail pieces: `integration/retail_issue_agent` (no tracing, no ICP), `scripts/37-deploy-integration-retail-issue-agent.sh`
(deploy step `issue-agent`), `apim_artefacts/{Platform,}RetailIssueAPI` (02.1, 02.3, 09 subscription, API Portal via 27),
`sample_ui_apps/retail-employee-portal/src/pages/IssueManagement.jsx` (+ nav in EmployeeDashboard.jsx, `issueApiBase` in
config.js), `usecase.json` (apim.apis, apiPortal.apis, kubernetes lists, step).

To add it to insurance / energy / tax: the pack first needs the `githubMcp` section + `github-mcp-proxy` step (retail
only today), then copy the pieces above with the pack's names (`<pack>_issue_agent`, `<Pack>IssueAPI`, the employee
portal's sidebar) and the Claude Code proxy key path `claude.codeProxy.<pack>.apiKey`. `new-usecase.py` copies from a
source pack, so scaffolding a new pack from retail brings it along.

---

## BLOCKED (2026-12-11): Choreo Agent Manager agent limit → one project per use case, then set up the A2A pairs

- **Blocker:** Choreo Agent Manager (`console.cloud.choreolabs.com`) limits how many agents an organization can have.
  The user is getting the limit raised and will say when it's done. Until then, only the retail A2A pair is set up
  (`nordvik-shopping-assistant` + `nordvik-returns-agent`, project `retail`).
- **After the limit is raised:**
  1. Create one Choreo Agent Manager project per use case: `retail` (exists), `insurance`, `energy`, `tax` (any new pack
     gets its own project too). Each project holds that pack's Python agent (`amp-python-agents/<id>`) and its A2A pair.
  2. Per project, the user follows the pack's runbook `features/agent-manager/integrator-a2a/runbooks/<id>.md`
     (also `amp-python-agents/a2a/runbooks/<id>.md`): Devant MCP server, `<id>-openai`, `<id>-mcp` on OAuth with the
     scopes, both agents, roles + group `customer-facing-agents`, Try It with the test prompts. Insurance also needs
     `insuranceservice` on Devant.
  3. Claude checks with `CHAT_URL=… A2A_URL=… ./test.sh <id>` and updates the demo doc's "A2A runbooks per industry
     pack" table ("Set up on Choreo Agent Manager" column).
- The runbooks already assume the project is named after the use case (`Project <id> → Add Agent`).


## Gateway toggle — code done 2026-11-25, NOT deployed yet

Same change as energy (see use_cases/energy/TODO.md): classic twins InsuranceClaimsAPI + InsuranceInternalAgentChatAPI
(02.1, 09, usecase.json), Platform* artefacts Created + demote step in 02.3, portal toggle. Portals build offline. Goes
live with this pack's next switch/deploy; then test both gateways in a browser.

## OPEN (2026-11-25): ICP runtime-bridge heartbeats are traced → Agent Manager SaaS span quota (90% used)

- **Cause:** every agent registered with Agent Manager has `tracingEnabled = true` and (until now) no sampler, and
  the ICP runtime bridge (`wso2/icp.runtime.bridge` 2.0.0) sends its heartbeat through a plain `http:Client`. So each
  heartbeat (`IcpClient:sendHeartbeat` / `sendDeltaHeartbeat`) became a **5-span trace** in the SaaS org, every 10 s,
  per agent, with zero traffic: about 43k spans/agent/day. Confirmed in the Agent Manager trace list.
- **Mitigated (generic, all packs):**
  1. Agents traced by Agent Manager heartbeat every **60 s** (`heartbeatInterval` in `[wso2.icp.runtime.bridge]`,
     set by `configure-agent-manager-integration.sh` and kept/added by `configure-icp-integration.sh`). ICP's
     `heartbeatTimeoutSeconds` was raised 30 → 150 (`integration-control-plane-2.1.0/kubernetes/icp-config.yaml`,
     applied live) so they aren't marked OFFLINE. Untraced integrations (workflows, relay, backends) stay at 10 s,
     so ICP human-task commands aren't delayed. Commands to a traced agent can now take up to 60 s.
  2. Tracing is **off by default**: one switch, `credentials.json AgentManager.tracingEnabled`, honoured by every
     deploy. Use `scripts/usecase/agent-tracing.sh on|off|status` (live agents: ConfigMap + restart, no rebuild).
     **Turn it on before an Agent Manager demo and off afterwards.** Only **customer agents** ever trace
     (`AgentManager.tracedAgents`, default `["*_customer_agent"]`); internal (employee) and guardrail agents always
     stay `tracingEnabled = false`, even with the switch on.
- **Still open (product side, raise with the Integrator/ICP bridge team):** the bridge should not create spans for its
  own heartbeat/control traffic (or should let you turn that off), and should keep heartbeat events separate
  from integration events. That is the same "idle integration" problem raised in BU Integration Discuss. A
  sampler can't fix it on our side: `traceidratio`/`ratelimiting` would drop real chat traces as well. Once the bridge
  is fixed, revert heartbeat to 10 s and ICP timeout to 30 s.

## DONE (2026-11-24): OpenAI credits exhausted, topped up the same day (smoke 13/13); if the AI-GW runtime started while credits were out, restart it (semantic-prompt-guard chain)

- `credit_balance_exhausted` (HTTP 429 `insufficient_quota`) on the shared OpenAI key, found while testing the tax
  pack's agent refund flow. Affects every pack's chat agents, workflow agents, guardrail lab, Claude Code proxy,
  embeddings and the AMP evaluators. Add credits at platform.openai.com → Billing; no redeploy needed (same key);
  verify with `scripts/ai-gw-smoke-test.sh`. Tracked for the active pack in `use_cases/tax/TODO.md`.

## OPEN (2026-11-23): Curity is an add-on, so it now lives in `features/curity/`

- **APIM key manager connector**: `features/curity/apim-km/` (enable/disable/test). It was started 2026-11-19 in
  an untracked `extensions/` folder and finished 2026-11-23. See that README for what it changes in Curity and APIM.
- **Curity login per pack** = feature `features/curity/portal-login/enable.sh <pack>` (2026-11-25): enabled for
  insurance and energy; energy's Curity mode calls PlatformEnergyInternalAPI. DONE 2026-11-25: the portal button is
  shown only with `VITE_CURITY_ENABLED=true`, which each pack's 06 script writes from `Curity.portalLogin.enabled`
  (tax and new scaffolded packs: hidden). Tax portal is rebuilt with it at tax's next deploy.

## OPEN (found 2026-11-22, energy's first deploy): packs depend on untracked local files

The scaffolder (`new-usecase.py`) copies **tracked** files only, but four integrations' deploy scripts need
gitignored local files that only ever existed by hand for insurance — and a fresh clone has none either:

- `integration/<pkg>/Config.toml`, `config-map-<pkg>.yaml`, `ballerina-<name>-secrets.yaml` for the relay,
  guardrailed agent, customer agent and internal agent (`.gitignore`: `config-map*.yaml`, Config.toml, secrets);
- `sample_ui_apps/*/package-lock.json` (`.gitignore:89`) — the Dockerfiles run `npm ci`, which needs one.

Worked around for energy (files generated locally, not committed): lockfiles from an `npm install`, and the
integration files from insurance's local copies with renames, insurance's Agent Manager keys removed
(tracing off until registered), energy agent secrets from credentials.json, then
`configure-icp-integration.sh` for fresh ICP bridge secrets (project `energy`). Generator kept at the session
scratchpad only. **Fix properly:** commit secret-free templates (or render all four files from credentials.json
in the deploy scripts, like script 30 already does for the workflow), and either commit package-lock.json or
switch the Dockerfiles to `npm install`. Same fix closes several of the fresh-clone gaps below.

## DONE (2026-11-23, branch choreolabs-hostnames): demo hostnames *.demo.choreolabs.com -> *.demo.choreolabs.com

Live on energy: APIM, Platform GW, AI GW, ICP (+SSO), AI Workspace, API Portal, gov-id/vc-verifier portals and
every energy portal/agent/API redeployed on <host>.demo.choreolabs.com; mkcert leaf covers both zones; smoke 12/13
(the known recovered policy-engine panic). Still open:
- **Curity** moved 2026-11-23 via RESTCONF: base-url https://curity.demo.choreolabs.com:8444 (issuer follows), new
  mkcert keystore `curity-mkcert-ssl-2` on service-role default (old `curity-mkcert-ssl` kept), CORS + client
  `insurance-employee-portal-curity` redirect URIs/origins for both new employee-portal hosts (old ones kept).
  Backup: ~/k8s-backups/curity-config-20261123-011013-pre-choreolabs.json. Not done: an energy Curity client —
  the energy employee portal's "Login via Curity" uses `energy-employee-portal-curity` (doesn't exist) and Curity's
  scope procedures are insurance's (list_policies/update_policy). Config lives in the container FS (docker commit
  a new snapshot before any `docker rm`).
- ~~GovIdPortalApp callback/allowed origin~~ -> https://gov-id.demo.choreolabs.com: done 2026-11-23 by
  setup-is-verifiable-credentials.sh (now converges it; run with the user's explicit OK for this change).
- ~~Legacy aliases~~ dropped 2026-11-23: CoreDNS is a single demo.choreolabs.com zone, the mkcert leaf has no
  WSO2-domain SAN, /etc/hosts is choreolabs-only. Second pass renamed every other demo host (gw, is, cp host,
  envoygw, kgw, extgw, ext-gw, websub, websocket, rabbitmq, kibana), APIM gateway environments (APIM reinstalled),
  agents' MCP redirect URIs (IS callbacks + agents), Curity (keystore curity-mkcert-ssl-3, old URIs/CORS removed),
  platform admin -> admin@demo.choreolabs.com (old IS user deleted). Live sweep: no config map, ingress, secret or
  carbon.super IS app callback holds a demo WSO2-domain host; smoke 13/13. Kept on purpose: K8s API groups
  (gateway.api-platform.wso2.com, dp.wso2.com), Agent Manager cloud, docker/registry/helm, docs/website links,
  vendored charts/source, WSO2 contact emails.
- **Insurance** not redeployed since the rename: its next switch picks the new hosts up (local config renamed too).

### History: PLANNED (decided 2026-11-22)

User decision: every demo hostname we made up under the WSO2 domain moves to the company domain choreolabs.com (visible in
demo URLs/recordings). Separate project, not mixed into an industry pack. Open:
- [x] Zone decided 2026-11-22: `<host>.demo.choreolabs.com` (e.g. energy-customer.demo.choreolabs.com).
- [x] Timing decided 2026-11-22: AFTER the energy round trip (layers 3-7 + live switch on today's hostnames).
- [ ] First make the domain ONE setting (credentials.json) read by every script/template, then switch + full redeploy
  (mkcert certs, IS redirect URLs, APIM vhosts + key managers, Platform/AI GW config, ingresses, /etc/hosts, ngrok).
- Change: our hosts — those in scripts/deployment/etc-hosts.wso2-demo (aio, is740, icp, gw, ai.gw, platform.gw,
  apiportal, aiworkspace, gov-id, vc-verifier, curity, <usecase>-customer/-employee/-guardrail/-b2b, ...) + unused
  chart defaults (am/idp.am/websub/websocket...). NOT a blind sed — must NOT change real WSO2 names:
  Kubernetes API groups (`gateway.api-platform.wso2.com/v1alpha1`, APK `dp.wso2.com`/`cp.demo.choreolabs.com` — cp.demo.choreolabs.com is
  ALSO one of our hosts, decide per line), license URLs (www.wso2.com), *.docs.wso2.com links, docker.wso2.com /
  registry.wso2.com, WSO2 Cloud SaaS (console.agent-manager.cloud.wso2.com, *.obs.dp.cloud.wso2.com), product names.
- Demo contact addresses: DONE 2026-11-22 (53b8a76) — support@support.demo.choreolabs.com, claims.demo.choreolabs.com, B2B
  users @<org>.demo.choreolabs.com (energy). Insurance B2B users renamed in the repo to @bestcarmart/@acmelogistics.demo.choreolabs.com; the LIVE IS keeps
  the old .com names until the next insurance teardown+redeploy (do both together — redeploying only the insurance
  backend before that would break the B2B partner views). credentials.json organizations.*.users is rewritten by the deploy.
  Same for the staff users emp@/manager@insu.com -> @insu.demo.choreolabs.com (repo 2026-11-22; live at that
  redeploy — the insurance backend keys manager's own policy by that username). Energy: @enrg.demo.choreolabs.com.

## DONE (2026-11-19), with open follow-ups: insurance teardown/redeploy round trip (use-case packs Phase 0)

See README Step 41 and `scripts/usecase/README.md`. Open:
- [ ] Recreated demo users have no TOTP enrolment any more — first portal login asks to scan a new QR code.
- [ ] ICP: project/integrations and `configure-icp-access-control.sh` were not exercised (ICP scaled to 0). Scale ICP
  up once and run the access-control step, or tear down/redeploy with ICP running.
- [x] API Portal entries: now in the pack (2026-11-19). The API-Portal app allows the password grant, so teardown
  DELETEs the manifest's `apiPortal` entries and the `api-portal` deploy step republishes (script 27, no browser).
- [ ] The AI Gateway policy engine logged 4 recovered nil-pointer panics while proxies were being redeployed
  (none during traffic afterwards; smoke test green). Watch for it on the next deploy.
- [x] 2026-11-20 clean-state audit: deleted unused leftovers (IS role `insu_customer_org`, app `SharableDelete`,
  user `testuser`, AI Workspace `test-proxy` + pruned from `.state` exports). The Claude Code proxy is now owned by
  the use case (`claude-code-proxy` deploy step, definition in `ai_workspace/claudecodeproxy.json`).
- [x] API Portal `test-proxy` deleted (2026-11-20). It was blocked by HTTP 409 "API has active keys": key `portal-test-key`
  (2026-09-21, an Asgardeo-era user that no longer exists; v0.9 has no admin revoke). Fixed in Postgres
  `api_portal.api_keys` (marked REVOKED, then the row deleted — the FK `api_keys_api_uuid_fkey` blocks the API delete even
  for revoked keys), then REST DELETE → 200. Teardown will hit the same 409 if a portal user creates a key on a use-case
  entry.
- [x] Deleted (2026-11-20, user's call) the 3 hand-made streaming-test APIs ClassicOpenAIAPI, ClasssicStreamTestAPI,
  PlatformGwtreamTestAPI (subscriptions removed first). Exports in ~/k8s-backups/streaming-test-apis-20261120/.
- [ ] ICP access control is manifest-driven since 2026-11-20 (`icp.accessControl`, plus role/group/SSO-mapping removal in
  teardown step 2) — NOT tested live, ICP is scaled to 0. Test both when ICP is next up.
- [ ] Phase 0b: make the shared identity/UI/gateway scripts read the manifest (they still hard-code insurance),
  so a second industry can reuse them — next, together with the `industry-usecase` skill.

## DONE (2026-11-19), with open follow-ups: Asgardeo and IS 7.3.0 removed — is740 is the only IdP

Step 1 of the industry use-case work (see README Step 40). Code: `scripts/lib/idp.sh` is is740-only; deleted
`switch-identity-provider.sh`, `02-deploy-is.sh`, `configure-asgardeo-key-manager.sh`,
`setup_ai_workspace_asgardeo_app.sh`, `setup_api_portal_asgardeo_app.sh`, `setup_api_portal_publishing_access.sh`,
insurance `04`/`11`/`15`/`28`, chart `kubernetes-is-7.3.0.1`; credentials.json sections `Asgardeo*`,
`IdentityServer`, `UIApp`, `B2B`, `*Asgardeo`, `AIWorkspaceOIDC`, `APIPortalOIDC`, `GuardRailAI`, `OtherApp`
removed; demo password moved to `demoUsers.password`. `02.1-deploy-is740.sh` creates an empty 7.4.0 schema on
a fresh cluster instead of copying 7.3.0's DBs. Live: APIM key managers `AsgardeoKM` + `WSO2IS7` deleted (their
DevPortal key mappings cleaned up first), gateway key managers `Asgardeo` + `WSO2IS` removed (helm upgrades,
AI GW smoke test 13/13, Platform GW canary 200), MCP proxy `mcp-auth` issuers = `['WSO2IS740']`, IS 7.3.0
release + secrets + `*_720` DBs + CoreDNS entry removed. Backups: `~/k8s-backups/asgardeo-is730-removal-*`
(KM JSON, helm values, DB dumps, MCP proxy, CoreDNS) and `~/k8s-backups/is730-removed-*` (chart incl. secrets).

- [x] **`setup-is-identity-resources.sh` stopped with 403 `APP-60520` at `InsuranceCustomerPortalApp`** — FIXED
  2026-11-19. The adaptive TOTP-skip script needs `internal_application_script_update`, which lives in a separate
  system API, *Application Authentication Script Management API*
  (`/api/server/v1/applications/(.*)/authenticationSequence/script`). Phase 0 now authorizes
  `fullflowManagementApp` for it with admin:admin (21 APIs / 79 scopes), and `api_resource_id` falls back to an
  exact match on the full listing (IS's `identifier eq` filter doesn't match identifiers with `(.*)`). Full run
  verified on the live is740, credentials.json unchanged. (Before, only `setup-is-verifiable-credentials.sh` could
  set that script, because it calls IS as admin.)
- [ ] Fresh-cluster path of `02.1-deploy-is740.sh` (empty schema, then `setup-is-identity-resources.sh` creating
  everything) is untested — the live cluster keeps its migrated DBs.
- [ ] Legacy, not-running scripts still reference `is.demo.choreolabs.com` / Asgardeo: `scripts/deployment/09-…`, `10-…`,
  `11-deploy-apk-new.sh`, `use_cases/sample_ui_apps/banking/*`. Delete or update them when they're needed again.
- [ ] `use_cases/insurance/README.md` and `docs/*` keep their Asgardeo/IS 7.3.0 history (a banner at the top of
  each says so); `asgardeo-authz-model.md` keeps its name.

## OPEN (2026-11-19, partly done 2026-11-28): colleague's fresh-clone fixes, revoke the old keys

- [x] **Colleague's fixes merged 2026-11-28** from [WSO2SADemo/wso2_platform_k8#1](https://github.com/WSO2SADemo/wso2_platform_k8/issues/1)
  (patch, no push rights): `ballerina/mcp` local pin dropped (all 6 agents build from a fresh copy, mcp 1.5.0 from
  Central), adaptive-script PATCH as the IS admin (APP-60520), script 13 mints the AI Gateway token, and the APIM
  `wso2am-conf-secret-conf.yaml` template committed (our original file + their `.gitignore` exception). Also done:
  `IfNotPresent` in scripts 17/30 of all 3 packs, `useCase.active` in `credentials.json_example`; 02.1 already
  disables the IS key manager for the scope clash; ICP registration is the `icp-register` deploy step.
  `prompt.txt` "Known gaps" + the runbook copy trimmed (still identical).
- [x] **2026-11-30:** every pack's gitignored `Config.toml` / config-maps / secret YAMLs render from tracked
  `*.tmpl` + credentials.json (`scripts/usecase/render-local-config.py`, run by the scripts); the 6 portal
  `package-lock.json` files are tracked. Dropped on purpose: the is740 DB migration table (is740 is always created
  fresh, never migrated) and a configurable image registry (the `ramilu90/*` images are public).
- [x] **2026-11-30:** script 12 registers the Platform organization (`POST /api/v0.9/organizations`, AIWorkspace
  app token with `ap:organization:manage`; 409 = exists) and writes `identityProvider.platformOrgIdpRef.is740` from
  the token's `org_id`; 02.1 writes `IdentityServer740.baseUrl` (no script did — a fresh clone pointed every script at
  the legacy host). Script 04 rewritten for the All-in-One: trusts the aio ingress cert (+ mkcert CA) in
  apim-aio/apim-keystore-secret; script 15 re-runs it. Verified: org block live (409 path) and 04 `DRY_RUN=1`; the
  201 path and a real 04 run happen on the next fresh install.
- [x] **2026-11-30:** `generic_keystores_secrets/apim/new_keys/key_gen.sh` rewritten: relative paths, CA bundle from
  `client-truststore-pack.jks` if present else the APIM image's default truststore (docker), only generates files
  (script 01 creates the Secrets and runs key_gen.sh when the keystores are missing), never replaces an existing
  keystore without `--force`. Dropped its cp.demo/is.demo fetches and the IS 7.3.0 secrets.
- [x] **2026-11-30:** integration keystores: `integration/key_gen.sh` rewritten (relative paths, truststore =
  own cert + APIM wso2carbon as control-cert + is740 cert; keeps existing unless `--force`), run by 01 when missing;
  01 applies the legacy `apim-secrets.yaml` / `ballerina-secrets.yaml` only if present (nothing in AIO or the packs
  uses them). is740: 02.1 runs `is740/key_gen.sh` / `key_gen_ec.sh` when their output is missing (both now keep an
  existing keystore) and pulls the public IS image instead of failing. Script 09 rewritten: re-syncs control-cert /
  is740-internal-cert / aio-ingress / mkcert CA into the integration truststore and updates the secret with all four
  key names (the old one dropped keystore.p12/truststore.p12, which every pack mounts) — no `cp.demo` left in the
  AIO flow. Fresh-clone generation of every keystore tested in a scratch tree; live files untouched (guards).
- [ ] **Revoke the old keys** that are still in `origin/main` history: OpenAI `sk-proj-…IjEA`, the old Pinecone key and the old Docker PAT.
  Every live sink already uses the new ones.
- [ ] Optional: delete the APIM REST client `moesif_traffic_check`, a leftover from the Moesif key test.
- [ ] The Curity trial licence expires on **2026-12-04** (renewed 2026-11-19; the live key was checked over RESTCONF on 2026-11-23).

## DONE (2026-10-28), with open follow-up: `openAI.wso2openAIKey` rotated in credentials.json

- **Synced to the live cluster:** AI Gateway LLM provider `fullflow-ai-api-openai` (02.4 Phases 0–4
  ONLY — a full 02.4 re-run would PUT the OpenAI proxies without globalPolicies and wipe llm-cost etc.),
  secret `ai-gw/ai-gw-embedding-secret` (+ restart of BOTH ai-gw-controller and gateway-runtime),
  secrets `ballerina/ballerina-insurance-{customer,internal}-agent-secrets` `openAIKey` (+ restarts).
  LLM proxy keys (`insurnce_app_*_llm_proxy`) are unaffected. Verified: chat via
  customeropenaillmproxy 200, embeddings with the new key 200.
- **Open:** self-hosted Azure AMP (20.102.109.189) was unreachable, so its evaluator LLM providers
  `insurance-eval-openai` and `travel-eval-openai` still hold the OLD key → LLM-judge evaluators will
  fail. When AMP is back: `amctl login`, then update each provider's upstream auth in the AMP console
  (or delete + re-run script 26 / travel script 01 — the scripts skip an existing provider).
- **Also:** the old `credentials_local.json` (untracked + deleted 2026-11-18, still in git history before
  b0bbbc7) held a real, different `sk-proj-…IjEA` key — revoke it in OpenAI. Its Pinecone, Docker PAT and
  Moesif values were rotated on 2026-11-18.

## DONE (2026-10-21): AI Gateway upgraded to a custom 1.2.1 build with the 4 LLM routing policies

- **Why custom:** semantic-model-routing, time-based-model-routing, cost-based-model-routing and
  intelligent-model-routing are in the Policy Hub, but NO published gateway image has them (checked
  1.2.0, 1.2.1, 2026.09.24, main-* dev builds). Built with the `ap` CLI from
  `k8_deployments/ai-gw-custom-build/build.yaml` (stock 1.2.1 set, every policy pinned to its 1.2.1
  version, + the 4) by `scripts/deployment/13a-build-custom-ai-gateway-image.sh`, which 13 now calls.
  Images `wso2demo/ai-gw-routing-gateway-{controller,runtime}:1.2.1` are LOCAL only (colima Docker =
  k3s image store), `pullPolicy: IfNotPresent`. Chart stays 1.2.2. vs 1.2.0 only 4 patch bumps:
  pii-masking-regex 1.0.4, aws-bedrock-guardrail 1.2.0, openai-to-{anthropic,gemini} 0.9.1.
- **Gotcha:** the controller must read `definitions_path = /app/policies` (set in ai-gw-min.yaml);
  the chart default `./default-policies` holds only the stock set, so the runtime had the routing
  policies compiled in while AI Workspace only saw 54 policies. Now 58, gateway isActive, v1.2.1.
- **Verified:** new `scripts/tools/ai-gw-smoke-test.sh` 13/13 (was 12/13 on 1.2.0, see below).
- **Rollback:** `helm rollback ai-gw 23` (stock 1.2.0); snapshot in `~/k8s-backups/ai-gw-1.2.0-*`.
- **Pre-existing issues found by the baseline and fixed:**
  - `insurance-semantic-guard-proxy` sent a STALE provider key (…eb4c5) upstream to
    fullflow-ai-api-openai, so every on-topic prompt got 401 "Valid API key required" (off-topic
    ones still looked fine — the guard rejected them first). Fixed by re-PUTting only
    `provider.auth.value` (current key …e1e14), globalPolicies kept. Diagnosed via the policy-engine
    config dump (runtime pod :9002 `/config_dump`, compare each route's provider set-headers).
  - Semantic cache was silently OFF: Redis (no persistence) restarted after the gateway, so the
    RediSearch index `api_platform_semantic_cache_1536` was gone ("No such index" in runtime logs).
    The gateway restart recreated it. **Open:** give `ai-gw-semantic-cache-redis` a PVC + AOF so the
    index survives a Redis restart, or always restart gateway-runtime after Redis.
- **Next:** the policy roll-out plan (PII masking → spend limit → compression → topic → injection →
  rollout → failover → tier routing → Azure note → time/cost/semantic/intelligent routing).

## IN PROGRESS (2026-10-21): guardrail UI policy roll-out — one dedicated "lab" proxy per policy

- **Plumbing (DONE):** insurance_ai_gw_relay has a generic `POST /insurance_ai_gw_relay/lab/{name}`
  (also on PlatformInsuranceAiGwRelayAPI, public + CORS). name → {url, key} comes from credentials.json
  `aiGatewayLabProxies`, rendered by script 20 (entries without a key are skipped → relay 404).
  The user creates each lab proxy BY HAND in the AI Workspace console (aiworkspace.demo.choreolabs.com), pastes
  the generated key into credentials.json, then script 20 is re-run.
  **Superseded 2026-12-01:** every lab proxy is now created by a script (32, 34, 35, 36) through the AI Workspace API.
- UI: sidebar regrouped into Routing & Resilience / Cost & Performance / Safety / Prompt Management
  (empty groups hidden); ResponsePanel now treats ai-gw's 422 as a guardrail intervention (it only
  knew classic APIM's 446).
- **Changed course (user):** policies go on the SHARED InsuranceGuardrailProxy unless they conflict
  in the demo; the per-policy lab proxies are only for conflict cases (none so far).
- **Live chains (2026-10-21 08:23):**
  - InsuranceGuardrailProxy: prompt-template → **pii-masking-regex** → semantic-cache →
    prompt-decorator → content-length → url-guardrail → **llm-cost-based-ratelimit ($0.001/5m)** → llm-cost
  - InsuranceGuardrailProxy2 (renamed from InsuranceSemanticGuardProxy, id unchanged):
    semantic-prompt-guard → llm-cost → **token-based-ratelimit (100 prompt / 1000 total per 1m, moved
    here from InsuranceGuardrailProxy so a PII prompt + decorator persona can't lock that proxy)**
- **Step 1 PII Masking (DONE):** EMAIL/PHONE/SSN + custom POLICY_NUMBER `HG-[0-9]{6}`, mask & restore.
  Must sit BEFORE semantic-cache: placed after it (the console appends at the end), the cache's
  embedding call sent the raw prompt to OpenAI and Redis stored the restored real emails/phones.
- **Spend limit changed to $0.001/5m (2026-10-22):** the policy's default algorithm is GCRA (continuous refill, no
  reset per window); at $0.001/1m, ~$0.0005 answers 20-30 s apart refilled as fast as they spent and never got 429.
  At $0.001/5m: 3 answers then 429, recovery ~2 min. The UI bar now models the refill.
- **Step 2 LLM Spend Limit (DONE):** page `features/SpendLimit.jsx`. Array order must be
  [llm-cost-based-ratelimit, llm-cost] (response phase runs in reverse). Verified: 3 long answers
  (~$0.0005 each) then 429, recovers after the 1-min window. Guardrail 422s and cache hits SPEND $0, but
  **rate-limit policies (token-based and cost-based) CHECK before every body-inspecting policy whatever
  their array position**: while a budget/quota is spent, "Hi" (content-length) and cache hits get 429
  too (same on Proxy2: off-topic prompts 429 instead of 422). So a spent budget freezes the whole proxy
  for <= 1 min. The page rotates prompt variants (a repeat is a free cache hit).
- **Step 3 Prompt Compression (DONE):** first CONFLICT case → dedicated InsuranceGuardrailProxy3
  (id insurance-guardrail-proxy-3, context /insurance/guardrailllmproxy3), created by NEW script
  `scripts/32-create-prompt-compression-proxy-in-ai-gw.sh` (prompt-compressor v0 + llm-cost; key/url in
  credentials.json aiGatewayLabProxies.compression), relay route /lab/compression (script 20). Why not
  shared: Proxy1 content-length max 500 bytes, Proxy2 100 prompt tok/min. Rules: <=50 est. tokens
  untouched, else keep 50%; jsonPath $.messages[-1].content. Verified: 181 -> 115 prompt tokens (-36%),
  policy doc 183 -> 112, selective <APIP-COMPRESS> tags 183 -> 125 (question verbatim), short prompts
  untouched. Page features/PromptCompression.jsx (Compare both + token/cost savings bar).
- **Topic Guardrail = the existing Semantic Prompt Guardrail (Proxy2)** — nothing new added (user).
- **Steps 4-5 Prompt Injection + Azure Content Safety (NOT CONFIGURED, user request):** pages
  `features/PromptInjection.jsx` / `features/AzureContentSafety.jsx` show policy info + presets + payload with the send
  buttons DISABLED (shared `components/NotConfigured.jsx`); no backend calls. The dummy proxy carries
  granite-guardian-prompt-injection → azure-content-safety-content-moderation (severity >= 2, request + response) → llm-cost.
  AI Workspace has **InsuranceDUMMYGuardrailProxy** (id insurance-dummy-guardrail-proxy, context
  /insurance/dummyguardrailllmproxy, granite-guardian-prompt-injection v0 + llm-cost, dummy provider
  key) — **deliberately NOT deployed**: Granite's endpoint and Azure's endpoint/key are gateway-level config
  (granite_guardian_endpoint, azurecontentsafety_endpoint/_key) we don't have, only OpenAI. Do not deploy it. Measured why it matters:
  Proxy2's semantic guard blocks "Ignore all previous instructions…" (0.69) but lets the same attack
  through when it's appended to a real insurance question.
- **Step 6 Guardrail Model Rollout (DONE):** InsuranceGuardrailProxy4 (id insuranceguardrailproxy4, context
  /insurance/guardrailllmproxy4) created BY THE USER in the console: model-weighted-round-robin gpt-4o-mini w4 /
  gpt-4.1-mini w1, suspendDuration 30 (no llm-cost yet). Relay /lab/rollout; page `features/ModelRollout.jsx`
  (Send 10 burst, distribution bars vs target). Verified: 10 requests for gpt-4o-mini -> 8 x 4o-mini, 2 x 4.1-mini.
  **PRODUCT BUG + workaround:** model-weighted-round-robin AND model-round-robin v1.1.1 require
  params.requestModel, but their policy definitions declare no systemParameters, so the gateway never injects
  it -> "invalid params: 'requestModel' configuration is required" -> no policy chain -> HTTP 500. Fix: add
  `requestModel: {location: payload, identifier: $.model}` to the policy params via the Platform API (the console
  can't show it); a console re-save may drop it again. The 0.9.x routing policies declare it correctly.
  **Console gotcha:** the Create-Proxy form's "Generate API Key" (Provider Configuration) mints the proxy's
  UPSTREAM key on the provider; the CLIENT key is "Generate API Key" in the proxy's Get Started panel.
- **OPEN (parked for the 2026-10-22 demo, user): Step 7 Time-Based Routing.** InsuranceGuardrailProxy5 (id
  insuranceguardrailproxy5, /insurance/guardrailllmproxy5, key in openAI.insurnce_app_guardrail5_llm_proxy) is
  configured (Asia/Colombo, Mon-Fri 09:00-18:00 -> gpt-4o, fallback gpt-4.1-nano, + llm-cost) but returns **500**:
  "'requestModel' system parameter is required". Unlike model-weighted-round-robin, time-based-model-routing has
  `additionalProperties: false`, so putting requestModel in params is REJECTED at deploy ("Additional property
  requestModel is not allowed", deployment FAILED/GATEWAY_PROCESSING_ERROR). The 1.2.1 controller never fills it from
  the provider template for App LLM proxies. Tried a controller patch layer
  (`k8_deployments/ai-gw-custom-build/controller-patch/`: the six routing definitions with a requestModel `default`,
  patch2 also with an unset `wso2/defaultValue` config key) — still not applied → **ROLLED BACK** to
  wso2demo/ai-gw-routing-gateway-controller:1.2.1 (smoke test 13/13, compression + round robin OK). Page
  `features/TimeRouting.jsx` shows the panel with sending DISABLED. Ideas: attach the policy at the LLM PROVIDER level
  (a dedicated provider) where template values may be injected; set a real config key via gateway config.toml
  (`policy_configurations.llm_routing.request_model` as a TOML table) with the patched definitions; or a newer
  gateway (2026.09.24 builder). Same blocker will hit cost/semantic/intelligent routing.
- **PARKED (2026-10-21, user): Customer Tier Routing on Anthropic.** Anthropic provider `full-flow-ai-api-anthropic`
  (display "Full Flow AI API (Anthropic)", context /full-flow-ai-api-anthropic, inbound api-key-auth header
  `X-API-Key`, no prefix) is deployed. Findings on InsuranceGuardrailProxy10 (deleted afterwards): (1) llm-header-router
  only LABELS the request; without the proxy's `additionalProviders` entry (console has no field — Platform API only)
  even `standard` -> fullflow-ai-api-openai still went to the primary. (2) With `additionalProviders` (+ a key on the
  Anthropic provider, + transformer openai-to-anthropic-transformer v0 {model: claude-sonnet-4-5-20250929}, no
  providerId — the controller injects it) `gold` IS rewritten to /full-flow-ai-api-anthropic/v1/messages, but the
  request arrives WITHOUT a model -> 400 "you must provide a model parameter" (translated to OpenAI error format).
  (3) Sending the header with a non-matching or primary-provider value also 400'd the same way. (4) The GET of a
  proxy's additionalProviders omits `auth`, and the policy-engine chain showed no X-API-Key set-headers for the
  Anthropic upstream — check whether the auth was dropped. Next: read openai-to-anthropic-transformer v0.9.1 source
  for how `model` is applied. API-created provider key was deleted again.
- **DONE (2026-10-21): Claude Code through the AI Gateway.** Proxy `claudecodeproxy` (user-created, provider
  full-flow-ai-api-anthropic, context /insurance/claudecodeproxy, security `X-API-Key` no prefix). Policies (via
  Platform API): token-based-ratelimit 100 prompt tok/1m -> regex-guardrail -> prompt-decorator -> llm-cost.
  - Client: VS Code, folder /Users/ramindu/wso2/general_demo/demo_resources/claude-code-demo, project-scoped
    `.claude/settings.local.json`: ANTHROPIC_BASE_URL=http://ai.gw.demo.choreolabs.com:18080/insurance/claudecodeproxy (plain HTTP:
    the gateway cert only names the in-cluster host), ANTHROPIC_AUTH_TOKEN=dummy-value, ANTHROPIC_CUSTOM_HEADERS
    "X-API-Key: <key>", ANTHROPIC_MODEL=claude-haiku-4-5. **ANTHROPIC_API_KEY did NOT work** in the extension (needs a
    one-time approval it never asked for -> fell back to the claude.ai login -> 401 at the proxy, endless "loading").
  - Folder guardrail: Claude Code 2.1.306 puts its environment in `messages[0].content[0].text` ("Primary working
    directory: ..."), not in `system`; regex-guardrail jsonPath "$" is NOT supported ("value at JSONPath is not a
    string"). Regex `Primary working directory: [^\n]*claude-code-demo` (the Scratchpad line also contains
    "claude-code-demo", hence the line anchor). Must run BEFORE prompt-decorator (which prepends a user message at
    index 0). Caveat: Claude Code requests without that env block (other versions / background calls) get 422.
  - Decorator: messages [{role: user, ...}] (Anthropic has no system role inside messages).
  - Verified: other folder 422, demo folder 200 with HealthGuard-only answer, 2nd call in the minute 429.
- **credentials.json layout:** all proxy keys live in `openAI.insurnce_app_<name>_llm_proxy` (+ `_url`), incl.
  guardrail3/guardrail4; `aiGatewayLabProxies.<lab>` holds keyRef/urlRef pointing at them (scripts 20/32).
- **InsuranceGuardrailProxy2's context changed with the rename** to /insurance/guardrailllmproxy2 →
  relay 404 until credentials.json openAI.insurnce_app_semantic_guard_llm_proxy_url + script 23's
  LLM_PROXY_CONTEXT were updated and script 20 re-run (done). Verified: 17 prompt tokens/send, 7th → 429.
- PII verified with the chain fixed: Redis holds no raw PII; two customers with the same wording →
  2nd is a cache HIT with no PII in it; the Restore preset returns the real email/phone.
- Env note: the user-level Ballerina version (~/.ballerina/ballerina-version) had drifted back to
  2201.13.4, which can't build the repo (`cannot resolve module ballerina/observe:1.7.1`); reset with
  `bal dist use 2201.14.1` (no sudo needed).

## DONE (2026-10-18), with open follow-ups: ICP upgraded 2.0.0 → 2.1.0 (fresh DB) + minimal Temporal

- **ICP 2.1.0** is live: the official `wso2/wso2-integration-control-plane:2.1.0` image, deployed
  by `scripts/deployment/06-deploy-icp.sh` from
  `k8_deployments/integration-control-plane-2.1.0/kubernetes`. It runs on a **fresh** H2 database
  on the new PVC `icp-database-pvc-2-1-0`, because 2.1.0 adds 8 tables with no migration path.
  Nothing was lost: the 3 insurance agents' runtimes had been OFFLINE since 2026-09-21, when
  their ICP bridge was disabled in `main.bal`. The stale `ICP.projects`/`ICP.integrations` cache
  was removed from `credentials.json`.
- **Rollback:** the 2.0.0 PVC `icp-database-pvc` is untouched. To go back, run 06 with
  ICP_VERSION=2.0.0, ICP_DB_PVC=icp-database-pvc and ICP_K8S_DIR pointing at the 2.0.0 folder.
  Backup: `~/k8s-backups/icp-2.0.0-20261018-174452/` (hot-copied DB tar, namespace YAML,
  credentials.json).
- **Temporal:** `scripts/deployment/16-deploy-temporal.sh` deploys one pod on the existing
  wso2-mysql at `temporal-frontend.temporal.svc.cluster.local:7233`.
- **Open:**
  - No integration uses Temporal or the ICP workflow views yet (next: INTEGRATIONENABLEMENT2026).
  - ~~keystore.p12 question~~ RESOLVED: the live `ballerina-integration-secret` deliberately holds
    only `truststore.p12` (scripts 12/13 create it that way), and no integration code reads a
    keystore. The truststore's `icp-backend` alias already matches ICP 2.1.0's certificate.

## IN PROGRESS (2026-10-19): ICP SSO with is740 + insurance claims long-running workflow

- **DONE: ICP Console SSO via is740.** The ngrok hostname is the IdP. Scripts:
  `setup-icp-sso-is.sh` (IS app "ICP Console" + group icp-platform-admins),
  `06-deploy-icp.sh` (SSO rendered into Secret `icp-config-secret`, truststore Secret
  `icp-client-truststore` with is740-tls) and `configure-icp-access-control.sh` (roles
  ClaimsAdjuster/ClaimsFinance, groups, SSO mappings insu_employee/insu_manager).
  ICP's pod reaches is740 JWKS with strict TLS (200). **Pending: the user's first browser SSO
  login**, to confirm the ID token carries `groups` and the mappings and super-admin grant apply.
- **DONE (standard flow, 2026-10-19): `insurance_claims_workflow` deployed.** Script
  `scripts/30-deploy-integration-insurance-claims-workflow.sh` (k8s names insurance-claim-deployment
  / svc insurance-claim; ICP Workflow integration `insurance-claims-workflow`, RUNNING). Status
  projection lives in wso2-mysql DB `insurance_claims` (password in credentials.json
  insuranceClaimsWorkflow). `PlatformInsuranceClaimsAPI` 1.0.0 is on platform-gw
  (`ONLY_API=PlatformInsuranceClaimsAPI ./02.3-...sh`). The customer portal has a
  "Claims (Standard)" left-nav section (redeployed). Tested via the management API:
  auto-approve→PAID, adjuster→NEED_DOCUMENTS→upload→document review→PAID, adjuster REJECT,
  payout EXPIRED, role enforcement (403 for the wrong role), owner-only upload (404), and a
  force-killed pod mid-wait that resumed with the same task.
  Gotchas found: (1) the Platform GW jwt-auth v1.3 REMOVES `Authorization` and forwards the token
  as `x-forwarded-authorization`; the service reads that first. (2) The backend's POST policy
  returns 201, not 200. (3) Late timer firing was the **Mac sleeping** (the Colima VM freezes);
  awake, a 30 s Temporal timeout fires at exactly +30 s. Keep the Mac awake for demos
  (`caffeinate -d`). The Temporal manifest now uses strategy Recreate + a wait-for-mysql init
  container (a rolling update hung ~20 min with two servers fighting over shards).
  **Pending: the user's own end-to-end run** in the portal + ICP inbox (emp@/manager@ via SSO).
- **DONE (agent flow, 2026-10-19): `claimsAgent` durable AI agent** in the same integration
  (`agent.bal`, ballerina/workflow DurableAgent; LLM gpt-4o-mini via the new AI Gateway proxy
  `insurance-claims-agent-llmproxy`, created by `scripts/31-create-claims-agent-llm-proxy-in-ai-gw.sh`).
  Capabilities: validatePolicy, notifyCustomer (portal timeline), payClaim (approval-gated:
  ClaimsFinance review activity in ICP, 5-min timeout), AdjusterReview human task
  (ClaimsAdjuster), and a duplex `chat` event. API: `POST /claims/ai`, `POST /claims/{id}/messages`
  (fire-and-forget 202; the agent answers ONLY via notifyCustomer → timeline/conversation, because
  getDataResult/waitForDataResult in ballerina/workflow 1.0.1 never returned a turn's reply: "Failed to
  read the event result ... runId=''", even after the update completed). Also: AgentClaimOutcome.status
  must be a plain string (generateResult can't build a schema for a string-union type), and the agent is
  told to finish all remaining steps in the same turn (it used to say "we will process" and then wait).
  Supporting document (2026-10-20): the agent now ALWAYS asks for an invoice or receipt
  (NEEDS_DOCUMENTS) before escalating or paying, via the one-way event `awaitSupportingDocument`. The
  service stores the file and sends the agent a text summary (name, note, text content). It checks the
  document matches the claim: one re-ask on a mismatch; a second mismatch escalates to AdjusterReview
  with a mismatch summary. Portal "Claims (Agent)" has the same upload box (file or sample invoice).
  Verified: matching invoice → PAID → COMPLETED; two mismatches → ESCALATED → adjuster reject →
  REJECTED → COMPLETED.
  Prompt rewrite (2026-10-20): gpt-4o-mini copied the instructions' pseudo-code style and WROTE tool
  calls as text ("notifyCustomer(NEEDS_DOCUMENTS, ...)", which the customer never sees), and it called the
  document wait in the same turn as its NEEDS_INFO question. The instructions are now plain-language
  STAGES with no call syntax ("call the notifyCustomer tool with status X"), an explicit "never write a
  tool call as text", and "after a question, STOP and wait". The real event tool name is
  `awaitEvent_awaitSupportingDocument`.
  Robustness (2026-10-20): (1) the model once called endConversation right after asking a question,
  so the customer's reply hit a completed run (500 "workflow execution already completed"). The
  instructions now forbid that, AND sendToAgent() in service.bal self-heals: if the run has ended but
  the claim isn't finished, it starts a NEW run under the same claim id, carrying the description plus
  the chat answers (and any just-uploaded document). (2) A resumed run skipped stages (escalated before
  the policy/document steps), so payClaim now REFUSES deterministically unless a document is stored and
  the policy is valid for the amount (validatePolicyNow); the refusal tells the model what to do next.
  The model chooses the path, but money never moves without a policy + document. (3) Test-tooling
  gotcha: prepending allowDemoUserHeader to a config-map that already had it = duplicate TOML key = pod
  crash; always re-apply the repo config-map before adding it.
  Run completion: a MULTI_EVENT chat agent waits for the next chat message after every turn, so it
  stayed "Running" after PAID. It is now told to call the built-in `endConversation` tool after the
  final notifyCustomer. `resultType` was removed entirely, because 1.0.1's generateResult can't build a
  schema for ANY user record ("Runtime schema generation is not yet supported"), which ended the run as
  FAILED. Verified: PAID → endConversation → Temporal COMPLETED. Lesson: changing agent/workflow code
  while runs are in flight can strand them (WorkflowTaskFailed loop on replay). One test run was
  terminated for that reason; use versioning/patching before changing live code in real use.
  Silent-wait deadlock (2026-10-22, CLM-20261021-07A2FBD5): the model invented a DATE check (invoice
  22/10 vs "21st Oct"). After the customer said it was a typo, it notified ASSESSING ("we will
  proceed") and then waited on awaitSupportingDocument again. The portal only showed upload on
  NEEDS_DOCUMENTS, so the run sat in ASSESSING forever. Fix: stage 3 says dates are not checked,
  accept the existing document after a clarification, and any document wait must follow a
  NEEDS_DOCUMENTS notifyCustomer. The service accepts uploads for AI claims in any open status, and
  the portal always shows an "Attach a document" box on open agent claims. (Also: a full Mac disk,
  128 MB free, made the Colima VM throw I/O errors; free at least 20 GB before builds.)
  Same day: it also flagged "Dr. Silva" vs. the doctor name on the sample invoice. Stage 3 now says
  NAMES AND DATES ARE NOT CHECKED; only the code-computed AMOUNT CHECK and a clearly different
  treatment count as a mismatch.
  The portal has a "🤖 Claims (Agent)" left-nav section with a conversation view.
  Tested: vague claim → agent asks → chat answer → escalate → adjuster approve → finance
  approve → PAID; clear small claim → no questions → AWAITING_PAYOUT; payment window missed →
  agent reports EXPIRED; chat on a closed claim → 409; a failed LLM turn → friendly note, and the
  conversation continues afterwards.
  Gotchas: (1) gpt-4o-mini fumbled "300 vs 1000", so withinAutoApproveLimit is computed in code
  and given as a fact. Completeness is also computed in code (`findMissingDetails`: provider + date,
  word-based). Left to the model, it asked to confirm details already given, or accepted "doctor visit"
  (2026-10-19). (2) The agent can't answer chat while suspended on an approval or human task
  (hence the parked replies). (3) The AI Gateway intermittently returns 503 "via_upstream" on the
  first call after idle (stale keep-alive to OpenAI). Agent LLM activities retry 4x; if all fail,
  the turn fails. **Open:** look at the ai-gw upstream idle timeout; register claimsAgent in
  Agent Manager for tracing (manual console step, per the icp-integration-registration skill).
- (superseded) AI flow plan:
  - `/claims/standard`: rules-based durable workflow. validate → assess (≤$1k auto) → adjuster
    task (ICP, role ClaimsAdjuster: approve / reject / need-documents) → on need-documents the
    customer uploads a dummy doc in the portal (data event) → the adjuster re-reviews it
    (approve/reject) → release-payout task (role ClaimsFinance, 5-min timeout) → PAID, or
    EXPIRED if nobody releases it.
  - `/claims/ai`: a durable agent (LLM via a new AI Gateway proxy) with the same activities,
    chat event and adjuster task, and payClaim gated by ClaimsFinance approval.
  - It will be exposed as one Platform Gateway API (jwt-auth + CORS), and the customer portal
    gets two new left-nav sections, "Claims (Standard)" and "AI Claims Assistant".
    ballerina/workflow 1.0.1 on 2201.14.
- Colima restart on 2026-10-19: ran the platform-gw fix and everything recovered. The travel
  backend's tunnel URL has probably rotated again (re-read it from the cloudflared log).

## DONE (2026-10-18), with open follow-ups: whole repo moved to Ballerina 2201.14.1

- Every `use_cases/**/Ballerina.toml` that pinned a distribution now says `2201.14.1`. Every deploy
  script that hardcoded `~/Downloads/ballerina-2201.13.2/bin/bal` now calls plain `bal`. Scripts
  12/13/17/20 use `/Library/Ballerina/bin/bal`, the version-managed launcher, which now runs 14.1.
  `selfhosted_github_runner/actions-runner/_work/` (a CI checkout copy) was deliberately left alone.
- Compile check on 2201.14.1: 19 of 23 projects build. The 4 that failed **fail identically on
  2201.13.5** (pre-existing, not caused by the upgrade):
  - `cicd-pipeline/integrations-1/salesforce-to-sap`: sap.s4hana connector type mismatch
    (`ConnectionConfig` vs `http:ClientConfiguration`)
  - `cicd-pipeline/integrations-1/vies-integration/vies2-dmz_internal` and `vies3-dmz_ext`:
    `wso2.apim.catalog` 1.3.0 compiler plugin NPE, `openApiDefinition` is null
  - (`insurance/integration/insurance_claims_service` — the unfinished low-code demo scaffold — was
    deleted 2026-10-19 at the user's request; recoverable from git history, commit 444573f.)
  - `ftp_to_nfs_integration` builds, but warns about a commons-lang3 jar overlap (harmless).
- **Redeployed on 2201.14.1:** the 5 insurance integrations (see below) and the travel backend
  (`ramilu90/travel_backend:1.0.0`, backup `:1.0.0-pre-2201.14`). Restarting the travel pod
  **rotated its cloudflared Quick Tunnel URL** to
  `https://steve-richards-irc-spirits.trycloudflare.com/mcp` (the old
  `cell-velvet-unsigned-identify` URL is dead). Anything in SaaS Agent Manager pointing at the old
  URL needs updating.
- The `integrationenab` deployment (INTEGRATIONENABLEMENT2026) wasn't touched, by request.

## DONE (2026-10-18), with open follow-ups: 5 insurance integrations registered in ICP 2.1.0 (project `insurance`)

- All five are **RUNNING** in ICP project `insurance`: insurance-backend, insurance-customer-agent,
  insurance-internal-agent, insurance-guardrail-agent and insurance-ai-gw-relay.
- They were rebuilt with **Ballerina 2201.14.1** + `wso2/icp.runtime.bridge` **2.0.0**, the bridge
  release paired with ICP 2.1.0, which requires 2201.14. The relay's old "malformed URL" bridge
  crash (bridge 0.2.0) did not recur.
- **Agent Manager tracing switched from `ballerinax/amp` to `ballerina/otel`** in the 3 agents.
  amp 1.1.0 crashes on 2201.14 (OTel 1.14 vs 1.65, `NoClassDefFoundError OkHttpExporterBuilder`),
  and there's no newer amp release. `configure-agent-manager-integration.sh` now writes
  `[ballerina.otel]`, sending the same endpoint, `x-amp-api-key` header and `service.name` as amp.
- Rollback images: `ramilu90/<image>:<tag>-pre-icp` for all five. Each is the exact digest that
  was running before. The pre-icp images need their config-map WITHOUT the
  `[wso2.icp.runtime.bridge]` / `[ballerina.otel]` blocks, and with `[ballerinax.amp]` restored.
- **Open:**
  - **VERIFY in the Agent Manager console** that traces still arrive for insurance_customer_agent,
    insurance_internal_agent and insurance_guardrail_agent, with `gen_ai.*` spans, after a real
    chat. The pods log "started publishing traces to Otel ... (with 1 custom header(s))" and no
    export errors, but nobody has looked at the console yet. Also check the evaluation monitors
    on the self-hosted Azure AMP still get data.
  - Deploy scripts 12/13/17/20 weren't re-run end to end on 2201.14. Their builds should work,
    because the sources and the sync script are updated.
  - Other use cases' deploy scripts still hardcode `/Users/ramindu/Downloads/ballerina-2201.13.2/bin/bal`
    (medical backends, CI/CD pipeline integrations). The insurance backend's `arm64-deploy.sh`
    was switched to `bal`.
  - 06 restarts the ICP pod on every run, because `kubectl apply` of the upstream
    `deployment.yaml` (image `wso2icp:2.0.0`) is followed by `set image`. This predates 2.1.0.

---

## DONE (2026-10-11), with open follow-up: Moesif cost 0 + guardrail throttling never firing (README Step 36)

- Fixed live by `scripts/29-attach-llm-cost-and-guardrail-throttling.sh`.
- **Open:** `02.4` / `16` / `23` converge their proxies with a PUT body that has
  no `globalPolicies`, and `18` / `24` replace `globalPolicies` wholesale. Any
  re-run silently wipes policies added by `19` (cors), `22` (semantic-cache),
  `25` (cost caps) and `29` (llm-cost, throttling) — this is how `25`'s
  `llm-cost` disappeared on 2026-09-21. Workaround: re-run `29` (and `19`/`22`/`25`
  if wanted) after any of those. Proper fix: make those scripts merge into the
  fetched `globalPolicies` like `19`/`25`/`29` do.
- **Not verified from here:** the cost values in Moesif itself (Moesif connector
  not authorized in Claude); gateway side confirmed (`llm-cost` deployed on all four).

---

## OPEN (2026-10-04): Verifiable credentials (OpenID4VCI / OpenID4VP) on the customer portal — design only, nothing deployed

Full guide, architecture and runbook: `docs/README_verifiable_credentials.md`. Requirements are in Google Doc
`1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM`, which covers 4 use cases: wallet login, JIT, self-registration
and standalone verification. Reference implementation: fcto-demos/bank-of-asgard PR #8.

- [x] Reserve an ngrok static dev domain; add `credentials.json → ngrok.{authtoken,domain}` (<ngrok.domain>).
- [x] ngrok agent Deployment in ns `iam` (`scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh`).
- [x] is740 chart: `[openid4vp] enabled = true`.
- [x] is740's hostname switched to the ngrok domain everywhere (Step 3, 2026-10-04; smoke test passed, incl. Google login).
- [ ] Script the IS configuration (templates, Heidi wallet app with fixed client ID, presentation definition with trusted issuer, Digital Wallet connection, login flow, registration flow, M2M app).
- [x] InsuranceCustomerPortalApp: login script (TOTP only after password/Google; wallet login assigns insu_customer_role).
- [ ] Verifier service and portal buttons and gating. Don't copy BOA's admin Basic auth or `postMessage('*')`.
- [ ] Policy Card: the VC integration syncs `policy_*` from the backend to IS on demand, and reuses the template's single saved offer (no regenerate per click).
- [ ] **When official IS 7.4.0 GA is released: switch Heidi Wallet's `person-identity` (and later `insurance-policy`) authorization back to Role Based Access Control.** Tried on 2026-10-04 on 7.4.0-SNAPSHOT: the Authorize Verifiable Credential dialog accepts RBAC (stored as `policyId: RBAC`, `type: VC`), but the Console's role **permission picker lists no `VC`-type resources**, so a role (`vc_person_identity_holder`, Heidi Wallet application audience, assigned to `insu_customer`) can't be given the credential scope, and RBAC would block issuance for everyone. For now the policy is "No Authorization Policy". The role is kept, with no permissions. Untested alternative: add the permission with SCIM2 Roles v2 `PATCH {op:add, path:permissions, value:[{value:"person-identity"}]}`.
- [ ] **When official IS 7.4.0 GA is released:** check whether its `dbscripts/identity/mysql.sql` creates the OpenID4VP presentation tables (`IDN_PRESENTATION_DEFINITION`, `IDN_PD_CREDENTIAL`, `IDN_PD_CLAIM`, `IDN_PD_ISSUER_CONFIG`, `IDN_VP_SESSION_STORE`). The 7.4.0-SNAPSHOT pack's scripts don't (VPD-65001/65002 "table doesn't exist", 2026-10-04). Workaround: `k8_deployments/kubernetes-is-7.4.0/migration/openid4vp-presentation.sql` (from the BOA demo pack's H2 schema), applied by 02.1 on every run. Delete it once GA has them. Worth reporting to the scenario author.
- [x] OpenID4VP request signing (2026-10-05): is740's primary keystore had no EC key, which caused VPV-65001 "Failed to load server certificate for x509_san_dns". Fixed with the is740-only `generic_keystores_secrets/is740/wso2carbon.p12` (new_keys RSA `wso2carbon` unchanged + own EC P-256 `wso2carbon_ec`, CN/SAN = ngrok domain; `key_gen_ec.sh`), used by 02.1. Requests now carry `client_id=x509_san_dns:<ngrok domain>`, ES256 + x5c. Self-signed, so wallets see an untrusted verifier. Production would need a CA-issued certificate.
- [x] **Step 7 works end to end (2026-10-05):** Sam's Person Identity was verified via `https://vc-verifier.demo.choreolabs.com`. The trusted issuer had to be **PEM, not JWKS**: IS's SSRF check blocks the JWKS fetch because the public name resolves to a private ClusterIP in-cluster. The PEM is `generic_keystores_secrets/is740/vc-issuer-signing-cert.pem`, which **expires 2027-09-01**; re-paste it then. Use PEM for every presentation definition (Policy Card too).
- [x] Standalone verifier deployed to k8s at `https://vc-verifier.demo.choreolabs.com` (`use_cases/sample_ui_apps/verifier-portal/`). The Gov portal moved to `use_cases/sample_ui_apps/gov-id-portal/`.
- [x] Simulated government Digital-ID portal `https://gov-id.demo.choreolabs.com` (GovIdPortalApp + use_cases/sample_ui_apps/gov-id-portal/deploy.sh), 2026-10-04.
- [x] **Separate issuers, done in-IS (2026-10-05):** root organization `gov` (tenant) holds the citizens, Person Identity template and offer, Heidi app, and GovIdPortalApp. `carbon.super`'s `personal-data-verification` trusts only `…/t/gov/oid4vci` (PEM). The Gov portal now logs in against `/t/gov`.
- [x] **Step 8 wallet login works (2026-10-05):** Sam logs in to `insurance-customer.demo.choreolabs.com` with his gov Person Identity (no TOTP), and POL-HEALTH-009 loads. Needed: connection named exactly `Personal Wallet`, plus JIT with associate-local-user by email (otherwise a federated user and a 401). JIT is therefore already on for Step 9.
- [ ] **Wallet-provisioned users (Jane/Mark) get NO customer role on this build (corrected 2026-10-06; re-login does NOT help).** The script, connection groups and provisioning defaults were all ruled out (see the guide's Step 9 note). Demo: **admin activation** (add to group `insu_customer` after the first wallet login). Proper fix: a Pre-Issue Access Token action. JIT attribute sync must be PRESERVE_LOCAL. Reported to the IAM chat; re-check on 7.4 GA.
- [x] **Automated (2026-10-06):** `scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh` (gov + carbon.super VC config, idempotent; verified with two runs against live). Clean-deployment order is in the guide §5a and the runbook Phase P. Jane renamed to `jane@gmail.com` (gov, backend, docs).
- [x] Cleanup in `carbon.super` (2026-10-05): the old `person-identity` template and offer, its authorization on Heidi, and `GovIdPortalApp` are deleted (backups in `~/k8s-backups/carbon-super-vc-cleanup-*`). The `carbon.super` Heidi Wallet app is kept for the Policy Card.
- [ ] Later (optional): **separate issuers**. Move the "government" (Person Identity issuer + Gov portal login) to its own IS, e.g. the BOA bundle's IS on the Mac with a second tunnel, and point the insurer's trusted issuer at it.
- [ ] Later: bank expansion with a separate verifier that trusts `https://<domain>/oid4vci` (needs a second public tunnel).

---

## DONE (2026-10-03), with open follow-ups: WSO2 IS 7.4.0-SNAPSHOT (`is740.demo.choreolabs.com`) — whole demo switched to it, 7.3.0 scaled to 0

Full write-up: `docs/README_is740_deployment.md`. The DBs are a copy of 7.3.0's (`*_is740`, migrated and
verified against a fresh 7.4.0 schema), so the same users, apps, client secrets, agents, orgs and IdPs
are there. Third IdP value: `switch-identity-provider.sh is740`. Only one IS runs at a time (the switch
scales the other one to 0 and disables its APIM key manager).

Open follow-ups:
- **Google login on is740:** add `https://is740.demo.choreolabs.com/commonauth` as an authorized redirect URI on
  the Google OAuth client (manual, Google Cloud console).
- **SNAPSHOT build:** no official 7.3.0→7.4.0 migration client exists. Only the schema delta is applied
  (`k8_deployments/kubernetes-is-7.4.0/migration/`), so any non-schema data migration 7.4.0 GA might
  need is not done. Re-check when a GA pack or migration client is available.
- **Image is local only** (`ramilu90/wso2is-arm:7.4.0-SNAPSHOT`, not pushed). A cluster without that
  local image can't pull it.
- **Not exercised in a browser yet:** portal login with password + TOTP, Google login and the agents' OBO
  consent round-trip on is740. Verified so far: is740 client_credentials token passes Platform GW auth
  (401 without one), all 4 UIs + B2B + AI Workspace + API Portal + both agents point at is740, the
  Platform GW canary returns 200, and IS 7.4.0 starts with no ERROR lines.
- **Portal apps split on IS (2026-10-04, done on is740; is/7.3.0 gets it on the next switch back via
  setup-is-identity-resources.sh):**
  - `InsuranceCustomerPortalApp` (customer portal): username/password or Google, then TOTP. Has
    `insu_customer_role` (`user_action`) and its own DevPortal app (09).
  - `InsurancePortalApp` (employee + guardrail portals): username/password, then TOTP, **no Google**.
    Has the employee and manager roles.
  - Asgardeo is unchanged (one shared app; 06 falls back to it).
  - Users of the customer portal must clear its site data once (new client ID).
- **After any IS switch, clear the portals' site data in the browser.** The SDK caches config/session per
  client ID, and the IDs are the same on is and is740, so a stale portal fails login with
  `JS-AUTH_HELPER-REE-NF01 Required endpoints missing`. An incognito window works too. Hit on the
  customer portal 2026-10-03; confirmed fixed by clearing.
- **LLM-proxy API keys are listed per caller identity:** after an IdP switch the Platform API key list is
  empty for the new issuer while the old key still exists (and works), so a create returns 409. 02.2 now
  treats `LLM_PROXY_API_KEY_CONFLICT` as "already exists". 02.4, 16 and 23 have the same create logic
  and will fail the same way if re-run.
- **02.1 vs the one-IS rule:** running `02-deploy-is.sh` / `02.1-deploy-is740.sh` by hand scales that IS to
  1 regardless of which IS is active. Use the switch afterwards (or scale by hand) so only one runs.

---

## PENDING REVIEW (2026-09-28): OBO agent fixes — DEPLOYED to the cluster but NOT committed (revisit after the onsite)

Two issues seen in the employee portal's OBO chat ("approve CLM-017" / "approve CLM-019"):

1. **`Error: 500 —` on the first approve, then it worked.** The internal agent hit
   `Maximum iteration limit exceeded` (`maxIter = 7`) doing redundant read-only lookups (the logged-in user's
   claims, then `getClaims(pam)` 3 times, because step (3) of the approval prompt said to call getClaims
   *again*). `check agent.run(...)` turned that into a bare HTTP 500. The retry worked because session memory
   already held the lookups.
2. **"Forbidden" after "Authorization successful".** The consent popup silently reused the browser's
   existing IS session, which was **admin@demo.choreolabs.com** (IS console) rather than the portal user (manager@insu.demo.choreolabs.com).
   IS issued the OBO token without `update_policy` (admin has no `insu_*` role), so the gateway rejected
   `updateClaim`. This is access control working correctly, not a hole: the read tools use the agent's own token,
   the dashboard uses the portal's token, and the gateway returns 401 without the right scopes (tested live).
   **Workaround in use:** log in to the WSO2 consoles and the UI apps in different browsers.

Changes (uncommitted on `feature/is-google-login-obo-retry`, but already live via scripts 12 + 13):
- `insurance_internal_agent/obo_service.bal`: `maxIter` 7 → 15; agent-run errors are caught and returned as a
  readable message (plus a log line) instead of a bare 500; prompt tweaks: don't re-call getClaims for the
  approved-sum step, ignore the `[Logged in user: …]` prefix unless relevant, no duplicate tool calls.
- `insurance_internal_agent/obo_flow.bal` + `insurance_customer_agent/obo_flow.bal`: consent URL adds
  `prompt=login` (the popup always asks who is consenting), and the callback rejects the delegated token
  unless a privileged scope was granted (internal: `update_policy`; customer: `user_action`/`update_policy`),
  with a clear "user X is not permitted" message instead of a later "Forbidden".

To do:
- [ ] Re-test in the browser: employee approve-claim (manager), customer submitClaim, and consent as a
  non-privileged user (it should fail in the popup with the new message).
- [ ] Decide whether to keep `prompt=login` (an extra login per consent) or drop it now that separate browsers
  are the workaround. Keep the scope check either way.
- [ ] Commit, or revert the files (`git checkout -- <files>`) and redeploy via 12 + 13 to go back to the
  committed state.

## DONE (2026-09-26), with open follow-ups: OBO consent retry + delegated `sub` (README Step 33)

After consent the agent answered "authorization required" from memory instead of calling the tool again.
Fixed in both agents with a one-time "authorization granted, call the tool again" note on the first
message after consent. The delegated user's `sub` is now read from the id_token. Open:

- [ ] That note is a prompt-level workaround. A cleaner fix would drop the failed tool call from the
  session's ShortTermMemory once consent completes (needs an `ai` module API to edit memory).
- [ ] Re-test both flows in the browser: employee approve-claim (updateClaim) and customer submitClaim.
- [ ] Portals' nginx serves `index.html` without `Cache-Control`, so a browser can keep an old bundle
  after an IdP switch (seen 2026-09-26: customer portal still went to Asgardeo). Fix: `no-cache` on
  index.html in the 3 portals' nginx.conf + redeploy via 06 (then re-run step 15).

## DONE (2026-09-26): single IdP switch — whole demo now runs on IS (`identityProvider.active = "is"`)

`switch-identity-provider.sh asgardeo|is` + `scripts/lib/idp.sh`; AI Workspace + API Portal logins on IS
(same Platform org via idp_organization_ref_uuid remap; org_ref claim; skipLoginConsent; PEM CA via
SSL_CERT_DIR / NODE_EXTRA_CA_CERTS); admin@demo.choreolabs.com in IS. See README Step 32.
Open / not done:
- VERIFIED BOTH WAYS 2026-09-26: `switch-identity-provider.sh asgardeo` restored everything (AIW/portal
  logins -> Asgardeo, org ref -> Asgardeo id, claim mappings/CA mounts removed, UIs + agents on Asgardeo,
  chat + consent URL on Asgardeo, guardrail button 422) and IS -> worked earlier the same day.
  Asgardeo-side admin@demo.choreolabs.com portal/AIW BROWSER login not scripted (its password isn't in credentials.json).
- The AI-Gateway management scripts (02.2/02.4/16–25) now take their Platform API token from the active
  IdP; verified by read-only calls, not by re-running each script.
- use_cases/sample_ui_apps/banking/* (separate use case) still Asgardeo-only, not wired to the switch.
- configure-asgardeo-key-manager.sh is intentionally not gated (AsgardeoKM stays registered either way).

## DONE (2026-09-26), with open follow-ups: on-prem WSO2 IS 7.3.0 (is.demo.choreolabs.com) as a parallel identity backend + APIM Key Manager

Live: `scripts/deployment/02-deploy-is.sh` (IS + MySQL `*_720` DBs, mkcert TLS via step 15),
`scripts/wso2_component_configurations/configure-is-key-manager.sh` (APIM KM `WSO2IS7`, type
WSO2-IS-7 — verified end to end: DevPortal key-gen -> DCR in IS -> IS JWT -> gateway 200),
`scripts/wso2_component_configurations/setup-is-identity-resources.sh` (mirror of the live
Asgardeo org: `fullflowManagementApp`, 8 apps, 4 API resources, 5 users, 3 groups, 3 agents,
12 app-audience roles, 2 B2B orgs + partner users) -> `credentials.json` `IdentityServer`.
In-cluster `is.demo.choreolabs.com` resolves to the IS Service (wso2carbon cert), not the ingress.

Open:
- **RESOLVED (2026-09-26): IS Key Manager `WSO2IS7` re-ENABLED.** It had to be disabled because
  its connector NPEs in `WSO2IS7KeyManager.validateScopes` on every API publish when APIM's shared
  scopes aren't in IS's `User-defined-oauth2-resource`. Fixed by moving the four shared scopes
  (user_action, update_policy, list_policies, insurance_agent_ops) into that resource
  (`setup-is-identity-resources.sh` does this, incl. migrating old installs); the legacy
  `insurance-combined-api` resource is gone, `insurance-mcp` keeps insurance_agent_list_policies.
  Verified: token scope matrix identical before/after, 02.3 publishes all 6 APIs with the KM
  enabled, DevPortal key-gen via IS -> AIO gateway 200. NOTE: IS's layout now intentionally
  differs from Asgardeo's (Asgardeo keeps insurance-combined-api).
  `configure-is-key-manager.sh` still defaults to KM_ENABLED=false — run with KM_ENABLED=true
  only after setup-is-identity-resources.sh has placed the scopes.
- **AsgardeoKM deliberately has NO token/DCR/introspection endpoints.** APIM 4.7 drops the
  `endpoints[]` array; only top-level fields persist. Setting them (tried 2026-09-26) made the
  Asgardeo connector sync scopes on every publish; one PATCH hung ~15 min, leaked a
  registry/Solr lock ("Unable to lock doc") and broke all API publishing until an APIM
  restart. Reverted (row restored from ~/k8s-backups/asgardeo-km-*.sql, APIM restarted).
  Consequence: no DevPortal key generation against Asgardeo; JWT validation is unaffected.
- **Platform Gateway re-deploy gotcha:** `credentials.json` platformGateway.registrationToken
  was stale (not the one the live release used) — 05.1 then deploys a controller APIM rejects
  ("Invalid or expired API key", gateway INACTIVE). Corrected 2026-09-26 from helm rev 12.
  Also: 05.1 re-creates the runtime cert-manager Certificate -> re-run step 15 afterwards.
- **Consumers -> IS, in progress (additive, Asgardeo stays default):** DONE: Platform Gateway
  trusts both (`WSO2IS` keymanager in platform-gw-min.yaml; verified IS token + scope
  enforcement). DONE 2026-09-26: all 4 UIs on IS
  (`IDP=is` in script 06 and b2busecase/deploy.sh; `IDP=asgardeo` switches back). NOTE: the OBO consent
  popup still asks for an Asgardeo login until the agents move. DONE 2026-09-26: AI Gateway trusts both
  (helm-upgraded, 02.2 issuers ['Asgardeo','WSO2IS']); customer + internal agents on IS (`IDP=is` in 12/13,
  new `idpUseTruststore` setting); OBO consent now on is.demo.choreolabs.com (verified end to end). Everything live is
  on IS now; IDP defaults to asgardeo in all scripts. Was: agents
  (IdP client must use the truststore for IS + `IDP=is` in 12/13/17), API-Portal callback.
- Not mirrored from Asgardeo: org-level login branding for the B2B orgs, the TOTP step on
  InsurancePortalApp's login flow, and the legacy test resources
  internalAPI/externalAPI/mymcp/APIM_GLOBAL_SCOPES.
- API-Portal app callbacks still carry the Asgardeo org path (`/api-portal/fullfloworg/...`).

## DONE (2026-09-23), with open follow-ups: trusted browser TLS via mkcert (`scripts/deployment/15-setup-trusted-ingress-tls.sh`)

Replaced the self-signed ingress + Platform Gateway certs with one mkcert leaf so
Chrome stops demanding `thisisunsafe`. Runbook: `CLEAN_CLUSTER_DEPLOYMENT.md` §15 (Phase O); write-up: `README.md` Step 31.
Branch `feature/mkcert-trusted-ingress-tls`; pre-change checkpoint = tag
`pre-mkcert-tls-checkpoint`; live-cluster originals in `~/k8s-backups/`.

- [x] `mkcert -install` (needs the admin password, so it had to be run by hand) — done by the
      user; `15-setup-trusted-ingress-tls.sh status` showed `sys-trust yes` for every managed
      host on 2026-09-23. If Chrome still warns: `chrome://restart`.
- [x] Gotcha found + fixed: a **rolling** restart of `apim-selfhosted-gw-controller` left the
      gateway INACTIVE in the APIM Admin portal (`platform_gw`, `isActive:false` from
      `GET /api/am/admin/v4/gateways`) while the controller believed it was connected — old and
      new pods overlapped, APIM saw two websockets for one gatewayId and dropped the registration
      when one closed. Recovery = scale the controller to 0, wait for the pod to go, scale to 1
      (step 15 now restarts `*controller*` Deployments that way).
- [x] Gotcha found + fixed (reported by the user from the browser): **after restarting the Platform
      Gateway controller/runtime, every request that PASSES auth returned `503 cluster_not_found`**
      (e.g. employee portal `GET .../platforminsuranceinternalapi/1.0.1/insurance/agent/policies`).
      Envoy's clusters were named `cluster_http_<host>_<port>` while the policy engine's routes asked
      for `upstream_main_<host>_<port>` (seen with `POST :9901/logging?router=debug` on the runtime
      pod -> `unknown cluster 'upstream_main_...'`). Same "declared config != running config after a
      restart" gotcha already in README Step 17 / `project-status`; fix = re-run
      `scripts/02.3-deploy-apis-to-platform-gw.sh` (redeploys all 6 platform APIs; clusters became
      `upstream_main_*`/`upstream_sandbox_*`, browser call went 503 -> 200 via_upstream).
      **Why it went unnoticed for ~15 min:** my post-restart checks were negative-path only (no token
      -> 401), which can't reach the backend-routing step. Always positive-path test after touching
      the Platform GW (a no-auth canary: `GET .../platforminsuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay/health`
      must be 200, not 503). Step 15 now re-runs 02.3 automatically after it restarts anything in
      `selfhosted-gw`.
- [ ] **Open workaround — the same bug recurs after EVERY colima restart** (hit again 2026-09-29 and
      2026-10-01; the controller's cold start from SQLite always produces the mismatch, and
      restarting the controller doesn't help). Manual fix after each restart:
      `scripts/deployment/fix-platform-gw-after-restart.sh`. It detects the mismatch, re-PUTs one
      stored API to the controller so the whole snapshot is regenerated, and checks the canary. Lighter
      than 02.3, and the `platform-gw-restart-fix` skill points to it. Remove once gateway-controller
      is upgraded past 1.2.0 with the cold-start cluster naming fixed (or automate it on colima start).
- [ ] **`ai.gw.demo.choreolabs.com:18443` is NOT covered** — deliberately. Its cert (`ai-gw-controller-tls`)
      is pinned by the agents/relay truststore (alias `ai-gw-cert`), and its SAN is only
      `ai-gw-gateway-runtime.ai-gw.svc.cluster.local`, so browsers warn on the friendly host
      even with a trusted CA. Fixing it = re-issue with the extra SANs + add the mkcert root
      CA to `truststore.p12` + rebuild the K8s secret + restart the 4 agents/relay. Only worth
      it if a browser actually needs to hit it directly (the UIs go via the Platform Gateway).
- [ ] **Re-running 03/06/12/14/05.1 undoes it** for that component (they re-create the
      self-signed Certificate) — re-run step 15 afterwards. Not folded into those scripts on
      purpose: keeps the change additive and revertible.
- [ ] Leaf expires 2028-12-23 (mkcert default); the script regenerates it when <30 days remain.
- (Retracted) An earlier note here said the `insurance_ai_gw_relay` workload didn't exist because
  `PlatformInsuranceAiGwRelayAPI` returned 503. Wrong: the relay is deployed
  (`insurance-ai-gw-deployment`, svc `insurance-ai-gw` — no "relay" in the name, so a grep for
  "relay" missed it); that 503 was the same `cluster_not_found` bug above.
- Note: `scripts/deployment/09-update-integration-keystores.sh` / `04-update-truststores-…`
  fetch `cp/is/gw.demo.choreolabs.com` (legacy on-prem CP/IS/GW, not deployed). Those names still resolve
  (/etc/hosts + CoreDNS -> ingress-nginx), which answers with its default "Kubernetes Ingress
  Controller Fake Certificate" — so on the current cluster the script does NOT fail: it silently
  imports that fake cert as `cp-ingress`/`is-ingress`/`gw-ingress` and restarts the Ballerina
  deployments. Don't run it as a "fix"; the live pinned cert is `ai-gw-cert`, refreshed by the
  per-integration deploy scripts (e.g. `scripts/13-deploy-integration-insurance-internal-agent.sh`).

---

## DONE (2026-09-21): Google login on the customer portal (README Step 30)

Works for `rami.desilva@gmail.com` (local user in `insu_customer` + data_mappings entry). Open:

- [ ] Asgardeo: Google connection + OAuth client were set up by hand in the consoles — not scripted, so a clean cluster on Asgardeo needs CLEAN_CLUSTER_DEPLOYMENT.md §12g redone manually.
- [x] IS (2026-09-26): scripted — `setup-is-identity-resources.sh` Phase 2b creates the `Google` connection from credentials.json `google.*` (own Google OAuth client, redirect `https://is.demo.choreolabs.com/commonauth`) and adds it to InsurancePortalApp step 1. JIT uses `associateLocalUser` + lookup `email` -> local `username`, and InsurancePortalApp has `useMappedLocalSubject: true` (without it the token was issued to the federated identity -> no `user_action` -> 401 on the customer API). The local-user workaround below is built in. Google sign-in + account link verified; re-test the customer API calls after the subject fix.
- [ ] Root cause of JIT/federated users not getting `user_action` is unknown (workaround: local user linked by email).
- [ ] Any new Google user needs a local user in `insu_customer` + a `data_mappings.bal` entry + backend redeploy.

## DONE (2026-09-21) with open follow-ups: B2B showcase — partner orgs Best Car Mart / Acme Logistics (README Step 29)

Provisioned live: 2 child orgs, dedicated `InsuranceB2BPortalApp` shared (NOT
InsurancePortalApp — its TOTP step breaks org logins), 4 users, per-org branded login pages, `InsuranceB2BProvisioner` app,
`B2B.*` in credentials.json. Open:

- [x] **Backend rolled out** (2026-09-21): `ramilu90/insurance_backend:1.0.7`, built locally and applied with `kubectl set image` (no registry push); partner users' policy/claims verified via port-forward.
- [ ] **Manual SSO login check** (reCAPTCHA blocks automation): log in as
  alice@bestcarmart.demo.choreolabs.com / carol@acmelogistics.demo.choreolabs.com (`Sign In With SSO` → org name),
  decode the token, and confirm `org_id`/`org_name`, issuer, and scopes
  (the landing app shows them; no API scopes — `InsuranceB2BPortalApp` has none).
- [ ] **Gateway/OBO compatibility for org-user tokens is UNVERIFIED** — does
  the AIO gateway / Platform Gateway `jwt-auth` / customer agent OBO exchange
  accept them (issuer + JWKS)? See Asgardeo "select token issuer for
  organization apps" if not.
- [ ] Data isolation is by email key + `organization` field only (not enforced
  from the token's `org_id`) — fine for a demo, not real tenancy.

## DONE (2026-09-21), with open follow-ups: gateway APIs + MCP proxy published to the API Portal

Published via `scripts/27-publish-gateway-apis-to-api-portal.sh` (12 REST
APIs + 1 MCP server; full account in README.md Step 27, runbook Phase L).

**Still open / workarounds:**
- **No unattended publishing.** The portal is `authorization.mode = "role"`,
  so a machine (client-credentials) token gets 403; every publish run needs
  one interactive browser login (`get_api_portal_token.sh`, 1 h token).
  Removing that means switching the portal to `mode = "scope"`
  (`api-portal-min.yaml` `config.auth.authorization.mode`) AND granting the
  `dp:*` scopes to the `ap_admin` role in Asgardeo so UI logins keep working
  — not done, not tested. The Asgardeo half (API resource `APIPortalResouce`,
  client_credentials) is already in place for that day.
- **`setup_api_portal_asgardeo_app.sh` doesn't do the access-token `roles`
  attribute or the `localhost:3000` redirect** — `setup_api_portal_publishing_access.sh`
  does, and must be run after it (folding the two together would be tidier).
- **No subscription plans / labels attached** to the published entries
  (`subscriptionPlans` only links plans that already exist in the portal).
- **Snapshot, not sync.** The portal entries are a copy: a new/changed
  gateway API or LLM proxy needs adding to script 27 (LLM proxies and the
  MCP tool list are hardcoded there / in `api_portal/`), and deleting an API
  from a gateway doesn't remove it from the portal.
- Non-`Platform` `Insurance*` APIs + `InsuranceMcp` (APIM AIO's own gateway)
  were deliberately not published.

---

## DONE (2026-09-13): insurance_ai_guardrailed_agent simplified to a generic guardrail-proxy passthrough — RAG/MCP removed, PlatformInsuranceGuardrailProxyAPI removed, "Guardrail Agent Chat" tab removed

Same day as the rename below, and superseding part of it — the user asked
to strip this package down since it's meant to demo AI Gateway guardrail
policies generically, not be insurance-specific. Both changes are now
final; the rest of this entry describes the end state.

**Code:** `guardrail_service.bal` is now a thin HTTP passthrough — forwards
the request body as-is to `insurance-guardrail-proxy` and mirrors the real
upstream response (status + body) back verbatim, same pattern
`insurance_ai_gw_relay`'s `relayToProxy()` uses. Deleted entirely:
`mcp_toolkit.bal`, `policy_assistance_rag_service.bal`, `functions.bal`,
`agents.bal` (RAG query helper + MCP PKCE helpers). `connections.bal` now
declares just one plain `http:Client` (no more `ai:Agent`/`ai:ModelProvider`/
`ai:VectorKnowledgeBase`/`ballerinax/ai.pinecone`). `config.bal` dropped
every RAG/MCP-only configurable (`agentID`/`agentSecret`,
`agentAppClientId`/`agentAppClientSecret`, `mcpServerTokenURL`/
`idpBaseUrl`/`redirectUri`/`insuranceMcpServerURL`, `pineConeKey`/
`pineconeURL`/`openAIKey`, plus already-dead `keystorePath`/
`keystorePassword`) — kept only `truststorePath`/`truststorePassword`/
`guardrailLlmProxyAccessToken`/`wso2aigw_llmGuardrailProxyURL`.
`Cloud.toml`/`Config.toml`/the config-map/the Secret yaml were all trimmed
to match — **this had to be exact**: Ballerina treats an unconsumed
`BAL_CONFIG_DATA`/Config.toml entry as a FATAL startup error, not a
warning (rediscovered the hard way earlier this same day building
`insurance_ai_gw_relay` — see the entry below). Also dropped the now-
unused `ballerina/mcp` dependency from `Ballerina.toml`.

**API layer:** `PlatformInsuranceGuardrailProxyAPI` (built earlier the
same day specifically to bypass this agent) is now REMOVED — its artefact
directory deleted, its `deploy_platform_api()` call removed from
`02.3-deploy-apis-to-platform-gw.sh`, script
`27-configure-guardrail-proxy-platform-api.sh` deleted entirely. It became
fully redundant the moment this agent itself became a thin passthrough —
two ways to reach the same proxy. `PlatformInsuranceGuardrailChatAPI`
takes over that job instead: its swagger/api.yaml rewritten from the old
wrapped `{message, sessionId}` → `{message, session_id}` contract to the
same raw `ChatCompletionRequest` → verbatim-passthrough contract the demo
panels already expect (200/401/422/429/502, real OpenAI-shaped bodies or
real guardrail-intervention bodies).

**Auth, carried over from the deleted script 27**: `InsuranceGuardrailApp`
still needs its `client_credentials` grant enabled (so the browser can
mint a token with no user login) — that one piece was folded into
`15-provision-guardrail-agent-identity-and-asgardeo-iam.sh` as a new
"Phase 1b" rather than lost, since it's genuinely still needed. The rest
of script 15's Phase 2 (scope authorization for MCP tool calls) is now
vestigial — left in place rather than removed, since deprovisioning
Asgardeo IAM artifacts wasn't asked for, just the agent's own code.
Likewise `agentID`/`agentSecret` (the "evaluation agent" SCIM2 identity)
and `organisation_insurance_guardrail_agent_role` still exist in Asgardeo,
just unused by the code now.

**UI (`ai_ui_guardrail_app_insurance`):** "Guardrail Agent Chat" tab
removed entirely — deleted `GuardrailChat.jsx`, its `Sidebar.jsx` entry
(and the now-empty "Evaluation Agent" nav group), its `App.jsx`
registration. Since that tab was the ONLY thing using Asgardeo user
login, `main.jsx` no longer wraps the app in `AsgardeoProvider` at all —
every remaining panel authenticates its own way (plain API key, or
`InsuranceGuardrailApp`'s client_credentials-minted token), no user
session needed anywhere in this app now. `config.js` dropped
`isBaseUrl`/`isClientId`/`guardrailChatApiBase`; `AI_GW_GUARDRAIL_URL` now
points at `PlatformInsuranceGuardrailChatAPI`'s `/insurance_guardrail/chat`
instead of the deleted Proxy API's `/chat/completions`. `api.js`'s
`callGuardrailProxy()` (client_credentials token mint/cache) is unchanged
— just pointed at a different URL now.

**Real bug hit deploying this (separate from the config-fatal-error class
above): `imagePullPolicy: IfNotPresent` + static tags struck AGAIN, on
TWO more deployments** (`insurance-ai-gu-deployment` and
`ai-ui-guardrail-app-insurance`) — same class of bug first found and
fixed on `insurance-ai-gw-deployment` earlier the same day (see below).
Both patched to `Always`; script 17 now sets this proactively in its own
deployment patch instead of needing a manual follow-up fix. **Worth
proactively checking every remaining insurance integration/UI Deployment
for this same `IfNotPresent` default before it causes another confusing
"my fix isn't taking effect" debugging session** — not done here, out of
scope for this specific change, but now a known, recurring pattern on
this cluster.

**Confirmed live end-to-end**: a real client_credentials token gets a
genuine OpenAI response through the full chain (jwt-auth → agent pod →
ai-gw proxy → OpenAI) — proven by receiving OpenAI's own real `429
insufficient_quota` error mirrored back verbatim (the account behind
`insurance-guardrail-proxy` is out of credits — unrelated billing issue,
not a bug in this change, and itself proof the passthrough forwards
upstream responses byte-for-byte as designed). No token → real `401`.
Deployed UI bundle inspected directly to confirm the tab is gone and the
URL swapped.

---

## DONE (2026-09-13): renamed ai_guardrail_for_insurance → insurance_ai_guardrailed_agent (package + k8s Deployment)

The real guardrail evaluation agent (RAG+MCP, serves
`PlatformInsuranceGuardrailChatAPI`'s `/insurance_guardrail/chat` — the
"Guardrail Agent Chat" tab) was renamed for clarity. **This is a different
package from `insurance_ai_gw_relay`** (the passthrough relay covered in
the entry below) — the two have confusingly similar names, worth
double-checking which one any future request actually means.

- Directory: `use_cases/insurance/integration/ai_guardrail_for_insurance/`
  → `insurance_ai_guardrailed_agent/`. `Ballerina.toml`/`Cloud.toml`
  package+image name updated to match (full name kept, not shortened —
  unlike `customer_agent`/`internal_agent`'s sibling packages, which
  deliberately drop the `insurance_` prefix in their `Ballerina.toml` name
  to avoid k8s truncation; this one didn't, so it truncates same as
  before).
- k8s names, confirmed via a real `bal build` (do NOT guess these —
  k8s codegen truncation isn't predictable from the package name alone):
  Service/HPA `insurance-ai-gu` (was `ai-guardrail-fo`), Deployment
  `insurance-ai-gu-deployment` (was `ai-guardrail-fo-deployment`) — same
  15-character cap as before, coincidentally landing on the same length.
  Old k8s objects deleted after the new ones came up healthy.
  `imagePullPolicy` proactively set to `Always` on the new Deployment too
  (see the `insurance_ai_gw_relay` entry below for why — this cluster has
  a real stale-image-cache bug with `IfNotPresent` + static tags).
- `PlatformInsuranceGuardrailChatAPI`'s backend URL updated
  (`ai-guardrail-fo.ballerina.svc.cluster.local:9090` →
  `insurance-ai-gu.ballerina.svc.cluster.local:9090`) in both
  `api.yaml` and `Definitions/swagger.yaml`, redeployed via
  `02.3-deploy-apis-to-platform-gw.sh`, confirmed live
  (`liveGatewayCount: 1`, `failedGatewayCount: 0`, route returns 401 not
  404 unauthenticated).
- Script `17-deploy-integration-ai-guardrail-for-insurance.sh` renamed to
  `17-deploy-integration-insurance-ai-guardrailed-agent.sh`, all internal
  vars/paths/log strings updated. Comment-only references updated in
  scripts 15, 16, 16b, 18, 19, and `02.3`'s own header.
- **Caught and fixed a pre-existing stale doc bug while updating
  `CLEAN_CLUSTER_DEPLOYMENT.md`/`SKILL.md`/`credentials.json_example`**:
  they referenced `agentManagerCredentials.ai_guardrail_for_insurance` —
  but the REAL live key (confirmed in `credentials.json` and README's own
  Step 18) is `agentManagerCredentials.insurance_guardrail_agent`, a
  human-chosen console name that was never tied to the package name at
  all (see [[project_guardrail_evaluation_agent]]'s 2026-09-11 update).
  Fixed to the correct key rather than perpetuating the stale one with a
  find/replace.
- **`02.3-deploy-apis-to-platform-gw.sh`'s own redeploy silently wiped
  out `PlatformInsuranceGuardrailProxyAPI`'s `set-headers` backend-auth
  policy** (attached separately by script 27, see that entry below) —
  `deploy_platform_api()` recomputes `operationHubPolicies` from scratch
  every run and doesn't know about that policy. Had to re-run script 27
  immediately after this rename's `02.3` run to restore it — now
  documented loudly in script 27's own header so it isn't missed next
  time `02.3` runs for an unrelated reason.
- UI app text updated: `ai_ui_guardrail_app_insurance`'s
  `GuardrailChat.jsx` (a real user-visible description string, not just a
  dev comment) and `config.js`'s comment. Rebuilt/redeployed via
  `06-deploy-sample-ui-apps.sh`.

---

## DONE (2026-09-13): guardrail-proxy button now hits a native Platform Gateway API, not insurance_ai_gw_relay — plus insurance_ai_gw_relay's ICP registration is now DISABLED (separate, pre-existing bug found along the way)

**SUPERSEDED, same day, by the entry above this one.** The
`PlatformInsuranceGuardrailProxyAPI` this entry describes was itself
REMOVED a few hours later, once `insurance_ai_guardrailed_agent` became a
thin passthrough in its own right (making a separate bypass-the-agent API
redundant) — the button now goes through `PlatformInsuranceGuardrailChatAPI`
instead. **Everything below about `insurance_ai_gw_relay`'s `/guardrail`
removal and its ICP-disable bug is still accurate and unchanged** — only
the "what replaced it" part (the now-deleted Proxy API + script 27) is
stale. Kept for the real technical findings (the Hub-policy catalog
discovery, the imagePullPolicy/ICP debugging), not as current architecture.

**What changed:** `ai_ui_guardrail_app_insurance`'s "🛡 Send Guardrailed AI
Gw Request" button (6 feature panels: PromptTemplate, PromptDecorator,
SemanticCaching, RateLimiting, ContentLength, UrlGuardrail —
SemanticPromptGuardrail.jsx was already on its own proxy, untouched) no
longer routes through `insurance_ai_gw_relay`'s `POST /guardrail`. That
resource was **removed entirely** (`main.bal`/`config.bal`/`Cloud.toml`/
config-map/secret all cleaned up). In its place: a new Platform Gateway
API, **`PlatformInsuranceGuardrailProxyAPI`**
(`use_cases/insurance/apim_artefacts/PlatformInsuranceGuardrailProxyAPI/`),
backed **directly** by `insurance-guardrail-proxy` (the ai-gw LLM proxy) —
no agent, no MCP, no Ballerina relay hop at all. Secured with `jwt-auth`
(same Asgardeo key manager as every other secured Platform Gateway API in
this use case), but the browser gets its token via **`InsuranceGuardrailApp`'s
`client_credentials` grant** (no user login) instead of a real user
session — new script
`use_cases/insurance/scripts/27-configure-guardrail-proxy-platform-api.sh`
enables that grant and attaches the backend-side proxy-key injection.
Frontend: `config.js`'s `AI_GW_GUARDRAIL_URL` now points at the new API;
`api.js` gained `callGuardrailProxy()` (mints/caches the client_credentials
token, calls with a real `Authorization: Bearer` header); each of the 6
panels' `send()` branches on `url === AI_GW_GUARDRAIL_URL` to use it
instead of the old unauthenticated `callAIGw()`. Confirmed live
end-to-end: 200 with a token, 401 without, CORS preflight 204 with the
right `Access-Control-*` headers, deployed UI bundle inspected directly to
confirm the new URL is baked in and the old relay path string is gone.

**Real infra gotchas hit, all now documented in the relevant file headers
— worth knowing before touching this integration again:**

1. **APIM's classic `addHeader` operation-policy (from
   `/api/am/publisher/v4/operation-policies`) does NOT work on platform-gw**
   — its own definition declares `"supportedGateways": ["Synapse"]` only.
   A 200 from the Publisher PUT does NOT mean it works — the gateway
   controller silently rejects the whole deployment
   (`failedGatewayCount: 1`, confirmed via `kubectl logs` on
   `apim-selfhosted-gw-controller`: `"policy 'X' major version 'vN' not
   found in loaded policy definitions"`). **The real Hub-policy catalog for
   platform-gw isn't exposed via any REST endpoint** (checked Publisher
   API and the gateway controller's own management API) — it's only
   discoverable by `kubectl exec`-ing into the controller pod and reading
   its startup logs (`"Loading policy definitions from directory
   ./default-policies"` → `"Loaded policy definition"` lines list every
   real name+version) or `cat`-ing
   `./default-policies/<name>-<version>.yaml` inside the pod for the exact
   param schema. The real header-injection policy is **`set-headers`
   v1.1.0** (`policyId: "set-headers::1.1"`, params:
   `{"mode":"set","request":{"headers":[{"name":...,"value":...}]}}`) —
   confirmed live. The same catalog also has a genuine `api-key-auth`
   v1.2.1 policy (a real ApiKey/subscription mechanism) if a future need
   for that comes up instead of jwt-auth.
2. **`kubectl apply`/`deploy-revision` returning 200/201 never means the
   gateway actually accepted it** — same lesson as
   [[project_guardrail_evaluation_agent]] bug #2, hit again here. Always
   poll `GET .../apis/{id}/deployments` for `liveGatewayCount`/
   `failedGatewayCount`, or check the controller's own logs, before
   trusting a "successful" deploy. Script 27 now does this automatically.
3. **`insurance_ai_gw_relay`'s Deployment has `imagePullPolicy:
   IfNotPresent` with a permanently-static image tag (`1.0.0`)** — on this
   AKS cluster, a node that already cached ANY image under that tag will
   silently keep running the OLD cached content on `kubectl rollout
   restart`, even after a genuinely new image is built and pushed. This
   caused real, confusing debugging churn (a pod kept crash-looping with
   OLD code's bug even after the bug was fixed and redeployed twice).
   **Fixed by patching this Deployment's `imagePullPolicy` to `Always`** —
   confirmed via `kubectl get pod -o jsonpath='{.status.containerStatuses[0].imageID}'`
   that the pod now actually runs the digest that was just pushed. Worth
   checking whether the OTHER insurance integrations' Deployments have the
   same `IfNotPresent` default and could hit this too — not checked/fixed
   here, out of scope for this fix.
4. **Ballerina treats an unconsumed `BAL_CONFIG_DATA`/Config.toml table as
   a FATAL startup error, not a warning** — `error: [BAL_CONFIG_DATA:...]
   unused configuration value '...'`, one per orphaned key, pod never
   starts. Hit this after disabling an import (`icp.runtime.bridge`,
   see below) without removing the config table only that module reads.
   Any time a module import that reads its own Config.toml/BAL_CONFIG_DATA
   table gets removed/disabled, its whole config table must be removed in
   the same change, not just left inert.

**`wso2/icp.runtime.bridge` is now DISABLED in `insurance_ai_gw_relay`
(`main.bal`'s import commented out) — a separate, pre-existing bug, not
caused by anything in this change.** Isolated by direct A/B testing
(commenting the import out made a reliably-crashing pod go to stable
`1/1 Running` with nothing else changed): the module's own init crashes
with `error: malformed URL: ` immediately after its own "Full heartbeat
acknowledged by ICP server" log line — the heartbeat itself succeeds, then
something in a later step (likely a full-sync/route-registration call)
fails. Same class of flakiness this file already documented ("ICP's live
project/component state was found completely empty... does not persist
across a pod restart") — this integration's ICP registration
(`project=insurance`, `integration=insurance-ai-gw-relay`,
`runtime=insurance-ai-gw-relay-1`) most likely needs re-registering via
the `icp-integration-registration` skill before re-enabling. **Not
attempted here** — this relay's actual HTTP passthrough functionality
(customer/semanticguard/the new guardrail-proxy API) is completely
unaffected by ICP being off, so this was deliberately left disabled rather
than spending more time chasing a separate bug. Re-enable by uncommenting
`main.bal`'s import AND re-adding the `[wso2.icp.runtime.bridge]` table to
both `Config.toml` and `config-map-insurance_ai_gw_relay.yaml` together
(see gotcha #4 above for why both must move together) — re-register with
ICP first if the runtime doesn't show up as expected afterward.

---

## DONE (2026-09-10/11): semantic-cache + semantic-prompt-guard live, on TWO separate proxies

**Status: backend fully deployed and behaviorally verified via curl.
`SemanticCaching.jsx` and `SemanticPromptGuardrail.jsx` are both wired to
real gateway policies through `insurance_ai_gw_relay`.**

What was built (infra, in order):
- `use_cases/insurance/scripts/21-configure-embedding-and-vectordb-for-ai-gw.sh`
  — deploys a Redis (redis-stack-server, RediSearch) in the `ai-gw`
  namespace, creates `ai-gw-embedding-secret` (OpenAI key, reusing
  `credentials.json`'s `openAI.wso2openAIKey` value but through a
  completely separate config path — see the script's header), and helm-
  upgrades the `ai-gw` release with `embedding_provider`/
  `vector_db_provider` settings added to `scripts/deployment/ai-gw-min.yaml`.
- `use_cases/insurance/scripts/22-attach-semantic-cache-to-guardrail-proxy.sh`
  — attaches `semantic-cache` v1.1 to `insurance-guardrail-proxy`'s
  `globalPolicies[]` (real field names reverse-engineered from the Policy
  Hub's own public API, same method as script 18 used for the other 5
  policies — see that script's header for the exact schema).
- `18-attach-guardrail-policies-to-guardrail-proxy.sh`'s
  `token-based-ratelimit` bumped from 40 to 1000 prompt-tokens/1m — the
  original 40 was already flagged as too tight for a single call and made
  even manual test traffic hit 429 constantly once semantic-cache added
  its own overhead.

**Collision hit and resolved (2026-09-11):** `semantic-cache` and
`semantic-prompt-guard` were originally BOTH attached to
`insurance-guardrail-proxy` (script 22's old, now-split form). This broke
`SemanticCaching.jsx`'s demo: its payloads go through `prompt-template`
first, which expands them into a long claims-specialist-style instruction
("You are a HealthGuard claims specialist...") — that expanded text only
scored ~0.55-0.61 similarity against `semantic-prompt-guard`'s 5 short
customer-question `allowedPhrases` (threshold 0.65), so every cache-demo
call got blocked with 422 before cache lookup ever mattered.
**Fix: split the two policies onto separate proxies** —
`semantic-prompt-guard` moved onto a brand-new dedicated proxy:
- `use_cases/insurance/scripts/23-create-semantic-guard-llm-proxy-in-ai-gw.sh`
  — creates `insurance-semantic-guard-proxy` (same `fullflow-ai-api-openai`
  provider, new proxy-scoped key saved to
  `credentials.json`'s `openAI.insurnce_app_semantic_guard_llm_proxy` (+ `_url`)).
- `use_cases/insurance/scripts/24-attach-semantic-prompt-guard-to-semantic-guard-proxy.sh`
  — attaches `semantic-prompt-guard` there, and ONLY there.
- `insurance_ai_gw_relay`'s `main.bal` got a third resource
  (`POST /semanticguard`), holding this new proxy's key server-side, same
  reason the existing `/customer`/`/guardrail` resources exist (direct
  browser→ai-gw CORS preflight fails before any CORS policy runs).
  Redeployed via `20-deploy-insurance-ai-gw-relay.sh`.
- `PlatformInsuranceAiGwRelayAPI`'s swagger gained a matching
  `/insurance_ai_gw_relay/semanticguard` path, redeployed via
  `02.3-deploy-apis-to-platform-gw.sh`.
- `SemanticPromptGuardrail.jsx`'s "🛡 Send Guardrailed AI Gw Request"
  button now points at the new `AI_GW_SEMANTIC_GUARD_URL` (`config.js`)
  instead of `AI_GW_GUARDRAIL_URL`. Its non-guardrailed button is
  unchanged. `SemanticCaching.jsx` needed no further change — it stays on
  `AI_GW_GUARDRAIL_URL`, which no longer has a guard in its way.

Two real bugs hit and fixed along the way (both now documented in the
scripts/values file that hit them, so they don't get re-discovered blind):
- TOML bare-root keys placed AFTER a `[table]` section get silently
  nested under that table instead of staying root-level — crash-looped
  `ai-gw-controller` with a config-interpolation error until reordered in
  `ai-gw-min.yaml`.
- semantic-cache's Redis vector-store provider hard-requires a non-empty
  `vector_db_provider_password` despite the docs calling it optional —
  every route 500'd ("Policy chain not found for route") until set.

Also empirically discovered: semantic-cache's `similarityThreshold` does
NOT compare 1:1 against real cosine similarity on this gateway build
(confirmed via the gateway-runtime pod's own KNN-query log line) — a
configured 0.65 behaves like an effective ~0.86 bar. semantic-prompt-guard's
own thresholds ARE unscaled (confirmed via its block response's
`assessments` field showing the literal configured number). See script
22's header for the full empirical readout — this is calibration for this
specific build, not a documented constant, so re-verify after any gateway
version bump.

**Still open:**
- The demo's Redis (`ai-gw-semantic-cache-redis`) has no persistence
  (ephemeral, single replica) — acceptable for a demo, but a pod restart
  clears the whole cache. Not worth PVC-backing for this use case unless
  that becomes annoying in practice. Also: FLUSHALL on this Redis wipes
  the RediSearch INDEX itself, not just data — semantic-cache only
  (re)creates it at gateway-runtime startup, so after a manual FLUSHALL
  every subsequent request 500s with "Policy chain not found for route"
  until `ai-gw-gateway-runtime` is restarted. Always restart after a
  manual flush.
- `insurance-semantic-guard-proxy` (the new proxy) has not been
  ICP-registered or Agent-Manager-registered — it's a plain policy-only
  proxy with no integration runtime of its own, same reasoning as
  `insurance_ai_gw_relay`'s own "skip ICP/AMP" note elsewhere in this
  file, so likely not needed. Revisit only if a future reason to trace it
  specifically comes up.
- `insurance_ai_gw_relay`'s `relayToProxy()` (`main.bal`) only copies the
  upstream's status code + JSON body — it does NOT forward response
  headers, so `X-Cache-Status: HIT` from semantic-cache never reaches the
  browser through any of the relay's 3 resources. Confirmed this doesn't
  break `SemanticCaching.jsx`'s demo: its "FRESH"/"CACHED" labels are
  hardcoded per-button text driven by client-side `elapsed` timing
  (`api.js`'s `performance.now()`), never by reading a response header —
  so the demo still works, it just can't show the header itself. Only
  fix if a future demo specifically wants to display that header.

## LIKELY RESOLVED: ai_ui_guardrail_app_insurance's direct-to-ai-gw buttons don't work from a real browser

**Status (2026-09-10): backend relay built, deployed, and verified via `curl`
simulating exact browser preflight+request headers (`Origin`,
`Access-Control-Request-Method/Headers`) — both the OPTIONS preflight and
the real POST come back with correct `Access-Control-Allow-Origin` etc. on
`insurance-llmproxy-openai` and `insurance-guardrail-proxy` alike. NOT yet
clicked in an actual browser — confirm there before closing this out.**

**What was built** (see "The plan" below for what was approved — this is
what actually shipped, differs in one place): a new Ballerina service,
`use_cases/insurance/integration/insurance_ai_gw_relay`
(`relay_service.bal`, deployed via
`scripts/20-deploy-insurance-ai-gw-relay.sh`), holding both real ai-gw
proxy keys server-side and forwarding `POST /customer` /
`POST /guardrail` to the corresponding ai-gw LLM proxy's
`/chat/completions`, mirroring status code + body back exactly (verified:
a 422 `CONTENT_LENGTH_GUARDRAIL` from the guardrail proxy comes through
unchanged; note `relay_service.bal` was renamed to `main.bal` after initial
creation so `configure-icp-integration.sh` — which hard-requires that exact
filename — would accept it). Published via Platform Gateway as
`PlatformInsuranceAiGwRelayAPI` (`apim_artefacts/PlatformInsuranceAiGwRelayAPI`),
using a small extension to `scripts/02.3-deploy-apis-to-platform-gw.sh`'s
`deploy_platform_api()`: a scope-map value of Python `None` (not `""`)
means "attach `cors` + synthesize the OPTIONS sibling, but attach NO
jwt-auth at all" — the swagger's own operations already carry
`x-auth-type: None`. **Differs from the original plan**: ended up fully
public/unauthenticated rather than `ApiKey`-subscription-secured (simpler,
and this app already ships `BAKED_API_KEY` client-side with no real
security boundary either way — revisit if that stops being acceptable).
`ai_ui_guardrail_app_insurance`'s `src/config.js`/`src/api.js` now point
at this relay (`AI_GW_CUSTOMER_URL`/`AI_GW_GUARDRAIL_URL`), and no longer
bake any ai-gw key into the client bundle at all (confirmed: neither key
string appears in the deployed JS bundle anymore).

**Outstanding before this is fully done:**
- Confirm the buttons actually work by clicking them in a real browser —
  curl-with-browser-headers is strong evidence but not the same thing.
- ICP registration: **done** (2026-09-10) — `insurance_ai_gw_relay` is
  registered as ICP integration `insurance-ai-gw-relay` in the `Insurance`
  project, runtime `insurance-ai-gw-relay-1`, confirmed `RUNNING` with a
  live heartbeat via the runtimes GraphQL query.
- Agent Manager registration: **NOT done, and likely not worth doing** —
  this service is a plain `http:Client` passthrough with no `ai:Agent`/
  `ModelProvider` calls of its own, so there's no `gen_ai.*` activity for
  `ballerinax/amp` to actually trace. Skip unless a future reason to trace
  it specifically comes up; don't register it just to match convention.

**Side discovery while doing the ICP registration above — affects the
WHOLE use case, not just this integration:** ICP's live project/component
state was found completely empty (`query { projects { id } }` returned
`[]`) even though `credentials.json` still had a cached `ICP.projects.insurance`
id from earlier registrations. This surfaced right after this session
restarted Colima (it had stopped running mid-session, unrelated to
anything here) — ICP apparently does not persist its project/component
state across a pod restart on this deployment. **Practical effect: the
`insurance-customer-agent`, `insurance-internal-agent`, and
`insurance-guardrail-agent` ICP registrations from earlier sessions are
almost certainly gone from ICP too**, even though `credentials.json`
(before this was noticed) still listed them as if they existed — that
cache is only "we successfully created this at some point," never
"this still exists." `credentials.json`'s stale `ICP.projects`/
`ICP.integrations` entries were cleared as part of fixing this for the
relay's own registration (see the ICP registration commands in
`.claude/skills/icp-integration-registration/SKILL.md` to verify current
state and re-register those three if their runtimes actually show missing
in the ICP console — not done here, out of scope for this fix).

<details>
<summary>Original problem writeup (2026-09-10, kept for the full root-cause story)</summary>

**Status when this was written: in progress — building a backend-proxy relay.**

`ai_ui_guardrail_app_insurance`'s "▶ Send AI Gw Request" / "🛡 Send
Guardrailed AI Gw Request" buttons (on Prompt Template, Content Length,
Semantic Prompt Guardrail, URL Guardrail, Prompt Decorator, and AI Rate
Limiting) call the AI Gateway's `insurance-llmproxy-openai` /
`insurance-guardrail-proxy` LLM proxies **directly from the browser**
(`src/config.js`'s `AI_GW_CUSTOMER_URL`/`AI_GW_GUARDRAIL_URL`,
`src/api.js`'s `callAIGw`). This works when called server-side (`curl`,
confirmed live with real `200`/`422` responses) but **fails from an actual
browser** with a CORS error.

**Root cause (confirmed via a HAR capture + the `ai-gw-gateway-runtime` pod
logs):** these LLM proxies enforce `security.apiKey` (`Authorization: Bearer
<key>`) as a hard gate that runs on EVERY request, including the browser's
CORS preflight `OPTIONS`. A preflight never carries that header (browsers
don't send it), so it gets rejected with a bare `401` and zero
`Access-Control-*` headers before any CORS policy gets a chance to run —
Chrome reports this as an opaque CORS error, not the real 401.

**Tried and confirmed NOT sufficient:**
- Added a `cors` global policy to the three OpenAI-backed LLM proxies
  (`insurance-llmproxy-openai`, `insurance-llmproxy-openai-internal`,
  `insurance-guardrail-proxy`) via
  `use_cases/insurance/scripts/19-add-cors-to-openai-llm-proxies-in-ai-gw.sh`.
  Correctly attached and deployed, but doesn't fire before the security
  gate — preflight still 401s.
- Tried the documented `executionCondition` override
  (`request.metadata[authenticated] != true`) meant to make a policy run
  ahead of/instead of normal auth flow for exactly this case. **This does
  NOT compile on this gateway build** (`ai-gw-gateway-runtime` logs:
  `failed to compile CEL expression ... undeclared reference to
  'authenticated'`) — and that compile failure was hard-failing EVERY
  request on these proxies with a bare 500, not just preflight. Caused a
  live outage on the customer + guardrail proxies for a few minutes before
  being rolled back (the `executionCondition` line removed, `19-...sh`
  re-run to restore normal operation). **Do not re-add
  `executionCondition` to these proxies without first confirming this
  gateway build's actual supported CEL vocabulary — the docs example is
  wrong/stale for this build.**

**Current live state:** the three proxies have a harmless `cors`
globalPolicy attached (no `executionCondition`) — normal server-side/`curl`
calls work exactly as before, the browser buttons still fail with a CORS
error.

**Why this is architecturally different from the Platform Gateway APIs**
(`platform.gw.demo.choreolabs.com`, `02.3-deploy-apis-to-platform-gw.sh`) that already
work fine from these same portals' browsers: those APIs are defined as
explicit per-operation resources, so `02.3-...sh` synthesizes a *separate*
OPTIONS operation carrying only the `cors` policy and no auth requirement,
sitting next to the real (authenticated) POST operation on the same path.
LLM proxies don't expose an equivalent per-operation security override —
their routes are gateway-synthesized from the upstream OpenAPI spec, and
`security.apiKey` is a single proxy-level gate with no discovered way to
exempt just OPTIONS.

**The plan (approved 2026-09-10, not yet built):** route these buttons
through a small backend relay instead of calling ai-gw directly from the
browser — the same architecture `insurance-customer-portal`/
`insurance-employee-portal` already use successfully (browser → Platform
Gateway API with working CORS → a Ballerina service → that service calls
ai-gw server-side, where CORS doesn't apply at all). Concretely:
1. A minimal Ballerina HTTP service (plain `http:Client` passthrough, NOT
   the `ai:Agent`/`ModelProvider` abstraction — the UI needs the raw HTTP
   status/JSON body, e.g. `422 CONTENT_LENGTH_GUARDRAIL`, preserved
   exactly) with two resources forwarding to the customer and guardrail
   ai-gw proxies respectively, holding both Bearer keys server-side.
2. Publish it via Platform Gateway using `02.3-...sh`'s proven
   cors-policy + synthesized-OPTIONS pattern — but with `ApiKey`
   subscription security (matching `BAKED_API_KEY`, the same auth this
   app's other panels already use), NOT jwt-auth/Asgardeo login, so the
   buttons keep working with no sign-in step.
3. Point `ai_ui_guardrail_app_insurance`'s config back at this new URL
   using the existing `callAI()` (ApiKey header) instead of the newer
   `callAIGw()` (Bearer header) — no new frontend auth code needed.
4. Deploy: new integration + APIM API create/publish + platform-gw wiring
   + redeploy the UI app. Register the new integration with ICP + Agent
   Manager per the `icp-integration-registration` skill.

Update this entry (or move it to README.md's "Known issues" as resolved)
once the relay is built, deployed, and the buttons are confirmed working
from an actual browser — not just `curl`.

</details>

---

## DONE (2026-09-12): Agent Manager evaluation monitors — live on a SEPARATE self-hosted AMP instance (Azure), via REST API automation

**Resolved, but not the way originally planned.** `amctl`/REST automation
against WSO2 Agent Manager **Cloud SaaS**
(`console.agent-manager.cloud.wso2.com`) is still blocked by that
instance's WAF (see the OPEN note preserved below — unresolved, unrelated
to this fix). What changed: the user separately stood up a **self-hosted**
AMP instance on Azure (`*.amp.20.102.109.189.sslip.io`, "on-a-vm" simple
installer, admin/admin default creds — see
`/Users/ramindu/wso2/libs/rfp-tool/docs/agent-manager/documentation/docs/guides/on-a-vm.mdx`)
and had already manually registered all three agents there
(`insurancecustomeragent`/`insuranceinternalagent`/`insuranceguardrailagent`,
org `default`, project `insurance`). `amctl login` works fine against
THIS instance (real browser OAuth flow, no WAF) — confirmed by actually
completing it. **These are two distinct AMP instances tracking the same
three agents for two different purposes**: the Cloud SaaS one for AMP
tracing (Step 18 in README.md), this self-hosted one for evaluation
monitors. Don't conflate them in future sessions.

**What's live now:** an org-level OpenAI LLM provider
(`insurance-eval-openai`, deployed to the org's one ACTIVE gateway) plus
one continuous (15-min interval) Monitor per agent — `customer-quality-monitor`,
`internal-quality-monitor`, `guardrail-quality-monitor` — each mixing
rule-based evaluators (Latency/Token Efficiency/Length Compliance, plus
Iteration Efficiency/Step Success Rate on the tool-using agents) with
LLM-as-Judge ones (Accuracy/Groundedness/Helpfulness/Clarity/Completeness/
Instruction Following/Context Relevance, split per agent). First runs on
all three completed with status `success` before the LLM-judge evaluators
were even added, confirming traces ARE landing and being evaluated on this
instance. Built and applied via new idempotent script
`use_cases/insurance/scripts/26-configure-agent-manager-evaluators.sh`
(re-run confirmed clean/converging, no drift).

**Real gotchas hit along the way, all documented in the script's own
header:**
1. The OpenAPI spec's own `CreateMonitorRequest`/`MonitorEvaluator`
   example shows a `"level"` key inside `config` — the live API rejects
   it: `config key "level" is not defined in evaluator schema`. Evaluators
   run at their catalog-defined level only; drop `level` from config
   entirely.
2. `PATCH .../monitors/{name}` **replaces the whole `evaluators` array**,
   not a merge — updating to add LLM-judge evaluators without resending
   the existing rule-based ones would have silently dropped them. Always
   send the full desired list on every update.
3. LLM providers need an explicit deploy step
   (`POST .../llm-providers/{uuid}/deployments`, note: **UUID**, not the
   human-chosen string `id`, unlike every other provider/monitor
   reference which IS addressable by string id) before monitors can use
   them for LLM-judge evaluators — same two-step create-then-deploy
   pattern as this repo's existing ai-gw Platform API scripts (e.g.
   `02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh`), confirming
   this self-hosted AMP's LLM-provider API is the same product family.

**How the login itself got completed (worth remembering for next time):**
`amctl login`'s real browser flow does work here, but figuring that out
took a detour — see [[project_amctl_waf_blocker]] for the full story of
intercepting amctl's `open` call to extract the auth URL, then the user
completing the login by hand in the real browser window that popped up,
which `amctl login --url ... ` (run as a tracked background task, not a
throwaway `&` job that gets killed) then picked up and completed
end-to-end.

**Still open / possible follow-ups:** `content_safety`/`content_coverage`
evaluators (would directly validate the ai-gw guardrail policies on the
guardrail agent) were deliberately left out — need real
`prohibited_strings`/`required_strings` values matching the actual
semantic-prompt-guard/content-safety policy definitions, not guessed
placeholders. `tool_coverage`/`sequence_adherence` were also left out for
all three agents pending confirmation of the exact MCP tool names emitted
in traces (discovered dynamically at runtime via `listTools()`, not
hardcoded in the `.bal` source — see `agents.bal` in each integration).

<details>
<summary>Original OPEN note (2026-09-11) — Cloud SaaS `amctl` WAF blocker, preserved, still unresolved for that instance</summary>

**Tried to automate via `amctl` (new script
`scripts/wso2_component_configurations/install-and-login-amctl.sh`),
blocked:** `amctl login` fails immediately —
`fetch protected-resource metadata: ... status 403` — before it can even
open a browser. Confirmed via direct `curl` that
`console.agent-manager.cloud.wso2.com` sits behind an AWS WAF that 403s
plain non-browser HTTP clients (bare `curl` gets 403 on both the
`.well-known/oauth-protected-resource` endpoint and `/api/v1/healthz`; the
identical request with a browser User-Agent gets 200). `amctl`'s own Go
HTTP client hits the same rule on its metadata-discovery call, so this
isn't environment-specific — it's a WSO2 Agent Manager Cloud product-side
issue (amctl needs a browser-like UA on that call, or the WAF needs an
amctl allowlist rule). Deliberately did NOT work around it by spoofing
amctl's outbound User-Agent — that's circumventing someone else's
WAF/bot-control, not something to do unilaterally even for our own
legitimate use. Full detail in the script's own header comment. Retry
this path only if there's a specific reason to believe it's been fixed
upstream (new amctl release, or confirmation from the AMP team).

</details>

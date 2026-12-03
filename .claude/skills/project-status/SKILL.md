---
name: project-status
description: Snapshot (as of 2026-09-07, with a 2026-11-18 full-sweep update pointing at docs/DEPLOYMENT_DIAGRAMS.md and a 2026-12-01 note on the first full clean-cluster run of the insurance use case) of what this k8-artefacts-apim-bi-elk demo repo actually deploys and what state each piece is in — APIM AIO, AI Gateway, Platform Gateway, and the insurance use case are live and in real depth; APK and ELK have chart/config present but are NOT running; IS 7.4.0-SNAPSHOT (is740) is the ONLY identity provider since 2026-11-19 (Asgardeo and IS 7.3.0 removed, no switch script any more; see skill is740-deploy-and-switch and insurance README Step 40). Use when asked "what has this project done", "what's deployed", "what's left", or before making changes so new work doesn't contradict already-resolved decisions. Always re-check the pointed-to README/git log, this snapshot goes stale.
---

# Project status — k8-artefacts-apim-bi-elk

> **Update 2026-12-01 — full clean-cluster run, verified end to end.** The insurance use case was deployed from
> scratch on a fresh Colima `default` profile following `use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md`: every
> phase (A–R, K2) except Curity (skipped, no license). OpenAI-only (no Mistral key). The user confirmed in the browser:
> customer and employee portal chat, agent claim, claims workflows (Standard + Agent, ICP human task via SSO), and
> wallet login (Heidi, Phase P); Claude Code ran through the AI Gateway's ClaudeCodeProxy.
> Fixes from that run are in commit `6a5f1a0` (see its message); the ones that change how to deploy:
> - **Phase R is fully scripted** through the AI Workspace API (`ai-workspace-platform-api`, the AI Gateway's control
>   plane; "Platform API" in older notes means this, never the Platform Gateway). Insurance got energy's 34/35
>   (PII masking + spend limit, Proxy4 model rollout); new `36-create-dummy-guardrail-proxy-and-guardrail-app.sh`
>   in all three packs. All are `usecase.json` deploy steps. `claude-code-proxy.sh` now also creates the
>   `full-flow-ai-api-anthropic` provider (was hand-made and "retained").
> - **Ordering:** register `mock_insurance_backend` with ICP *before* `01` (all five integrations import the ICP
>   bridge and crash without its secret); deploy the relay (`20`) *after* Phase K's `23`.
> - **Platform Gateway registration form** (APIM Admin → Add WSO2 Gateways → Platform Gateway): Name `platform-gw`,
>   Display name `platform_gw`, Base URL `https://apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local:8443`.
> - Gov tenant admin is automatic (`govadmin` / `demoUsers.password`); `02.2` works without Mistral; `01` no longer
>   drops 02.1's is740 CoreDNS entries.
> - **Environment gotchas (not repo bugs):** `ghcr.io` blob pulls ran at 20–180 KB/s on this network while Docker
>   Hub did ~9 MB/s, so the gateway image builds took ~2 h (options: `docker login ghcr.io`, one gateway version
>   for both gateways, mirror the images to Docker Hub). A corrupt Ballerina BIR cache
>   (`~/.ballerina/repositories/central.ballerina.io/cache-2201.14.1/ballerina/workflow/1.0.4`) broke the claims
>   workflow build — delete that directory if `bal build` says "failed to load the module ... from its BIR".
> - Platform Gateway moved to 1.2.1 the same day (shares base images with the AI Gateway; opa-policy v0.1.0
>   unchanged, same sdk/core v0.3.4). Still open: 02.2's closing check
>   still probes the skipped Mistral proxies (404, harmless); 36 for energy/tax not yet run live.

> **Update 2026-11-19:** Asgardeo and IS 7.3.0 were removed (code, credentials.json, live key managers, the
> IS 7.3.0 release and DBs). WSO2 IS 7.4.0-SNAPSHOT (is740) is the only IdP; identity resources come from
> `setup-is-identity-resources.sh`. Anything below about `asgardeo|is|is740` switching is history. Next:
> industry use-case packs (manifest + REST-API teardown + switch), insurance first — see
> `use_cases/insurance/TODO.md`.

This repo is a set of Kubernetes deployment artefacts + use-case demos for
WSO2 API Manager, the newer AI Gateway/API Platform product line, APK,
Identity Server/Asgardeo, and an ELK-based BI/observability stack, run
against a local k3s cluster. It's a working lab, not a product — state
changes fast, so treat everything below as a snapshot and re-verify against
the live sources listed rather than trusting it blindly for anything you're
about to act on.

## Where the live truth actually lives (check these, not just this file)

- `git log --oneline` — most recent work; commit messages here are terse
  ("add pharmacy api changes 4") so also check the README of whatever
  directory that commit touched.
- `docs/README_*.md` — deployment guides for the AI/API platform stack and
  self-hosted-gateway APIM.
- `use_cases/insurance/README.md` — by far the most detailed doc in this
  repo (2000+ lines): a running log of every step, bug, and root-cause for
  the flagship AI Gateway + MCP + agentic use case. Read its "Current
  status" section at the top before assuming anything about this use case.
- `use_cases/insurance/scripts/*.sh` header comments — each script documents
  its own prerequisites, idempotency behavior, and (for the AI Gateway
  scripts especially) real bugs it worked around, with root causes.
- `use_cases/insurance/scripts/asgardeo-authz-model.md` — current
  customer/employee/manager scope model (mermaid diagram), superseding an
  earlier ordinary/privilege model that was deleted live from Asgardeo on
  2026-09-04.

## Reusable gotcha: verifying anything on the AI Gateway / Platform Gateway family

Both gateways in the newer "API Platform" product line (AI Gateway, `ai-gw`;
Platform Gateway, `platform-gw`) share the same architecture: Envoy +
policy-engine, with a separate controller/control-plane pushing config
dynamically (xDS-style). **Confirmed three times independently** (2026-09-07
on each gateway, then again 2026-09-08 on `platform-gw` after an unrelated
Moesif-analytics config change triggered a `helm upgrade` restart): a
declared config change does NOT automatically mean the currently-running
gateway process has it — this is especially true right after ANY
controller/gateway-runtime restart, whether or not that restart had
anything to do with the API/proxy config itself. On `ai-gw` this showed up
as a retired scope still being enforced (fixed by force-redeploying via
`scripts/02.2-...sh`); on `platform-gw` it showed up as `503
cluster_not_found` for a request with a perfectly valid token (fixed by
re-running `scripts/02.3-deploy-apis-to-platform-gw.sh`) — see
`use_cases/insurance/README.md`'s Known Issues and Step 17 respectively.
**A negative-path test (no token / garbage token → 401/403) can never
catch this class of bug** — it's rejected before ever reaching the
backend-routing step that's actually broken; the router's own access log
(`kubectl logs <gateway-runtime-pod> | grep '^\[rtr\]'`) shows
`"respCdDtl":"cluster_not_found"` when this is the cause, which is the
fastest way to confirm it before reaching for anything heavier. Always
spot-check the positive path (a real, validly-scoped token reaching the
backend and getting real data) too, especially after any restart on
either gateway.

**Standing rule — treat this as mandatory, not optional, after ANY restart
of either gateway's pods** (a `helm upgrade`/`upgrade --reuse-values` for
any reason, a `kubectl rollout restart`, a node/cluster restart, an OOM
kill — not just changes that look API-related): re-run the redeploy-config
scripts for whatever's actually registered on that gateway before trusting
it again —
  - `ai-gw`: `scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`
    (LLM proxies + MCP proxy)
  - `platform-gw`: `scripts/02.3-deploy-apis-to-platform-gw.sh`
    (all 6 Platform-prefixed APIs)
Both are idempotent and safe to re-run even when nothing actually needed
fixing. Cheaper to always re-run after a restart than to wait for a user
report of a silent `503`/stale-enforcement bug that a health check will
never catch.

**Two more restart gotchas on `platform-gw`, found 2026-09-23 while swapping its TLS cert
(`scripts/deployment/15-setup-trusted-ingress-tls.sh`, README Step 31):**
  - Restart the *controller* with **scale 0 → 1, not a rolling restart.** Overlapping old/new pods
    make APIM see two websockets for one gatewayId and drop the registration: `platform_gw` shows
    INACTIVE in the Admin portal (`GET /api/am/admin/v4/gateways` → `isActive:false`) while the
    controller logs "connected" the whole time.
  - The standing rule above is not optional even for a "harmless" restart: it was skipped once here
    and the browser hit `503 cluster_not_found` on `.../insurance/agent/policies`. Diagnose fast with
    `POST http://127.0.0.1:9901/logging?router=debug` on the runtime pod (`kubectl exec … curl`) →
    the router logs `unknown cluster '<name>'` (Envoy had `cluster_http_*`, routes wanted
    `upstream_main_*`); reset with `?router=info`. **Positive-path canary that needs no token:**
    `GET https://platform.gw.demo.choreolabs.com:8443/platforminsuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay/health`
    must be `200` (the relay is the `insurance-ai-gw` deployment — no "relay" in its k8s name).
  - Step 15 (trusted browser TLS) does both of the above automatically when it restarts the gateway.

## Repo layout

- `k8_deployments/` — Helm charts/values per component: `am-all-in-one`
  (APIM AIO), `am-gateway-4.7.0`, `apk-gateway` + `apk-agent`, `k8gw`,
  `envoy-gateway`, `integration-control-plane(-2.0.0)`, `kubernetes-is-7.3.0.1`,
  `icp`, `otel-collector`, `ai-workspace-database`, `am-is-database`,
  `api-platform-helm-gateway-1.1.2` (a **vendored, pulled-once copy** of the
  AI/Platform Gateway chart source — useful for reading Go policy-engine
  internals, but has repeatedly proven stale relative to the actually
  *deployed* chart version referenced in `scripts/deployment/*-min.yaml`
  (currently `1.2.2`, pulled live from the OCI registry, not this vendored
  copy) — see `project_ai_gateway_deployment` memory for three confirmed
  docs/vendored-spec-vs-live-API mismatches this caused).
- `generic_keystores_secrets/` — keystore/truststore generation shared
  across use cases: `apim/new_keys/key_gen.sh` (APIM's `wso2carbon.jks`),
  `apim/secrets_and_configs/` (e.g. `apim-secrets.yaml`, the AIO GW's
  Moesif key), `integration/key_gen.sh` (Ballerina `keystore.p12`/
  `truststore.p12`, imports `wso2carbon.crt`) — both run by
  `scripts/deployment/01-create-secrets-and-core-dns.sh`.
- `selfhosted_github_runner/` — **not source, don't search or grep here**:
  a self-hosted GitHub Actions runner installation (~2GB, binaries +
  `_work/` build workspaces that contain full historical copies of this
  repo's own directory tree under different old paths). Every broad
  repo-wide search in this project should `--exclude-dir=selfhosted_github_runner`
  or its results balloon with irrelevant/stale duplicate matches.
- `use_cases/` — demo use cases: `insurance` (the flagship, most-worked-on
  one — AI Gateway + MCP + Ballerina agent + OBO), `apim-integration-artefacts-for-cicd-pipeline`
  (CI/CD-deployed APIs, e.g. Pharmacy/Product APIs — see recent commits),
  `azure_to_wso2_migration`, `mock_backends`, `sample_ui_apps`.
- `image_builders/` — custom Docker image build contexts (arm64 variants for
  APIM AIO/gateway/ICP, IS).
- `scripts/deployment/` — cluster-wide deployment scripts (e.g. AI Gateway
  deploy, Platform Gateway deploy) shared across use cases.
- `scripts/wso2_component_configurations/` — generic, reusable component
  config scripts (e.g. registering Asgardeo as a third-party Key Manager)
  shared across use cases rather than duplicated per use case.
- **UPDATE 2026-11-19:** the repo has a root `README.md` as its entry point. A colleague's first fresh-clone run of
  `prompt.txt` deployed A–K2, P and Q on is740 and hit 13 gaps, listed in README Step 39 and in `prompt.txt` "Known gaps on a
  fresh clone". Their fixes are NOT merged yet (TODO.md, top).
- **UPDATE 2026-11-18 — FULL SWEEP: start with `docs/DEPLOYMENT_DIAGRAMS.md`.** It has the use-case inventory
  with status, a Level 0 context diagram, and one Level 1 deployment diagram per use case. Status at that date:
  - **Running:** shared platform (APIM AIO, Platform GW with a custom image + opa-policy, AI Workspace + AI GW
    custom 1.2.1 build, API Portal, is740), insurance core, guardrail lab + ClaudeCodeProxy, durable claims
    (Temporal), B2B, verifiable credentials, Curity key manager (docker, trial license until 2026-12-04, renewed 2026-11-19).
  - **Scaled to 0:** ICP (since 2026-11-11; claims human tasks need it back), IS 7.3.0.
  - **Removed / dormant:** travel mock backend (2026-11-11; AMP evaluators still live), CI/CD pipeline,
    Azure→APK migration tooling, legacy bank demos, APK, ELK, RabbitMQ.
  - **Not from this repo:** the `integrationenab` deployment in ns `ballerina` (INTEGRATIONENABLEMENT2026).
  - **Clean install:** `prompt.txt` (repo root) → skill `insurance-clean-cluster-deployment` §-0.5 pre-flight. The
    is740 image `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` is on Docker Hub.
- **UPDATE 2026-10-06 — VERIFIABLE CREDENTIALS LIVE on is740**:
  - is740's hostname is now the **public ngrok domain** (tunnel pod `ngrok-is740`).
  - Root organization **`gov`** (simulated government) issues **Person Identity** SD-JWT credentials, with `citizenship_status`, to Heidi Wallet.
  - **`carbon.super`** verifies them:
    - presentation definition `personal-data-verification`, trusted issuer = gov PEM;
    - **Personal Wallet** login on the customer portal (no TOTP);
    - standalone verifier at `vc-verifier.demo.choreolabs.com`;
    - Gov portal at `gov-id.demo.choreolabs.com`.
  - All IS config is automated in `scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh`.
  - Known gap: users created by a wallet login (JIT) get no role, so admin-activate them via group `citizen`.
  - Guide: `docs/README_verifiable_credentials.md`; skill `verifiable-credentials`; README Step 35.
- **UPDATE 2026-10-03/04 — IS 7.4.0-SNAPSHOT (`is740.demo.choreolabs.com`), DEMO RUNS ON IT**: third IdP value
  `is740` (`switch-identity-provider.sh asgardeo|is|is740`). Release `wso2is740` (ns `iam`), DBs `*_is740` =
  copy of 7.3.0's `_720` + schema delta (`scripts/deployment/02.1-deploy-is740.sh`), same apps/users/secrets.
  **Only one IS runs at a time** (the switch scales the other to 0 + disables its APIM key manager
  `WSO2IS7`/`WSO2IS740`); 7.3.0 is currently scaled to 0. Customer portal has its own IS app
  `InsuranceCustomerPortalApp` (Google + TOTP); employee/guardrail use `InsurancePortalApp` (no Google).
  Runbook: skill `is740-deploy-and-switch`, `docs/README_is740_deployment.md`, TODO.md.
- **UPDATE 2026-09-26 (later) — THE WHOLE DEMO NOW RUNS ON IS**: `credentials.json` →
  `identityProvider.active = "is"`; one switch `scripts/wso2_component_configurations/switch-identity-provider.sh
  asgardeo|is`, shared resolver `scripts/lib/idp.sh`. AI Workspace, API Portal, UIs, agents all log in at IS.
- **UPDATE 2026-09-26 — on-prem WSO2 IS 7.3.0 IS NOW RUNNING** (`iam` ns, `https://is.demo.choreolabs.com`),
  additive next to Asgardeo: APIM key manager `WSO2IS7` (enabled), mirror of the Asgardeo org
  (`credentials.json` → `IdentityServer`), trusted by the Platform Gateway. Portals, agents and the AI
  Gateway are being moved to IS in stages. Read `use_cases/insurance/README.md` Step 32 and TODO.md
  first. The IS paragraph below is historical.
- **APK and on-prem Identity Server — chart/config present, confirmed NOT
  running, checked live 2026-09-07**: `kubectl get ns`/`get pods -A` shows
  no APK namespace or resources anywhere (despite `k8_deployments/apk-gateway`
  + `apk-agent` existing as chart source) — never deployed in this cluster's
  current incarnation, or torn down without a trace. The `iam` namespace
  (for `kubernetes-is-7.3.0.1`) exists but has **zero** pods/Deployments/
  StatefulSets in it — an empty shell, likely left over from
  `01-create-secrets-and-core-dns.sh`'s namespace creation after IS itself
  was later torn down. This lines up with everything else observed this
  session: every script across this whole repo (APIM AIO, AI Gateway,
  Platform Gateway, API Portal, all sample UI apps) authenticates against
  **Asgardeo**, not this on-prem IS — treat on-prem IS as effectively
  retired for this cluster's current setup, not a working alternative
  identity path, until proven otherwise by an actual re-deploy.
- `3rdparty_sw/` — RabbitMQ, ELK. **Neither is running live, checked
  2026-09-07** (`kubectl get pods -A` shows nothing RabbitMQ- or
  ELK/Kibana/Logstash/Elasticsearch-named). ELK specifically:
  `3rdparty_sw/elk/` has raw Helm values (`logstash-values.yaml`,
  `kibana-values.yaml`, `kibana-ingress.yaml`, `kibana-export.ndjson`) but
  **no deploy script anywhere** in `scripts/deployment/` references it, and
  no `docs/README_*.md` mentions it either. Despite "BI/ELK" appearing in
  this repo's own name, treat both as effectively unintegrated/dormant, not
  working documented pieces like everything else in this file — don't
  assume either is deployed or working without checking live first.
- `credentials.json` (repo root) — the actual live secrets/config values
  (client IDs/secrets, API keys, org names) that every script under
  `use_cases/`/`scripts/` reads at runtime. Treat as sensitive; don't paste
  its contents into any external system.

## Insurance use case — status as of 2026-09-07

The flagship demo: an `insurance_agent` Ballerina AI agent (chat + OBO/
delegated-auth flows) backed by a mock insurance backend, exposed through
classic APIM AIO, the newer AI Gateway, AND the API Platform Gateway
(`platform-gw`), with Asgardeo as the identity provider throughout.

**Working, confirmed live:**
- Mock backend (Customer/Internal/MCP APIs) deployed and reachable.
- `fullflow-ai-api` Mistral LLM provider created on the self-hosted AI
  Gateway (`onprem-ai-gw`).
- Asgardeo registered as a third-party Key Manager in APIM AIO.
- LLM proxy (`insurance-llmproxy`) and MCP proxy (`CustomerEmployeeMcpServer`)
  both created, deployed, and working on the AI Gateway. Auth here is
  resource-scoped, not Application/Subscription-based: the LLM proxy has no
  auth of its own and relies on the underlying LLM *provider*'s static
  `api-key-auth` policy; the MCP proxy is secured with `mcp-auth` (Asgardeo
  as OIDC issuer) + `mcp-authz` (per-tool OAuth scopes), in that policy
  order — see `scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`'s header
  for the full root-cause story of why order matters.
- `insurance_agent` deployed and healthy in-cluster; its own chat/OBO API
  published on both APIM AIO (`InsuranceAgentChatAPI`) and the Platform
  Gateway (`PlatformInsuranceAgentChatAPI`).
- Both sample UI portals (customer/employee) deployed and reachable.
- Asgardeo customer/employee/manager scope model fully wired (replacing an
  earlier ordinary/privilege model) — see `asgardeo-authz-model.md`.
- **API Platform Gateway (`platform-gw`) — actively used, not just
  deployed**: `PlatformInsuranceCustomerAPI`/`PlatformInsuranceInternalAPI`/
  `PlatformInsuranceAgentChatAPI` secured with gateway-native `jwt-auth` +
  `cors` policies (`scripts/02.3-deploy-apis-to-platform-gw.sh`). The
  customer portal's API calls are actually switched to route through this
  gateway (`platform.gw.demo.choreolabs.com:8443` — a real, stable cert-manager-backed
  hostname, not the raw LoadBalancer IP) instead of AIO. Verified live
  end-to-end with a real customer login, not just negative-path (401)
  checks. See `use_cases/insurance/README.md` Step 17 for the full
  incident (cert warnings → CORS 404s → a stale-xDS-cluster bug that only
  a *valid* token could surface) and what got fixed. The now-unused
  "API Platform Gateway" second-instance script (`15-deploy-api-platform-
  gateway.sh`, distinct from `platform-gw`/`05.1`) was deleted entirely —
  never deployed, superseded by giving `platform-gw` a proper hostname.

**Not yet done / open gaps** (see README's "Current status" → "Not yet
done" for the authoritative, current list — it changes faster than this
summary):
- `internalInsuranceApp`/`ExternalInsuranceApp` — classic APIM DevPortal
  subscription Applications for the backend APIs — deliberately deferred,
  not started. (This is direct evidence for the app-model answer: the
  classic Application/Subscription pattern was a considered option here
  and was explicitly *not* built, in favor of the OAuth/scope model that
  was built instead.)
- RAG ingestion into Pinecone not confirmed run (needs a real policy PDF
  not present in this repo).
- OBO browser-consent round trip: exercised live on IS (2026-09-26). The retry after consent needed a fix:
  the LLM answered from memory instead of calling the tool again. Now a one-time "authorization granted"
  note is added to the message (README Step 33). Delegated user `sub` now read from the id_token.
- Google login on IS (2026-09-26): scripted in `setup-is-identity-resources.sh` Phase 2b from credentials.json
  `google.*`; needs JIT email->username lookup + app `useMappedLocalSubject` (README Step 30).
- `PlatformInsuranceAgentChatAPI`'s OBO chat path (the customer portal's
  `oboChatApiBase`, also switched to `platform-gw` alongside the customer
  API) has only been structurally checked (auth wired, no stale-cluster
  errors seen) — not yet confirmed with a real end-to-end OBO-delegated
  token the way the customer API was.

## Answering questions about this project

Prefer reading the actual script/README content over summarizing from this
file when the user is about to act on the answer (e.g. run a script, change
a policy) — this snapshot compresses out exact IDs, flags, and ordering
that matter (e.g. the MCP proxy's `mcp-auth`-before-`mcp-authz` policy
ordering requirement, documented with its full root-cause story in
`02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`).

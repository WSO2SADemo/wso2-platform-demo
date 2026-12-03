# Deployment diagrams — all use cases

What this repo deploys, where each piece runs, and what each use case talks to.
Snapshot of 2026-11-18, built from the deploy scripts, the docs listed under each use case, and the live
cluster as it was on that date. Diagrams are Mermaid, so they render on GitHub.

- **Level 0** — one context view: who uses the demo, the local cluster as one box, and every external service.
- **Level 1** — one deployment view per use case: Kubernetes namespaces, workloads, hostnames/ports and the
  calls between them.

Everything runs on **one Colima VM (k3s) on a Mac**. All `*.demo.choreolabs.com` hostnames resolve to `127.0.0.1` on the
Mac ([`scripts/deployment/etc-hosts.wso2-demo`](../scripts/deployment/etc-hosts.wso2-demo)) and to in-cluster
Services inside the cluster (CoreDNS, `scripts/deployment/coredns-custom.yaml`).

---

## Use-case inventory

> **2026-11-24: industry packs.** Rows 1–3 and 5 are now one *pack* among three — `insurance`, `energy`
> (Solara Energía), `tax` (Civica Tax Agency) — and only one is deployed at a time
> (`scripts/usecase/switch-usecase.sh <id>`, see [`scripts/usecase/README.md`](../scripts/usecase/README.md)).
> **Active: tax** (since 2026-11-23): the diagrams below show insurance names; tax has the same shape with
> `tax-*` hosts, `PlatformTax*` APIs and `tax_refund_workflow` (ICP TaxOfficer → RevenueFinance). Per-pack agent
> diagram: `use_cases/<id>/docs/architecture-agents.png`. Status cells below are from 2026-11-18.

| # | Use case | Status (2026-11-18) | Main doc |
|---|---|---|---|
| 0 | **Shared platform** — APIM All-in-One, Platform Gateway, AI Workspace + AI Gateway, API Portal, IS 7.4.0 (only IdP since 2026-11-19), ICP, Temporal, databases | Running (ICP scaled to 0 since 2026-11-11) | [`README_apim_deployment_with_selfhosted_gw.md`](README_apim_deployment_with_selfhosted_gw.md), [`README_ai-platform-deployment.md`](README_ai-platform-deployment.md), [`README_api-platform-deployment.md`](README_api-platform-deployment.md) |
| 1 | **Insurance — core**: customer/employee portals, 2 AI agents (chat + OBO + RAG), APIs on 2 gateways, MCP | Running | [`use_cases/insurance/README.md`](../use_cases/insurance/README.md), [`CLEAN_CLUSTER_DEPLOYMENT.md`](../use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md) |
| 2 | **Insurance — AI Gateway guardrail lab** (policy catalogue UI) + Claude Code through the gateway | Running | README Steps 19–22, 36, 38 |
| 3 | **Insurance — durable claims** (Temporal workflows + ICP human tasks + claims AI agent) | Workflow running; human tasks need ICP scaled back up | [`insurance_claims_workflow/README.md`](../use_cases/insurance/integration/insurance_claims_workflow/README.md) |
| 4 | **Verifiable credentials** — gov-issued ID in the Heidi wallet, wallet login + verification (is740) | Running | [`README_verifiable_credentials.md`](README_verifiable_credentials.md) |
| 5 | **B2B partner organizations** — org-specific login pages (Best Car Mart, Acme Logistics) | Running | [`use_cases/b2busecase/README.md`](../use_cases/b2busecase/README.md) |
| 6 | **Curity add-on** (`features/curity/`): extra key manager for the Platform Gateway with per-pack employee-portal "Login via Curity" (`features/curity/portal-login`), and APIM key manager connector (DCR, introspection of opaque tokens, backend JWT) | Platform GW: running; portal login enabled for insurance + energy (2026-11-25). APIM KM: `features/curity/apim-km/enable.sh` (enabled 2026-11-23). Docker container, trial licence until 2026-12-04 | [`features/curity/README.md`](../features/curity/README.md), [`apim-km/README.md`](../features/curity/apim-km/README.md) |
| 1b | **Energy / Tax packs** — same building blocks as insurance, rebranded; each with an Agent Manager Cloud Python agent (`amp-python-agents/<id>`) and a Devant MCP server (`iPaaSMocks/<id>mcp`) | tax: Running (2026-11-23); energy: not deployed | [`use_cases/tax/README.md`](../use_cases/tax/README.md), [`use_cases/energy/README.md`](../use_cases/energy/README.md), [`INDUSTRY_USECASE_PLAYBOOK.md`](INDUSTRY_USECASE_PLAYBOOK.md) |
| 7 | **Travel** — Agent Manager evaluators for externally hosted travel agents | Evaluators live on self-hosted AMP; mock backend removed from the cluster 2026-11-11 | [`use_cases/travel/README.md`](../use_cases/travel/README.md) |
| 8 | **CI/CD pipeline** — APIs + Ballerina integrations deployed by GitHub Actions (self-hosted runner) | Dormant (artefacts + one workflow kept) | `use_cases/apim-integration-artefacts-for-cicd-pipeline/`, `.github/workflows/` |
| 9 | **Azure APIM → WSO2/APK migration** — apictl export/modify/import script | Tooling only, nothing deployed | `use_cases/azure_to_wso2_migration/migrate-api.sh` |
| — | Legacy: bank/customer portals + mock backends, APK, ELK, RabbitMQ | Not running | `use_cases/sample_ui_apps/`, `use_cases/mock_backends/`, `3rdparty_sw/` |

---

## Level 0 — context (all use cases)

```mermaid
flowchart LR
  subgraph People
    CUST["Customer<br/>(sam@gmail.com)"]
    EMP["Employee / Manager<br/>(emp@ / manager@insu.demo.choreolabs.com)"]
    PART["Partner-org user<br/>(Best Car Mart, Acme)"]
    CIT["Citizen with<br/>Heidi wallet (phone)"]
    DEV["Presenter / developer<br/>(browser, VS Code + Claude Code)"]
  end

  subgraph MAC["Mac — Colima VM (k3s), all *.demo.choreolabs.com → 127.0.0.1"]
    PLAT["WSO2 demo platform<br/>APIM AIO · Platform GW · AI Workspace + AI GW<br/>API Portal · IS 7.4.0 · ICP · Temporal<br/>Ballerina integrations · React portals · MySQL / Postgres"]
    CUR["Curity IdSvr<br/>(docker, :8444)"]
  end

  subgraph SaaS["External services"]
    OAI["OpenAI<br/>(gpt-4o-mini, embeddings)"]
    ANT["Anthropic<br/>(Claude Code proxy)"]
    PC["Pinecone<br/>(policy RAG index)"]
    MOE["Moesif<br/>(API + LLM analytics)"]
    AMP["WSO2 Agent Manager SaaS<br/>(OTEL traces)"]
    AMPS["Self-hosted AMP on Azure<br/>(evaluators)"]
    NG["ngrok edge<br/>(public is740 hostname)"]
    GOO["Google OAuth<br/>(social login)"]
    MT["Mailtrap SMTP<br/>(IS mail)"]
    HUB["Docker Hub · GitHub<br/>(images, repo, Actions)"]
  end

  CUST --> PLAT
  EMP --> PLAT
  PART --> PLAT
  DEV --> PLAT
  CIT -- "OID4VCI / OID4VP" --> NG --> PLAT
  EMP -. "employee portal login (Curity mode)" .-> CUR
  PLAT --> OAI
  PLAT --> ANT
  PLAT --> PC
  PLAT --> MOE
  PLAT --> AMP
  AMPS -. "evaluates traces" .-> AMP
  PLAT --> GOO
  PLAT --> MT
  PLAT --> CUR
  HUB --> PLAT
```

---

## Level 1 — 0. Shared platform (what every use case sits on)

```mermaid
flowchart LR
  B["Mac browser / curl<br/>*.demo.choreolabs.com → 127.0.0.1"]

  subgraph K3S["Colima k3s"]
    ING["ingress-nginx :443<br/>(mkcert TLS)"]

    subgraph CP["Control planes and UIs (behind ingress)"]
      AIO["ns apim-aio<br/>APIM 4.7.0 All-in-One<br/>aio.demo.choreolabs.com<br/>Publisher · DevPortal · Synapse GW"]
      AIWS["ns ai-workspace<br/>AI Workspace UI + Platform API<br/>aiworkspace.demo.choreolabs.com"]
      AP["ns api-portal<br/>API Portal & MCP Hub<br/>apiportal.demo.choreolabs.com"]
      ICP["ns icp<br/>ICP 2.1.0 · icp.demo.choreolabs.com<br/>(scaled to 0)"]
    end

    subgraph IDN["ns iam — identity"]
      IS74["IS 7.4.0-SNAPSHOT (is740)<br/>&lt;ngrok domain&gt;"]
      NGP["ngrok-is740 tunnel pod"]
    end

    subgraph DP["Gateways (LoadBalancer)"]
      PGW["ns selfhosted-gw<br/>Platform GW controller + runtime<br/>platform.gw.demo.choreolabs.com:8443"]
      AIG["ns ai-gw<br/>AI GW controller + runtime + Redis<br/>ai.gw.demo.choreolabs.com:18443 / :18080"]
    end

    subgraph DATA["State"]
      MY["ns databases: wso2-mysql<br/>APIM · IS · ICP · Temporal · claims"]
      PG["ns databases: ai-workspace-postgres<br/>AI Workspace · API Portal"]
      TMP["ns temporal: Temporal :7233"]
    end
  end

  CUR["Curity (docker)<br/>curity.demo.choreolabs.com:8444"]
  NGE["ngrok edge"]

  B --> ING --> CP
  ING --> IS74
  B --> PGW
  B --> AIG
  B --> CUR
  NGE --> NGP --> IS74
  PGW -- "registers with" --> AIO
  AIG -- "registers with" --> AIWS
  AP --> AIWS
  AIO & IS74 & ICP & TMP --> MY
  AIWS & AP --> PG
```
Notes
- **Token trust:** APIM (key managers Resident, WSO2IS740), the Platform GW (`jwt-auth` key managers:
  WSO2IS740, Curity) and the AI GW (`mcp-auth` issuers: WSO2IS740) validate tokens from IS 7.4.0 / Curity
  via JWKS. Not drawn, to keep the picture readable.
- **cert-manager** (ns `cert-manager`) issues the gateways' runtime certs; browser TLS is mkcert (step 15).
- **Identity:** IS 7.4.0 (is740) is the only identity provider since 2026-11-19; Asgardeo and IS 7.3.0
  (and `switch-identity-provider.sh`) were removed. All identity resources come from
  `scripts/wso2_component_configurations/setup-is-identity-resources.sh`.
- **Gateways are config-pushed (xDS):** after any gateway restart run
  `scripts/deployment/fix-platform-gw-after-restart.sh` (Platform GW) / re-run `02.2` (AI GW).
- Deploy order and scripts: `CLEAN_CLUSTER_DEPLOYMENT.md` Phases A–D, C2, C3.

---

## Level 1 — 1. Insurance core (portals, agents, APIs, MCP, RAG, OBO)

```mermaid
flowchart LR
  subgraph UI["ns sample-ui-apps"]
    CPO["Customer portal<br/>insurance-customer.demo.choreolabs.com"]
    EPO["Employee portal<br/>insurance-employee.demo.choreolabs.com"]
  end

  subgraph GW["API gateways"]
    PGW["Platform GW :8443<br/>Customer · Internal · AgentChat<br/>InternalAgentChat · Claims · AiGwRelay<br/>GuardrailChat APIs (jwt-auth + cors)"]
    AIO["APIM AIO (classic path)<br/>InsuranceCustomer · Internal<br/>AgentChat · RAG APIs"]
  end

  subgraph BAL["ns ballerina (Ballerina 2201.14.1)"]
    subgraph AG["AI agents"]
      CA["customer-agent :9090<br/>chat + OBO"]
      IA["internal-agent :9090<br/>chat + OBO + RAG"]
    end
    RL["insurance-ai-gw relay :9090"]
    BE["insurance-backend<br/>:8082 Customer · :8083 Agent<br/>:8084 MCP server"]
  end

  AIG["AI GW :18443<br/>LLM proxies (customer, internal)<br/>MCP proxy (mcp-auth + mcp-authz)"]

  subgraph EXT["External"]
    IDP["IS 7.4.0 (is740)"]
    OAI["OpenAI"]
    PC["Pinecone"]
    AMP["Agent Manager SaaS"]
    MOE["Moesif"]
  end

  UI -- "login: PKCE + TOTP / Google / wallet" --> IDP
  UI -- "Bearer token" --> PGW
  EPO -. "classic path" .-> AIO
  PGW --> AG
  PGW --> RL
  PGW --> BE
  AIO --> AG
  AIO --> BE
  AG -- "LLM calls + MCP tools" --> AIG
  AIG -- "MCP" --> BE
  AIG -- "chat + embeddings" --> OAI
  AG -- "RAG lookup" --> PC
  AG -- "agent token, OBO exchange" --> IDP
  AG -. "OTEL traces" .-> AMP
  GW -. "analytics" .-> MOE
  AIG -. "analytics + cost" .-> MOE
```
Scope model: customer `user_action`, employee `list_policies`, manager `update_policy`, agent
`insurance_agent_ops` / `insurance_agent_list_policies` (`use_cases/insurance/scripts/asgardeo-authz-model.md`).
Deploy: Phases E–I, K2.

---

## Level 1 — 2. AI Gateway guardrail lab + Claude Code

```mermaid
flowchart LR
  GUI["Guardrail UI<br/>insurance-guardrail.demo.choreolabs.com"]
  VS["VS Code + Claude Code<br/>(claude-code-demo folder)"]
  PGW["Platform GW<br/>PlatformInsuranceGuardrailChatAPI<br/>PlatformInsuranceAiGwRelayAPI"]
  GA["insurance-ai-gu<br/>(guardrailed agent, passthrough)"]
  RL["insurance-ai-gw relay<br/>POST /lab/{name}"]
  subgraph AIG["AI GW onprem-ai-gw (project insurance)"]
    P1["InsuranceGuardrailProxy<br/>template · PII mask · semantic cache · decorator<br/>length · URL · spend limit · llm-cost"]
    P2["Proxy2: semantic-prompt-guard<br/>+ token rate limit"]
    P3["Proxy3: prompt-compressor"]
    P4["Proxy4: model weighted round robin"]
    CC["ClaudeCodeProxy<br/>rate limit · regex · decorator"]
  end
  RED["Redis (semantic cache)"]
  OAI["OpenAI"]
  ANT["Anthropic"]
  MOE["Moesif (cost per GenAI app)"]

  GUI --> PGW
  PGW --> GA --> P1
  PGW --> RL
  RL -- "compression" --> P3
  RL -- "rollout" --> P4
  RL --> P2
  P1 --> RED
  P1 & P2 & P3 & P4 --> OAI
  VS -- "http :18080, X-API-Key" --> CC --> ANT
  AIG -. "analytics + x-llm-cost" .-> MOE
```

Deploy: Phases J, K, K2, R. Smoke test: `scripts/tools/ai-gw-smoke-test.sh`.

---

## Level 1 — 3. Durable insurance claims (Temporal + ICP)

```mermaid
flowchart LR
  CP["Customer portal<br/>Claims (Standard) / Claims (Agent)"]
  PGW["Platform GW<br/>PlatformInsuranceClaimsAPI"]
  subgraph BAL["ns ballerina"]
    CW["insurance-claim :9090<br/>workflow + claimsAgent<br/>ICP runtime bridge"]
  end
  TMP["Temporal<br/>(workflow ID = claim ID)"]
  MY["wso2-mysql<br/>insurance_claims projection"]
  ICP["ICP 2.1.0 task inbox<br/>ClaimsAdjuster / ClaimsFinance"]
  IS74["IS 7.4.0 (ICP SSO)"]
  AIG["AI GW<br/>insurance-claims-agent-llmproxy"]
  OAI["OpenAI"]
  ADJ["Adjuster / Finance<br/>(emp@ / manager@)"]

  CP --> PGW --> CW
  CW -- "runWithId / sendData" --> TMP
  CW -- "activities write status" --> MY
  CW -- "heartbeat; gets queued commands" --> ICP
  ADJ -- "SSO" --> IS74
  ADJ --> ICP
  CW -- "agent steps" --> AIG --> OAI
```

ICP never calls the pod: the runtime bridge heartbeats and executes the commands ICP returns. Deploy: Phase Q.
Keep the Mac awake during demos (`caffeinate -d`); a sleeping Mac freezes durable timers.

---

## Level 1 — 4. Verifiable credentials (is740 + phone wallet)

```mermaid
flowchart LR
  PH["Phone: Heidi wallet"]
  NGE["ngrok edge<br/>&lt;ngrok domain&gt;"]
  subgraph K3S["Colima k3s"]
    NGP["ngrok-is740 pod"]
    subgraph IS["IS 7.4.0 (is740)"]
      GOV["root org gov<br/>OID4VCI issuer<br/>Person Identity (SD-JWT)"]
      SUP["carbon.super<br/>OID4VP verifier<br/>'Personal Wallet' login"]
    end
    GP["Gov ID portal<br/>gov-id.demo.choreolabs.com"]
    VP["VC verifier portal<br/>vc-verifier.demo.choreolabs.com"]
    CP["Customer portal"]
  end
  CIT["Citizen (browser)"]

  CIT --> GP -- "credential offer QR" --> PH
  PH -- "OID4VCI" --> NGE --> NGP --> GOV
  CIT --> CP -- "Sign in with Personal Wallet" --> SUP
  PH -- "OID4VP presentation" --> NGE
  NGP --> SUP
  VP -- "M2M request" --> SUP
```

All IS config: `setup-is-verifiable-credentials.sh`. Deploy: Phases C3 + P. Wallet-created users need admin
activation (group `citizen`).

---

## Level 1 — 5. B2B partner organizations

```mermaid
flowchart LR
  PU["Partner user<br/>(alice@bestcarmart.demo.choreolabs.com …)"]
  LA["B2B landing app<br/>insurance-b2b.demo.choreolabs.com"]
  IDP["IS 7.4.0<br/>root org + child orgs<br/>Best Car Mart · Acme Logistics<br/>InsuranceB2BPortalApp (PKCE)"]
  PROV["setup-is-identity-resources.sh<br/>(Phase 5, InsuranceB2BProvisioner M2M)"]
  PU --> LA -- "authorize?fidp=OrganizationSSO&orgId=…" --> IDP
  IDP -- "org-branded login → code" --> LA
  PROV -- "orgs, users, sharing, branding" --> IDP
```

The landing app only shows the org user's token; partner access to the insurance APIs is open work.
Deploy: Phase N.

---

## Level 1 — 6. Curity as a Platform Gateway key manager

```mermaid
flowchart LR
  EP["Employee portal<br/>(Curity login mode)"]
  CUR["Curity IdSvr 11.6.0<br/>docker on the Colima VM<br/>curity.demo.choreolabs.com:8444"]
  PGW["Platform GW<br/>4th key manager 'Curity'"]
  BE["&lt;pack&gt;-backend<br/>Platform&lt;Pack&gt;InternalAPI"]
  EP -- "code + PKCE" --> CUR
  EP -- "Bearer (Curity JWT)" --> PGW -- "JWKS" --> CUR
  PGW --> BE
```

Not Kubernetes: a plain `docker run` container; CoreDNS maps `curity.demo.choreolabs.com` to the node IP.
Per pack: `features/curity/portal-login/enable.sh <pack>` creates the pack's Curity client, scopes, CORS and role→scope
rules; the portal button is compiled in only when enabled (`VITE_CURITY_ENABLED`, written by the pack's 06 script from
`credentials.json` `Curity.portalLogin.enabled`). Enabled: insurance, energy.

### 6b. Curity as an APIM key manager (add-on `features/curity/apim-km`)

```mermaid
flowchart LR
  DP["APIM Dev Portal<br/>Generate Keys"]
  APIM["APIM AIO<br/>key manager 'Curity'<br/>(custom connector jar)"]
  CUR["Curity IdSvr<br/>curity.demo.choreolabs.com:8444"]
  APP["Client app"]
  BE["Backend API"]
  DP --> APIM -- "DCR / RFC 7592 (apim-km-client)" --> CUR
  APP -- "token (client credentials)" --> CUR
  APP -- "Bearer (opaque or JWT)" --> APIM
  APIM -- "introspection (opaque) / JWKS (JWT)" --> CUR
  APIM -- "X-JWT-Assertion (backend JWT)" --> BE
```

Enable/disable/test: `features/curity/apim-km/{enable,disable,test}.sh`; see its README for what it changes.

---

## Level 1 — 7. Travel (Agent Manager evaluators)

```mermaid
flowchart LR
  TA["travel-planner-agent<br/>travel-policy-agent<br/>(externally hosted, other repo)"]
  AMP["WSO2 Agent Manager SaaS"]
  AMPS["Self-hosted AMP on Azure<br/>(evaluation monitors)"]
  OAI["OpenAI (LLM judge)"]
  S01["use_cases/travel/scripts/01-…sh<br/>(amctl api)"]
  MTB["mock_travel_backend + MCP :8094<br/>+ cloudflared Quick Tunnel<br/>(removed from cluster 2026-11-11)"]
  TA -. "traces" .-> AMPS
  S01 -- "LLM provider + monitors" --> AMPS
  AMPS --> OAI
  MTB -. "public MCP URL (rotating)" .-> AMP
```

---

## Level 1 — 8. CI/CD pipeline (dormant)

```mermaid
flowchart LR
  GH["GitHub repo<br/>.github/workflows/pharmacy_api.yml"]
  RUN["Self-hosted GitHub runner<br/>(on the Mac)"]
  APICTL["apictl 4.6.0"]
  BAL["bal build --cloud=k8s"]
  AIO["APIM AIO"]
  K8S["ns ballerina"]
  GH --> RUN
  RUN --> APICTL -- "import / deploy API" --> AIO
  RUN --> BAL -- "image + manifests" --> K8S
```

Artefacts: `use_cases/apim-integration-artefacts-for-cicd-pipeline/` (Pharmacy, Product, OAS, Orchestration APIs;
content-based routing, store-and-forward, parallel orchestration, Salesforce/ServiceNow agent, Kafka/FTP
integrations). Older workflows are in `.github/workflows_old/`.

---

## Level 1 — 9. Azure APIM → WSO2 / APK migration (tooling only)

```mermaid
flowchart LR
  OP["Operator"] --> SCR["migrate-api.sh"]
  SCR -- "apictl export (JSON)" --> SRC["Source APIM environment"]
  SCR -- "set gatewayVendor / gatewayType,<br/>deployment_environments.yaml" --> PKG["Modified API folder"]
  PKG -- "apictl import --update" --> DST["Target APIM / APK environment"]
```

# insurance_claims_workflow — durable insurance claims (Standard workflow + AI agent)

One Ballerina integration (WSO2 Integrator 5.1, `ballerina/workflow` 1.0.1, Ballerina 2201.14.1) that
runs insurance claims as **durable workflows on Temporal**, with the human decisions taken in the
**ICP 2.1.0 task inbox**. It has two flows behind one service:

| Flow | Code | Who decides the steps | Customer portal section |
|---|---|---|---|
| **Standard** | `processClaim` in `functions.bal` | Fixed code (rules) | ⏳ Claims (Standard) |
| **Agent** | `claimsAgent` in `agent.bal` (durable AI agent) | An LLM (gpt-4o-mini via the AI Gateway), within rules and code safeguards | 🤖 Claims (Agent) |

Every completed step is recorded in Temporal, so a pod restart, a crash or a wait of days never loses a claim.

- [Where everything runs](#where-everything-runs)
- [APIs](#apis)
- [Standard flow](#standard-flow)
- [How the UI and ICP reach a running workflow](#how-the-ui-and-icp-reach-a-running-workflow)
- [Agent flow](#agent-flow)
- [Human tasks: who raises them, who decides](#human-tasks-who-raises-them-who-decides)
- [Files, config, deploy](#files-config-deploy)
- [Gotchas learned the hard way](#gotchas-learned-the-hard-way)

---

## Where everything runs

```mermaid
flowchart LR
    subgraph Users
        C["👤 Customer<br/>(browser)"]
        E["👤 Employee<br/>emp@ / manager@"]
    end
    subgraph ns_ui["ns: sample-ui-apps"]
        P["Customer Portal<br/>insurance-customer.demo.choreolabs.com"]
    end
    subgraph ns_iam["ns: iam"]
        IS["WSO2 IS 7.4 (is740)<br/>ngrok host · OIDC / JWT"]
    end
    subgraph ns_gw["ns: selfhosted-gw"]
        GW["Platform Gateway :8443<br/>PlatformInsuranceClaimsAPI 1.0.0<br/>jwt-auth · cors"]
    end
    subgraph ns_bal["ns: ballerina"]
        WF["insurance_claims_workflow<br/>svc insurance-claim:9090<br/>API + workflow worker + agent"]
        BE["Mock insurance backend<br/>insurance-backend-svc:8082"]
    end
    subgraph ns_aigw["ns: ai-gw"]
        AIGW["AI Gateway<br/>insurance-claims-agent-llmproxy → OpenAI"]
    end
    subgraph ns_tmp["ns: temporal"]
        T["Temporal server<br/>temporal-frontend:7233<br/>queue INSURANCE_CLAIMS_TASK_QUEUE"]
    end
    subgraph ns_icp["ns: icp"]
        ICP["ICP 2.1.0<br/>icp.demo.choreolabs.com · runtime svc :9445"]
    end
    subgraph ns_db["ns: databases (wso2-mysql)"]
        DB1[("insurance_claims<br/>claims · claim_events · claim_documents · claim_messages")]
        DB2[("temporal + temporal_visibility")]
    end

    C -- "login (OIDC)" --> IS
    C --> P
    P -- "REST + Bearer JWT" --> GW
    GW -. "validate JWT (JWKS)" .-> IS
    GW -- "x-forwarded-authorization" --> WF
    WF -- "userinfo → username" --> IS
    WF -- "start runs / send data<br/>worker polls tasks (gRPC)" --> T
    T -- "event history" --> DB2
    WF -- "activity: policy lookup" --> BE
    WF -- "activities: status, timeline, docs" --> DB1
    WF -- "agent LLM calls" --> AIGW
    WF -- "ICP runtime bridge<br/>heartbeats + command tunnel" --> ICP
    E -- "SSO login" --> ICP
    ICP -. "OIDC: IS groups → ICP roles" .-> IS
    E -- "Human Tasks inbox" --> ICP
```

- **Two separate stores in one MySQL server.** `insurance_claims` is the portal's view of each claim, written
  only by the workflow's activities. `temporal` / `temporal_visibility` are Temporal's own execution history.
- **The integration pod has two roles.** It is the *API/client* (starts runs, sends data) and the *worker*
  that executes the workflow and agent steps when Temporal hands them out.
- **ICP never talks to Temporal or into the pod.** See [the tunnel](#icp-the-heartbeat-command-tunnel).

## APIs

All customer calls go to `https://platform.gw.demo.choreolabs.com:8443/platforminsuranceclaimsapi/1.0.0/insurance_claims`
with the customer's is740 access token. The gateway validates it (`jwt-auth`) and forwards it as
`x-forwarded-authorization`; the service resolves the username with is740 `/oauth2/userinfo`.

| Method + path | Flow | Effect |
|---|---|---|
| `GET /health` (public) | – | Liveness |
| `POST /claims/standard` `{claimType, amount, description}` | Standard | Inserts the claim, `workflow:runWithId(processClaim, claimId, …)` |
| `POST /claims/ai` `{claimType, amount, description}` | Agent | Inserts the claim, `claimsAgent.runWithId(claimId, query, input)` |
| `GET /claims` | both | The caller's claims (from MySQL) |
| `GET /claims/{claimId}` | both | Claim + timeline + documents + chat (from MySQL; owner only) |
| `POST /claims/{claimId}/documents` `{fileName, contentType, note, content(base64)}` | both | Only in `NEEDS_DOCUMENTS`: Standard → data event `documents`; Agent → stores the file, sends a text summary to `awaitSupportingDocument` |
| `POST /claims/{claimId}/messages` `{message}` | Agent | Chat turn to the agent (202; the answer appears via `notifyCustomer`) |

Internal only (not behind any Service; `kubectl port-forward` for tests): the Workflow Management REST API
on port 8234, API-key protected (`credentials.json` → `insuranceClaimsWorkflow.managementApiKey`).

## Standard flow

| # | Step | Kind | Status written |
|---|---|---|---|
| 1 | `validatePolicy` → `POST insurance-backend-svc:8082/insurance/customer/policy` | activity (retried) | `POLICY_VALIDATED` / `REJECTED` |
| 2 | `assessClaim` (≤ `autoApproveLimit` $1,000 → auto) | activity | `AWAITING_PAYOUT` or `PENDING_REVIEW` |
| 3 | **ReviewClaim**: APPROVE / REJECT / NEED_DOCUMENTS | human task, `ClaimsAdjuster`, 24 h | → `NEEDS_DOCUMENTS` / `REJECTED` |
| 4 | wait for `documents` (portal upload) | data event, 30 min | → `PENDING_DOCUMENT_REVIEW` / `EXPIRED` |
| 5 | `storeDocument` | activity | |
| 6 | **ReviewClaimDocuments**: APPROVE_CLAIM / REJECT_CLAIM | human task, `ClaimsAdjuster` | `AWAITING_PAYOUT` / `REJECTED` |
| 7 | **ReleasePayout**: release true/false | human task, `ClaimsFinance`, **30 min** (`payoutTimeoutMinutes`) | false → `REJECTED`, timeout → `EXPIRED` |
| 8 | `processPayout` (mock, `PAY-<id>`) | activity | **`PAID`** |

```mermaid
sequenceDiagram
    autonumber
    actor Cust as Customer
    participant Portal as Customer Portal
    participant GW as Platform Gateway
    participant Svc as Claims service
    participant IS as is740
    participant DB as MySQL insurance_claims
    participant Tmp as Temporal
    participant WF as processClaim (worker)
    participant BE as Insurance backend
    participant ICP as ICP 2.1.0
    actor Adj as Adjuster
    actor Fin as Finance

    Cust->>Portal: Submit claim ($4,500)
    Portal->>GW: POST /claims/standard (Bearer JWT)
    GW->>Svc: forward (x-forwarded-authorization)
    Svc->>IS: userinfo → username
    Svc->>DB: INSERT claim (SUBMITTED)
    Svc->>Tmp: runWithId(processClaim, claimId)
    Tmp->>WF: workflow task
    WF->>BE: validatePolicy
    WF->>DB: recordStatus PENDING_REVIEW
    WF->>Tmp: awaitHumanTask ReviewClaim [ClaimsAdjuster]
    loop every 4 s
        Portal->>Svc: GET /claims/{id} (via GW) → MySQL
    end
    Adj->>ICP: Complete: NEED_DOCUMENTS
    ICP->>WF: decision (heartbeat tunnel)
    WF->>DB: recordStatus NEEDS_DOCUMENTS
    Cust->>Portal: Upload invoice
    Portal->>Svc: POST /claims/{id}/documents (via GW)
    Svc->>Tmp: sendData(processClaim, id, "documents")
    Tmp->>WF: resume with the document
    WF->>Tmp: awaitHumanTask ReviewClaimDocuments
    Adj->>ICP: Complete: APPROVE_CLAIM
    WF->>Tmp: awaitHumanTask ReleasePayout [ClaimsFinance] (30 min)
    alt released in time
        Fin->>ICP: Complete: release = true
        WF->>DB: processPayout → PAID
    else no decision
        Tmp-->>WF: HumanTaskTimeoutError → EXPIRED
    end
```

## How the UI and ICP reach a running workflow

### The claim ID is the workflow ID
`runWithId(processClaim, claimId, …)` makes Temporal's **workflow ID = the claim ID**, which is also the primary key
of the `claims` row. The UI only ever holds the claim ID:

- **Reading status** (`GET /claims/{id}`) reads the MySQL projection. It never touches Temporal.
- **Acting** (`POST …/documents`, `…/messages`) → `workflow:sendData(processClaim, claimId, "documents", doc)` (or
  `claimsAgent.sendData(…)`). The pod's Temporal client sends a signal/update over gRPC; Temporal routes it **by
  workflow ID** to the open run, stores it in history, then hands a workflow task to the worker, which resumes at
  the waiting step.
- **Knowing the next step:** the workflow publishes it as the claim **status** (via `recordStatus` /
  `notifyCustomer`). The portal polls every 4 s and maps status → UI (`NEEDS_DOCUMENTS` → upload box,
  `AWAITING_PAYOUT` → countdown, `PAID`/`REJECTED`/`EXPIRED` → done).

### ICP: the heartbeat command tunnel
ICP **never connects into the integration** (its Service only exposes 9090). The ICP runtime bridge in the pod
dials ICP on every heartbeat (~10 s); ICP returns queued commands in the heartbeat **response**
(ICP 2.1.0, `docs/workflow-command-tunnel.md`):

```mermaid
sequenceDiagram
    autonumber
    actor Fin as Finance
    participant ICP as ICP server
    participant ICPDB as ICP DB (outbox)
    participant POD as insurance-claim pod (bridge + runtime + worker)
    participant T as Temporal
    Fin->>ICP: Complete task ReleasePayout {release: true}
    ICP->>ICPDB: queue command → 202 {operationId}
    POD->>ICP: POST /icp/heartbeat (outbound, :9445)
    ICP-->>POD: response carries the command
    POD->>T: complete child workflow humantask-processClaim.ReleasePayout (gRPC)
    T-->>POD: workflow task → processClaim resumes → processPayout → PAID
    POD->>ICP: POST /icp/commandResult
```

A human task is **not a service**: `ctx->awaitHumanTask(...)` starts a durable **child workflow**
(`humantask-processClaim.<Task>`, `parentWorkflowId` = claim ID); completing it = delivering the decision to
that child. ICP views (runs, task lists) are fetched over the same tunnel and cached (~15 s), so ICP can look
slightly stale.

## Agent flow

`claimsAgent` is itself a durable workflow (`workflow-claimsAgent`, workflow ID = claim ID) running the module's
loop: **ask the model → run the tools it picks → repeat**. Each `llmChat` call and each tool call is a recorded step.

```mermaid
flowchart TD
    S([POST /claims/ai → claimsAgent.runWithId]) --> L["llmChat (activity) → AI Gateway → OpenAI"]
    L --> D{tools requested?}
    D -- "no: turn ends" --> W["⏸ wait for next chat (eventTimeout 30 min)"]
    W --> L
    D -- yes --> K{tool kind}
    K -- "activity: validatePolicy / notifyCustomer" --> A[result]
    K -- "event: awaitEvent_awaitSupportingDocument" --> E["⏸ wait for portal upload"]
    K -- "human task: AdjusterReview" --> HT["⏸ ICP task (ClaimsAdjuster)"]
    K -- "gated activity: payClaim" --> R["⏸ ICP review (ClaimsFinance) → payClaim runs"]
    K -- endConversation --> END([run COMPLETED])
    A --> L
    E --> L
    HT --> L
    R --> L
```

**Stages the agent is told to follow** (plain-language instructions in `agent.bal`):
1. `notifyCustomer` ASSESSING → `validatePolicy` (invalid → REJECTED).
2. If `missingDetails` (computed in code: provider, date) → ask one question (NEEDS_INFO), **stop and wait** for the chat reply.
3. Ask for the invoice (NEEDS_DOCUMENTS) → wait on `awaitEvent_awaitSupportingDocument`. Check it: the amount via the
   computed `AMOUNT CHECK` line; only a *different* provider/treatment is a mismatch. First mismatch → ask once more;
   second → escalate.
4. Escalate (`AdjusterReview`) if over the limit (`withinAutoApproveLimit`, computed in code), mismatch, or unusual.
5. AWAITING_PAYOUT → `payClaim` (Finance review, 30 min) → PAID / REJECTED / EXPIRED → `endConversation`.

**While paused** (document, adjuster, Finance), nothing runs and no LLM calls are made; the run's history sits in
Temporal. On resume, earlier model outputs are replayed from history; only the next decision is a new LLM call.
Chat messages sent while paused are merged in as side turns.

**The customer only sees `notifyCustomer` output.** The agent's plain-text replies are not readable back:
`getDataResult` / `waitForDataResult` don't return them in `ballerina/workflow` 1.0.1. So chat is
fire-and-forget (202), and answers appear in the conversation as `notifyCustomer` events.

**Code safeguards** (the model picks the path; these always hold):
- `withinAutoApproveLimit`, `missingDetails` and the document `AMOUNT CHECK` are computed in code and given as facts.
- `payClaim` **refuses** unless a document is stored *and* the policy is valid for the amount (`validatePolicyNow`),
  and its refusal tells the model what to do next. It also needs the Finance approval (`approvalPolicy`).
- `sendToAgent` self-heals: if the model ended its run early while the claim isn't finished, the next message or
  document starts a **new run under the same claim ID**, carrying the description plus the chat answers.

## Human tasks: who raises them, who decides

| Task | Raised by | Trigger | Decided by (ICP role) | Form |
|---|---|---|---|---|
| `processClaim.ReviewClaim` | **Code** (`ctx->awaitHumanTask`) | amount > limit | `ClaimsAdjuster` | action APPROVE / REJECT / NEED_DOCUMENTS + comment |
| `processClaim.ReviewClaimDocuments` | Code | after the document upload | `ClaimsAdjuster` | APPROVE_CLAIM / REJECT_CLAIM |
| `processClaim.ReleasePayout` | Code | before paying (30 min) | `ClaimsFinance` | release true/false |
| `claimsAgent.AdjusterReview` | **The model** (tool call) | its escalation rules | `ClaimsAdjuster` | approve true/false + comment |
| `claimsAgent.payClaim` review | **Code-declared gate** | whenever the model calls `payClaim` | `ClaimsFinance` | Proceed / Reject |

For the agent's task, **when** to raise it and the **task input** (its summary) come from the model. The **role,
title, timeout and form** are fixed in code (`humanTasks` / `approvalPolicy` in `agent.bal`). Each task has its own
ID and `parentWorkflowId` = claim ID; that link is how ICP shows the claim and wakes the right run.

ICP roles come from is740 groups via SSO: `insu_employee` → **ClaimsAdjuster** (emp@, manager@),
`insu_manager` → **ClaimsFinance** (manager@). Task visibility is an **exact role-name match** with `userRoles`.

## Files, config, deploy

| File | Content |
|---|---|
| `service.bal` | REST API, user resolution, `findMissingDetails`, `documentSummary` + `amountCheck`, `sendToAgent` |
| `functions.bal` | Activities (`validatePolicy`, `assessClaim`, `recordStatus`, `storeDocument`, `processPayout`) + `processClaim` |
| `agent.bal` | `claimsAgent`, its instructions, `notifyCustomer`, `payClaim` (gated + safeguards) |
| `db.bal` | MySQL schema (created on start) and queries |
| `config.bal`, `types.bal` | Configurables and records |
| `main.bal` | ICP runtime bridge + workflow management REST imports |

Configurables (set in the config-map rendered by script 30): `autoApproveLimit` (1000), `adjusterTimeoutHours` (24),
`documentsTimeoutMinutes` (30), `payoutTimeoutMinutes` (5), `adjusterRole` / `financeRole`, `agentChatTimeoutMinutes`
(30), plus Temporal (`[ballerina.workflow]` SELF_HOSTED, `temporal-frontend.temporal.svc.cluster.local:7233`,
`INSURANCE_CLAIMS_TASK_QUEUE`), the LLM proxy URL/key and the DB password.

Deploy order (clean cluster; see `CLEAN_CLUSTER_DEPLOYMENT.md`, Phase Q):
```bash
./scripts/deployment/16-deploy-temporal.sh
./scripts/wso2_component_configurations/setup-icp-sso-is.sh
ICP_SKIP_INTEGRATION_UPDATE=1 ./scripts/deployment/06-deploy-icp.sh && ./scripts/deployment/15-setup-trusted-ingress-tls.sh
./scripts/wso2_component_configurations/configure-icp-access-control.sh
./use_cases/insurance/scripts/31-create-claims-agent-llm-proxy-in-ai-gw.sh
./use_cases/insurance/scripts/30-deploy-integration-insurance-claims-workflow.sh
ONLY_API=PlatformInsuranceClaimsAPI ./use_cases/insurance/scripts/02.3-deploy-apis-to-platform-gw.sh
# then rebuild/redeploy the customer portal (06-deploy-sample-ui-apps.sh)
```

## Gotchas learned the hard way

- **Platform Gateway jwt-auth v1.3 strips `Authorization`** and forwards the token as `x-forwarded-authorization`.
- **The Mac sleeping freezes the Colima VM**, so durable timers fire late (all at wake). Keep the Mac awake for demos (`caffeinate -d`).
- **Temporal must run as a single pod** (`strategy: Recreate`) and start after MySQL (wait-for-mysql init container).
- `ballerina/workflow` 1.0.1: the agent `resultType` can't be a user record (`generateResult` fails → run FAILED),
  so it's omitted; `getDataResult` / `waitForDataResult` don't return chat replies.
- gpt-4o-mini: it fumbled numeric comparisons (→ computed in code); copied pseudo-code from the prompt and **wrote
  tool calls as text** (→ plain-language instructions); ended runs early (→ forbidden + self-heal); skipped stages
  (→ `payClaim` safeguards).
- **Changing workflow or agent code while runs are in flight can strand them** (`WorkflowTaskFailed` on replay).
  Let in-flight claims finish before redeploying; real use needs workflow versioning.
- Testing tip: `allowDemoUserHeader = true` (test only) lets `x-demo-user` replace the token. Never prepend it to a
  config-map that already has it (a duplicate TOML key crashes the pod); re-apply the repo config-map first.

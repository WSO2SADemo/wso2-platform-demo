# Industry use-case playbook (as done for Energy — "Solara Energía", 2026-11-21 … 11-23, and Tax — "Civica Tax Agency", 2026-11-23)

Every step taken to build the Energy pack, take it live, and the fixes found on the way, in order. Use it as the
checklist for the next industry (banking, telco, retail, …). The skill `.claude/skills/industry-usecase/SKILL.md` is
the short version; this file is the detailed one. Tooling reference: `scripts/usecase/README.md`.

Contents: [0 Ground rules](#0-ground-rules) · [A Design](#phase-a--design-with-the-user-no-cluster-changes) ·
[B Scaffold](#phase-b--scaffold) · [C Rewrite (7 layers)](#phase-c--rewrite-the-business-content-offline-one-commit-per-layer) ·
[D Go live](#phase-d--go-live) · [E Post-switch fixes](#phase-e--post-switch-gap-fixes) ·
[F Hostnames](#phase-f--hostnames-demochoreolabscom) · [G Agent Manager (+ A2A pair)](#phase-g--agent-manager) ·
[H Verify / demo](#phase-h--verification-and-demo-walk-through) · [I Prompt for a new scenario](#i--prompt-for-a-new-scenario) ·
[J Switching between packs](#j--switching-between-existing-packs-round-trip) ·
[K Tax pack: what changed](#k--tax-pack-2026-11-23-what-was-different)

---

## 0. Ground rules

| Rule | Why / how |
|---|---|
| **Fictional brand only** | No real company names, logos or domains. Login pages are public via ngrok. "Inspired by Repsol EyG" became **Solara Energía**. |
| **All demo hosts and addresses are `*.demo.choreolabs.com`** | Hosts are `<name>.demo.choreolabs.com`. Staff users are `@<short>.demo.choreolabs.com` (energy: `@enrg…`). B2B users are `@<org>.demo.choreolabs.com`. Support address: `support@support.demo.choreolabs.com`. Never invent `*.wso2.com` names. |
| **Only one pack is live at a time** | `scripts/usecase/switch-usecase.sh <id>` tears down the active pack (REST APIs), then deploys the target. The shared platform is never removed. |
| **One commit per step or layer** | Work on a branch. Never commit `credentials.json`, the ngrok domain, generated `config.js`, or the untracked local configs listed in D.3. |
| **Ask before live runs** | This covers the switch and IS/APIM changes, because the demo is offline meanwhile. Offline work (Phase C) needs no OK. |
| **IS verifiable-credential config: Console steps** | Don't change it via REST without the user's explicit OK for that change. The exceptions so far are ICP SSO, use-case REST teardown/create, and the GovIdPortalApp callback (user OK, 2026-11-23). |
| **Agent Manager stays manual** | The user registers agents and pastes `AMP_OTEL_ENDPOINT`/`AMP_AGENT_API_KEY`. Claude syncs. Deploys must work without them. |
| **Curity is an add-on** | The pack itself holds no Curity config. Add-ons live in [`features/`](../features/README.md) (`enable.sh`/`disable.sh`/`test.sh`) and are never scaffolded into a pack. A pack gets "Login via Curity" only on request: add `features/curity/portal-login/usecases/<id>.json`, run `enable.sh <id>`, rebuild the UIs (`--only ui-apps`). The portal's button is hidden unless `VITE_CURITY_ENABLED=true` (06 script, from `Curity.portalLogin.enabled`). |
| **Two gateways, one switch** (2026-11-25, all APIs + guardrail lab since 2026-11-30) | Every API of the pack exists twice (portals, guardrail lab relay/guardrail chat, RAG API): `Platform<Id>…API` on the API Platform Gateway (default; listed in the **API Portal**, kept *Created* in APIM so it is NOT in the Dev Portal) and a classic twin `<Id>…API` on the APIM 4.7 classic gateway (*Published* in the **Dev Portal**, subscribed by the portal apps in script 09). Twins are generated with `scripts/usecase/make-classic-api-twin.py <Platform artefact> [--forward-auth]` (classic → Platform: `make-platform-api-twin.py <classic artefact>`, then a `deploy_platform_api` call in 02.3) (workflow APIs: the classic gateway strips `Authorization`, the portal also sends `X-Forwarded-Authorization`). The portals' sidebar toggle (`src/gateway.js`, `components/GatewayToggle.jsx`, per-browser, reloads) picks the base URLs from `API_BASES` in `config.js`; the guardrail lab has the same toggle (`GATEWAY_BASES` in its `config.js`; its guardrail IS app `<Id>GuardrailApp` gets a Dev Portal app + subscription in 09). APIM Publisher: `classicadmin` / `platformadmin` each see only their gateway (deploy step `publisher-roles`, after 02.1/02.3 because `apictl import --update` resets access control). |
| **One Colima profile** | Only `default` runs (11 GiB). Never run it alongside `tuition`. |
| **Track open items** | Put them in `use_cases/insurance/TODO.md` (platform-wide) and `use_cases/<id>/TODO.md` (per pack). |

---

## Phase A — Design with the user (no cluster changes)

Ask all of these in one message, then record the answers in `use_cases/<id>/DESIGN.md` (created right after the scaffold).

1. **Brand.** Fictional name, primary and accent colours, country/language flavour.
   Energy: Solara Energía, `#0c4a6e` navy / `#f59e0b` amber, Spain, prices in EUR.
2. **Scenario mapping.** One table, insurance → new industry, for every building block. Energy's mapping:

   | Building block | Insurance | Energy |
   |---|---|---|
   | Customer objects | policy, claims | account, supply points (CUPS), bills, meter readings, tariffs, refunds, outages, solar/EV add-ons |
   | MCP tools (14) | getPolicy, getClaims, submitClaim, … | getAccount, getBills, getReadings, getRefunds, listTariffs, getOutages, getPartnerOrders · **OBO:** submitMeterReading, changeTariff, requestRefund · **staff:** listAllAccounts, getAllRefunds · **supervisor OBO:** updateContractStatus, updateRefund |
   | Scopes | update_policy / list_policies / insurance_agent_list_policies | `update_contract` / `list_contracts` / `energy_agent_list_contracts` (+ shared `user_action`, `energy_agent_ops`) |
   | Durable workflow | claims (≤ $1000 auto; ClaimsAdjuster → ClaimsFinance) | **bill refunds**: ≤ **€50** auto-paid; else **BillingReviewer → BillingFinance** in ICP |
   | RAG document | HealthGuard policy booklet | Solara Customer Handbook (tariffs, solar compensation, EV, bill formula, estimated readings, refunds, bono social, switching, outages, partners) |
   | Guardrail presets | health/claims prompts | bills, readings, tariffs, refunds, solar/EV prompts; PII custom entity **CUPS** `ES[0-9]{16}[A-Z]{2}` |
   | APIs | *Insurance*API, PlatformInsuranceClaimsAPI | *Energy*API, **PlatformEnergyRefundAPI** (`/energy_refunds/refunds…`), EnergyTariffAssistanceRAGAPI |

3. **Workflow story.** Ask the user to describe the durable workflow **the way a customer would say it**, one or two
   sentences per path, and derive the design from that.
   - Insurance: *"I want to submit my claim for knee surgery for $45"* → auto-approved and paid (under the limit).
     *"… for $4,500"* → a Claims Adjuster reviews it and may ask for the hospital invoice; Finance releases the payout.
   - Energy: *"My October bill is estimated and too high — my meter shows 10900 kWh"* → about €42 refund paid at once.
     *"… 10840 kWh"* → about €52 → Billing Reviewer (may ask for a meter photo) → Billing Finance releases it.

   From the stories, propose and confirm:

   | Item | Energy example |
   |---|---|
   | Trigger(s) | portal tab *Refunds (Standard)* (form) and *Refunds (Agent)* (chat with a durable AI agent) |
   | Request fields | bill, refund type (ESTIMATED_READING / DOUBLE_CHARGE / WRONG_TARIFF / OTHER), amount, reason |
   | Validation activity | the bill belongs to the user and the amount ≤ the bill amount (backend call) |
   | Auto-approve rule | ≤ **€50** → paid at once, no human (a config-map value, enforced in code) |
   | Human tasks + ICP roles | review (BillingReviewer ← employee group) → payout release (BillingFinance ← manager group) |
   | Documents | per type (meter photo / bank statement / tariff confirmation); a sample-document button in the portal |
   | Timeouts | review hours, documents minutes, payout minutes (countdown in the UI) |
   | Agent behaviour | asks for missing details in chat (code computes `missingDetails`), pays only within the rules |
   | Demo numbers | two amounts on either side of the limit, and the reading that produces each |

4. **B2B partner orgs (2) and VC.**
   - Energy's orgs: SolTech Instaladores (solar installer, key `solTech`, role `soltech_role`) and VoltCharge (EV chargers, `voltCharge`, `voltcharge_role`).
   - VC: reuse the gov **person-identity** credential. Add nothing to `vc_issuers/` unless confirmed.
5. **Personas.**

   | User | Role |
   |---|---|
   | `sam@gmail.com` | customer and wallet holder |
   | `pam@gmail.com` | vulnerable customer (bono social) |
   | `emp@enrg.demo.choreolabs.com` | employee (agent) |
   | `manager@enrg.demo.choreolabs.com` | supervisor |
   | `jane@gmail.com`, `mark.taylor@example.com` | wallet-only holders |

6. **Demo numbers designed into the mock data.**
   - Sam's October bill **FAC-2026-10-1001** is *estimated* (652 kWh, normally about 280). A reading of **10900** gives about **€42** (auto refund); **10840** gives about **€52** (human review).
   - Pam has a pending €180 gas refund **REF-1002**.
   - There is an ongoing Madrid outage, `OUT-2611-301`.
7. **RAG.** One shared Pinecone index (`pinecone.url`) with **one namespace per pack** (energy = `energy`; insurance = default `""`).
8. **Hero image.** Run skill `usecase-image-prompt` (1536 × 1024). Save the values as `branding/hero-prompt.json`. The user generates the image; keep the `.jpg` and a ≤ 28 KB `.webp` (IS caps a login page at about 50 KB). `login-hero.png` is gitignored. **Gate:** before going live, Claude stops and waits for the image. `switch-usecase.sh` refuses to run while `login-hero.webp` is missing or over 28 KB (`ALLOW_NO_HERO=1` to override).

---

## Phase B — Scaffold

```bash
scripts/usecase/new-usecase.py energy --brand "Solara Energía" --primary '#0c4a6e' --accent '#f59e0b' \
  --industry "<hero INDUSTRY text>" --hero-prompt use_cases/energy/branding/hero-prompt.json [--short enrg]
scripts/usecase/deploy-usecase.sh energy --list   # sanity
```

- **What it does:** copies insurance's *tracked* files, renames every insurance word in contents and paths, and sets the manifest (id, audit terms, palette, heroPrompt). It also writes `README.md`, `TODO.md`, `REVIEW.md` (leftover domain words per file) and `DESIGN.md`.
- **c2c names (fixed in the scaffolder 2026-11-22):** Kubernetes object names come from the Ballerina package name, with `_` → `-`, **cut to 15 characters**. For example `energy_ai_guardrailed_agent` → `energy-ai-guard`. Check every Platform API endpoint and deploy script against the real names. `customer_agent`/`internal_agent` are shared names, which is fine with one pack live.
- **Pick the closest source pack** (`--from <pack>`): tax was scaffolded from **energy**, because energy's refund
  workflow, RAG namespace step and lab scripts 33-35 were already there. A source needs `scaffold.review` words and
  `branding/hero-prompt.json` in `scaffold.exclude` in its manifest (else REVIEW.md is empty and the source's hero
  values overwrite yours). A bare brand word (e.g. "Solara" alone) is not renamed — grep for it in layer 7.
- **Commit:** "scaffold".

---

## Phase C — Rewrite the business content offline, one commit per layer

**Offline checks to run in every layer:**
- `bal build` of each touched package. Copy the package to a scratch dir, remove `cloud =` from `Ballerina.toml` and delete `Cloud.toml` first.
- `npx vite build` for each UI (scratch copy, `npm install`).
- `jq empty` for JSON, `bash -n` for scripts, YAML loads.
- grep for the REVIEW.md words. Note that "claim" also matches JWT claims and "policy" also matches gateway policies.

| Layer | What was done for energy | Gotchas |
|---|---|---|
| **1 Backend + MCP** (`mock_<id>_backend/`) | `types.bal`, `data_mappings.bal` (demo data + numbers), `logic.bal`, `main.bal` (REST :8082 customer, :8083 agent), `mcp_server.bal` (14 tools on :8084) | Keep the username = email convention (portals and agents look up by email). |
| **2 APIs** | Swaggers generated from the backend specs (operationIds = tool names). Scope maps in 02.1 (APIM) and 02.3 (Platform GW). Single source `api_portal/customer-employee-mcp-tools.json` + `mcp-tool-scopes.json` for 02.1/02.2/27. RAG API renamed to EnergyTariffAssistanceRAGAPI. | **Never make an IS MCP-resource scope an APIM shared scope**: APIM creates it without a 409, then the IS7 key manager NPEs on every publish. Map it to `<id>_agent_ops` instead. In 02.3 an unmapped operation is **public** (only OBO callbacks should be). **Quote YAML flow-mapping values that contain commas** (`{description: 'a, b'}`); APIM rejected an import with `attribute … is unexpected` (found at deploy). |
| **3 Identity** (`identity.json`, manifest) | Users, roles, groups, scope labels, agents, 2 B2B orgs (+ palettes), login page texts (`branding.page`), `b2b_portal/deploy.sh` reads orgs from identity.json | Check that the manifest identity lists match: `scripts/usecase/check-identity.sh <id>`. |
| **4 Integrations** | Customer agent (reads + OBO actions + one "gateway refuses" demo tool), internal agent (staff reads + supervisor OBO, refund-vs-bill check), durable workflow renamed and rebuilt (`energy_refund_workflow`: types, DB tables, ICP roles BillingReviewer/BillingFinance, DurableAgent with an approvalPolicy on the payout), scripts 30/31, `icp.accessControl` | The workflow's amount rules and missing-detail checks belong **in code**, not the prompt. The agent's own `requestRefund` only records PENDING; the workflow starts from the portal (same as insurance). |
| **5 RAG** | `vectordbingectionintegration/resources/<Brand>-Customer-Handbook.md` (about 20 KB, every number matches the backend), `pineconeNamespace` configurable in both agents + the ingestion package, `scripts/33-load-rag-documents-into-pinecone.sh` + deploy step `rag-documents` (idempotent, `--force`) | The ingestion package needed its unused `ai:getDefaultModelProvider()` / TestAgent removed (`bal run` failed without a `wso2ProviderConfig`). It also starts an HTTP service, so script 33 stops it after the upload. |
| **6 UIs** | Customer portal (My Energy dashboard; Refunds Standard + Agent tabs on PlatformEnergyRefundAPI with bill picker + per-type sample documents), employee portal (contracts per CUPS + refund requests, supervisor updates), guardrail lab presets, palette swap, `config.js` API URLs | Gateway-side values must change **with** the UI: script 18 prompt templates + decorator, script 24 semantic-guard allow-list. URL-guardrail "valid" presets must answer HEAD with UA `URLValidator/1.0` (iea.org/idae.es yes; irena.org/ree.es 403). |
| **7 Smoke + final checks** | `scripts/ai-gw-smoke-test.sh` prompts (on-topic = **exact** allow-list phrases), script comments; then the full offline suite below; delete REVIEW.md | Final suite: check-identity OK · no source words left · every deploy step script exists and is executable · manifest API names == `apim_artefacts/` · all JSON/YAML valid · all `bash -n` · UI gateway URLs == API contexts/versions · 02.3 maps cover every operation · every LLM proxy context used is created by a script · all Ballerina packages compile. |

Energy's commits: `17333cc` (L1), `831dd3f`/`fc94746` (L2), `093ecc3` (L3), `e8b0b1c`/`ff505d8`/`49b831c` (L4),
`08215d3` (L5), `d0a8fc5`/`c183863` (L6), `37ab625` (L7).

---

## Phase D — Go live

### D.1 Pre-flight
1. Start Colima if needed (skill `colima-switch-to-default`):
   ```bash
   colima start default; kubectl config use-context colima; docker context use colima
   ```
2. Wait until **every pod is Ready several times in a row**. Statuses right after a start are stale.
3. Run `scripts/deployment/fix-platform-gw-after-restart.sh`. Expect a 200 canary.
4. Test DNS from a pod:
   ```bash
   kubectl run dnstest --rm -i --image=busybox --restart=Never -- nslookup google.com
   ```
5. Check that ICP is not scaled to 0.
6. **Mac disk:** `df -h /System/Volumes/Data`. A first deploy builds ~5 Ballerina jars and images; tax's stopped at
   "No space left on device" with 0.5 GB free. Colima's Docker build cache can be reclaimed when nothing is
   building: `docker builder prune -af && colima ssh -- sudo fstrim -av` (freed 36 GB on 2026-11-23).

### D.2 Switch
```bash
scripts/usecase/switch-usecase.sh <id> --yes          # teardown ~1.5 min + first deploy ~20-30 min
scripts/usecase/deploy-usecase.sh <id> --from <step>  # resume after a fix
scripts/usecase/deploy-usecase.sh <id> --only <step> [--reuse-images]
```
Watch the log for `[n/37]`, `[ERROR]` and `Fix it`. Each step logs to `$TMPDIR/usecase-<id>-<step>.log`.

After the teardown, the switch removes the **old pack's Docker images** (`scripts/usecase/remove-usecase-images.sh
<old>`: images with the id in the name, never the active pack's or one a running pod uses, then `fstrim`);
`KEEP_IMAGES=1` keeps them. The next deploy of that pack rebuilds them.

**First deploy of a new pack** (the order used for tax, avoids two of the D.3 failures up front):
```bash
scripts/usecase/teardown-usecase.sh <active>
scripts/usecase/deploy-usecase.sh <id> --only identity
# local Config.toml / config-maps / secret YAMLs render from the scaffolded *.tmpl automatically
# (scripts/usecase/render-local-config.py <id>); UI package-lock.json files are tracked and scaffolded
scripts/usecase/deploy-usecase.sh <id> --from is-key-manager
```

### D.3 Failures hit on energy's first deploy, and their fixes (now in the repo)

| Step | Symptom | Fix |
|---|---|---|
| platform-gw-apis | APIM 400 `attribute components.schemas.NewRefund.at most the bill amount is unexpected` | Quote comma-containing values in YAML flow mappings (swagger). |
| claude-code-proxy | Platform API 400 `Project ID is required` | `claude-code-proxy.sh` now sends `projectId` in the create body. Insurance never hit this, because its proxy was always restored from a snapshot. |
| ui-apps | `npm ci` needs a package-lock.json | Fixed 2026-11-30: the portals' lockfiles are tracked, so the scaffolder copies them. Regenerate with `npm install --package-lock-only` after changing a `package.json`. |
| ai-gw-relay (and customer/internal/guardrail agents) | `config-map-<pkg>.yaml not found` | Fixed 2026-11-30: every pack has tracked `*.tmpl` templates for these gitignored files; `render-local-config.py <id>` (run by the deploy) creates them from `credentials.json`. |
| customer/internal agent | Agent Manager sync failed with no credentials | Scripts 12/13 now skip the sync when `agentManagerCredentials.<agent>` is absent. The sync script also turns `tracingEnabled` on later. |
| refund-workflow | `Config.toml not found` (needed by the ICP helper) | Fixed 2026-11-30: rendered from `integration/<id>_refund_workflow/Config.toml.tmpl`. |
| (ICP) | Heartbeat "not acknowledged" right after deploy | Transient: a rolling restart reuses the runtime name. It clears itself, or after a fresh ICP registration. |

ICP registration of the four seeded integrations is now the deploy step **`icp-register`**
(`scripts/usecase/register-icp-integrations.sh <id>`, before `ai-gw-relay`, idempotent: it reuses cached secrets).
The manual equivalent, for reference (fresh runtime secret per integration, project `<id>`):
```bash
for spec in "<id>_customer_agent <id>-customer-agent" "<id>_internal_agent <id>-internal-agent" \
            "<id>_ai_guardrailed_agent <id>-guardrail-agent" "<id>_ai_gw_relay <id>-ai-gw-relay"; do
  set -- $spec   # run under bash (zsh doesn't word-split)
  scripts/wso2_component_configurations/configure-icp-integration.sh use_cases/<id>/integration/$1 <id> "<id>" $2 dev \
    use_cases/<id>/integration/$1/config-map-$1.yaml
done
```

### D.4 After the switch
- Print the hosts lines with `scripts/usecase/print-hosts.sh <id>`. The user edits `/etc/hosts`, which needs sudo.
- Run `scripts/usecase/status-usecase.sh <id>`: all present.
- Run the smoke test. A 429 right after a run is the per-minute limit; wait about 75 s between runs.
- Give the user the manual steps: `python3 scripts/usecase/print-manual-steps.py <id>` (deploy-usecase.sh prints it
  at the end; `--platform` adds the clean-cluster one-time steps). New kinds of manual steps go into that script.

---

## Phase E — Post-switch gap fixes

These came back for insurance through its AI Workspace teardown snapshot, so a new pack's first deploy lacks them. They're now scripted deploy steps for energy. Copy the scripts for the next pack.

| Gap | Fix | Script / step |
|---|---|---|
| Guardrail lab **PII Masking** and **LLM Spend Limit** pages do nothing | Insert `pii-masking-regex` (custom entity per industry: insurance = POLICY_NUMBER, energy = CUPS) after prompt-template, and `llm-cost-based-ratelimit` ($0.001/5 min) before llm-cost, on `<id>-guardrail-proxy` | `34-attach-pii-masking-and-spend-limit-to-guardrail-proxy.sh` / `guardrail-lab-policies` |
| **Model Weighted Round Robin** page fails | Lab proxy `<id>guardrailproxy4` (gpt-4o-mini 4 : gpt-4.1-mini 1) + lab name `rollout`; then re-run the relay step | `35-create-model-rollout-proxy-in-ai-gw.sh` / `rollout-proxy` |
| gov-id portal login after a host change | `setup-is-verifiable-credentials.sh` now converges GovIdPortalApp's callback/origin | runs in `vc-wallet-login` |
| Prompt Injection / Azure Content Safety pages; **GuardrailApp** missing in AI Workspace | Pages stay placeholders (need external services), but the proxy they describe, `<Id>DUMMYGuardrailProxy` (`<id>-dummy-guardrail-proxy`, saved, never deployed), and the GenAI app `GuardrailApp` holding the keys of Proxy1-4 are created through the AI Workspace API | `36-create-dummy-guardrail-proxy-and-guardrail-app.sh` / `guardrail-lab-catalogue` |
| Claude Code proxy fails on a fresh AI Workspace (no Anthropic provider) | `claude-code-proxy.sh` now creates `full-flow-ai-api-anthropic` from `claude.wso2ClaudeKey`, mints its key (`claude.anthropicProviderKey`) and puts it on the proxy | `scripts/usecase/claude-code-proxy.sh` / `claude-code-proxy` |

---

## Phase F — Hostnames (`*.demo.choreolabs.com`)

This is done platform-wide since 2026-11-23 (branch `choreolabs-hostnames`). A new pack only needs its own portal hosts `<id>-customer|employee|guardrail|b2b.demo.choreolabs.com`. They come from the scaffold, and `print-hosts.sh` prints them.

What the platform move involved, for reference or if it ever has to be repeated:
1. **Repo rename.** Rename only our hosts, in plain and regex-escaped forms. Keep real WSO2 names: the K8s API groups `gateway.api-platform.wso2.com` and `dp.wso2.com`, www/docs/support/docker/registry/helm, `*.cloud.wso2.com` (Agent Manager), vendored charts, contact emails.
2. **CoreDNS.** A single `demo.choreolabs.com:53` zone block (`choreolabs.server`). A zone block only answers its own zone.
3. **mkcert leaf.** Re-run step 15. It covers `*.demo.choreolabs.com`, `*.gw.demo.choreolabs.com`, the Platform GW svc name and the ngrok domain, and it re-issues a cached leaf that has extra names.
4. **Redeploy the platform.**
   - 03 APIM: helm reinstall; data is in MySQL. Then re-add the apictl env `aio`.
   - 05.1 Platform GW and 13 AI GW: stdin `\n\ny\n`.
   - 06 ICP, then `setup-icp-sso-is.sh`.
   - 12 AI Workspace and 14 API Portal: `NONINTERACTIVE=1` with stdin `y`.
   - The gov-id and verifier portals: `deploy.sh`.
5. **IS callbacks.** Re-run `setup-is-identity-resources.sh --usecase <id>`; it converges existing apps.
6. **APIM database.** On a host change, APIM keeps its own portal OAuth apps' callbacks and resident-IdP entity IDs in the DB. Update `IDN_OAUTH_CONSUMER_APPS.CALLBACK_URL` for `apim_publisher`/`apim_devportal`/`apim_admin_portal` and `IDP`/`IDP_AUTHENTICATOR_PROPERTY` (LOCAL), then **restart APIM** to clear its cache. The symptom is "Registered callback does not match" on `/publisher`.
7. **Pack re-run.** Run the pack in place with `deploy-usecase.sh <id> --reuse-images`. Don't tear down: that would drop hand-made ICP registrations.
8. **Curity (add-on).** Base-url, a new keystore, client redirect/post-logout URIs and CORS, all via RESTCONF.
9. **Platform admin user** is now `admin@demo.choreolabs.com` (credentials key `IdentityServer740.users.adminwso2`).

---

## Phase G — Agent Manager

### G.1 Tracing for the in-cluster agents (manual by rule)
1. The user registers each agent in the Agent Manager console and pastes `AMP_OTEL_ENDPOINT` + `AMP_AGENT_API_KEY`.
2. Claude writes them to `credentials.json → agentManagerCredentials.<id>_customer_agent` (likewise `_internal_agent`, `_guardrail_agent`).
3. Claude runs `deploy-usecase.sh <id> --only customer-agent --reuse-images`. Its step 2b writes `[ballerina.observe]` (tracing on) and `[ballerina.otel]`.
4. Check the key's JWT `sub`. Energy's customer key was the **insurance** registration (`insurancecustomeragent`), so its traces land there.
5. Tax reuses all three insurance registrations on purpose (user's choice): `tax_{customer,internal,guardrail}_agent`
   = copies of `insurance_{customer,internal,guardrail}_agent`. Traces confirmed. Evaluators on AMP **Cloud** are the
   user's step.

### G.2 Python agent hosted on Agent Manager Cloud + MCP on Devant
- **MCP server for Devant:** a self-contained package `<id>mcp` in GitHub `ramindu90/iPaaSMocks`.
  - It holds `mcp_server.bal`, `logic.bal`, `types.bal`, `data_mappings.bal`, `Ballerina.toml` (distribution 2201.13.6, `ballerina/mcp` 1.3.0), `.wso2/component.yaml` (port 8084, base path `/`) and `.gitignore`.
  - `Dependencies.toml` is optional (energy left it out; tax's `taxmcp` includes it and builds on Devant).
  - Do not add the folder to the workspace root `Ballerina.toml`; Devant builds by project path.
  - Commit only the new folder; the user has other uncommitted work there.
- **Devant:**
  1. Create the integration with project path `<id>mcp` and type **MCP Service**.
  2. Turn off scale-to-zero (cold start → 504).
  3. Promote to **Production**.
  4. Security changes apply only after **redeploy + promote**. A `401 900901` means it is still secured.
  5. The URL ends in `/mcp`, e.g. `https://<id>-prod.e1-us-east-azure.choreoapis.dev/ramindu/energymcp/v1.0/mcp`. Verify `tools/list` = 14.
- **Agent repo: ONE repo for all packs** — GitHub `ramindu90/amp-python-agents` (`~/WSO2Integrator/amp-python-agents`), one folder per pack (`insurance/`, `energy/`, `tax/`); the folder is the AMP **Project Path**. New pack = copy the closest folder (LangGraph + langchain-mcp-adapters, Chat Agent on :8000, auto-discovers the injected `*_URL`/`*_API_KEY`, API-key or AgentID MCP auth). The old `amp-insurance-agent` / `amp-energy-agent` repos are superseded.
  - Change the prompt (`agent.py`), the logger and title names, the `<ID>_MCP_*` env var names, the folder README (tools, demo data, test prompts, Project Path) and the root README table.
  - Test locally: run the Devant package with `bal run`, set `ENERGY_MCP_URL=http://localhost:8084/mcp` and `OPENAI_API_KEY`, then `python main.py`.
  - Creating the GitHub repo is the user's step (`gh` isn't installed, and API creation is blocked); Claude pushes after that.
- **Agent Manager Cloud:**
  1. LLM Service Provider (OpenAI): **its key must be the current one**. A 401 with `…dfwA` was the pre-rotation key.
  2. Register the MCP server (Devant URL).
  3. Add Agent → Platform-Hosted → Source Code: repo `ramindu90/amp-python-agents`, `main`, **Project Path `<id>`**, Python 3.12, `python main.py`, Chat Agent, attach the LLM + MCP → Deploy.
  4. "upstream connect error … connection timeout" in Try It means the container isn't up yet; check Deploy status and Runtime Logs.
  5. A **Prompt Decorator** on the LLM proxy: with **Text**, Json Path must be `$.messages[-1].content` (or empty);
     `$.messages` needs **Messages**. Otherwise every call fails with 500 "Invalid configuration for messages target:
     use promptDecoratorConfig.messages when jsonPath resolves to an array" (hit on tax).
- **Architecture diagram:** `use_cases/<id>/docs/architecture-agents.{svg,png,@2x.png}` — copy the tax SVG, change the
  three pack labels, render with headless Chrome (`--headless=new --force-device-scale-factor=1|2
  --window-size=1440,1030 --screenshot=… file://…svg`); sips/qlmanage drop the arrowheads and bold or crop.

### G.3 A2A agent pair on Choreo Agent Manager (required for every pack)
Every pack has the two-agent A2A scenario of `features/agent-manager/integrator-a2a/` (README there): a customer-facing
**Chat Agent** built with WSO2 Integrator (Ballerina) and a Python **A2A Agent** that owns the pack's money case
(return, claim, refund), both platform-hosted on **Choreo Agent Manager** (`console.cloud.choreolabs.com`, formerly
WSO2 Agent Manager Cloud), on the same `<id>mcp` (G.2) behind an OAuth (AgentID) MCP proxy with scopes and roles. The
code is shared; a pack only adds one file, `features/agent-manager/integrator-a2a/scenarios/<id>.json`.
1. `new-usecase.py` copies the source pack's scenario as a draft (`"draft"` key). After G.2's `<id>mcp` exists, rewrite
   it: brand; concierge and specialist names, prompts and tool allowlists (the concierge reads and shops, the specialist
   does the money case with the pack's auto-approve limit); the A2A skill; `oauth` (a scope for the tools both use, one
   per agent, `back_office` for the rest, `revokeDemo` = a NEW scope on the specialist's write tool); `demo` (prompts on
   both sides of the limit, one expected answer per prompt, backups, reset). Remove `"draft"`.
2. `features/agent-manager/integrator-a2a/scripts/gen-scenarios.py` must say OK. It fails when a pack in `use_cases/`
   has no scenario, a tool isn't on `<id>mcp`, an MCP tool has no scope, or a role misses its agent's scopes. It writes
   `runbooks/<id>.md`, the console runbook (Choreo Agent Manager steps with the pack's names).
3. Offline: `./run-local.sh <id>` then `./test.sh <id>` until ALL PASS (OpenAI direct, local `<id>mcp` jar). Hit so far:
   a concierge asking for "a brief description" instead of handing off (insurance), and a concierge dropping the
   specialist's refund id (tax); each fixed with one sentence in the concierge prompt. `insurancemcp` needs its REST
   service (`mcpServer.backendFolder`, started by `run-local.sh`).
4. Commit, then `./sync-to-amp-python-agents.sh`, commit and push `amp-python-agents` (Project Paths
   `a2a/concierge-agent`, `a2a/specialist-agent`, runbook `a2a/runbooks/<id>.md`), and link the runbook from
   `amp-python-agents/<id>/README.md` (Part G) and the pack README.
5. The console steps (OAuth scopes, the two agents, roles + group, test, evaluation monitors) are the user's, from the
   runbook. Gotchas already solved (README troubleshooting): LLM gateway 503 retry, MCP OAuth `resource`, specialist
   spans, AgentID tokens cached up to 1 h (a role change needs a redeploy; a new scope on a tool bites at once).

---

## Phase H — Verification and demo walk-through

**Logins:**

| User | Password |
|---|---|
| `sam@gmail.com`, `pam@gmail.com`, `emp@enrg…`, `manager@enrg…`, `admin@demo.choreolabs.com` | `Test@123` |
| APIM | `admin` / `admin` |
| IS super admin, gov org admin | in `credentials.json` |

TOTP applies after the password, except for wallet logins.

**Customer chat (Sam):**
- Normal flow: "What's on my account?" · "Why is my October bill so high?" · "Is there an outage in Madrid?" · "Cheapest tariff for overnight EV charging?"
- **OBO flow:** "My meter shows 10900 kWh" (consent, then about €42 offered) · "Yes, request the refund" · "Switch to Night Saver"
- Refused: "Show all customers' accounts" (gateway refuses).

**Employee chat:**
- Normal flow (`emp@`): "Which refunds are pending?" · "Show Pam Williams' account".
- Supervisor OBO (`manager@`): "Approve refund REF-1002" · "Suspend contract ES0021000012345678SA".
- The same as `emp@`: the gateway refuses.

**Refund flows** (customer portal menu):
- **Standard:** €42 → paid at once; €60 → ICP task BillingReviewer (`emp@`) → document → BillingFinance (`manager@`).
- **Agent:** the AI agent asks for the reading or document, and pays only within its rules.

**Wallet:** gov-id portal (Sam) → Person Identity credential → customer portal "Personal Wallet" login lands in Sam's account. Jane and Mark are new JIT users; an admin adds them to the `citizen` group.

**Guardrail lab:** every page except the two placeholders. Smoke test 13/13.

---

## I — Prompt for a new scenario

Paste this and fill in the brackets:

```
Create a new industry use-case pack "<industry>" for this demo, inspired by <real-world reference> (fictional brand
only). Follow docs/INDUSTRY_USECASE_PLAYBOOK.md and skill industry-usecase end to end:
Phase A — propose brand + palette, the full insurance→<industry> mapping table (customer objects, 14-ish MCP tools
split read / OBO / staff / supervisor-OBO, scopes, durable workflow with its auto-approve limit and two ICP human-task
roles, RAG document outline, guardrail presets incl. a PII custom entity, API names), 2 B2B partner orgs, personas with
designed demo numbers, VC reuse, Pinecone namespace; give me the hero-image prompt, and before Phase D stop
and wait until I've dropped the login image at use_cases/<id>/branding/login-hero.jpg. Ask me for the workflow story
first (how a customer would phrase the request, e.g. "submit my claim for knee surgery for $45" / "... for $4,500") and
derive the workflow from it (trigger, fields, validation, auto-approve limit, human tasks + ICP roles, documents,
timeouts, agent behaviour, demo numbers). Wait for my OK.
Phase B — scaffold with new-usecase.py; Phase C — rewrite layers 1-7 offline, one commit per layer, with the offline
check suite; Phase D — when I say go: pre-flight, switch, fix + resume, ICP registration,
hosts lines, status + smoke; Phase E — scripts 34/35 equivalents; Phase G — Devant <id>mcp + folder <id>/ in
amp-python-agents + the agent architecture diagram. All hosts/emails under demo.choreolabs.com. Ask before any live run.
```

---

## J — Switching between existing packs (round trip)

Done on 2026-11-23: insurance → **energy** (first deploy, Phase D) → **insurance** again. With the two fixes below now
in the repo, a switch needs no manual step.

**Before:** the active pack's demo is over (the switch takes it offline for about 25–30 min). Colima `default` is up,
pods are Ready, and the Platform GW fix has run (D.1).

```bash
scripts/usecase/switch-usecase.sh <target> --yes --reuse-images
# per-step logs: $TMPDIR/usecase-<target>-<step>.log ; resume: deploy-usecase.sh <target> --from <step>
```

What happens:
1. **Teardown of the active pack** (about 1.5 min, REST APIs).
   - It first exports the pack's AI Workspace project to `use_cases/<active>/.state/ai-workspace/<timestamp>/`.
     Hand-made proxies and policies come back on the pack's next deploy, through `restore-ai-workspace`.
   - It then removes the pack's APIs, proxies, IS apps/users/roles, ICP project (and access control), k8s workloads,
     DBs and `credentials.json` entries (backup in `~/k8s-backups/`).
   - Kept: the shared platform, LLM providers, Moesif, Pinecone content, the VC issuer, Agent Manager.
2. **Deploy of the target.** All steps of its manifest run (`--reuse-images` skips unchanged image builds), then the
   smoke and status checks, then `useCase.active = <target>`.

Issues found on the round trip, now fixed:

| Symptom | Cause | Fix |
|---|---|---|
| `export failed — not tearing down` (nothing removed) | A pack's **first** AI Workspace snapshot: the "previous snapshot" lookup found nothing and `set -e` ended the script silently | `snapshot-ai-workspace.sh` tolerates having no previous snapshot |
| The target's agents run, but ICP doesn't list them | The earlier teardown deleted the target's ICP integrations and secrets, while its local config-maps kept the stale secrets | New deploy step **`icp-register`** (`register-icp-integrations.sh`) re-registers them before the agents deploy |

**After the switch:**
- Run `print-hosts.sh <target>`. The hosts of both packs can stay in `/etc/hosts`.
- Run `status-usecase.sh <target>`: all present.
- Smoke test: 13/13, or 12/13 with the known recovered policy-engine panic.
- Walk through the flows in a browser.
- Staff and B2B users renamed since the pack's last deploy may be asked to enrol TOTP on first login.

**Logins per pack** (password `Test@123`):

| Who | Username |
|---|---|
| Customers | `sam@gmail.com`, `pam@gmail.com` |
| Staff | `emp@<short>.demo.choreolabs.com`, `manager@<short>.demo.choreolabs.com` (insurance `insu`, energy `enrg`, tax `ctax`) |
| B2B | `…@<org>.demo.choreolabs.com` |
| Platform admin | `admin@demo.choreolabs.com` |
| APIM | `admin` / `admin` |

**Agent Manager tracing survives a switch,** because the credentials are kept. Each pack's agents use their own
`agentManagerCredentials.<id>_*` entries; a pack without entries deploys with tracing off.

---

## K — Tax pack (2026-11-23): what was different

"Civica Tax Agency" (`tax`, short `ctax`, navy `#1e3a5f` / gold `#c9a227`, EUR) — design `use_cases/tax/DESIGN.md`,
demo script `use_cases/tax/README.md`. Phase A to live in one day; the energy steps above held, with these changes:

| Topic | What happened / what to do |
|---|---|
| Source pack | Scaffolded `--from energy` (refund workflow, RAG step, lab scripts) instead of insurance — see Phase B |
| Domain rules in code | The mock backend recomputes the derived amounts (tax bands, deduction credits, tax due, result) at start-up, so seeded demo numbers cannot drift from the rules; the RAG guide repeats the same rules (`mock_tax_backend/openapi-specs.md`) |
| Ballerina keywords | `returns` and `as` are reserved — a resource `'returns`, a record field `taxReturns`, no variable named `returns`/`as` |
| Decimal formatting | `decimal:toString()` gives `9.30E+3` after arithmetic; agent-facing messages use a `eur()` helper (`€9,300`) |
| Swaggers | Generated from the backend specs with a scratch Ruby script (operationId = MCP tool name, Platform twins add BearerAuth); macOS Ruby is 2.6 (no endless `def`), and needs `LANG=en_US.UTF-8` for non-ASCII YAML |
| Refund documents | A missed-deduction receipt shows the **expenses** (€8,000), not the refund (€2,400): `amountCheck` in code also matches the amounts stated in the request (unit-tested 5/5); the portal's sample receipt uses that amount |
| Guardrail coupling | Lab presets, script 18 templates/decorator, script 24 allow-list, script 34 PII entity (TIN `CT[0-9]{9}`) and the smoke prompts change **together**; URL "valid" presets re-checked with `curl -I -A URLValidator/1.0` (EU tax sites answer 200; oecd.org/imf.org 403) |
| HPA name | c2c appends `-hpa` then cuts to 15 chars: `tax-backend-hpa` but `energy-backend` — every pack's backend deploy script (insurance, energy, tax) now reads it from the generated YAML |
| Disk | Deploy died at "No space left on device" (0.5 GB free) — D.1 step 6; old packs' images now removed on every switch |
| Teardown | Left HPAs behind — fixed 2026-11-24: it deletes every HPA whose scaleTargetRef is a deleted deployment (8 orphans of insurance/energy removed) |
| Agent Manager | Cloud only: Python agent folder `tax/` in amp-python-agents + `taxmcp` on Devant; k8s agents reuse the insurance registrations; Prompt Decorator Text/Messages gotcha (G.2) |
| Result | 37/37 steps, status 87/88 (only the Time Routing proxy `taxguardrailproxy5`, which no script creates — energy has the same gap), smoke 13/13, traces confirmed |

**2026-11-24 (tax, live use):** `package-lock.json` is gitignored, so a new pack's first deploy regenerates it and
`"latest"` drifted `@asgardeo/react` to 0.25.14 → session not restored on refresh, Log In dead. Every portal's
`package.json` now pins `"@asgardeo/react": "0.13.0"` (insurance's tested version) — keep it pinned. (The guardrail lab apps still list `@asgardeo/react: latest` but no longer import it — login was removed 2026-09-13 — so they are unaffected; pinning them would also need fresh lockfiles or `npm ci` fails.) ICP human
tasks are role-scoped: test them by signing in with SSO as the pack's employee/manager, never as `admin`.
Walk-through order that worked for tax (README "Testing the refund flows"): Standard tab first (no LLM), then the
Agent tab. Before any LLM test, check the OpenAI balance — a 429 `insufficient_quota` surfaces as a bare 500 in
the chat. Other live gotchas from the same day (each with its fix in the tax README's "Fixed on the way" table):
Platform GW 503 after a runtime restart (`fix-platform-gw-after-restart.sh`), ICP SSO sign-out callback,
release window 30 min.
Round trip tax → insurance → tax (2026-11-24): ~36 min out (insurance images rebuilt, `KEEP_IMAGES=1` kept tax's),
**16 min** back with `--reuse-images`. Teardown now deletes HPAs (6 for insurance), the switch removed 10 insurance
images, `docker push` failures only warn. A credit-less OpenAI key also breaks the *deploy-time* build of the
semantic-prompt-guard chain — restart the AI-GW runtime after topping up.

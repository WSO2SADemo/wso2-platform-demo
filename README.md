# WSO2 platform demo on Kubernetes

Demo environment for WSO2 API Manager 4.7.0 (All-in-One), the API Platform gateways (Platform Gateway and
AI Gateway with AI Workspace and API Portal), WSO2 Identity Server 7.4.0-SNAPSHOT (the only identity provider), ICP,
Temporal and Ballerina 2201.14.1 integrations. It runs on a single local cluster (Colima k3s on a Mac).

On top of that shared platform runs one **industry use-case pack** at a time: `insurance` (HealthGuard),
`energy` (Solara Energía) or `tax` (Civica Tax Agency). Each pack has customer and employee portals, AI agents with
RAG and on-behalf-of flows, MCP, a guardrail lab, a durable workflow with ICP human tasks, B2B partner orgs and
verifiable credentials in a phone wallet.

Each pack also has two cloud-hosted pieces:

- **A Python agent on Agent Manager Cloud** ([`ramindu90/amp-python-agents`](https://github.com/ramindu90/amp-python-agents),
  one folder per pack). This is the internal agent deployed and run by Agent Manager.
- **An MCP server on Devant** ([`ramindu90/iPaaSMocks`](https://github.com/ramindu90/iPaaSMocks), folder `<id>mcp`).
  It gives that agent a publicly reachable MCP endpoint.

Agent Manager runs in the cloud, not on the laptop, because the laptop doesn't have the resources for it next to
the rest of the platform. A cloud-hosted agent can't reach MCP servers inside the local cluster, so its MCP server
runs on Devant.

A clean install always deploys the platform plus **insurance**. Once that works, switch to another pack with one
command (see [After the install](#after-the-install-prompts-for-everyday-use)).

The whole install is driven by **Claude Code** in this repo. You paste one prompt, and Claude runs the scripts and
asks you for the values it can't get itself.

> **The only manual step during the deployment:** creating the **Platform Gateway registration token** in the APIM
> Admin Portal. When Claude reaches Phase B (after APIM is up), open `https://aio.demo.choreolabs.com/admin` →
> **Gateways → Add WSO2 Gateways → Platform Gateway**, fill in exactly Name `platform-gw`, Display name
> `platform_gw`, Base URL `https://apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local:8443`,
> generate the token and paste it into the chat. Everything else (IS apps and users, LLM proxy keys, the AI Gateway
> token, ICP, and so on) is scripted.

---

## Clean deployment: how to set it up

### Step 1: Machine and tools

| Need | Detail |
|---|---|
| Mac | Apple silicon, 16 GB RAM is enough. Room for an 80 GB Colima disk, plus ~10 GB free for each pack build |
| Colima | Exactly **one** profile running: `colima start --cpu 8 --memory 11 --disk 80 --kubernetes`. Don't run any other Colima profile alongside it. On a 16 GB Mac a second VM starves this one and every pod starts restarting |
| CLI tools | `kubectl`, `helm`, `apictl` **4.6.0**, `bal` **2201.14.1** (`sudo bal dist pull 2201.14.1`), `python3`, `jq`, `openssl`, `keytool`, `mkcert` (only for trusted browser TLS) |
| Docker Hub | **Stay logged out** (`docker logout`). The build scripts push `ramilu90/*` images whenever Docker is logged in. Images are built locally; the IS image `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` is public and is pulled automatically |
| Claude Code | Installed and signed in. Open it at the repo root so it picks up `.claude/skills/` |

Claude checks the tools during pre-flight and tells you what's missing.

### Step 2: Create your own accounts and keys

Create these yourself. Don't reuse anyone else's keys or `credentials.json`.

| What | Exact settings | Required? |
|---|---|---|
| Demo users' password | Your choice, e.g. `Test@123`. Every demo user (customer, employee, manager, VC citizens) gets it | Required |
| OpenAI API key | Project key with access to `gpt-4o-mini`, `gpt-4.1-mini` and `text-embedding-3-small`, and some credit on the account | Required |
| Pinecone | An account and an **API key** (app.pinecone.io → API keys → Create API key). Don't create the index: Claude runs `scripts/deployment/00-create-pinecone-index.sh`, which creates `openaiproviderusecasepolicy` (dimension 1536, cosine, serverless) and saves its URL. Every pack shares it, one namespace each | Required |
| ngrok | A **reserved (static) domain** and your **authtoken** (dashboard.ngrok.com → Domains / Your Authtoken). This becomes IS 7.4.0's public hostname, which the phone wallet reaches | Required |
| Moesif | 3 applications: AI Gateway, Platform Gateway, APIM All-in-One. Copy each Application ID | Required for the per-call cost view (Phase K2) |
| WSO2 Agent Manager | An account at console.agent-manager.cloud.wso2.com. You register the agents yourself later (Claude tells you when) | Required |
| Anthropic API key | Only for the Claude Code proxy in the guardrail lab | Optional |
| Google OAuth web client | Authorized redirect URI `https://<your-ngrok-domain>/commonauth`. The Google-login demo customer is `rami.desilva@gmail.com` (see below) | Optional ("Sign in with Google") |
| Mailtrap Email Sandbox | SMTP host, port, user and password | Optional (IS self-registration and recovery mail) |
| Curity licence file | Trial licence | Optional (Curity add-on only) |

**"Sign in with Google" demo data:** `rami.desilva@gmail.com` already has demo data: it is a local customer in every pack's `identity.json` and has a dataset in each mock backend, so signing in with that Google account shows a populated home screen (customer portal). To demo Google login with a different Gmail account, add it as a user in `use_cases/<id>/identity.json` (customer group) and give it an entry in the mock backend's `data_mappings.bal`, then re-run `setup-is-identity-resources.sh` and the pack's `01-deploy-mock-backend.sh`.

You do **not** create:
- an M2M app in IS. A script creates `fullflowManagementApp` with the IS admin user.
- any IS users, roles or apps. `setup-is-identity-resources.sh` creates all of them.
- a Docker Hub account (not needed on Colima).
- the LLM proxy keys. Scripts create them and write them back to `credentials.json`.
- the AI Gateway registration token. Claude mints it through the Platform API. The **Platform Gateway** token is the
  one thing you create by hand, in the APIM Admin Portal during the run (see the note at the top).
- a list of the logins you need. Every credential for every portal (IS Console, APIM, AI Workspace, API Portal, ICP,
  the pack's customer/employee portals, demo users) ends up in `site_passwords.json` in the repo root, written by
  `scripts/usecase/generate-site-passwords.py` at the end of the run (see
  [`site_passwords.json`](#site_passwordsjson-every-sites-url-and-login)).

### Step 3: Fill in `credentials.json`

```bash
cp credentials.json_example credentials.json     # gitignored, never commit it
```

You can either fill it in yourself or paste your values into the Claude chat during pre-flight and let Claude write
them into the file. Claude doesn't echo secrets back in full, and it validates the OpenAI and Pinecone keys.

`credentials.json_example` holds **only the fields you provide**. Every other field (IS app ids and secrets, LLM
proxy keys, the AI Gateway token, ICP ids, `pinecone.url`, …) is added by the scripts the first time they write it,
so the file grows during the run. Don't add those fields yourself.

| Field in `credentials.json` | Value |
|---|---|
| `demoUsers.password` | the demo users' password |
| `openAI.wso2openAIKey` | OpenAI key |
| `pinecone.APIKey` | Pinecone API key (`pinecone.url` is written by `00-create-pinecone-index.sh`) |
| `ngrok.domain`, `ngrok.authtoken` | e.g. `my-demo.ngrok-free.app` and the authtoken |
| `AIMoesif.key` | Moesif app for the AI Gateway |
| `APIPlatformMoesif.key` | Moesif app for the Platform Gateway |
| `APIMAIOMoesif.key` | Moesif app for APIM All-in-One |
| `platformGateway.registrationToken` | leave `""`. You create it in the APIM Admin Portal during the run (the only manual step) and paste it into the chat; Claude saves it here |
| `identityProvider.platformOrgHandle` | keep the default `fullfloworg` (script 12 registers it) |
| `useCase.active` | keep `insurance` for a clean install |
| `claude.wso2ClaudeKey`, `claude.codeDemoSettingsFile` | Anthropic key and Claude Code settings path (optional, guardrail lab's Claude Code proxy) |
| `github.mcpPat` | GitHub fine-grained PAT for the Claude Code demo's GitHub MCP proxy (optional; packs with `githubMcp`, e.g. retail — steps in `use_cases/retail/README.md`). `github.mcpClient` is written by `github-mcp-proxy.sh` |
| `mistral.mistral_key` | Mistral key (optional; the demo runs on OpenAI, and the Mistral steps skip when it's empty) |
| `google.clientId`, `google.clientSecret`, `google.redirectUri` | Google OAuth client (optional) |
| `IdentityServer740.smtp.*` | Mailtrap SMTP (optional; set `enabled` to `true`) |

Added later, when Claude asks: `agentManagerCredentials.<agent>.{AMP_OTEL_ENDPOINT,AMP_AGENT_API_KEY}` (after you
register the agents in Agent Manager). The IS super admin password (`IdentityServer740.admin.password`) is generated
by 02.1. The full field-by-field list is §13 of the runbook,
[use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md](use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md). The Curity add-on's
block is in [features/curity/credentials.Curity.example.json](features/curity/credentials.Curity.example.json).

### Step 4: `/etc/hosts` (manual on purpose)

Copy the demo lines from [scripts/deployment/etc-hosts.wso2-demo](scripts/deployment/etc-hosts.wso2-demo) into your
own `/etc/hosts` (`sudo nano /etc/hosts`). Replace `<your-ngrok-domain>` with your domain and delete any older lines
for the same names. Then flush the DNS cache:

```bash
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
```

Claude prints the filled-in lines during pre-flight, so you can also wait for that and paste them then.

### Step 5: Paste the install prompt

Start Claude Code at the repo root and paste the whole of [prompt.txt](prompt.txt). It runs the skill
`insurance-clean-cluster-deployment`, which follows the runbook
[use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md](use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md). What happens next:

1. **Pre-flight.** Claude gives you the account checklist from Step 2, writes your values into `credentials.json`,
   creates your Pinecone index and loads the policy document into it (and confirms it has vectors), checks your tools and
   that the Colima VM has internet, and prints your `/etc/hosts` lines.
2. **Optional phases.** Claude lists the optional scenarios and asks which ones you want (the default is all):
   guardrail lab and Claude Code proxy (J, K, R), API Portal (L), login branding (M), B2B partner orgs (N),
   verifiable credentials (P), durable claims on Temporal + ICP (Q), Curity key manager, trusted browser TLS (O).
   The core is always deployed: APIM AIO, Platform Gateway, IS 7.4.0, AI Workspace + AI Gateway, ICP, the insurance
   portals, customer and internal agents, MCP, RAG, OBO and per-call cost in Moesif (K2).
3. **Phases A → R.** Claude runs each script itself and tells you which phase it's on. It stops only for things it
   can't do:
   - **Agent Manager (Phase G):** register the agents in the Agent Manager console, then paste their OTel endpoint
     and API key into the chat and say "updated". Claude syncs them. Tracing stays **off** by default (the SaaS
     span quota is small); turn it on only for an Agent Manager demo.
   - **IS Console / AI Workspace / Moesif:** only if a phase needs a check or click that has no API.
   - **Phone wallet (Phase P):** install the wallet app and scan the QR codes yourself.
4. **End of the run.** Claude runs the smoke tests (including `scripts/tools/ai-gw-smoke-test.sh`), files a
   high-value claim for the durable-workflow check, then reports:
   - the URLs and demo users for each scenario, also written to `site_passwords.json` in the repo root (see below);
   - what you still have to try in a browser or on your phone (TOTP set-up at first portal login, wallet flow, ICP SSO);
   - which phases ran, which ones you skipped, and what works and what doesn't;
   - every repo change it made, with an offer to commit them to a branch.

Keep the Mac awake for the durable-claims demo (`caffeinate -d`). Workflow timers freeze while the Mac sleeps.

### `site_passwords.json`: every site's URL and login

`site_passwords.json` in the repo root lists the login URL, usernames and passwords of every demo site: IS console
(and the gov tenant's), APIM Publisher/Dev Portal/Admin/Carbon, AI Workspace, API Portal, ICP, and the active
pack's portals (customer, employee, guardrail, B2B, gov ID, VC verifier), with which users can log in where and
whether TOTP follows. It is **git-ignored** (it holds real passwords): never commit it.

[scripts/usecase/generate-site-passwords.py](scripts/usecase/generate-site-passwords.py) `[<id>]` writes it from
`credentials.json` and the pack's `use_cases/<id>/usecase.json` + `identity.json`, so it follows the use case with no
edits. It runs automatically at the end of `setup-is-identity-resources.sh` (Phase C of the clean install),
`rotate-is-admin-password.sh` and every `deploy-usecase.sh` / `switch-usecase.sh`. Run it by hand after changing a
password in `credentials.json`.

### Known gaps on a fresh clone

A colleague's first fresh-clone install (2026-11-19) worked end to end (core, K2, P and Q on is740, with the claim
reaching an ICP human task), but hit problems the runbook didn't cover. Most are fixed in the repo now
(see [issue #1](https://github.com/WSO2SADemo/wso2_platform_k8/issues/1), merged 2026-11-28):

- the APIM chart's `wso2am-conf-secret-conf.yaml` template is committed;
- the agents get `ballerina/mcp` from Ballerina Central (the local-repository pin is gone);
- IS adaptive auth scripts are set as the IS admin (no more APP-60520);
- `13-deploy-ai-gateway.sh` mints the AI Gateway registration token itself;
- locally built images run with `imagePullPolicy: IfNotPresent`, so your build runs, not the author's Docker Hub copy;
- `02.1` handles the is740 scope clash and writes `IdentityServer740.baseUrl`; ICP registration is a deploy step;
- script 12 registers the AI Workspace organization, and script 04 makes APIM trust its own `aio` ingress certificate;
- `credentials.json_example` has `useCase.active = insurance`, so the IS set-up creates the insurance users and apps.

- each pack's gitignored `Config.toml`, ConfigMaps and secret YAMLs render from tracked `*.tmpl` templates and
  `credentials.json` (`scripts/usecase/render-local-config.py`, run by the scripts), and the portals'
  `package-lock.json` files are tracked.

- every keystore is generated by the scripts: APIM and integration keystores by script 01, is740's by 02.1
  (each `key_gen.sh` keeps an existing keystore unless `--force`);
- scripts 04 and 09 re-sync APIM's and the integrations' truststores with the current certificates
  (no more `cp.demo.choreolabs.com`).

[prompt.txt](prompt.txt) keeps a short "Known gaps on a fresh clone" list for the remaining runtime quirks (e.g. a
02.3 lookup race, Temporal memory), so Claude handles them instead of stopping.

---

## After the install: prompts for everyday use

Each prompt below triggers a repo skill (`.claude/skills/`) or script. Type it into Claude Code at the repo root.

| When | Prompt | What Claude does |
|---|---|---|
| Fresh cluster | *paste [prompt.txt](prompt.txt)* | Full clean install: platform plus insurance (above) |
| After a Colima restart, or the portal returns **503** | `Platform gateway returns 503, run the restart fix` | `scripts/deployment/fix-platform-gw-after-restart.sh` (needed after **every** Colima or gateway restart) |
| Bring the demo VM back up | `start colima for this project` | Starts the `default` profile only, fixes contexts, waits for pods, runs the restart fix, tests pod DNS |
| What's running? | `what's deployed and what's left?` | Project status, live checks, open items from the TODO files |
| Switch industry | `switch the live demo to the energy use case` (or `tax`, `insurance`) | `scripts/usecase/switch-usecase.sh <id>` (~25-30 min): tears down the active pack, removes its images, deploys the new one |
| New industry | `create a new banking use case like the insurance one` | Designs the pack with you (it asks for the workflow story in the customer's words), gives you the login hero-image prompt (you save the image as `use_cases/<id>/branding/login-hero.jpg`), scaffolds `use_cases/<id>/` (making the embedded `login-hero.webp`), deploys after your OK |
| Agent Manager demo | `turn agent tracing on` / `... off` | `scripts/usecase/agent-tracing.sh on\|off`. Turn it off afterwards (span quota) |
| Logins for every site | `regenerate site_passwords.json` | `scripts/usecase/generate-site-passwords.py`: URLs + usernames/passwords of the platform and the active pack |
| URLs to add to `/etc/hosts` | `print the hosts lines for the active use case` | `scripts/usecase/print-hosts.sh` |
| Login hero image | `give me the image prompt for the energy login page` | A ChatGPT image prompt from the pack's values |
| Verifiable credentials | `set up / debug the verifiable credentials flow` | The wallet issuer/verifier set-up on is740 |
| IS problems | `rebuild is740` / `login fails with invalid_client on the portal` | The is740 runbook skill (image, DB, identity set-up) |
| Rotated an LLM proxy key | `I regenerated the customer LLM proxy key` | Asks, then syncs the key to the live agents |
| Curity add-on | `enable Curity login for the energy portal` | `features/curity/portal-login/enable.sh <pack>`. Curity is never part of a pack |
| Product behaviour question | `how does the AI Gateway semantic cache policy work?` | Looks it up in the local WSO2 docs clones (if present) before answering |

Good habits:
- Ask in plain words; you don't need the skill name.
- Before anything destructive (teardown, IS DB recreate, key rotation), Claude asks first. Say "yes" only after
  reading what it lists.
- The demo script for each pack is in `use_cases/<id>/README.md`; the live logins are in `site_passwords.json`.

---

## Create a new industry use case with one prompt

Got a banking, telco, retail or public-sector customer? Claude can build a complete new pack for them (portals,
agents, MCP tools, guardrail lab, durable workflow, B2B orgs, branded IS login) from the insurance pack. In Claude
Code at the repo root, type:

```
Create a new industry use case "<industry>" for this demo, inspired by <customer or real-world reference>
(fictional brand only). Follow the industry-usecase skill end to end.
```

The full prompt with every option is in section I of [docs/INDUSTRY_USECASE_PLAYBOOK.md](docs/INDUSTRY_USECASE_PLAYBOOK.md).

What happens, and where Claude stops for you:

| Phase | Claude does | You do |
|---|---|---|
| A. Design | Asks for the **workflow story in the customer's words** (e.g. "claim for knee surgery for $45"), then proposes the brand, palette, the insurance→industry mapping, personas, APIs, MCP tools and the workflow | Answer, adjust, **say OK** |
| A. Login image | Gives you a ChatGPT image prompt (1536 × 1024) for the IS login page | Generate the image and save it as `use_cases/<id>/branding/login-hero.jpg` |
| B–C. Build (offline) | Scaffolds `use_cases/<id>/` with `scripts/usecase/new-usecase.py`, rewrites the business content layer by layer, runs offline checks, commits per layer | Review if you like |
| **Gate** | **Stops and waits for the login image** if it isn't there yet, checks it, makes the ≤ 28 KB WebP | Drop the image in and say "done" |
| D. Go live | After your **"go"**: switches the cluster to the new pack (`switch-usecase.sh`, ~25-30 min), registers ICP, prints the `/etc/hosts` lines, smoke-tests | Add the hosts lines |
| E. Extras | Prepares the Agent Manager Python agent folder and the Devant MCP server | The console steps it lists |

`switch-usecase.sh` refuses to start (before tearing anything down) while the login image is missing, so the
active demo never goes offline for a pack without branding.

---

## Where to read more

| You want to… | Read |
|---|---|
| See what gets deployed where | [docs/DEPLOYMENT_DIAGRAMS.md](docs/DEPLOYMENT_DIAGRAMS.md): use-case inventory, Level 0 and Level 1 diagrams |
| Follow the install by hand, phase by phase | [use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md](use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md) |
| Switch or tear down a pack | [scripts/usecase/README.md](scripts/usecase/README.md) |
| Build a new industry pack | [docs/INDUSTRY_USECASE_PLAYBOOK.md](docs/INDUSTRY_USECASE_PLAYBOOK.md) and the skill `.claude/skills/industry-usecase` |
| Demo a pack: URLs, logins, prompts | `use_cases/<id>/README.md` ([insurance](use_cases/insurance/README.md), [energy](use_cases/energy/README.md), [tax](use_cases/tax/README.md)) |
| See what's broken, worked around or still open | [use_cases/insurance/TODO.md](use_cases/insurance/TODO.md) and each pack's `TODO.md` |
| Deploy the shared platform pieces on their own | the READMEs in [docs/](docs/) (APIM + Platform GW, API Platform, AI platform, is740, verifiable credentials) |
| Add an optional add-on (Curity, …) | [features/README.md](features/README.md) |

## Rules that save you a debugging session

- **Values files with placeholders.** `__IS740_HOST__` in the gateway and is740 values files is filled from
  `credentials.json` (`ngrok.domain`) by `scripts/lib/render-values.sh`. Deploy through the scripts, never with
  `helm` directly. If your ngrok domain changes, redeploy the Platform Gateway.
- **After any Colima or gateway restart**, run `scripts/deployment/fix-platform-gw-after-restart.sh` before trusting
  the Platform Gateway. Pods look healthy while it returns 503.
- **APIM "Communications link failure"** while MySQL is up: delete the APIM pod once, and it starts cleanly.
- **Never commit** `credentials.json`, recreated secret YAMLs, `Config.toml` files or keystores. They're gitignored.

## Repo layout

- `k8_deployments/`: Helm charts and values (APIM AIO, gateways, IS, ICP, Temporal, …)
- `scripts/deployment/`: cluster-wide deployment scripts, numbered in run order
- `scripts/wso2_component_configurations/`: reusable configuration scripts (key managers, IS resources, …)
- `scripts/usecase/`: deploy, tear down, switch and scaffold industry packs
- `use_cases/<name>/`: one folder per use case (industry packs insurance, energy, tax; plus travel, b2b, …) with its
  integrations, UIs, APIM artefacts and scripts
- `features/<product>/<feature>/`: optional add-ons for a specific demo, each with `enable.sh` / `disable.sh` /
  `test.sh`. Never part of a use-case pack
- `image_builders/`: custom image build contexts (arm64 APIM, IS, ICP, gateways)
- `generic_keystores_secrets/`, `secret-config/`: keystore and secret templates. The real files are gitignored and
  generated per environment
- `.claude/skills/`: Claude Code runbooks for this repo (clean install, pack switch, is740, Platform GW restart fix, …)

# Use-case packs: deploy, tear down and switch industries

The demo platform (IS 7.4.0, APIM AIO, Platform Gateway, AI Workspace + AI Gateway, ICP, Temporal, API Portal)
stays installed. A **use case** (an industry: insurance today) is everything that sits on top of it: users,
groups, roles, apps and agents in IS; APIs, MCP servers and scopes in APIM; Platform Gateway APIs; AI Workspace
proxies and policies; Ballerina integrations and React UIs in Kubernetes; databases. Only one use case is
deployed at a time.

Each use case is described by `use_cases/<id>/usecase.json`. It lists what the use case **owns** on every
product (teardown removes exactly that) and its ordered **deploy steps** (deploy runs them). Anything not
listed belongs to the shared platform and is never touched.

| Script | What it does |
|---|---|
| `status-usecase.sh <id>` | Read-only: present/absent for every listed artefact |
| `teardown-usecase.sh <id>` | Removes the use case through the REST APIs. `DRY_RUN=1` previews |
| `deploy-usecase.sh <id>` | Runs `deploy.steps` in order, logs to `$TMPDIR/usecase-<id>-<step>.log`; `--list`, `--from <step>`, `--only <step>`, `--reuse-images` |
| `switch-usecase.sh <id>` | Teardown of the active use case (`credentials.json → useCase.active`), removal of its Docker images, then deploy of `<id>`; `--yes`, `--reuse-images`; `KEEP_IMAGES=1` keeps the old images |
| `remove-usecase-images.sh <id> [--dry-run]` | Removes the local Docker images whose name contains `<id>` (refuses the active pack, skips images a pod uses), then `fstrim` so Colima returns the space to macOS. Run by the switch |
| `snapshot-ai-workspace.sh <id>` | Exports the use case's AI Workspace project (run by teardown) to `use_cases/<id>/.state/` (gitignored) |
| `restore-ai-workspace.sh <id>` | Deploy step: re-applies hand-made proxies and policies from the newest export |
| `audit-usecase.sh <id> [--files]` | Read-only, ~6 min: searches IS, APIM, AI Workspace, API Portal, Kubernetes (names + ConfigMap data), Helm values, MySQL, ICP and credentials.json for the manifest's `audit.terms` / exact names. After a teardown a clean platform has 0 HITs (`audit.keep` lists what stays on purpose); `--files` adds platform-script lines |
| `check-identity.sh <id>` | Offline: the manifest's identity lists vs `use_cases/<id>/identity.json` (what `setup-is-identity-resources.sh --usecase <id>` creates) |
| `generate-site-passwords.py [<id>] [--out <file>]` | Writes `site_passwords.json` (repo root, git-ignored): URL + usernames/passwords of every platform site and of the pack's portals, derived from `credentials.json` and the pack's `usecase.json` (`hosts`, `vc`) + `identity.json` (login apps by `allowedOrigins`, role → group → members, B2B orgs, TOTP). Run at the end of every `deploy-usecase.sh` (so switches too), by `setup-is-identity-resources.sh` and `rotate-is-admin-password.sh` |
| `print-hosts.sh [<id>\|--all]` | `/etc/hosts` lines for the platform + use case(s) (from the manifests' `hosts`) and the names your `/etc/hosts` still lacks |
| `claude-code-proxy.sh <id>` | Deploy step: the use case's own Claude Code proxy from `claudeCode.definition`, its key, and the Claude Code demo client's `settings.local.json` |
| `github-mcp-proxy.sh <id>` | Deploy step (packs with a `githubMcp` section, today retail): GitHub MCP proxy `githubmcp` from `githubMcp.definition` — PAT `github.mcpPat` upstream, is740 M2M app `ClaudeCodeGitHubMcp` (mcp-auth), `mcp-acl-list` tool allowlist — plus the demo client's `.mcp.json`, `.claude/github-mcp-token.sh` (headersHelper, copy of `github-mcp-token.sh`) and `settings.local.json` (`enabledMcpjsonServers`, `deniedMcpServers` hiding claude.ai connectors). Verifies 401 / allowlist / denied tool |
| `agent-tracing.sh on\|off\|status` | Agent Manager tracing switch for every pack (`credentials.json AgentManager.tracingEnabled`, default off). Only customer agents trace (`AgentManager.tracedAgents`, default `*_customer_agent`). Turn it on for an Agent Manager demo, off afterwards: the SaaS span quota is small. Live agents get the ConfigMap + restart, no rebuild. See `use_cases/insurance/TODO.md` (2026-11-25) |
| `register-icp-integrations.sh <id>` | Deploy step `icp-register`: registers the pack's 4 agent/relay integrations with ICP and writes their runtime secret into the local `Config.toml`/config-map (a teardown deletes them). Idempotent |
| `render-local-config.py <id> [--list\|--force]` | Creates the pack's gitignored `Config.toml` / `config-map-*.yaml` / `ballerina-*-secrets.yaml` from the tracked `*.tmpl` next to them and `credentials.json` (`{{cred:path}}`, `{{b64cred:path}}`, `{{repo}}`). Never overwrites an existing file unless `--force`. Run automatically by `deploy-usecase.sh`, the pack scripts 01/12/13/17/20/30 and the ICP registration helpers, so a fresh clone or a newly scaffolded pack needs nothing by hand |
| `make-classic-api-twin.py <use_cases/<id>/apim_artefacts/Platform<X>API> [--forward-auth]` | Classic-gateway twin `<X>API` of a Platform API (same swagger/backend, no gatewayType, Published, API-level CORS; `--forward-auth` allows `X-Forwarded-Authorization`). Then add it to 02.1 (import), 09 (subscriptions), `usecase.json` `apim.apis` and the portal's `API_BASES.classic` |
| `make-platform-api-twin.py <use_cases/<id>/apim_artefacts/<X>API>` | Reverse: Platform Gateway twin `Platform<X>API` of a classic API (gatewayType APIPlatform, Created, no API-level CORS). Then add a `deploy_platform_api` call with its scope map to 02.3 and the handle to `usecase.json` `apiPortal.apis` (script 27 publishes every `Platform*` artefact). Every pack's APIs all exist on both gateways since 2026-11-30 |

### Two Publisher views: classic vs Platform (deploy step `publisher-roles`)

`scripts/wso2_component_configurations/configure-apim-publisher-roles.sh [--check]` sets APIM Publisher access
control by each API's `gatewayType`: classic-gateway APIs/MCP servers → role `classic`, Platform Gateway APIs
(`APIPlatform`) → role `platform`. Users `classicadmin` / `platformadmin` (+ Internal/creator, publisher,
subscriber; password `credentials.json → publisherUsers.password`, default `Test@123`) each see only their gateway's
APIs at https://aio.demo.choreolabs.com/publisher; `admin` still sees everything. Roles and users live in the APIM
user store (platform, never torn down); the step re-applies the access control after every pack deploy. The Dev
Portal (classic APIs, Published, apps + subscriptions from step `devportal-apps`) and the API Portal (Platform APIs,
step `api-portal`) are unchanged. The Publisher's lists can lag the change by a few seconds (search index).

## Teardown order

0. Export the AI Workspace project.
1. Kubernetes: deployments (+ the c2c HPAs that scale them — not listed in the manifest), services, ingresses,
   configmaps, secrets.
2. ICP (only while ICP runs): SSO group mappings → group-role mappings → groups → roles, then the project's
   runtimes → integrations (components) → the project. Their cached ids/secrets in credentials.json are cleared
   in step 7, so the deploy registers fresh ones. (ICP's GraphQL rejects UUIDs passed as `$variables` in these
   mutations — "Syntax Error: Expected Name" — so the ids are inlined.)
3. APIM: subscriptions → DevPortal apps → APIs (Platform Gateway APIs are undeployed with them) → MCP servers →
   shared scopes.
3b. API Portal: the manifest's `apiPortal` entries (token: password grant as the IS admin on the API-Portal app).
4. AI Workspace: every proxy of the project except `aiWorkspace.retain` (empty for insurance — the Claude Code proxy
   belongs to the use case too).
5. IS: B2B organizations (their users first if IS refuses), apps (+ their application-audience roles), leftover
   roles, agents, groups, users, the use case's API resources and the APIM shared scopes left in
   `User-defined-oauth2-resource`.
6. MySQL databases/users.
7. credentials.json: the use case's `IdentityServer740` entries (backup in `~/k8s-backups/`).

Kept on purpose: LLM providers, Moesif, Pinecone content, the VC issuer side (gov org, Personal Wallet
connection, presentation definition, `citizen` group), and Agent Manager.

**Agent Manager is manual by decision.** The user registers a use case's agents in the Agent Manager console
(tracing on Cloud SaaS, evaluation on the self-hosted AMP), pastes each agent's OTel endpoint and API key into
`credentials.json → agentManagerCredentials.<agent>`, and tells Claude it is updated. Claude then syncs it with
`scripts/wso2_component_configurations/configure-agent-manager-integration.sh` (the agents' deploy steps also
run it). Neither teardown nor deploy calls Agent Manager.

## Things learned building it (2026-11-19)

- **AI Workspace proxy keys can't be supplied.** The Platform API ignores an `apiKey` value and always generates
  one, so a recreated proxy gets a new key. Restore writes it to `aiWorkspace.proxyKeys[<id>]` in credentials.json
  and the consumers (relay, agents, UIs) are deployed after the restore step.
- **`POST /llm-proxies/{id}/deployments/undeploy` returns 405** on this Platform API version; `DELETE` of the
  proxy removes its deployments anyway (the gateway answers 404 on its context right after).
- **APIM key managers / IS apps:** see `docs/README_is740_deployment.md` for the 412 key-mapping clean-up and the
  adaptive-script scope.
- Hand-made AI Workspace configuration (lab proxies 4/5, the dummy proxy, policies added in the UI) only
  survives because of the export; keep `.state/` until the next deploy has finished.

## Disk space (Colima)

Every pack builds ~10 images (5 Ballerina, 3 React UIs, B2B landing, workflow) plus BuildKit cache. Before a
switch check `df -h ~` (Mac) and `colima ssh -- df -h /` — a deploy needs ~10 GB free. 2026-11-23 the tax deploy
stopped at `ai-gw-relay` with "No space left on device" at 3.7 GB free. Reclaim:
`docker builder prune -af` (36 GB of build cache that time) then `colima ssh -- sudo fstrim -av`; the switch
itself now removes the previous pack's images. Leave `docker volume prune` alone: the volumes hold database data.

## Reusing images on a redeploy (`--reuse-images`)

Most of a redeploy is image builds (3 React UIs, the B2B landing, 5 Ballerina packages). Every build records a
hash of its inputs in `~/.cache/wso2-demo-builds/` (`scripts/lib/build-cache.sh`). With `--reuse-images` (or
`REUSE_IMAGES=1`) a build is skipped when its hash is unchanged and the image is still in the local Docker daemon
(for Ballerina also `target/kubernetes/`). Inputs include what is baked into an image — a UI's `.env` (IS client
ids), the B2B landing's `config.js` — so a recreated IS app still forces that UI's rebuild. Runtime config
(ConfigMaps, secrets, `Config.toml`) is applied separately and is not part of the hash. The first deploy after
this change records the hashes; reuse starts from the next one.

## Claude Code proxy (generic, every use case)

The Claude Code proxy is generic: a web developer's coding assistant, the same in every use case (don't theme it
per pack). One definition, `scripts/lib/claude-code/claudecodeproxy.json`: token rate limit (300,000 prompt tokens a
minute) → regex guardrail (`claude-code-demo` folder only) → prompt decorator (web development only, other requests
politely declined) → llm-cost. Only the context differs: `/<id>/claudecodeproxy`. The `claude-code-proxy` deploy
step creates and deploys it (or re-applies the definition's policies when an older export restored themed ones),
mints a key into `claude.codeProxy.<id>.apiKey`, and rewrites `ANTHROPIC_BASE_URL` + the `X-API-Key` header in the
file at `credentials.json → claude.codeDemoSettingsFile`. Teardown deletes it, so the Claude Code demo is offline
while no use case is active. A new industry needs nothing: its manifest points at the shared definition.

**GitHub MCP for the same Claude Code project (optional, retail today).** A pack's `usecase.json` `githubMcp`
section + `ai_workspace/githubmcp.json` + deploy step `github-mcp-proxy` (after `claude-code-proxy`) add a GitHub
MCP proxy with a read-only tool allowlist. Teardown deletes the proxy with the project, but the is740 app
`ClaudeCodeGitHubMcp` and `credentials.json github.*` stay. The restore PUT keeps the stored PAT, because the
Platform API keeps an upstream auth value that an update leaves empty. PAT steps, the full layer table and the demo
flow: `use_cases/retail/README.md` → "Claude Code + GitHub MCP through the AI Gateway". To add it to another pack,
copy those two pieces and the step.

## Adding an industry

Packs today: `insurance`, `energy` (Solara Energía), `tax` (Civica Tax Agency, active since 2026-11-23).
Each pack also has a Python agent for Agent Manager Cloud (one repo, [`ramindu90/amp-python-agents`](https://github.com/ramindu90/amp-python-agents),
folder = pack id = AMP Project Path) and an MCP server on Devant (`ramindu90/iPaaSMocks`, folder `<id>mcp`) —
playbook G.1/G.2, skill `industry-usecase` Phase E.

Full step-by-step (design incl. the workflow story, scaffold, 7 rewrite layers, go-live failures and fixes,
switching between packs): `docs/INDUSTRY_USECASE_PLAYBOOK.md`.


Skill `industry-usecase` (design with the user → scaffold → rewrite → verify → switch). The scaffold step:

```bash
scripts/usecase/new-usecase.py <id> --brand "<Brand Name>" --primary '#rrggbb' --accent '#rrggbb' \
  [--industry "<hero text>"] [--hero-prompt use_cases/<id>/branding/hero-prompt.json] [--short abcd] [--dry-run]
```

It copies the source pack (`--from`, default insurance) as directed by the source manifest's `scaffold`
section — `brand`/`brandDisplay`/`short`/`typos` (the source's spellings), `external` (files the source owns
outside its directory: insurance's `use_cases/b2busecase` → `<id>/b2b_portal`, `scripts/tools/ai-gw-smoke-test.sh`
→ `<id>/scripts/`, `../..` depth fixed), `exclude`, `review` — renaming ids, brand and the short prefix
(`insu_` → `<short>_`, IS scope/role names are tenant-unique) in contents and paths. It sets the manifest id,
displayName, audit terms and its own `scaffold` section (so the new pack can be a source too), the palette,
heroPrompt and `login-hero.webp`, and writes README.md, TODO.md and REVIEW.md (source domain words per file
still to rewrite). Nothing on the cluster or in credentials.json is touched. Tested 2026-11-21 with a
throwaway pack: 230 files, ~2,700 renames, all 33 deploy steps + smoke resolve, JSON / `bash -n` clean.

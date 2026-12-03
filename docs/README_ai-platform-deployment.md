# AI Workspace + AI Gateway Deployment

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


Deploys WSO2's standalone **AI Platform** product (control plane: "AI Workspace";
data plane: "AI Gateway") into this cluster — separate from APIM and from the
APIM Platform Gateway (`05.1-deploy-platform-gateways.sh`), though the gateway
runtime is the same Helm chart both use.

Product docs (local checkout, not part of this repo):
`/Users/ramindu/wso2/libs/rfp-tool/docs/docs-api-platform/en/docs/ai-workspace/1.0.0/`

## Why a separate control plane from APIM

"AI Workspace" and "APIM" are two different WSO2 products that happen to share
the `gateway` Helm chart (`oci://ghcr.io/wso2/api-platform/helm-charts/gateway`)
for their data-plane runtime:

| | Control plane | Gateway connects to |
|---|---|---|
| APIM Platform Gateway | APIM AIO (`aio.demo.choreolabs.com`) | `05.1-deploy-platform-gateways.sh` → namespace `selfhosted-gw` |
| AI Workspace + AI Gateway | AI Workspace (`ai-workspace` namespace, deployed by `12-deploy-ai-workspace.sh`) | `13-deploy-ai-gateway.sh` → namespace `ai-gw` |

Don't point one gateway at the other's control plane — same chart, different
registration tokens and encryption keys, not interchangeable.

## What gets deployed

```
namespace: databases       ai-workspace-postgres        (new Postgres pod — AI Workspace needs
                                                          Postgres/SQL Server, not MySQL)
namespace: ai-workspace     ai-workspace-platform-api    (control plane API, port 9243)
                            ai-workspace-ai-workspace    (control plane UI/BFF, port 9643)
                            Ingress: https://<AIW_HOST>/ai-workspace/
namespace: ai-gw            ai-gw-gateway-controller     (connects to platform-api)
                            ai-gw-gateway-runtime        (the actual Envoy-based AI gateway,
                                                          port 18443, LoadBalancer service —
                                                          not the chart default 8443, see
                                                          "Known issues")
```

## New files in this repo

| File | Purpose |
|---|---|
| `k8_deployments/ai-workspace-database/postgres-deployment.yaml` | Single-pod Postgres (PVC + Service + Deployment), same pattern as `k8_deployments/am-is-database/mysql-deployment.yaml`. Reads `POSTGRES_USER`/`POSTGRES_PASSWORD`/`POSTGRES_DB` from a Secret (`ai-workspace-postgres-credentials`) created by the deploy script — not hardcoded, unlike the MySQL manifest's plaintext `root` password. |
| `scripts/deployment/ai-workspace-min.yaml` | Helm values for the `ai-workspace` umbrella chart (`platform-api` + `ai-workspace-ui` subcharts). Schema was verified against the actual pulled chart (`helm pull oci://ghcr.io/wso2/api-platform/helm-charts/ai-workspace --version 1.0.0`), not just the product docs' example. Static config only — OIDC issuer/client ID, secret names, and hostnames are injected at deploy time via `--set`. Also overrides both subcharts' `claimMappings.organization` from the chart default `organization` to `org_id` — Asgardeo issues the org identifier under `org_id`, and without this override every authenticated call fails with 401 "organization claim not found in token" (hit this for real, see "Claim mappings" below). |
| `scripts/deployment/ai-gw-min.yaml` | Helm values for the `gateway` chart, same shape as `scripts/deployment/platform-gw-min.yaml` (05.1's file) but pointed at `ai-workspace-platform-api.ai-workspace.svc.cluster.local:9243` instead of `aio.demo.choreolabs.com`, with its own encryption-key secret name (`ai-gw-encryption-keys`) and fullname (`ai-gw`). Also registers Asgardeo as a JWT key manager for MCP/LLM proxy traffic via `config_toml` — see "Asgardeo as a JWT key manager" below. |
| `scripts/deployment/12-deploy-ai-workspace.sh` | Deploys the control plane only (Postgres, schema, `platform-api`, `ai-workspace-ui`, Ingress). Interactive-prompt style copied from `05.1-deploy-platform-gateways.sh`. |
| `scripts/deployment/13-deploy-ai-gateway.sh` | Deploys the gateway runtime only, connected to the control plane from `12-`. Split out from `12-` so a gateway can be (re)deployed — including adding a second one later — without touching the control plane. Prompts for the registration token + Moesif key, same style as `05.1`. |
| `scripts/wso2_component_configurations/setup_ai_workspace_asgardeo_app.sh` | Automates the Asgardeo setup below (API Resource + OIDC app + authorization + RBAC role + user assignment) using the M2M app already in `credentials.json`, and saves the result back into `credentials.json` under `AIWorkspaceOIDC`. |
| `docs/README_ai-platform-deployment.md` | This file. |

## Running it

Two scripts, run in order — split so a gateway can be added/redeployed later
without re-touching the control plane.

### 1. `12-deploy-ai-workspace.sh` — control plane

```bash
./scripts/deployment/12-deploy-ai-workspace.sh
```

Prompts, in order:

1. **AI Workspace hostname** (default: `AIWorkspaceOIDC.hostname` from
   `credentials.json` if present, else `aiworkspace.demo.choreolabs.com`) — used to build
   the OIDC redirect/logout URLs it prints next.
2. If `credentials.json`'s `AIWorkspaceOIDC` block is already fully populated
   (org, Client ID, Client Secret — written by
   `setup_ai_workspace_asgardeo_app.sh`), those become the defaults for the
   next prompt and the manual Asgardeo instructions are skipped. Otherwise it
   prints the manual steps (see "Asgardeo setup" below) and pauses for you to
   do them.
3. **Asgardeo organization name**, **OIDC Client ID**, **OIDC Client Secret**
   — each shown as `[default]` when pre-filled from `credentials.json`; press
   Enter to accept, or type a different value to override.
4. Confirmation summary → `[y/N]`.
5. Deploys cert-manager if missing, then Postgres, then applies the AI
   Workspace Postgres schema (see "Postgres schema" below), then the AI
   Workspace control plane and its Ingress.

Re-running the script upgrades the release in place. Postgres credentials and
the encryption-key secret are generated once and never rotated on re-run
(same "don't touch it if it exists" pattern as 05.1's platform gateway
encryption key).

Once it finishes, add the `/etc/hosts` + CoreDNS entries it prints. **No need
to go create a gateway in the AI Workspace UI** — `13-deploy-ai-gateway.sh`
now does that for you (see below); this used to say to go to **AI Gateways →
+ Add AI Gateway** here, but that manual step is exactly what caused the
`:8443`-vs-`:18443` bug documented in that section's "Known issues" entry.

### 2. `13-deploy-ai-gateway.sh` — gateway runtime

```bash
./scripts/deployment/13-deploy-ai-gateway.sh
```

**Gateway record/endpoint registration is fully automated — no AI Workspace
UI step required for that.** Earlier versions of this script required
logging into the UI, clicking **+ Add AI Gateway**, typing the gateway's URL
by hand, and pasting back a one-time registration token. The endpoint half
of that is gone: the script now calls the Platform API directly (same
`client_credentials` + `AIWorkspaceOIDC` pattern
`use_cases/insurance/scripts/02-create-and-deploy-ai-api.sh` uses) to
create/self-heal the gateway record itself, with the correct endpoint
(`ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443`) baked in. See the
script's own header comment for the full rationale; short version: the UI
form's URL field is pre-filled with the chart's default example
(`https://localhost:8443`), which is *not* this repo's actual port (see
"Known issues" below) — a human filling that form had no reason to know to
override it, and the resulting drift never self-corrects. This repo hit it
for real (a stale `:8443` sat unnoticed for 2+ days on an already-Active,
already-serving-traffic gateway) before this automation existed.

**The registration TOKEN, however, is entered manually** — same UX as
`05.1-deploy-platform-gateways.sh`'s platform gateway token (see that
script's docs below): prompted every run, defaulting to `credentials.json`'s
`aiGateway.registrationToken` (Enter to reuse). This used to be auto-minted
via the Platform API and silently reused forever once `ai-gw-secrets`
existed (see the old step 4 description this replaces); switched to manual
entry so rotating it doesn't require deleting a Secret first. Generate/rotate
one via the Platform API (`POST /gateways/{id}/tokens`, `ap:gateway:manage`
scope) or the AI Workspace UI, paste it into the prompt, and save it to
`credentials.json` for next time.

> **Don't hand-patch `ai-gw-secrets`' `token` key to rotate this — it's
> dead and does nothing.** The value that actually matters
> (`APIP_GW_CONTROLLER_CONTROLPLANE_TOKEN`) is a literal `--set` value on
> the Deployment, set from `credentials.json`'s `aiGateway.registrationToken`
> by this script. Always rotate via `credentials.json` + re-running this
> script (or scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh), never via
> `kubectl patch secret` — see "Known issues" below for the full story and
> what it looks like when you get this wrong (`ai-gw-controller` crash-loops
> on a `401` that looks like an invalid token even when it isn't).

On every run, the script:

1. Ensures `AIWorkspaceOIDC` has the `client_credentials` grant enabled
   (same Phase 0 check as script 02 — can't assume script 02 already ran,
   since it's insurance-specific and runs much later).
2. Gets a Platform API token (`ap:gateway:manage`) and port-forwards to
   `ai-workspace-platform-api:9243` (no external Ingress on that service).
3. `GET`s the gateway (`onprem-ai-gw`, a fixed ID) — creates it via `POST`
   if missing, or **self-heals its `endpoints` field via `PUT`** if it's
   drifted from the correct value (covers exactly the stale-`:8443` case,
   automatically, on every future run — not just at first creation).
4. **Prompts for the registration token** — defaults from `credentials.json`'s
   `aiGateway.registrationToken` if present (`[from credentials.json, Enter
   to reuse]`); Enter accepts it, or type a different value to override.
   Required (unlike the Moesif key below) — aborts if left empty. Generate
   or rotate a token via the Platform API (`POST /gateways/{id}/tokens`,
   `ap:gateway:manage` scope) or the AI Workspace UI.
5. Prompts for a **Moesif key** — defaults from `credentials.json`'s
   `AIMoesif.key` if present (prompt shows `[from credentials.json, Enter to
   reuse]`); Enter accepts it, or type a different value to override.
   Optional — leave both the file and the prompt empty to skip Moesif
   entirely.

   Unlike 05.1's `gatewayRuntime.deployment.env.moesifKey` (a literal value
   embedded directly in the pod spec, visible via `kubectl get pod -o yaml`),
   this goes into its own dedicated Secret, `ai-gw-moesif-secret`
   (`MOESIF_KEY` key), which `ai-gw-min.yaml` references via
   `gatewayRuntime.deployment.extraEnv` + `secretKeyRef` — same pattern
   already used for the registration token. Re-created on every run (not a
   "generate once" credential), so entering a different key on a later run
   replaces it. Deliberately a separate Secret/key from APIM's Moesif key
   (`credentials.json`'s `APIPlatformMoesif.key`, read by
   `05.1-deploy-platform-gateways.sh`, still passed as a literal `--set`
   value — different gateway, different Moesif application, never
   converted to the secretKeyRef pattern since it wasn't broken and doing so
   was out of scope). Verified against the actually *deployed* chart version
   (`helm pull oci://.../gateway --version 1.2.2`), not the vendored
   `k8_deployments/api-platform-helm-gateway-1.1.2/` copy — see the warning
   below about why that distinction matters.

   Unlike 05.1's `gatewayRuntime.deployment.env.moesifKey` (a literal value
   embedded directly in the pod spec, visible via `kubectl get pod -o yaml`),
   this goes into its own dedicated Secret, `ai-gw-moesif-secret`
   (`MOESIF_KEY` key), which `ai-gw-min.yaml` references via
   `gatewayRuntime.deployment.extraEnv` + `secretKeyRef` — same pattern
   already used for the registration token. Re-created on every run (not a
   "generate once" credential), so entering a different key on a later run
   replaces it. Deliberately a separate Secret/key from APIM's Moesif key
   (`credentials.json`'s `APIPlatformMoesif.key`, read by
   `05.1-deploy-platform-gateways.sh`, still passed as a literal `--set`
   value — different gateway, different Moesif application, never
   converted to the secretKeyRef pattern since it wasn't broken and doing so
   was out of scope). Verified against the actually *deployed* chart version
   (`helm pull oci://.../gateway --version 1.2.2`), not the vendored
   `k8_deployments/api-platform-helm-gateway-1.1.2/` copy — see the warning
   below about why that distinction matters.

   **Because it's a secretKeyRef, not a literal, the pod spec never changes
   when only the secret's *content* changes — helm has nothing to diff and
   won't roll the deployment on its own.** Hit this for real: updated the
   secret with a real key, `helm upgrade` reported success, and the running
   container was still holding the old empty value until an explicit
   restart. The script now always runs `kubectl rollout restart
   deployment/ai-gw-gateway-runtime` right after the helm step, specifically
   because of this. (05.1 doesn't need this — it still uses the literal
   `--set` value, which *does* produce a pod-spec diff helm detects on its
   own.)
6. Confirmation summary → `[y/N]` — shows the gateway ID/endpoint (and
   whether it was just created or already existed), a masked preview of the
   registration token, and the Moesif key status.
7. Deploys cert-manager if missing (in case this script somehow runs before
   `12-` ever did), then the gateway.

Re-running upgrades the release in place; only the encryption-key secret is
generated once and never rotated on re-run — the registration token is
re-entered (or reused via the `credentials.json` default) on every run (see
step 4 above). This script always manages exactly the one fixed gateway ID
(`onprem-ai-gw`), so re-running never creates a second gateway. To run a
second, independent gateway, copy this script under a new name with
different `GW_ID`/`GW_RELEASE`/`GW_NAMESPACE`/secret names.

**Setting the Moesif key (step 5 above) did not actually enable analytics —
the `[analytics]` block was entirely missing from `config.toml`.** Confirmed
live: `ai-gw-config`'s rendered `config.toml` had zero `analytics`/`moesif`
occurrences even with `ai-gw-moesif-secret`/`MOESIF_KEY` fully wired up as
described in step 5 — the chart's `gateway-config.yaml` ConfigMap template
(verified against the actually-deployed 1.2.2 chart via `helm pull`, not the
vendored 1.1.2 tree) only emits `[analytics]` at all when
`gateway.config.analytics` is set in values, and `ai-gw-min.yaml` never set
it. `MOESIF_KEY` is only read (`os.Getenv("MOESIF_KEY")`) inside the Moesif
publisher's constructor, which is never called without that block — so the
key sat there doing nothing, silently, for however long the gateway had been
running. Fixed by adding a `gateway.config.analytics` block to
`ai-gw-min.yaml`: `enabled: true` plus
`publishers.moesif.application_id` set to a placeholder (`config.go`'s
`validateAnalyticsConfig` requires it non-empty, but the real value always
comes from the `MOESIF_KEY` env var above, which the publisher prefers over
the config value whenever set). `enabled_publishers`/`publish_interval`/etc.
were left unset — the policy-engine's own `defaultConfig()` already defaults
`enabled_publishers` to `["moesif"]` and fills sane non-zero defaults for the
rest. See `docs/ai-gateway/1.1.0/analytics/moesif-analytics/` for the
documented schema (its `[[analytics.publishers]]`/`type=`/`settings.*` shape
doesn't match what the chart's template actually renders — same
docs-vs-chart drift pattern as the `_v0`/`_v1` mismatch below; the real shape
is `[analytics.publishers.<name>]` with flat keys). Confirmed live
afterward: `[analytics]`/`[analytics.publishers.moesif]` now present in
`ai-gw-config`, and `ai-gw-gateway-runtime`'s logs show `"Moesif publisher
added"` on startup with 0 restarts.

**Control plane host must include the port — there is no separate `port`
field.** `ai-gw-min.yaml` sets `gateway.controller.controlPlane.host:
"ai-workspace-platform-api.ai-workspace.svc.cluster.local:9243"` (port
embedded, colon-separated), not a separate `host`/`port` pair. Hit this for
real: an earlier version set them as two separate keys (matching the AI
Workspace product docs' own Kubernetes example, `--set
controlPlane.host=... --set controlPlane.port=...`), and the controller
silently connected on the default port 443 instead — sat retrying forever
with `dial tcp ...:443: i/o timeout`, no error surfaced anywhere except the
controller's own logs. Confirmed by pulling the actually-deployed chart
version (`helm pull oci://ghcr.io/wso2/api-platform/helm-charts/gateway
--version 1.2.2`) and reading its real template — chart 1.2.2's own
values.yaml comment says it outright: *"host: Used directly as the
HTTPS/WSS authority... 443 is assumed if omitted."* There's no `port` key in
this chart version's schema at all.

⚠️ **The vendored `k8_deployments/api-platform-helm-gateway-1.1.2/` source
tree is a different, older chart version than what's actually deployed
(1.2.2) — this is what caused the bug above (the docs/schema had already
changed between versions).** Don't trust it for anything version-sensitive
without cross-checking against `helm pull` of the exact version being
deployed. It's fine for things confirmed unchanged between versions (like
`moesifKey` above), but verify before relying on it for anything else.
`scripts/deployment/platform-gw-min.yaml` (05.1's APIM gateway) has this
exact same separate-host/port pattern and is likely only "working" by
coincidence — `aio.demo.choreolabs.com:443` happens to hit the Nginx Ingress rather
than the intended `9443` directly. Not fixed here (out of scope, already in
active use), but worth knowing.

## Custom gateway image (LLM routing policies) — 2026-10-21

`semantic-model-routing`, `time-based-model-routing`, `cost-based-model-routing` and `intelligent-model-routing`
are in the Policy Hub, but no published gateway image includes them (checked 1.2.0, 1.2.1, 2026.09.24 and the
`main-*` dev builds). The gateway is therefore a custom build made with the `ap` CLI (v0.9.1):

| Piece | What |
|---|---|
| `k8_deployments/ai-gw-custom-build/build.yaml` | Stock 1.2.1 policy set, each pinned to the exact version the 1.2.1 image ships (from its `/app/build-manifest.yaml`), plus the four routing policies. vs stock 1.2.0 only four patch bumps (pii-masking-regex 1.0.4, aws-bedrock-guardrail 1.2.0, openai-to-anthropic/gemini 0.9.1). |
| `scripts/deployment/13a-build-custom-ai-gateway-image.sh` | Installs `ap` into `~/.wso2ap/bin`, builds `wso2demo/ai-gw-routing-gateway-{controller,runtime}:1.2.1` into the local Docker (= k3s's image store on Colima; never pushed), retries up to 5×. Skips if the images exist (`--force` to rebuild). Called by `13-deploy-ai-gateway.sh`. |
| `scripts/deployment/ai-gw-min.yaml` | `gateway.controller.image` / `gateway.gatewayRuntime.image` → the custom images, `pullPolicy: IfNotPresent`; `gateway.config.controller.policies.definitions_path: /app/policies`. |
| `scripts/tools/ai-gw-smoke-test.sh` | 13 behavioural checks across the insurance proxies; exit code = failures. |

Gotchas:
- **Don't pass `--platform` to `ap gateway image build`** — it then builds with buildx and tries to PUSH to
  `docker.io/<repository>` instead of loading locally.
- The builder downloads ~58 Go modules per run; an occasional proxy.golang.org stall trips its per-module timeout on
  a random module. Not a policy problem — retry (13a does).
- **`definitions_path`**: the builder puts all definitions (stock + custom) in `/app/policies`, but the chart default
  `./default-policies` holds only the stock set. With the default, the runtime has the routing policies compiled in
  while the controller pushes a 54-policy manifest to AI Workspace (so they can't be attached). Now 58.
- **`requestModel`**: the routing/round-robin policies need to know where the model sits (`payload`, `$.model`).
  The 1.2.1 controller never fills it from the provider template for App LLM proxies.
  `model-(weighted-)round-robin` v1.1.1 accept it as a normal param (workaround, set via the Platform API);
  the 0.9.x routing policies reject it as a param (`additionalProperties: false`) → their proxies don't build (500).
  A controller patch layer that gives the definitions a default (`k8_deployments/ai-gw-custom-build/controller-patch/`,
  images `…-controller:1.2.1-patch1/2`) did **not** help and was rolled back; it is kept only for reference.
- Rollback to stock: `helm rollback ai-gw 23` (stock 1.2.0); pre-upgrade snapshot in `~/k8s-backups/ai-gw-1.2.0-*`.

## Postgres schema

The `ai-workspace` chart ships no migration Job or init container. The
`platform-api` binary self-manages a SQLite database, but for Postgres/SQL
Server it expects the schema to already exist — confirmed by hitting it for
real: a fresh Postgres came up fine, but `platform-api` crash-looped with
`relation "organizations" does not exist (SQLSTATE 42P01)`.

The schema file itself lives **inside the platform-api container image**, not
in this repo — there's a dialect-specific one per supported database
(`schema.postgres.sql`, `schema.sqlite.sql`, `schema.sqlserver.sql`; the
plain `schema.sql` is the SQLite one and is **not** valid Postgres — it uses
`DATETIME`, which Postgres doesn't have). The deploy script now:

1. Runs a throwaway pod from the exact same `platform-api` image the chart
   deploys (`PLATFORM_API_IMAGE`, pinned to the version the `ai-workspace`
   chart's `platform-api` subchart pulls — check/update it if
   `AIW_CHART_VERSION` changes).
2. `kubectl cp`s `/app/internal/database/schema.postgres.sql` out of it.
3. `kubectl cp`s it into the Postgres pod and applies it via `psql`.

Every `CREATE TABLE`/`CREATE INDEX` in that file uses `IF NOT EXISTS`, so this
step runs unconditionally on every deploy/re-deploy — safe, idempotent, no
existence check needed. Extracting from the live image instead of vendoring a
copy in this repo means it can't silently drift out of sync with whatever
chart version is actually being deployed.

## Claim mappings (organization claim)

Hit this for real, end to end, after everything else was already working:
login would succeed, the token would carry the right `ap:*` scopes, but every
Platform API call still failed with `401` — `"organization claim not found in
token"`.

The `platform-api`/`ai-workspace-ui` charts default
`config.auth.claimMappings.organization` (and the UI's matching
`config.auth.claimMappings`) to the literal claim name `organization`. Asgardeo
does not issue a claim by that name — it puts the org identifier under
`org_id` (confirmed by decoding a real Asgardeo-issued token: it carries
`org_id` / `org_name` / `org_handle`, never `organization`). `ai-workspace-min.yaml`
now overrides `claimMappings.organization: org_id` on **both** subcharts (they
must agree with each other — the chart itself validates this and refuses to
render on a mismatch). If you ever reset either subchart's claim mappings
back to chart defaults without the other, expect this exact 401 to return.

## Using on-prem WSO2 IS instead of Asgardeo (2026-09-26)

`scripts/deployment/12-deploy-ai-workspace.sh` follows `credentials.json` → `identityProvider.active`
(through `scripts/lib/idp.sh`). With `is`:
- **OIDC app and tokens:** issuer, JWKS and the OIDC app come from IS
  (`IdentityServer.applications.AIWorkspace`).
- **Trusting IS from inside the cluster:** the Platform API and the UI BFF (both Go) get
  `SSL_CERT_DIR=/etc/ssl/idp-ca` and an `idp-ca` ConfigMap holding IS's cert as **PEM**. The in-cluster
  `is.demo.choreolabs.com` serves the self-signed wso2carbon cert, and the DER `.crt` is silently ignored by Go.
- **UI organization claims:** the UI maps `orgHandle`/`orgName` to IS's `org_ref` claim (= `fullfloworg`),
  because IS's own org handle is `carbon.super`.
- **Same organization, same data:** the script points `organizations.idp_organization_ref_uuid` at the
  active IdP's `org_id`. Every table references the org by its internal UUID, so the same organization and
  all its data (projects, gateways, providers, proxies, keys) stay visible. The Platform API trusts one JWKS,
  so after a switch the other IdP's tokens get 401.
- **Management scripts:** the AI-Gateway scripts (02.2, 02.4, 16–25) take their `client_credentials`
  token from the active IdP's AI-Workspace app.

Switch the whole demo with `scripts/wso2_component_configurations/switch-identity-provider.sh asgardeo|is|is740`
(`is740` = IS 7.4.0-SNAPSHOT, at its public ngrok hostname since 2026-10-04 (formerly `is740.demo.choreolabs.com`), see [README_is740_deployment.md](README_is740_deployment.md); only
one on-prem IS runs at a time).
Details: `use_cases/insurance/README.md` Step 32.

## Asgardeo setup (required before step 3 above)

**Automated path (preferred):** run
`scripts/wso2_component_configurations/setup_ai_workspace_asgardeo_app.sh`. It reuses
the M2M management app already in `credentials.json` (an `Asgardeo` block
with `org`/`clientId`/`clientSecret` — see the script's own header comment
for the exact JSON shape) to create the `platform-ai-api` API Resource, the
confidential `AI Workspace` OIDC application, the RBAC authorization between
them, an application-audience role granting all the `ap:*` permissions, and
(if you give it usernames when prompted) assigns users to that role — then
saves the resulting org/Client ID/Client Secret into `credentials.json` under
`AIWorkspaceOIDC`, ready to paste into step 3 above. Idempotent (safe to
re-run) via the same check-before-create pattern used throughout this
repo's Asgardeo-automation scripts.

Whether `GET .../inbound-protocols/oidc` returns `clientSecret` in plaintext
on every call (vs. only once at creation) wasn't independently confirmed —
confirmed live that it does **not**: a plain GET never includes it, only
`POST .../inbound-protocols/oidc/regenerate-secret` does, and the script calls
that exactly once, right after creating a new app, so re-running against an
already-existing app never rotates a secret you may already have deployed.

**Manual path (fallback / what the automated script does under the hood):**

AI Workspace's Kubernetes deployment path requires OIDC login (file-based
`admin`/`admin` is quickstart/Docker-Compose-only). Authorization is
**scope-based** (`authorization.mode: scope`, the chart default) — the
Platform API checks the token's `scope` claim directly against `ap:*` scopes
per endpoint. That means the login app's token must actually carry those
scopes, which in Asgardeo requires three steps — not two; the third one is
easy to miss and doesn't fail loudly:

### 1. Create an API Resource for the `ap:*` scopes

**Console → APIs → API Resources → + New API Resource**

- Identifier: `platform-ai-api` (arbitrary, not called over the network)
- Add every scope from `scripts/deployment/ai-workspace-min.yaml`'s
  `ai-workspace-ui.config.auth.oidc.scope` value:
  ```
  ap:organization:manage  ap:project:manage  ap:gateway:manage
  ap:gateway_custom_policy:manage  ap:rest_api:manage  ap:llm_provider:manage
  ap:llm_proxy:manage  ap:llm_template:manage  ap:mcp_proxy:manage
  ap:application:manage  ap:subscription:manage  ap:subscription_plan:manage
  ap:secret:manage  ap:api_key:read  ap:api_key:all:manage
  ```
  (This is the `ap_admin` role's full scope list, taken from the chart's own
  `charts/platform-api/values.yaml` default `config.auth.authorization.roles`
  entry — admin-equivalent access for the demo login.)

### 2. Create the confidential OIDC app

**Console → Applications → New Application → Traditional Web Application**

- Grant types: Authorization Code, Refresh Token
- PKCE: Mandatory
- Public client: **off** (must stay confidential — the BFF exchanges the code
  server-side with a client secret; a public-client registration is refused
  at Asgardeo's token endpoint per the product docs)
- Authorized redirect URL: `https://<AIW_HOST>/ai-workspace/api/auth/callback`
- **API Authorization tab**: authorize this app for the API Resource from
  step 1, with **all** its scopes checked, using the **RBAC** policy — it's
  the only policy this resource allows (confirmed live: re-authorizing it
  with "No Policy" is rejected outright — `platform-ai-api` is a "BUSINESS"
  type API resource, and those require RBAC).

There is no post-logout-redirect-URL field to set anywhere in this flow —
confirmed against Asgardeo's own OpenAPI spec that no such field exists on
OIDC applications at all (see "Known issues" below).

### 3. Create a role and assign users to it — required, RBAC doesn't stop at step 2

This is the step that's easy to miss, because failing to do it doesn't look
like a config error: login succeeds, the app's consent screen even lists the
`ap:*` scopes, but the **issued token only ever carries `openid profile
email`** and every subsequent API call comes back `403`. Under RBAC policy,
authorizing the *app* for a scope (step 2) is necessary but not sufficient —
Asgardeo only puts that scope in a *user's* token if the user also holds a
role granting it.

**Console → Applications → AI Workspace → Roles → Create Role** (or via the
app's associated roles, depending on Console version):

- Audience: this application
- Permissions: all the same `ap:*` scopes from step 1
- Assign whichever users need AI Workspace access

The automated script does all of this for you (Phase 5), including looking
up users by username or email and reporting any it can't find rather than
failing silently.

## Asgardeo as a JWT key manager (securing MCP/LLM proxy traffic)

**Not to be confused with the Asgardeo setup above** — that's AI Workspace's
*own* login (the BFF's OIDC client). This section is about registering
Asgardeo as a trusted token issuer that MCP/LLM proxies *deployed on this
gateway* can validate inbound Bearer tokens against — e.g. so the MCP
Authentication policy's `issuers` param (attached per-proxy from **AI
Workspace → MCP → MCP Proxies → [proxy] → Policies tab**, or the equivalent
LLM proxy policy) has something to reference. Two unrelated auth flows,
same product, easy to conflate.

There's no UI screen for this in AI Workspace (that's different from **API
Portal → Settings → Key Managers**, which is for developer-portal users
generating their own `client_credentials` tokens — not for securing inbound
proxy traffic). It's a Gateway-level `config.toml` setting, added to
`ai-gw-min.yaml`:

```yaml
gateway:
  config_toml: |
    [[policy_configurations.jwtauth_v1.keymanagers]]
    name   = "Asgardeo"
    issuer = "https://api.asgardeo.io/t/fullfloworg/oauth2/token"

    [policy_configurations.jwtauth_v1.keymanagers.jwks.remote]
    uri = "https://api.asgardeo.io/t/fullfloworg/oauth2/jwks"
```

`policy_configurations.*` isn't modeled as structured Helm values in this
chart (no `gateway.config.policy_configurations.*` key exists) — unlike
`gateway.config.router.*`/`gateway.config.controller.*` above, which are.
`gateway.config_toml` is the chart's documented raw-TOML passthrough for
exactly this (confirmed via chart 1.2.2's own `values.yaml` comment/example
and `templates/gateway/gateway-config.yaml`, which prepends this string
verbatim, ahead of every structured `[table]` the chart emits itself — so it
can carry bare root keys too, not just `[table]` sections). No secret is
involved here (JWKS-based signature validation only), so a plain literal is
fine — `config_toml` renders into a ConfigMap, not a Secret; a value that
*did* need to be secret would use a `{{ env "VAR" }}`/`{{ file "/path" }}`
interpolation token instead (resolved by the policy engine at load time),
with the backing env var supplied via `gateway.gatewayRuntime.deployment.extraEnv`.

**Verified before applying, not just written and hoped**: pulled the exact
deployed chart version (`helm pull oci://.../gateway --version 1.2.2` — the
same "don't trust the vendored 1.1.2 tree" caution as everywhere else in
this file applies here too), `helm template`-rendered the full `config.toml`
with this addition, and parsed the *entire* rendered output (chart defaults
+ this block together, not just the new fragment in isolation) with Python's
`tomli` to confirm it's valid TOML and the `policy_configurations.jwtauth_v1.keymanagers`
structure comes out shaped as expected — a syntax mistake here (e.g. wrong
array-of-tables nesting) wouldn't necessarily fail loudly at the Helm level,
since `config_toml` is opaque string content to Helm; it'd only surface once
the policy engine tried to parse it. Applied live via `helm upgrade
--reuse-values` (reuses the existing release's registration token/Moesif
key/etc. unchanged — this is a config-only addition, no reason to touch
either) rather than re-running `13-deploy-ai-gateway.sh` end-to-end, since
that would have re-prompted for the registration token/Moesif key for no
reason (harmless with credentials.json defaults now, but still an
unnecessary extra step for a config-only change). Confirmed live afterward: `ai-gw-config` ConfigMap carries the new
block, both `ai-gw-controller`/`ai-gw-gateway-runtime` pods rolled and came
up `Running` with 0 restarts, no `jwtauth`/config-parse errors in either
pod's logs.

#### A real `_v0` vs `_v1` mismatch was caught and fixed — the local docs checkout is stale here too

First pass at this used `policy_configurations.jwtauth_v0`/`mcpauth_v0`
(camelCase `keyManagers`), copied from
`/Users/ramindu/wso2/libs/rfp-tool/docs/docs-api-platform/en/docs/ai-gateway/1.2.0/mcp-proxy/policies/mcp-authentication.md`
— the closest versioned folder to the deployed chart (1.2.2) in that local
checkout. **Wrong**, and TOML syntax validation alone didn't catch it, since
`config_toml` is opaque string content the chart never inspects — a
plausible-looking but wrong table name parses fine and gets silently
ignored by whatever eventually reads it.

Caught by going straight to the deployed artifact instead of the docs a
second time: `kubectl exec` into the running `ai-gw-gateway-runtime` pod and
`grep -a -c 'jwtauth_v0' /app/policy-engine` (the compiled binary) returned
`0` — that config-table name doesn't exist in this version at all, only
`jwtauth_v1`/`mcpauth_v1` do. Confirmed definitively by pulling the
ground-truth policy definitions straight out of the `ai-gw-controller`
pod's own `/app/default-policies/jwt-auth-v1.3.0.yaml` and
`mcp-auth-v1.2.1.yaml` — these are what the running policy engine actually
validates config against, and their `systemParameters` schema settled the
casing question too: each parameter carries a
`"wso2/defaultValue": "${config.policy_configurations.jwtauth_v1.keymanagers}"`
interpolation string, confirming the *TOML* key is lowercase `keymanagers`
(matching every other `policy_configurations.*` key elsewhere in this file
— `jwkscachettl`, `authheaderscheme`, `gatewayhost`, etc.), even though the
JSON-schema parameter *name* shown in the docs/schema is camelCase
(`keyManagers`). The docs sample's camelCase TOML keys don't match what the
binary reads either. Re-verified (render + `tomli` parse) and re-applied
live with the corrected `_v1` names — same clean rollout, 0 restarts.

**Lesson generalized**: for this chart, neither the local `docs-api-platform`
checkout nor the vendored `k8_deployments/api-platform-helm-gateway-1.1.2/`
source tree can be trusted for exact `config.toml` key names/versions
without cross-checking the actually-deployed artifact — `kubectl exec` +
`grep` the compiled binary, or better, pull the real
`/app/default-policies/*.yaml` definition file straight out of a running
pod, settles it definitively.

**If you add more `config_toml` content later**, merge it into this same
`gateway.config_toml` block in `ai-gw-min.yaml` — it's a single YAML key, so
a second `config_toml:` entry anywhere else in the values file would
*replace* this one, not merge with it (standard YAML map-key-collision
behavior, not something the chart guards against).

**To actually secure a specific MCP/LLM proxy with this key manager** (not
done as part of this — registering the key manager and attaching it to a
proxy are separate steps): open the proxy in AI Workspace's UI, go to its
**Policies** tab, attach **MCP Authentication** (or the LLM equivalent), and
set `issuers: [Asgardeo]` in the policy's params (plus `requiredScopes`/
`audiences` if you want finer-grained enforcement). None of this use case's
proxies are deployed on this gateway yet — `insurancemcp` is proxied through
classic APIM AIO instead (see `use_cases/insurance/README.md`) — so this is
infrastructure-ready but not yet wired to anything.

## Known issues

- **Browser certificate warning (`thisisunsafe`) on `aiworkspace.demo.choreolabs.com`** — the ingress serves a
  self-signed cert-manager cert. `scripts/deployment/15-setup-trusted-ingress-tls.sh` (+ a one-time
  `mkcert -install`) swaps it for a trusted one. It does **not** cover `ai.gw.demo.choreolabs.com:18443`: that cert is
  pinned by the agents'/relay's Ballerina truststore, and its SAN is only the service DNS name.
- **`ai-gw-gateway-runtime`'s Service `EXTERNAL-IP` stays `<pending>` forever
  / `svclb-ai-gw-gateway-runtime-*` pod stuck `Pending` in `kube-system` with
  `FailedScheduling: 0/1 nodes are available: 1 node(s) didn't have free
  ports for the requested pod ports`.** Hit this for real on the single-node
  k3s (colima) cluster this repo targets: `apim-selfhosted-gw-gateway-runtime`
  (05.1's APIM Platform Gateway) and `ai-gw-gateway-runtime` are two separate
  `LoadBalancer` Services from the same `gateway` chart, and the chart
  defaults both to ports 8080/8443/9003. k3s's ServiceLB gives every
  `LoadBalancer` Service its own hostPort-bound helper pod
  (`svclb-<service>-*`) in `kube-system`, and two Services can't hostPort-bind
  the same port on the same node — whichever one was created second (usually
  `ai-gw`, deployed after 05.1) sits Pending indefinitely. The
  `ai-gw-gateway-runtime` *Deployment* pod itself is healthy the whole time —
  only external reachability is broken, so this is easy to miss if you only
  check `kubectl get pods -n ai-gw`. Fixed by overriding
  `gateway.gatewayRuntime.service.ports` in `ai-gw-min.yaml` to
  18080/18443/19003 (see that file); `13-deploy-ai-gateway.sh`'s printed
  gateway URL was updated to match. If you rebase this against a fresh chart
  version, keep these off both ingress-nginx's 80/443 and whatever the
  platform gateway is using. If a gateway was already registered in the AI
  Workspace UI using the old `:8443` URL before this fix, that stale port
  doesn't self-correct — the gateway controller doesn't re-report its
  endpoint on reconnect, and this repo hit it for real: an MCP proxy created
  through the UI (`insurance-mcp-server-test`) inherited the stale `:8443`
  in its auto-generated connection URL. **Fixed via the Platform API**, not
  the UI (the vendored `k8_deployments/api-platform-helm-gateway-1.1.2/`
  OpenAPI spec claims `PUT /gateways/{id}` only updates `description` — also
  stale; confirmed live it accepts `endpoints` too, just requires
  `displayName` in the same payload or it 400s "displayName is required"):
  ```bash
  curl -sk -X PUT "https://<platform-api>/api/v0.9/gateways/onprem-ai-gw" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    -d '{"displayName":"onprem ai gw","endpoints":["ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443"]}'
  ```
  (`$TOKEN` needs `ap:gateway:manage`, same client-credentials pattern as
  script 02.) Confirmed live: `GET /gateways/onprem-ai-gw` afterward shows
  the corrected `:18443` endpoint. If you hit this again on a different
  gateway, same fix applies — just swap the ID and endpoint.

  **Now self-healing, not just manually fixable**: `13-deploy-ai-gateway.sh`
  runs exactly this check-and-`PUT` logic itself on every invocation (see
  "2. `13-deploy-ai-gateway.sh`" above) — a fresh deployment never manually
  registers a gateway in the UI at all anymore (removing the root cause,
  the pre-filled `:8443` placeholder in that form), and re-running the
  script against an already-registered-but-drifted gateway repairs it
  automatically. The manual `curl` above is now only needed if you're
  fixing this by hand outside the script (e.g. debugging, or a
  differently-named gateway this script doesn't manage).
- **`ai-gw-controller` crash-loops with `Authentication failed - invalid or
  revoked token` / `websocket dial returned 401`, even with a freshly-minted,
  correctly-scoped registration token.** Confirmed live 2026-09-13. Root
  cause: the registration token lives in **two different places**, and only
  one of them actually does anything. `ai-gw-secrets`' `token` key (wired to
  the `GATEWAY_REGISTRATION_TOKEN` env var — this is what the controller
  binary's own error message tells you to check) is **dead** — nothing reads
  it. The config.toml the controller actually loads has
  `[controller.controlplane] token = '{{ env
  "APIP_GW_CONTROLLER_CONTROLPLANE_TOKEN" "" }}'`, and that env var is set as
  a **literal value** on the Deployment spec (`--set
  gateway.controller.controlPlane.token.value=${GW_TOKEN}`, same pattern as
  05.1's Moesif key above) — not a `secretKeyRef`. So `kubectl patch secret
  ai-gw-secrets` (the obvious first move, and what the error message points
  you toward) silently does nothing; the pod keeps using whatever value is
  still baked into the live Deployment, which is why this can look like "the
  token itself is invalid" even when it's freshly issued and correctly
  scoped to the right gateway ID.
  **Diagnose:** `kubectl get deploy ai-gw-controller -n ai-gw -o
  jsonpath='{.spec.template.spec.containers[0].env}'` — look at
  `APIP_GW_CONTROLLER_CONTROLPLANE_TOKEN`'s actual `value`, not the
  `ai-gw-secrets` Secret.
  **Fix:** update `credentials.json`'s `aiGateway.registrationToken` (mint a
  fresh one via `POST /gateways/{id}/tokens`, `ap:gateway:manage` scope, if
  the old one is genuinely stale/revoked — old tokens aren't auto-invalidated
  by minting a new one, "Old token remains active until revoked" per the API
  response), then re-run `13-deploy-ai-gateway.sh` or
  `scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh`
  (both pass this value via the same `--set`) — **never** hand-patch
  `ai-gw-secrets`. If you *do* hand-patch the Deployment directly (e.g. via
  `kubectl set env deployment/ai-gw-controller -n ai-gw
  APIP_GW_CONTROLLER_CONTROLPLANE_TOKEN=...` to unblock something
  immediately), release that field's ownership afterward
  (`kubectl set env deployment/ai-gw-controller -n ai-gw
  APIP_GW_CONTROLLER_CONTROLPLANE_TOKEN-`) before the next `helm upgrade`, or
  it fails with `Apply failed with 1 conflict: conflict with "kubectl-set"`
  (server-side-apply field-manager conflict) — `credentials.json` should
  always be the source of truth for this value, not a live `kubectl set env`.

- **Restarting/upgrading `ai-gw-controller` can hang forever** —
  `Waiting for deployment "ai-gw-controller" rollout to finish: 1 old
  replicas are pending termination...` that never resolves, or a stuck
  `ContainerCreating` pod with event `FailedAttachVolume: Multi-Attach error
  ... Volume is already used by pod(s) <old-pod>`. Root cause: the
  `ai-gw-controller-data` PVC is `ReadWriteOnce` (only one pod can mount it
  at a time) but the Deployment uses the default `RollingUpdate` strategy at
  `replicas: 1` — with `maxUnavailable: 25%` rounding down to 0 for a single
  replica, Kubernetes refuses to terminate the old pod until the new one is
  `Ready`, but the new pod can never become `Ready` because it can't attach
  the RWO volume while the old pod still holds it. A genuine deadlock, not a
  transient timing issue — it will not resolve on its own. Confirmed to
  recur on **every** controller restart triggered this way (hit it three
  times in one session: an embedding-key `helm upgrade`, a
  `rollout restart` after a token fix, and a plain `kubectl set env`).
  **Fix:** deleting the old pod alone doesn't work — the Deployment
  controller just spawns another replica of the same stale ReplicaSet (it's
  still sitting at `desired: 1`, waiting for the new RS to become available
  before scaling down). You have to force it directly:
  ```bash
  kubectl get rs -n ai-gw | grep ai-gw-controller   # find the OLD (non-current) hash — matches OldReplicaSets in `kubectl describe deploy ai-gw-controller -n ai-gw`
  kubectl scale rs <old-hash> -n ai-gw --replicas=0
  ```
  This breaks the deadlock immediately — the PVC frees up and the new pod
  attaches within seconds. A proper fix would change the chart's controller
  Deployment to `strategy.type: Recreate` (correct for any single-replica
  workload with an RWO volume), which is out of scope for this repo to patch
  (upstream chart, `oci://ghcr.io/wso2/api-platform/helm-charts/gateway`) —
  worth a note back to the WSO2 API Platform team if this keeps recurring.

- ~~**Logout ends in "OAuth Processing Error."**~~ **RESOLVED.** Root cause
  found while debugging the identical symptom on API Portal (see
  `README_api-platform-deployment.md` "Known issues" for the full story) and
  confirmed live here too: Asgardeo's `OIDCLogoutConfiguration` schema really
  does only have `backChannelLogoutUrl`/`frontChannelLogoutUrl` — that part
  of the original diagnosis was correct — but RP-initiated (front-channel)
  logout doesn't use that schema at all. It validates
  `post_logout_redirect_uri` against the application's **`callbackURLs`
  list**, the same one used for the login `redirect_uri` (confirmed against
  the product docs: "The redirect_uri sent in the login request and the
  post_logout_redirect_uri sent in the logout request should match one of
  the registered authorized redirect URLs"). `setup_ai_workspace_asgardeo_app.sh`
  registered only `REDIRECT_URL`, never `LOGOUT_URL` — fixed by registering
  both as a single `regexp=(...)` `callbackURLs` entry (Asgardeo rejects
  multiple plain array entries with HTTP 501 "Multiple callbacks for OAuth2
  are not supported yet"). If you set this app up before this fix, either
  re-run `setup_ai_workspace_asgardeo_app.sh` or add `LOGOUT_URL` to the
  app's `callbackURLs` by hand (Console → Applications → AI-Workspace →
  Protocol → Authorized redirect URLs).

## Manual steps not automated by the script

- **LLM provider setup** — after the gateway shows **Active** in the UI, add
  an LLM provider (**LLM → LLM Providers → + Add New Provider**, e.g. OpenAI/
  Anthropic/Azure OpenAI) and **Deploy to Gateway**. Not scripted: doing this
  via the Platform API would need its own auth flow, which wasn't verified
  against a real endpoint before writing this script — safer to do by hand
  than to guess.
- **App LLM Proxies** — only needed if a specific GenAI app/agent needs its
  own guardrails/auth/routing on top of a provider (see the product docs'
  "Configure an App LLM proxy").
- **`/etc/hosts` and `scripts/deployment/coredns-custom.yaml`** — the script
  prints the line to add for `<AIW_HOST>` but doesn't edit either file itself
  (both need to point at the Nginx Ingress IP the same way `aio.demo.choreolabs.com`
  etc. already do — see the main README's "Network configuration" section).

## How the chart schema was verified

Unlike the `gateway` chart (already vendored + OCI-referenced in this repo
via 05.1), nothing in this repo referenced the `ai-workspace` chart before
this task — the product docs' Kubernetes examples in
`ai-workspace/1.0.0/production/deploy.md` use a local path (`./ai-workspace`),
never an OCI reference. The actual OCI location
(`oci://ghcr.io/wso2/api-platform/helm-charts/ai-workspace:1.0.0`) was found
by testing the naming convention against its sibling charts (`gateway`,
`developer-portal`, both documented with OCI refs) — confirmed with
`helm show chart`, then verified for real by `helm pull --untar` and reading
both subcharts' actual `values.yaml`, and finally by `helm template`-rendering
the full values file + `--set` overrides used by the deploy script end-to-end
(checked service names, Issuer names for cert-manager, and the exact Secret
name/key every container env var resolves against) before treating any of it
as trustworthy enough to script.

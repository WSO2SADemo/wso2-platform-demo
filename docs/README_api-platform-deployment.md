# API Portal & MCP Hub Deployment

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


Deploys WSO2's standalone **API Portal & MCP Hub** product into this cluster —
a THIRD product in the "API Platform" family alongside APIM
(`README_apim_deployment_with_selfhosted_gw.md`) and AI Workspace
(`README_ai-platform-deployment.md`).

> API Portal doesn't stand up a gateway of its own — it propagates
> credential/subscription changes via a webhook subscriber registered against
> the existing `ai-workspace-platform-api` control plane (see "Webhook
> subscriber registration" below), so they reach whatever gateway is
> registered against that same control plane.

Product docs (local checkout, not part of this repo):
`/Users/ramindu/wso2/libs/rfp-tool/docs/docs-api-platform/en/docs/api-portal/1.0.0/`

## Why this reuses AI Workspace's control plane instead of deploying a new one

API Portal is architecturally different from AI Workspace: it has **no
runtime dependency on a control plane at all**. It stores its own catalog in
its own database, authenticates users directly against Asgardeo, and reaches
gateways only by emitting signed webhook events to whatever endpoint you
register — see
[`deployment/control-plane-connection.md`](file:///Users/ramindu/wso2/libs/rfp-tool/docs/docs-api-platform/en/docs/api-portal/1.0.0/deployment/control-plane-connection.md)
in the product docs, quoted here because it's the crux of the whole
architecture:

> If you already run a Platform API fronting your gateways, that is the
> natural subscriber... That Platform API belongs to your existing estate —
> you point the portal at it, rather than deploying one alongside the portal.

We already run one: `ai-workspace-platform-api` (deployed by
`12-deploy-ai-workspace.sh`). So:

- API Portal's own bundled `platform-api` subchart dependency is **disabled**
  (`platform-api.enabled: false` in `api-portal-min.yaml`).
- `api-portal-ui.config.platformApi.baseUrl` points at the existing
  `ai-workspace-platform-api.ai-workspace.svc.cluster.local:9243` — required
  by the chart's `validation.yaml` fail-fast guard even in idp-auth mode,
  where this URL is actually never called (it only serves the local-auth
  login path, which is off).
- The portal propagates credential/subscription changes to gateways by
  registering that same `ai-workspace-platform-api` as a **webhook
  subscriber** — a one-time runtime API call, not chart config. See
  "Webhook subscriber registration" below.

This also means: **no second Postgres pod**. API Portal gets its own
database (`api_portal`) on the *existing* `ai-workspace-postgres` pod, under
the *same* `ai_workspace` role — the same "share the pod, separate database"
pattern already used for MySQL (`WSO2AM_DB_460` / `WSO2AM_SHARED_DB_460`
under one `wso2carbon` user).

## What gets deployed

```
namespace: databases         (existing ai-workspace-postgres pod — new
                               "api_portal" database added to it, same
                               "ai_workspace" role)
namespace: api-portal        api-portal-api-portal   (control plane UI + Management
                                                       API + webhook dispatcher, port 9543)
                              Ingress: https://<AP_HOST>/api-portal/
```

## New files in this repo

| File | Purpose |
|---|---|
| `scripts/deployment/api-portal-min.yaml` | Helm values for the `api-portal` umbrella chart (`platform-api` disabled, `api-portal-ui` only). Verified against the actual pulled chart (`helm pull oci://ghcr.io/wso2/api-platform/helm-charts/api-portal --version 1.0.0`), not just the product docs — see "How the chart schema was verified" below. |
| `scripts/deployment/14-deploy-api-portal.sh` | Deploys the control plane: creates the `api_portal` database on the existing Postgres pod, extracts+applies its schema from the live image, provisions secrets, installs the chart, applies the Ingress. Interactive-prompt style copied from `12-deploy-ai-workspace.sh`. |
| `scripts/wso2_component_configurations/setup_api_portal_asgardeo_app.sh` | Creates the confidential OIDC app for API Portal login, the `ap_admin`/`ap_subscriber` application roles (chart default `portalRoles`), assigns users, and saves the result into `credentials.json` under `APIPortalOIDC`. Simpler than `setup_ai_workspace_asgardeo_app.sh`: API Portal's default `role`-mode authorization needs no Asgardeo API Resource / scope registration at all — see "Asgardeo setup" below. |
| `docs/README_api-platform-deployment.md` | This file. |

## Running it

Two steps, run in order:

### 1. `setup_api_portal_asgardeo_app.sh` — Asgardeo app + roles

```bash
./scripts/wso2_component_configurations/setup_api_portal_asgardeo_app.sh
```

Prompts only for the API Portal hostname (default `apiportal.demo.choreolabs.com`).
Reuses the Asgardeo M2M management app already in `credentials.json` (an
`Asgardeo` block with `org`/`clientId`/`clientSecret` — see the script's
own header comment for the exact JSON shape). Creates:

- A confidential OIDC application `API-Portal` (Authorization Code + PKCE
  mandatory), callback URL `https://<AP_HOST>/api-portal/<org>/callback`.
- Two application roles: `ap_admin`, `ap_subscriber` — these are the chart's
  own *default* `config.auth.authorization.portalRoles` mapping (see
  `api-portal-ui`'s `values.yaml`), deliberately left un-overridden in
  `api-portal-min.yaml` so these exact names are all that's needed.
- Optionally assigns users you specify (space-separated usernames/emails) to
  each role.
- Saves `org` / `hostname` / `clientId` / `clientSecret` into
  `credentials.json` under `APIPortalOIDC`.

**One step it cannot automate** — see "Known issues" below.

### 2. `14-deploy-api-portal.sh` — control plane

```bash
./scripts/deployment/14-deploy-api-portal.sh
```

Prompts, in order: API Portal hostname, Asgardeo org, OIDC Client ID, OIDC
Client Secret (all pre-filled from `credentials.json`'s `APIPortalOIDC` block
if step 1 already ran), then a confirmation summary.

Deploys, in order: cert-manager (if missing) → `api_portal` database on the
existing `ai-workspace-postgres` pod → schema (extracted from the live
`ghcr.io/wso2/api-platform/api-portal:1.0.0` image, see "Postgres schema"
below) → secrets → the Helm release → a self-signed Issuer/Certificate +
Ingress for the portal.

Re-running upgrades the release in place. The encryption key and session
secret are generated once and never rotated on re-run (same pattern as every
other "generate once" secret in this repo).

Once it finishes, add the `/etc/hosts` + CoreDNS entries it prints (same
mechanism as `aio.demo.choreolabs.com`, `aiworkspace.demo.choreolabs.com`, etc. — see the main
README's "Network configuration" section), then register the webhook
subscriber (see below) and open `https://<AP_HOST>/api-portal/`.

## Postgres schema

Same shape as AI Workspace's platform-api gap, but a **different in-image
path** — verified LIVE via a throwaway pod (`kubectl run ... --image
ghcr.io/wso2/api-platform/api-portal:1.0.0 ... -- ls /app/database/`),
because the product docs claim a path that doesn't actually exist in the
image:

| | Docs claim | Actual (verified via throwaway pod) |
|---|---|---|
| Schema path | `resources/api-portal/db-scripts/schema.postgres.sql` | `/app/database/schema.postgres.sql` |

`14-deploy-api-portal.sh` uses the verified path. All `CREATE TABLE`/`CREATE
INDEX` statements use `IF NOT EXISTS`, so re-running is safe — confirmed live
(second run against an already-seeded database produced only `NOTICE:
relation "..." already exists, skipping` lines, no errors).

There is no migration Job or init container in the chart (checked every
template file) — schema application is entirely out-of-band, same as AI
Workspace's platform-api.

## Webhook subscriber registration

Runtime state stored in the portal's own database, per organization — **not
chart config**, and not automated by `14-deploy-api-portal.sh` (it requires
an authenticated API Portal admin session, which needs an interactive OIDC
login this script can't perform). Do it once via **Settings → Webhooks** in
the UI (easiest) or the Management API:

```bash
curl -X POST https://<AP_HOST>/api-portal/api/v0.9/webhook-subscribers \
  -H "Authorization: Bearer $ACCESS_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{
    "id": "api-platform-gateway",
    "displayName": "API Platform Gateway",
    "targetUrl": "https://ai-workspace-platform-api.ai-workspace.svc.cluster.local:9243/api/internal/v0.9/webhook/events",
    "secret": "<value of APIP_CP_WEBHOOK_SECRET in secret/ai-workspace-platform-api-secrets -n ai-workspace>",
    "events": ["apikey.*", "subscription.*"],
    "enabled": true
  }'
```

Get the secret value:
```bash
kubectl get secret ai-workspace-platform-api-secrets -n ai-workspace -o jsonpath='{.data.APIP_CP_WEBHOOK_SECRET}' | base64 --decode
```

`targetUrl` and `secret` must match *exactly* what the receiving `platform-api`
expects — confirmed live that the webhook receiver is enabled on
`ai-workspace-platform-api` (`14-`'s prerequisite; this repo's deploy history
did this via `helm upgrade ai-workspace ... --reuse-values --set
platform-api.config.webhook.enabled=true` plus adding
`APIP_CP_WEBHOOK_SECRET` to `ai-workspace-platform-api-secrets`). Confirmed in
the pod's own logs: `"Webhook receiver enabled","path":"/api/internal/v0.9/webhook/events"`.

**No subscriber means silent non-propagation** (the product docs' own
warning): with nothing registered, credentials are created and shown to
developers but never reach a gateway, and nothing reports an error anywhere.
If a freshly generated API key is rejected at the gateway, check this
registration first.

## Using on-prem WSO2 IS instead of Asgardeo (2026-09-26)

`scripts/deployment/14-deploy-api-portal.sh` follows `credentials.json` → `identityProvider.active`
(through `scripts/lib/idp.sh`). With `is`, three things differ from Asgardeo:
- **Organization claim:** the portal's organization claim must **equal** its handle `fullfloworg`. IS's
  own `org_name` is `Super`, so IS users carry `organization = fullfloworg`, issued as the OIDC claim
  **`org_ref`** (in the `profile` scope), and the portal maps `claimMappings.organization: org_ref`.
- **The portal reads roles and organization from the ID token.** The IS apps set `skipLoginConsent`:
  IS 7's attribute-consent page otherwise remembers a "no attributes" approval, and the admin then logs in
  without `roles` (not admin).
- **Trusting IS:** the portal is Node, so IS's cert (as PEM) is appended to its existing
  `NODE_EXTRA_CA_CERTS` bundle (`platform-api-ca` ConfigMap), and the pod restarts when the bundle changes.

The admin user on IS is `admin@demo.choreolabs.com` (`ap_admin`), with its password in `credentials.json` →
`IdentityServer.users.adminwso2`. `get_api_portal_token.sh` uses the active IdP;
`setup_api_portal_publishing_access.sh` is Asgardeo-only. On IS its job is done by
`setup-is-identity-resources.sh`. Details: `use_cases/insurance/README.md` Step 32.

## Asgardeo setup — why this is simpler than AI Workspace's

API Portal's default authorization mode is `role` (`api-portal-ui` chart:
`config.auth.authorization.mode`, left at its default in
`api-portal-min.yaml`) — the portal reads role **names** straight from the
token's `roles` claim and expands them locally via the image's own bundled
`role-to-scope-mapping.yaml`. This needs **no Asgardeo API Resource, no
`dp:*`/`ap:*` scope registration, no RBAC scope-authorization step** — unlike
AI Workspace, which uses `scope` mode and needed all of that (see
`README_ai-platform-deployment.md`'s "Asgardeo setup").

What it does need: an application role named exactly `ap_admin` or
`ap_subscriber` (matching the chart's default `portalRoles` mapping) assigned
to each user, AND that role name actually present in the `roles` claim of
their issued token.

### `Settings` menu missing / admin rights not working — FULLY RESOLVED, four stacked issues

**Confirmed working end-to-end** as of this deployment: `admin@demo.choreolabs.com` logs
in, `Settings → APIs → Add API` is visible and usable. Getting there took
four separate, independently-necessary fixes. Worth reading in order even
though it's resolved now — each one looked like "the" fix when found, and
each time the symptom persisted, which is exactly the trap: it's easy to
stop at the first plausible cause and misdiagnose a live system as "still
broken" when actually a *second*, unrelated bug is stacked underneath.

**1. Finding a claim URI that exists at all.** The on-prem WSO2 IS/Carbon
dialect's usual singular role claim, `http://wso2.org/claims/role`, does
**not exist in an Asgardeo SaaS tenant** — fails live with `APP-60001 "Local
claim http://wso2.org/claims/role is not available in the server for
tenantDomain:<org>"`. Tried bare `roles`, `.../identity/role`,
`urn:scim:wso2:schema:roles` next — all rejected the same way. The one that
actually exists is the **plural** `http://wso2.org/claims/roles`.

**2. Role assignment is separate from the claim mechanism working.**
Getting a valid claim URI wired up is necessary but not sufficient — a user
also needs the role actually **assigned** to them.
`setup_api_portal_asgardeo_app.sh`'s user-assignment prompt is easy to skip
(just press Enter), and if you do, **nobody** has `ap_admin`, including
whatever admin account you plan to log in with. Hit this for real:
`admin@demo.choreolabs.com` had zero roles on the `API-Portal` application after a
skipped prompt — confirmed via `GET /scim2/Users?filter=userName+eq+...`,
whose `roles` array only showed `ai_workspace_admin` (a *different*
application's role) and the org-wide `everyone` role. Fixed with a `PATCH
/scim2/v2/Roles/{ap_admin role id}` adding the user.

**3. `pageRoleValidation` — real, necessary, but not sufficient alone.** A
switch distinct from both `authorization.enabled` (REST scope enforcement)
and `role-to-scope-mapping.yaml` (which scopes a role grants) — governs
whether the frontend differentiates admin vs. subscriber UI tiers at all.
**Chart default is `false`.** Flipped to `true` in `api-portal-min.yaml`
(plus a `rollout restart` — see the ConfigMap gotcha below). Necessary, but
Settings *still* didn't appear after this alone, with steps 1 and 2 also
already done — which is what led to digging into fix 4.

**4. The actual remaining blocker: the claim-path resolver splits on `.`,
and the claim URI from step 1 contains one.** Found by reading the portal's
own source directly inside the running container
(`kubectl exec ... cat /app/src/middlewares/passportConfig.js` /
`/app/src/utils/jwtDecode.js`) once black-box debugging stalled — worth
doing this early rather than guessing further; the image ships its own
source, not just compiled output. `getNestedClaim(obj, path)` does
`path.split('.')` and walks nested properties, to support things like
Keycloak's `realm_access.roles`. The plural claim URI from step 1,
`http://wso2.org/claims/roles`, itself contains a dot (in `wso2.org`) — so
pointing `config.auth.claimMappings.roles` directly at it (the obvious thing
to try, and what this repo did initially) gets wrongly split into
`["http://wso2", "org/claims/roles"]`, `getNestedClaim` tries
`decodedJWT["http://wso2"]` (undefined), and silently returns `undefined`.
This resolves to `roles = []` and `isAdmin = false` at login — **with zero
errors anywhere** — and REST calls kept succeeding throughout (they read role
data from an already-session-shaped object via a different fallback path
unaffected by this bug), which is exactly why this looked like a config
problem on the Asgardeo/portal-config side rather than a claim-name
collision with the resolver's own parsing logic.

**The actual fix is on the Asgardeo side, not the portal config side**: add
an explicit `claimConfiguration.claimMappings` entry that ALIASES the raw
local claim URI down to a plain, dot-free `roles` key in the issued
token — `{"applicationClaim": "roles", "localClaim": {"uri":
"http://wso2.org/claims/roles"}}` — confirmed live via a `PATCH
.../applications/{id}` returning `200`, and independently reconfirmed by
minting a real token through a full manual authorization-code+PKCE exchange
(see "Manual OIDC debugging" below) and decoding it: `"roles": ["ai_workspace_
admin", "ap_admin", "everyone"]`, a plain array under a plain key. With the
alias in place, `api-portal-min.yaml`'s `config.auth.claimMappings.roles`
goes back to the plain chart default (`"roles"`) — no portal-side
special-casing needed at all. `setup_api_portal_asgardeo_app.sh`'s Phase 3
now sets this mapping by default for new orgs.

**`requestedClaims` needs the ALIAS name once a mapping exists, not the raw
URI** — sending `{"claim": {"uri": "http://wso2.org/claims/roles"}}` there
(matching the mapping's `localClaim`) gets silently dropped by Asgardeo on
the next `GET`; it has to be `{"claim": {"uri": "roles"}}` (the
`applicationClaim` name) instead.

**ConfigMap gotcha, hit twice (steps 3 and 4 both need it)**: after a `helm
upgrade --reuse-values --set api-portal-ui.config....`, the running pod does
**not** automatically pick up the change — `kubectl exec ... cat
config.toml` keeps showing the old value even though the release shows
`deployed` / revision incremented cleanly. A ConfigMap-only change (no
Secret, no image/env-var diff) doesn't change the pod template hash, so
Kubernetes has no reason to roll the Deployment — same class of bug already
documented for `13-deploy-ai-gateway.sh`'s Moesif `secretKeyRef`, just
triggered by a ConfigMap literal instead of a Secret this time. **If you
change any `api-portal-ui.config.*` value via `helm upgrade` on an
already-running release, always follow it with `kubectl rollout restart
deployment/api-portal-api-portal -n api-portal` — don't assume the pod
picked it up just because Helm reported success.**

**Log out and log back in** after any of these fixes — an existing session's
token was minted before the fix and won't retroactively gain the role or the
claim.

## Manual OIDC debugging (auth-code + PKCE by hand)

When server-side inference (config files, source reading, logs) isn't enough
and you need to see a *real* issued token's actual claims, this is the
fastest way to get one for a confidential-client app without a browser
devtools session — the raw ID token normally never reaches the browser in
this flow (the server consumes it), so intercept the auth code instead.

**Trick**: use an already-authorized redirect URL that the app does NOT wire
up as an OIDC callback handler — e.g. the logout redirect URL, or (simplest)
any `http://localhost:<port>` you add as an authorized redirect URL in the
Asgardeo Console for the app (**Applications → API-Portal → Protocol →
Authorized redirect URLs**). Nothing needs to be listening on that port —
the browser will just fail to connect, but the `code` parameter is sitting
right there in the address bar either way.

```bash
# 1. Generate a PKCE pair
CODE_VERIFIER=$(openssl rand -base64 96 | tr -d '=+/\n' | cut -c1-64)
CODE_CHALLENGE=$(printf '%s' "$CODE_VERIFIER" | openssl dgst -sha256 -binary | openssl base64 | tr -d '=' | tr '+/' '-_')

# 2. Build the authorization URL (adjust client_id/org/redirect_uri)
python3 -c "
import urllib.parse as u
params = {
    'response_type': 'code', 'client_id': '<CLIENT_ID>',
    'redirect_uri': 'http://localhost:3000',
    'scope': 'openid profile email roles',
    'code_challenge': '$CODE_CHALLENGE', 'code_challenge_method': 'S256',
    'state': 'debug',
}
print('https://api.asgardeo.io/t/<org>/oauth2/authorize?' + u.urlencode(params))
"
```

Open that URL, log in, copy the `code=...` from the resulting (failed-to-load,
that's fine) `localhost:3000` URL, then **immediately** (Asgardeo auth codes
are single-use and expire in roughly a minute — round-tripping the code
through chat/Slack/email is often too slow and gets "Inactive authorization
code received from token request") exchange and decode in one shot:

```bash
CODE="<paste immediately>"
curl -s -X POST "https://api.asgardeo.io/t/<org>/oauth2/token" \
  -u "<CLIENT_ID>:<CLIENT_SECRET>" \
  -d "grant_type=authorization_code" -d "code=${CODE}" \
  -d "redirect_uri=http://localhost:3000" -d "code_verifier=${CODE_VERIFIER}" \
| python3 -c "
import sys, json, base64
d = json.load(sys.stdin)
payload = d['id_token'].split('.')[1]
payload += '=' * (-len(payload) % 4)
print(json.dumps(json.loads(base64.urlsafe_b64decode(payload)), indent=2))
"
```

This is what confirmed the claim-aliasing fix above actually worked, ground
truth, independent of every other layer of inference.

### Organization claim — confirmed working end-to-end, not just at deploy time

`api-portal-ui`'s chart default is `config.auth.claimMappings.organization:
org_name` — different from AI Workspace, which needed the default overridden
from `organization` to `org_id` because Asgardeo never issues a claim
literally named `organization`. `api-portal-min.yaml` leaves this at the
chart default. `14-deploy-api-portal.sh` sets
`api-portal-ui.config.organization.handle` to the same string as the
Asgardeo org name entered (`fullfloworg`).

**Confirmed working live**, not just inferred: after the roles-claim and
role-assignment fixes above, a real browser login by `admin@demo.choreolabs.com`
succeeded end-to-end — the portal's own audit log shows `USER_LOGIN`
followed by `200` responses on `/views/default`, `/applications`,
`/subscriptions`, `/api-keys`, and `/apis`, with no organization-mismatch
errors anywhere. The `org_name` claim value genuinely matches
`organization.handle: "fullfloworg"` for this tenant — no further action
needed here.

## How the chart schema was verified

Same discipline as `README_ai-platform-deployment.md`: pulled the actual OCI
chart (`helm pull oci://ghcr.io/wso2/api-platform/helm-charts/api-portal
--version 1.0.0 --untar`) and read the real `values.yaml` / `_helpers.tpl` /
`templates/validation.yaml` rather than trusting the product docs alone. Two
concrete "docs vs chart" gaps this caught, both incorporated into
`api-portal-min.yaml`:

- **Health probe path.** `resources-and-scaling.md` recommends `/health`
  (bypasses session middleware); the chart's own shipped default is `/`
  (`deployment.livenessProbe.httpGet.path: /`). `api-portal-min.yaml`
  explicitly overrides both liveness and readiness probes to `/health`.
- **Schema file path** — see "Postgres schema" above; the docs' claimed path
  doesn't exist in the actual image.

Also confirmed live (not inferred): `platform-api.enabled: false` alone is
**not** sufficient — `templates/validation.yaml`'s fail-fast guard requires
`api-portal-ui.config.platformApi.baseUrl` to be set to *something* whenever
the bundled `platform-api` is disabled, regardless of auth mode.

## Known issues

- **Browser certificate warning (`thisisunsafe`) on `apiportal.demo.choreolabs.com`** — the ingress serves a
  self-signed cert-manager cert; `scripts/deployment/15-setup-trusted-ingress-tls.sh` (+ a one-time
  `mkcert -install`) replaces it. Re-run it after re-running `14-deploy-api-portal.sh`, which re-creates
  the self-signed Certificate.
- **Settings menu / admin rights not working — RESOLVED, confirmed
  end-to-end** (`admin@demo.choreolabs.com` can reach Settings → APIs → Add API). Took
  four stacked, independently-necessary fixes — see "Settings menu missing"
  above for the full story: (1) find a claim URI that exists in Asgardeo
  SaaS at all (the plural `http://wso2.org/claims/roles`, not the singular
  the docs implied), (2) assign the role to the user (skipped by default if
  you don't give `setup_api_portal_asgardeo_app.sh` a username), (3) flip
  `pageRoleValidation` to `true` (chart default `false`), (4) alias the claim
  to a dot-free key on the Asgardeo side, because the portal's own claim-path
  resolver treats `.` as nested-property notation and the raw claim URI
  contains one. All four are now baked into `setup_api_portal_asgardeo_app.sh`
  and `api-portal-min.yaml` by default for new orgs. Also: a ConfigMap-only
  `helm upgrade` needs a manual `rollout restart` to actually reach the
  running pod — Helm reporting `deployed` is not confirmation the pod picked
  up the change.
- **Organization claim value — confirmed working**, not just plausible — see
  "Asgardeo setup" above. A real login by `admin@demo.choreolabs.com` succeeded
  end-to-end with no organization-mismatch errors, so `org_name` /
  `organization.handle: "fullfloworg"` genuinely match for this tenant.
- ~~**Logout ends in "OAuth Processing Error."**~~ **RESOLVED.** Hit this
  live, same as AI Workspace's identical symptom. Root cause: Asgardeo
  validates the logout flow's `post_logout_redirect_uri` against the SAME
  `callbackURLs` list used for the login `redirect_uri` — there's no separate
  field for it. `setup_api_portal_asgardeo_app.sh` originally registered only
  the login callback URL, never `LOGOUT_REDIRECT_URL`. Fixed by adding it as
  a second entry in a combined `regexp=(...)` — Asgardeo rejects a plain
  multi-item `callbackURLs` array outright (HTTP 501 "Multiple callbacks for
  OAuth2 are not supported yet. Please use regex to define multiple
  callbacks."). Confirmed live against this deployment's actual app (PUT
  `.../inbound-protocols/oidc` with the combined regex returned `200`); the
  same fix was applied retroactively to AI Workspace's app too — see
  `README_ai-platform-deployment.md` "Known issues". Both
  `setup_api_portal_asgardeo_app.sh` and `setup_ai_workspace_asgardeo_app.sh`
  now register the regex-combined URL by default for new orgs.

## Manual steps not automated by the scripts

- **`/etc/hosts` and `scripts/deployment/coredns-custom.yaml`** — `14-`
  prints the line to add for `<AP_HOST>` but doesn't edit either file itself,
  same as `12-deploy-ai-workspace.sh`.
- **Webhook subscriber registration** — see above; needs an authenticated
  admin session.
- **Publishing an API / MCP server through the portal, applications,
  subscriptions** — none of this is scripted; it's the normal day-to-day
  catalog workflow the portal exists for, done through its own UI once
  everything above is wired up.

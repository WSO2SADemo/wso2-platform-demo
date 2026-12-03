# WSO2 Identity Server 7.4.0-SNAPSHOT (`is740.demo.choreolabs.com`)

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


IS 7.4.0-SNAPSHOT runs as a separate deployment next to IS 7.3.0 (`is.demo.choreolabs.com`). It starts with a
**copy of 7.3.0's data**: the same users and passwords, TOTP enrolments, apps (same client IDs and
secrets), roles, SCIM2 agents (same secrets), B2B organizations, the Google IdP and consents. The
whole demo can be pointed at it with the same IdP switch that is used for Asgardeo and 7.3.0.

> **Update 2026-10-04/06: is740 now runs on a public hostname, for verifiable credentials.**
> - is740's **only** hostname is the ngrok domain (`credentials.json → ngrok.domain`, today `<ngrok.domain>`), set in the chart
>   `values.yaml` `hostName` and `IdentityServer740.baseUrl`. `is740.demo.choreolabs.com` below is the historical name; it stays mapped
>   in CoreDNS during the move.
> - Routes: phone → ngrok tunnel (`scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh`, pod `ngrok-is740` in `iam`); Mac →
>   `/etc/hosts` 127.0.0.1 **and** `::1` → ingress (mkcert); pods → CoreDNS zone block `is740-public.server` → IS Service.
> - Extra keys: `generic_keystores_secrets/is740/key_gen.sh` (TLS SAN + ngrok domain) and `key_gen_ec.sh` (primary
>   keystore + EC `wso2carbon_ec`, which signs OpenID4VP requests).
> - `02.1` also applies `migration/openid4vp-presentation.sql` (presentation tables missing from the SNAPSHOT dbscripts),
>   and the chart enables `[openid4vp]`.
> - Repoint without IS writes: `SKIP=setup switch-identity-provider.sh is740`. The Google connection's `callbackUrl` must
>   be updated through the API (read-only in the Console).
> - Full guide: `docs/README_verifiable_credentials.md` (automated order: §5a).

Only one IS runs at a time. The colima node (8 CPU, 10 GiB) can't run both servers and APIM
together. See [Switching](#switching).

Claude Code skill with the same runbook: `.claude/skills/is740-deploy-and-switch/SKILL.md`.

| | IS 7.3.0 | IS 7.4.0-SNAPSHOT |
|---|---|---|
| IdP value (`identityProvider.active`) | `is` | `is740` |
| Host | `is.demo.choreolabs.com` | `is740.demo.choreolabs.com` |
| Release / deployment (ns `iam`) | `wso2is` / `wso2is-identity-server` | `wso2is740` / `wso2is740-identity-server` |
| MySQL DBs | `WSO2_SHARED_DB_720`, `WSO2_IDENTITY_DB_720`, `AGENT_DB_720` | `WSO2_SHARED_DB_is740`, `WSO2_IDENTITY_DB_is740`, `AGENT_DB_is740` |
| credentials.json section | `IdentityServer` | `IdentityServer740` |
| APIM key manager | `WSO2IS7` | `WSO2IS740` |
| Gateway key manager name | `WSO2IS` | `WSO2IS740` |
| In-cluster TLS cert | `new_keys/wso2carbon` | `generic_keystores_secrets/is740/is740-tls.pem` |

## Pieces

| What | Where |
|---|---|
| Image `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` (on Docker Hub, public, since 2026-11-18) | built by `image_builders/is-arm-image-builder/Dockerfile.is740` (+ `Dockerfile.is740.dockerignore`) from the local pack `wso2is-7.4.0-SNAPSHOT/` (gitignored); only needed to rebuild it |
| Helm chart (release `wso2is740`, namespace `iam`) | `k8_deployments/kubernetes-is-7.4.0/` (a copy of the 7.3.0 chart) |
| DB migration 7.3.0 → 7.4.0 (MySQL) | `k8_deployments/kubernetes-is-7.4.0/migration/` |
| TLS keystore (SAN `is740.demo.choreolabs.com`) | `generic_keystores_secrets/is740/key_gen.sh` |
| Deploy script | `scripts/deployment/02.1-deploy-is740.sh` |
| Credentials | `credentials.json` → `IdentityServer740` (same shape as `IdentityServer`), `identityProvider.platformOrgIdpRef.is740` |
| APIM key manager | `WSO2IS740`, display name "WSO2 Identity Server 7.4.0" |
| Gateway key managers | `WSO2IS740` in `scripts/deployment/platform-gw-min.yaml` and `ai-gw-min.yaml`; AI Gateway `mcp-auth` issuers in 02.2 |

## The image

`Dockerfile.is740` is the 7.3.0 `Dockerfile` with the download step replaced by a `COPY` of the local
pack. The source pack is left untouched; everything below happens in the image:

- `Dockerfile.is740.dockerignore` leaves out the snapshot's runtime state: `backup/`, `tmp/`,
  `wso2carbon.pid`, `set-ngrok-url.sh`, `repository/logs`, `repository/database`. The
  ngrok-edited `carbon.xml`/`identity.xml`/console config are regenerated from the chart's
  `deployment.toml` on every start.
- The pristine local-registry H2 file `WSO2CARBON_DB.mv.db` is copied from the 7.3.0 image
  (`COPY --from=ramilu90/wso2is-arm:7.3.0`), so the 7.3.0 image must exist locally.
- Event-publisher passwords are reset to `encrypted="false"` / `admin`.
- Adds `mysql-connector-j-8.4.0.jar`, `dnsjava` and `wso2is.notification.event.handlers-2.1.3.jar`
  (needed for IS as an APIM key manager). The pack's own `log4j2.properties` is kept (the chart
  mounts its console-style one anyway).
- The image is arm64, with Temurin JDK 21. It is local only (not pushed). The chart uses
  `IfNotPresent`, so a rebuilt image with the same tag is picked up when the pod restarts.

## Build and deploy

```bash
# The image is pulled from Docker Hub. To rebuild it (only when changing the pack; needs the 7.3.0 image locally):
#   cd image_builders/is-arm-image-builder && docker build -f Dockerfile.is740 -t ramilu90/wso2is-arm:7.4.0-SNAPSHOT . && cd -
generic_keystores_secrets/is740/key_gen.sh        # once
scripts/deployment/02.1-deploy-is740.sh           # idempotent; RECOPY=1 re-copies from 7.3.0
# /etc/hosts (sudo): copy the lines from scripts/deployment/etc-hosts.wso2-demo, with your ngrok domain
scripts/wso2_component_configurations/switch-identity-provider.sh is740
```

What `02.1` does:

1. **Copies the databases** (only if they are not migrated yet, or with `RECOPY=1`).
   - `mysqldump --single-transaction --hex-blob` of `WSO2_SHARED_DB_720`, `WSO2_IDENTITY_DB_720` and
     `AGENT_DB_720`. 7.3.0 can keep running. Dumps are kept in `~/k8s-backups/is740-<timestamp>/`.
   - Rewrites `is.demo.choreolabs.com` to `is740.demo.choreolabs.com` in the data: SCIM `meta.location`, resident-IdP
     entity IDs, the Google IdP `callbackUrl`, back-channel logout URLs and the registry `host-name`.
     Blobs stay hex-encoded, so binary data is never touched. The only blobs that contain the
     hostname are login sessions, which are purged.
   - Re-creates `*_is740` (`latin1`, `GRANT ALL` to `wso2carbon`) and loads the dumps.
   - Purges `IDN_AUTH_SESSION_STORE`, `IDN_AUTH_TEMP_SESSION_STORE` and `IDN_OAUTH2_AUTHORIZATION_CODE`.
   - Applies `migration/shared.sql`, `agent.sql` and `identity.sql`. These are the whole 7.3.0 →
     7.4.0 delta of the snapshot's `dbscripts` (see `migration/README.md`).
   - **Checks the result against a fresh 7.4.0 schema.** The snapshot's `dbscripts` are loaded into
     throw-away `is740ref_*` DBs and compared with `information_schema`: every column (type, null,
     default, extra) and every index must match. On a mismatch the `*_is740` DBs are dropped, so a
     half-migrated set can never look done.
   - A set counts as migrated when all three marker tables exist: `UM_ORG_GOVERNANCE_POLICY`,
     `UM_ORG_USER_ASSOCIATION` and `CM_PURPOSE_VERSION_PROPERTY`. `RECOPY=1` scales IS 7.4.0 to 0
     and copies again, **discarding anything created only in 7.4.0**.
2. **Creates the secrets.**
   - The primary/internal keystore is the **same** `new_keys/wso2carbon.p12` as 7.3.0. Together with
     the chart's `encryption.key`, this decrypts the copied secrets and keeps the same token-signing key.
   - TLS uses its own `wso2is740-tls.p12`.
3. **Runs helm, patches the Service and updates CoreDNS.** CoreDNS maps `is740.demo.choreolabs.com` to the
   Service ClusterIP. In-cluster callers get the is740 cert. Browsers go through the ingress and get the mkcert cert.
4. **Adds the is740 cert to APIM's truststore.** It is imported into the *live*
   `apim-aio/apim-keystore-secret` (which differs from `new_keys/`) and into `new_keys/`. APIM
   restarts only if the truststore changed.
5. **Runs step 15** (mkcert).

## Switching

```bash
scripts/wso2_component_configurations/switch-identity-provider.sh is740   # or: is | asgardeo
```

Switching to `is` or `is740`:

- scales that IS up first;
- redeploys everything that depends on the IdP;
- at the end, scales the **other** IS to 0 and disables its APIM key manager.

An enabled IS7 key-manager connector whose IS is down breaks API publishing, because it validates
scopes on every publish. Set `KEEP_OTHER_IS=1` to keep both running. Switching to `asgardeo`
leaves both IS deployments as they are.

`scripts/lib/idp.sh` treats `is` and `is740` the same (`idp_is_onprem`). They differ only in:

- the credentials section (`idp_is_section`: `IdentityServer` or `IdentityServer740`);
- the base URL;
- the CA cert (`idp_ca_cert_file`: is740 → `generic_keystores_secrets/is740/is740-tls.pem`).

The agents' `truststore.p12` gets the is740 cert as the `is740-internal-cert` alias (scripts 12/13).

**Browser state after a switch:** the Asgardeo React SDK caches its config and session in the
portal origin's storage, keyed by client ID. The client IDs are the same on `is` and `is740` (copied
DB), so a portal used before the switch can fail at login with `JS-AUTH_HELPER-REE-NF01 "Required
endpoints missing"` (seen on the customer portal 2026-10-03). Fix: DevTools → Application → Clear
site data for that portal's origin (or use an incognito window). Nothing is wrong server-side.

**Google login:** the Google OAuth client must list **both**
`https://is.demo.choreolabs.com/commonauth` and `https://is740.demo.choreolabs.com/commonauth` as redirect URIs.

### Switching back to 7.3.0

```bash
scripts/wso2_component_configurations/switch-identity-provider.sh is
```

This scales `wso2is-identity-server` to 1. Then `setup-is-identity-resources.sh` brings the 7.3.0
data in line with the current definitions, including the portal split below. Everything is pointed
back at `is.demo.choreolabs.com`. At the end, 7.4.0 is scaled to 0 and `WSO2IS740` is disabled. Data changed
on one server is **not** synced to the other: the two DB sets are independent after the copy.

### Customer portal has its own app (2026-10-04, IS only)

| IS app | Portal(s) | Login | Roles |
|---|---|---|---|
| `InsuranceCustomerPortalApp` | customer | username/password **or Google**, then TOTP (`useMappedLocalSubject`) | `insu_customer_role` (`user_action`) |
| `InsurancePortalApp` (same client ID as before) | employee, guardrail | username/password, then TOTP, **no Google** | `insu_employee_role`, `insu_manager_role` |

Where the split is defined and wired:

- **Definition:** `setup-is-identity-resources.sh` (`APPS`, `ROLES`). Its `RETIRED_ROLES` list
  deletes the old copy of the moved role and drops its dangling id from the old app's
  `associatedRoles`.
- **UI build:** 06 builds the customer portal with the new client ID.
- **APIM:** 09 creates a DevPortal app `InsuranceCustomerPortalApp` (key manager `WSO2IS740`/`WSO2IS7`),
  subscribed to `InsuranceCustomerAPI` and `InsuranceAgentChatAPI`.
- **Lookup:** `idp_app_client customerPortal` resolves it.
- **Asgardeo:** unchanged. It keeps one shared app, and 06 falls back to it.

## Troubleshooting: adaptive login script 403

**Troubleshooting: 403 `APP-60520` ("Operation is not permitted") when `setup-is-identity-resources.sh` updates
`InsuranceCustomerPortalApp`.** That app's login flow carries an adaptive script (skip TOTP after a wallet
login). Changing a login script needs the scope `internal_application_script_update`, which is NOT in the
Application Management API: it belongs to the system API **Application Authentication Script Management API**
(`/api/server/v1/applications/(.*)/authenticationSequence/script`). Since 2026-11-19 the script's Phase 0
authorizes `fullflowManagementApp` for it automatically (with admin:admin). If you still see the 403 (e.g. an
older copy of the script), grant it by hand, then re-run the setup script — no secret regeneration needed:
1. IS Console (`https://<ngrok domain>/console`, as `admin`) → **Applications** → **fullflowManagementApp** →
   **API Authorization** → **+ Authorize an API Resource**.
2. API Resource: **Application Authentication Script Management API**; tick **Update Application Authentication
   Script** (and any other scope listed); policy **Role Based**; **Finish**.
3. Check: a `client_credentials` token for the app requested with
   `scope=internal_application_script_update` returns that scope.
Or with the REST API as admin: `POST /api/server/v1/applications/<mgmt app id>/authorized-apis` with
`{"id":"<that API resource id>","policyIdentifier":"RBAC","scopes":["internal_application_script_update"]}`
(find the id with `GET /api/server/v1/api-resources?limit=500`; the `identifier eq` filter does not match
identifiers containing `(.*)`).

## Verify

```bash
kubectl get pods -n iam                                             # exactly one wso2is* pod
curl -s https://is740.demo.choreolabs.com/oauth2/token/.well-known/openid-configuration | jq -r .issuer
curl -sk -u admin:admin https://aio.demo.choreolabs.com/api/am/admin/v4/key-managers | jq -c '.list[]|{name,enabled}'
kubectl logs -n iam deploy/wso2is740-identity-server | grep -E " ERROR | FATAL "   # expect nothing
scripts/deployment/fix-platform-gw-after-restart.sh                 # Platform GW canary -> 200
```

Verified on 2026-10-03/04:

- **Data:** 7 users plus 3 agents, 3 SCIM agents, 9 apps, 17 roles, 2 B2B orgs and the Google IdP
  carried over.
- **Platform Gateway:** an is740 `client_credentials` token passes its auth (401 without one).
- **Clients:** the 4 UIs, B2B, AI Workspace, API Portal and both agents point at is740.
- **Login pages:** the customer login page offers Google and the employee one doesn't.

## Files added or changed

| File | Change |
|---|---|
| `image_builders/is-arm-image-builder/Dockerfile.is740`, `.dockerignore` | new image |
| `k8_deployments/kubernetes-is-7.4.0/` | chart copy. Changes: hostname, image, DBs, TLS keystore, clustering domain `wso2.is740.domain`, `maxSurge: 0`, plus `migration/` |
| `generic_keystores_secrets/is740/key_gen.sh` | TLS keystore (`.p12` is gitignored) |
| `scripts/deployment/02.1-deploy-is740.sh` | deploy script |
| `scripts/deployment/15-setup-trusted-ingress-tls.sh` | `iam/is740-tls` target + host |
| `scripts/deployment/platform-gw-min.yaml`, `ai-gw-min.yaml` | `WSO2IS740` key manager |
| `scripts/lib/idp.sh` | `is740`, `idp_is_onprem`, `idp_is_section`, `customerPortal`, CA cert per IS |
| `scripts/wso2_component_configurations/switch-identity-provider.sh` | `is740`, one-IS-at-a-time, key manager toggle |
| `.../setup-is-identity-resources.sh`, `configure-is-key-manager.sh` | per-IS section, URL, key manager name; Google redirect per IS; portal split |
| `use_cases/insurance/scripts/06, 09, 12, 13`, `use_cases/b2busecase/deploy.sh` | read the active IS section; 12/13 import the is740 cert into the agents' truststore |
| `use_cases/insurance/scripts/02.2-...sh` | `WSO2IS740` `mcp-auth` issuer; 409 key conflict = already exists |
| `credentials.json(_example)` | `IdentityServer740`, `platformOrgIdpRef.is740` |

## Gotchas hit on 2026-10-03 (already handled in the scripts)

- **Local registry DB.** `WSO2CARBON_DB` (the local registry) is an embedded H2 file inside the pack.
  The snapshot's copy came from a local run, so it is excluded and the pristine copy is taken from
  the 7.3.0 image (same H2 engine). Without it, startup fails with `Table "REG_PATH" not found`.
- **Event publishers.** The snapshot had its event-publisher passwords encrypted with its own key,
  which caused `Unable to decrypt ... IsAnalytics-Pub`. The image resets them to plain text
  (`admin`), which is how a fresh pack ships them.
- **Migration index.** The migration drops `CM_SP_PURPOSE_ASSOC_fk1`. A fresh 7.4.0 schema doesn't
  have that index because the new composite FK index covers it.
- **CoreDNS restart.** Restarting CoreDNS while IS is serving causes `UnknownHostException` for MySQL.
  The `AGENT` user store's JDBC circuit breaker then stays open for 2 minutes, and SCIM `/Users` and
  `/Agents` return 500. 02.1 now updates DNS before IS is ready.
- **Rollout overlap.** Two IS pods during a rollout, plus APIM, starved the node: liveness restarts
  everywhere, and APIM took more than 8 minutes. The 7.4.0 chart now rolls with `maxSurge: 0`.
- **Secret size.** `kubectl apply` of the keystore secret fails because the last-applied annotation
  exceeds 256 KiB with the big truststore. The script deletes and re-creates the secret instead.
- **Gateway upgrades.** The gateway helm upgrades started from the live `helm get values` (never
  `credentials.json` tokens), and each controller was restarted without overlap. After that,
  `fix-platform-gw-after-restart.sh` brought the Platform Gateway canary back to 200.
- **02.2 after a switch.** The Platform API lists LLM-proxy API keys per caller identity
  (issuer + sub). Under the new IS the list is empty, but the old key still exists and still works,
  so the create returns 409 `LLM_PROXY_API_KEY_CONFLICT`. 02.2 treats that as "already exists" and
  leaves credentials.json alone. Scripts 02.4, 16 and 23 have the same create logic and still fail
  on it. 02.2 also needs the active IS to be up, because it gets its Platform API token from it.
- **Ballerina build.** `failed to load the module 'ballerinax/ai.pinecone:1.1.6' from its BIR` came
  from a corrupt local cache entry. Move
  `~/.ballerina/repositories/central.ballerina.io/cache-2201.13.5/ballerinax/ai.pinecone/1.1.6` aside
  and rebuild. Resume the switch with `SKIP=aiw,portal,km,ui`.
- **Portal login after a switch.** See "Browser state" above: clear site data.
- **zsh.** Don't `source scripts/lib/idp.sh` from zsh (`BASH_SOURCE` is unset there); use bash.
  `GID` is read-only in zsh.

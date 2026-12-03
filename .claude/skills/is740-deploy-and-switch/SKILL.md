---
name: is740-deploy-and-switch
description: Whenever WSO2 Identity Server 7.4.0-SNAPSHOT (is740) — the demo's ONLY identity provider since 2026-11-19 (Asgardeo and IS 7.3.0 removed), on its public ngrok hostname — is involved: building/rebuilding its image, (re)deploying it, recreating its databases, re-running its identity setup, or debugging a login/token problem. Use this before running 02.1-deploy-is740.sh or setup-is-identity-resources.sh, before scaling iam/wso2is740-identity-server by hand, and before looking for an IdP switch script (there is none any more).
---

# IS 7.4.0-SNAPSHOT: build, deploy, operate

Full write-up: `docs/README_is740_deployment.md`. Open items: `use_cases/insurance/TODO.md`.

> **2026-11-19: is740 is the only identity provider.** Asgardeo and IS 7.3.0 were removed: their scripts
> (`switch-identity-provider.sh`, `02-deploy-is.sh`, the Asgardeo provisioning scripts), credentials.json
> sections (`Asgardeo*`, `IdentityServer`, …), APIM key managers (`AsgardeoKM`, `WSO2IS7`), gateway key
> managers (`Asgardeo`, `WSO2IS`) and the IS 7.3.0 release + `*_720` DBs (dumps in
> `~/k8s-backups/asgardeo-is730-removal-*`). `scripts/lib/idp.sh` keeps its function names; `idp_active`
> always answers `is740`.

## The model

| | IS 7.4.0-SNAPSHOT |
|---|---|
| Host | the ngrok domain (`credentials.json → ngrok.domain` = `IdentityServer740.baseUrl`); `is740.demo.choreolabs.com` is a legacy alias still in CoreDNS and the TLS SAN |
| Release / deployment | `wso2is740` / `wso2is740-identity-server` (ns `iam`) |
| Chart | `k8_deployments/kubernetes-is-7.4.0` |
| Image | `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` (Docker Hub, public) |
| MySQL DBs | `WSO2_SHARED_DB_is740`, `WSO2_IDENTITY_DB_is740`, `AGENT_DB_is740` (live ones are a migrated copy of the old 7.3.0 DBs; a fresh cluster gets an empty 7.4.0 schema) |
| credentials.json section | `IdentityServer740` (written by `setup-is-identity-resources.sh`) |
| APIM key manager | `WSO2IS740` (`configure-is-key-manager.sh`) |
| Gateway key managers | `WSO2IS740` in `platform-gw-min.yaml` / `ai-gw-min.yaml`; MCP proxy `mcp-auth` issuers `['WSO2IS740']` |
| TLS cert served in-cluster | `generic_keystores_secrets/is740/is740-tls.pem` |

- Routes: phone → ngrok tunnel (`scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh`, pod `ngrok-is740`); Mac →
  `/etc/hosts` 127.0.0.1 **and** `::1` → ingress (mkcert); pods → CoreDNS zone block `is740-public.server` → IS Service.
- Keys: `generic_keystores_secrets/is740/key_gen.sh` (TLS SAN + ngrok domain) and `key_gen_ec.sh` (primary
  keystore + EC `wso2carbon_ec`, which signs OpenID4VP requests).
- `02.1` applies `migration/openid4vp-presentation.sql` on every run; the chart enables `[openid4vp]`.
- The Google connection's `callbackUrl` is read-only in the Console; change it through the API.
- Verifiable credentials guide: `docs/README_verifiable_credentials.md` (automated order: §5a).

## Identity resources

`scripts/wso2_component_configurations/setup-is-identity-resources.sh [--platform | --usecase <id>]` creates/
converges two layers (since 2026-11-20): the PLATFORM (management app, API-Portal/AI-Workspace apps and roles,
admin@demo.choreolabs.com, org_ref, Google connection — defined in the script) and the USE CASE (scopes, API resources,
users, groups, agents, apps, branding, roles, B2B orgs — read from `use_cases/<id>/identity.json`). No argument
= platform + `credentials.json useCase.active`. Writes `IdentityServer740` (use case: identity.json
`credentialsSection`). It is idempotent. New industry identities go into their own identity.json, never into the
script; `scripts/usecase/check-identity.sh <id>` checks it against the manifest. **Ask the user before running it on the live IS** (memory: no IS API config without a go-ahead,
except where the user asked for it).

Adaptive login scripts (InsuranceCustomerPortalApp's TOTP-skip script) need `internal_application_script_update`
from the separate *Application Authentication Script Management API*; Phase 0 authorizes the management app for
it (fixed 2026-11-19 — a missing authorization shows up as 403 `APP-60520` on the app PATCH).

## Fresh build + deploy of 7.4.0

```bash
# 1. image: ramilu90/wso2is-arm:7.4.0-SNAPSHOT is on Docker Hub (public, pushed 2026-11-18, digest sha256:8b44465a…);
#    the chart pulls it. Rebuild ONLY when changing the pack (needs ramilu90/wso2is-arm:7.3.0 locally — the pristine
#    local-registry H2 file is copied from it), then push it again:
#    cd image_builders/is-arm-image-builder && docker build -f Dockerfile.is740 -t ramilu90/wso2is-arm:7.4.0-SNAPSHOT . && cd -
# 2. keystores, once
generic_keystores_secrets/is740/key_gen.sh
generic_keystores_secrets/is740/key_gen_ec.sh
# 3. public tunnel
scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh
# 4. DBs (empty 7.4.0 schema if absent) + helm + service + CoreDNS + APIM truststore (+APIM restart) + step 15
scripts/deployment/02.1-deploy-is740.sh          # RECREATE=1 drops the DBs and starts from an empty IS
# 5. /etc/hosts (needs sudo — ask the user): copy the lines from scripts/deployment/etc-hosts.wso2-demo
#    (replace <your-ngrok-domain> with credentials.json ngrok.domain)
# 6. identity resources, then the APIM key manager (order matters: shared scopes first)
scripts/wso2_component_configurations/setup-is-identity-resources.sh
scripts/wso2_component_configurations/configure-is-key-manager.sh
```

Both `setup-is-identity-resources.sh` and `rotate-is-admin-password.sh` end by regenerating `site_passwords.json`
(repo root, git-ignored: every demo site's URL + logins) with `scripts/usecase/generate-site-passwords.py`. After changing
any IS password in `credentials.json` by hand, run that script too.

"Schema present" means all 3 marker tables exist: `UM_ORG_GOVERNANCE_POLICY`, `UM_ORG_USER_ASSOCIATION`
and `CM_PURPOSE_VERSION_PROPERTY`. A fresh schema comes from the pack's `dbscripts` (`mysql.sql`,
`identity/mysql.sql` + `consent/mysql.sql`, `identity/agent/mysql.sql`).

Keystores:

- Primary/internal = is740's copy of `new_keys/wso2carbon.p12` (+ EC key), together with the chart's
  `encryption.key`. They decrypt the secrets stored in the DBs — never swap them on a live install.
- Only `[keystore.tls]` uses `wso2is740-tls.p12`.
- APIM gets the is740 cert imported into its **live** `apim-aio/apim-keystore-secret`, which differs
  from `new_keys/`, so never overwrite it from the repo. APIM is then restarted.

## Verify

```bash
kubectl get pods -n iam                                   # wso2is740 + ngrok-is740 Running
curl -s "$(jq -r .IdentityServer740.baseUrl credentials.json)/oauth2/token/.well-known/openid-configuration" | jq -r .issuer
curl -sk -u admin:admin https://aio.demo.choreolabs.com/api/am/admin/v4/key-managers | jq -c '.list[]|{name,enabled}'
kubectl logs -n iam deploy/wso2is740-identity-server | grep -E " ERROR | FATAL "   # expect none
scripts/deployment/fix-platform-gw-after-restart.sh       # Platform GW canary -> 200
```

Token through the Platform Gateway: get a `client_credentials` token for `InsuranceGuardrailApp`
(credentials in the section) and POST to
`https://platform.gw.demo.choreolabs.com:8443/platforminsuranceguardrailchatapi/1.0.0/insurance_guardrail/chat`.
Expect 401 without a token, and anything else with one. A 400 from `SEMANTIC_CACHE` means auth passed.

## Portal apps (split 2026-10-04)

| App | Portal | Login | Roles |
|---|---|---|---|
| `InsuranceCustomerPortalApp` | customer | username/password, **Google** or Personal Wallet, then TOTP (not after wallet); `useMappedLocalSubject` | `insu_customer_role` |
| `InsurancePortalApp` | employee + guardrail | username/password, then TOTP, **no Google** | employee, manager roles |

- The customer app has its own DevPortal app in 09 (customer API + chat API); `idp_app_client customerPortal` resolves it.
- Google needs the Google OAuth client to list `https://<ngrok domain>/commonauth`.

## Gotchas (all already handled in the scripts — don't re-diagnose)

- **Startup `Table "REG_PATH" not found`.** The in-pack H2 local registry (`WSO2CARBON_DB`) is
  missing or empty. The image copies the pristine file from the 7.3.0 image.
- **`Unable to decrypt ... IsAnalytics-Pub`.** The snapshot encrypted its event-publisher passwords
  with its own key. The image resets them to `encrypted="false"` / `admin`.
- **SCIM `/Users` or `/Agents` 500 `Error while getting total user count in domain: AGENT`.**
  CoreDNS restarted while IS was serving, which caused `UnknownHostException` for MySQL. The AGENT
  JDBC circuit breaker then stays open for 2 minutes. Wait for it, or restart the IS pod.
  02.1 now updates DNS before IS is ready.
- **Node starved.** Avoid rollout overlap: the 7.4.0 chart uses `maxSurge: 0`. When APIM and IS
  restart together, start APIM first, then scale IS to 1.
- **APIM key manager deletion 412 "used by an API or an Application".** Clean up the DevPortal key
  mappings first: `POST /api/am/devportal/v3/applications/{app}/oauth-keys/{keyMappingId}/clean-up`
  (a disabled KM hides its mappings from the listing; the ids are in `AM_APPLICATION_KEY_MAPPING`).
- **Keystore secret.** `kubectl apply` fails because the annotation exceeds 256 KiB. Use
  delete + create.
- **Gateway helm upgrades.** Always start from live `helm get values -o json`, never credentials.json
  tokens. Restart controllers without overlap (scale 0 → 1). Then run
  `fix-platform-gw-after-restart.sh` (Platform GW) and 02.2 (AI GW).
- **02.2 409 `LLM_PROXY_API_KEY_CONFLICT`.** The Platform API lists keys per caller identity (seen after
  the old IdP switches). 02.2 treats it as "already exists". Scripts 02.4, 16 and 23 still don't.
- **Ballerina `failed to load the module ... from its BIR`.** A corrupt entry in
  `~/.ballerina/repositories/central.ballerina.io/cache-<ver>/`. Move that one entry aside and rebuild.
- **Dangling role id.** IS leaves a deleted role's id in the app's `associatedRoles`. The setup
  script's `RETIRED_ROLES` cleanup drops it. Never PATCH an empty roles list: it deletes all roles.
- **zsh.** Don't `source scripts/lib/idp.sh` in zsh, because `BASH_SOURCE` is unset; run a bash
  script instead. `GID` is a read-only zsh variable, so don't use it as a variable name.
- **Editing a running script.** Never edit a bash script while it runs: bash reads it incrementally,
  and this gave a mid-run syntax error.

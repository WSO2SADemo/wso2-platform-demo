---
name: verifiable-credentials
description: Whenever the verifiable-credentials (OpenID4VCI / OpenID4VP, Heidi wallet, Digital Wallet connection, gov root organization, Person Identity credential, presentation definition, trusted issuer, gov-id.demo.choreolabs.com, vc-verifier.demo.choreolabs.com, "Personal Wallet" login) scenario on is740 is set up, changed, debugged or demoed. Use this before creating any IS VC configuration by hand or via ad-hoc API calls, before touching the gov tenant's custom attributes, and before assuming wallet-created users get a role.
---

# Verifiable credentials on is740

Guide (concepts, runbook, troubleshooting): `docs/README_verifiable_credentials.md`. The automated order is in **§5a**.
Runbook: `use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md` Phase P. README Step 35. Open items: `use_cases/insurance/TODO.md`.

## The model
- **`gov` root organization (tenant)** is the simulated government **issuer**. It holds:
  - citizens `sam@gmail.com`, `jane@gmail.com` and `mark.taylor@example.com`, with `citizenship_status=citizen` and group `citizen`;
  - the template `person-identity` (SD-JWT: email, given_name, family_name, citizenship_status) and its offer, generated **once**;
  - the Heidi Wallet app (fixed client id `c3ce7a6c-…`, created via API) and GovIdPortalApp.
  - Its issuer is `https://<ngrok>/t/gov/oid4vci`. The admin is in `credentials.json → IdentityServer740.gov` (API basic auth needs `admin@gov`).
- **`carbon.super`** is the insurer and **verifier**. It holds:
  - the presentation definition `personal-data-verification`, with trusted issuer = gov **PEM**;
  - the connection **Personal Wallet** (JIT associate-by-email, **PRESERVE_LOCAL**) on InsuranceCustomerPortalApp step 1;
  - the TOTP-skip login script (single source: `CUSTOMER_LOGIN_SCRIPT` in `setup-is-identity-resources.sh`);
  - group `citizen` → the active pack's customer role (`usecase.json vc.holderGroupRole`, e.g. insurance `insu_customer_role`, retail `nvk_customer_role`), and the Verifier Portal M2M app.
- **is740's only hostname is the public ngrok domain.** Routes:
  - phone → the tunnel (`02.2-deploy-is740-ngrok-tunnel.sh`);
  - Mac → `/etc/hosts` **127.0.0.1 and ::1**;
  - pods → the CoreDNS zone `is740-public.server`.

## Do / don't
- **All IS VC config:** `scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh [--usecase <id>]` (idempotent,
  verified on live, last 2026-11-20). Don't hand-build it again. Since 2026-11-20 it is data-driven:
  - the ISSUER comes from the catalog `vc_issuers/<id>/issuer.json` (gov = root org, `citizenship_status`, group `citizen`,
    `person-identity`, GovIdPortalApp). Issuers are created on first use and NEVER torn down (their signing keys back
    the credentials already in wallets). A new industry either reuses an issuer or adds `vc_issuers/<new>/issuer.json`.
  - the VERIFIER side comes from the use case's manifest `vc` (issuer, credential, holders it adds to the issuer,
    presentation definition, loginApps, holderGroupRole). The "Personal Wallet" connection is shared and only
    re-pointed at the active use case's presentation definition (wallet-created users are linked to it).
  - the wallet/TOTP login script is `scripts/lib/is-login-scripts/wallet-skips-totp.js` (shared with the IS setup).
- The user prefers to **learn by doing in the Console**. When they ask for steps, give Console steps. Only run IS API
  calls when they say so, and show the curl first.
- **Custom attributes via API** must mirror the Console body exactly (`USER_CUSTOM_ATTRIBUTE=TRUE`, `profiles`, `inputFormat`).
  A bare local claim + custom SCIM claim broke `/t/<tenant>/scim2/Users` (`SCIMCustomSchemaProcessor`
  ArrayIndexOutOfBounds) until an IS restart.
- **VC claim names** must be **short** (`citizenship_status`). The Console's Verifiable Credentials attribute screen stores
  the full URL (bug); the script fixes it.
- **The trusted issuer must be PEM**, never a JWKS URI. The OpenID4VP SSRF check (`HttpClientUtil`) rejects site-local IPs,
  and the ngrok name resolves to the IS ClusterIP in-cluster. The error only shows at DEBUG (`VPV-60006`).
- **Wallet-created users get NO role** on this build. Ruled out:
  - script `assignUserRolesV2` (acts on the federated subject);
  - connection groups (not supported for Digital Wallet);
  - `roleClaim` (JIT then wipes roles);
  - provisioning defaults (`provisioningClaims` not stored);
  - mapping to Groups (computed, read-only);
  - issuing `groups` (issuance omits computed claims).

  The demo uses **admin activation**: add the user to group `citizen` in carbon.super. The proper fix is a Pre-Issue Access
  Token action. Reported to the IAM chat.
- **JIT attribute sync must be PRESERVE_LOCAL.** OVERRIDE_ALL deletes the user's `roles` value at every wallet login.
- **Connection name** must be exactly `Personal Wallet` (the login script matches it).
- **Gateway helm upgrades** (05.1/13) re-create the cert-manager Certificate. Re-run step 15 (mkcert), then
  `fix-platform-gw-after-restart.sh`.
- **Debug VP failures:** temporarily add `logger.vp-debug.name = org.wso2.carbon.identity.openid4vc` at DEBUG in the IS pod's
  `log4j2.properties` (hot-reloads), then revert. The IS access log shows `GET /openid4vp/v1/request/…` and
  `POST /openid4vp/v1/response`; ngrok `join connections` shows the phone's IP. No POST means Heidi failed client-side.
- **Heidi:** set Untrusted Issuer/Verifier to **Always Ask**. Cards of the same type look identical, so check the name inside
  before sharing.

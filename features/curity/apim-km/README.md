# Curity key manager for WSO2 API Manager 4.7 (feature `curity/apim-km`)

Lets APIM use **Curity Identity Server** as a key manager with the **classic (Synapse) gateway** and the **Dev Portal**:

| APIM action | What the connector does at Curity |
|---|---|
| Dev Portal → *Generate Keys* | Registers an OAuth client by **DCR** (RFC 7591), using APIM's Curity client `apim-km-client` (built-in scope `dcr`) |
| Dev Portal → view / update / delete keys | RFC 7592 client management with the registration access token returned at registration (kept in `<APIM_HOME>/repository/data/curity-km/registrations.json`) |
| Dev Portal → *Generate Access Token* | Token endpoint call with the application's credentials |
| Gateway receives an **opaque** Curity token | **Introspection** (RFC 7662) with `apim-km-client`: active, client_id (= APIM app, so subscriptions are enforced), scopes, sub |
| Gateway receives a Curity **JWT** | The gateway validates it itself against Curity's JWKS (issuer match, consumer key claim `client_id`) |

With the backend JWT on, the gateway sends a signed `X-JWT-Assertion` to the backend: opaque token in, JWT to
the API. This is the phantom token pattern, with no code in the backend. Every pack's mock backend logs the claims
(`jwt_assertion_log.bal`); the walkthrough page is [apim/externalKM-gateway-demo/demo-ui](../../apim/externalKM-gateway-demo/demo-ui/README.md).

## Use

```bash
features/curity/apim-km/enable.sh    # Curity config + jar into APIM (AIO restarts) + key manager "Curity"
features/curity/apim-km/test.sh energy   # pack's business API + Dev Portal app with Curity keys; PASS/FAIL
features/curity/apim-km/disable.sh   # removes all of it again
```

Prerequisites: the `curity` container is running (see [../README.md](../README.md)), APIM AIO is deployed, and APIM
trusts the mkcert CA (true since 2026-10-28). Flags: `enable.sh --skip-curity|--skip-apim-deploy|--skip-km`.

## What `enable.sh` changes

**Curity** (RESTCONF, additive; backup in `~/k8s-backups/curity-config-*-pre-apim-km-enable.json`):
- client `apim-km-client`: client-credentials + introspection. Secret in `credentials.json` →
  `Curity.apimKmClient`, stored at Curity as a `$5$` hash.
- profile `token-service`: non-templatized **DCR** (client_credentials capability, secrets via
  `default-credential-manager`, clients in `default-datasource`, any profile scope), authenticated by
  `apim-km-client`. Client management is on, and `apim-km-client` is also a management client.
- endpoint `/oauth/v2/oauth-dynamic-client-registration`, added to service-role `default`.
- custom token issuer `apim-opaque` (opaque access tokens) and token procedure `apim-km-client-credentials`
  ([curity/apim-km-client-credentials.js](curity/apim-km-client-credentials.js)) for the client-credentials
  flow. Clients with a UUID `client_id`, which are the ones APIM registers by DCR, get an **opaque** token
  with `apim-km-client` in its audience so it can introspect it. Named static clients such as
  `platform-gw-demo-client` keep the default **JWT**, so the Platform GW key manager is unaffected.

**APIM** (`helm upgrade aio --reuse-values -f apim/helm-values.yaml`):
- ConfigMap `curity-km-connector` (the jar) mounted at `wso2-config-volume/repository/components/dropins/`.
  The chart entrypoint copies it into the server, so no image rebuild is needed.
- `[apim.jwt] enable = true` (backend JWT).
- Admin REST: key manager **Curity** (type `Curity`). Token handling: REFERENCE matched by the regex
  `^_[A-Za-z0-9]{7}_<uuid>$` (Curity's opaque format, introspection), and JWT with `iss` = Curity issuer.
  Its id is saved in `credentials.json` → `Curity.apimKeyManager`.

## Connector source ([connector/](connector/))

```bash
connector/build.sh     # compiles against the jars in image_builders/am-arm-image-builder-aio/wso2am-4.7.0.14.zip
# -> connector/target/curity.key.manager-1.0.0.jar (enable.sh builds it if missing)
```

Java 11 bytecode, Maven 3.6+. All runtime dependencies (Gson, Apache HttpClient, commons-lang) already ship
with APIM. Debug logging: `logger.curity.name = org.wso2.curity.client`, `logger.curity.level = DEBUG` in
`log4j2.properties`.

## Known limits

- The registration store is a local file, so it is lost when the pod is recreated (no persistent volume).
  Older apps then show only their client ID, and update/delete is skipped with a warning; delete those
  clients in Curity by hand.
- Curity stores secrets hashed. The consumer secret is shown once, at *Generate Keys*; `test.sh` keeps its
  test app's secret in `credentials.json` → `Curity.apimKmTestApp`.
- *Provide existing OAuth keys* (out-of-band) accepts the given client ID without checking it at Curity.
- Scopes are not pushed to Curity: API scopes must exist in Curity's token profile.
- Curity's own phantom-token variant (introspection with `Accept: application/jwt`) is not used; APIM issues
  the backend JWT instead.

## Changes after live testing (2026-11-25)

- **DCR token is no longer cached.** Curity drops issued tokens when the container restarts or the token-service
  profile is reconfigured; the cached token then failed every Generate Keys with 401 `invalid_token`. The connector
  now gets a fresh token per registration.
- **Scopes are never null.** A token without any scope made APIM's scope check fail with HTTP 500 ("Unclassified
  Authentication Failure"); it now gets a clean 403.
- **API scopes must exist in Curity.** Generate Keys with a scope Curity doesn't know fails with
  `invalid_client_metadata` (the Dev Portal only says "Server Error Occurred") and leaves an empty key mapping;
  use the Dev Portal's clean-up (REST `POST .../oauth-keys/{keyMappingId}/clean-up`) before retrying.
- **`enable.sh` restarts APIM when only the jar changed** (a jar-only helm upgrade would not restart the pod).
- **Backend JWT encoding:** `encoding = "base64url"` alone still left the signature in plain Base64 on 4.7.0 U14;
  `generator_impl = URLSafeJWTGenerator` (extends the default generator) encodes every segment base64url, so any
  RFC 7515 library verifies `X-JWT-Assertion` with the gateway JWKS. (The mock backends also re-encode the
  signature, a no-op now.)
- **Curity claims in the backend JWT:** the connector implements `getUserClaims`: APIM's backend JWT generator
  calls it (with `[apim.jwt] enable_user_claims = true`) and passes the access token; the connector introspects it
  and returns every non-token claim (custom Curity claims, `scope`). Claim names arrive without the
  `http://wso2.org/claims/` prefix; APIM's own claims (and, with enable_user_claims, the app owner's local user
  claims) keep it.
- **JWT claim cache off** (`[apim.cache.jwt_claim] enable = false`): it is keyed on user name + tenant, not on the
  token. With client-credentials tokens the "user" is the app owner, so all apps of one owner would share one cached
  set of Curity claims and a changed claim would appear only after 15 minutes.
- **Demo claim:** the Curity token procedure adds `partner_tier` to DCR clients' tokens (`curity/apim-km-client-
  credentials.js`, `PARTNER_TIER`). `set-claim.sh <value>` changes it live (or the Curity admin UI: System >
  Procedures > apim-km-client-credentials); a new token carries it to the backend.
- The echo test API (`CurityKmEchoAPI`) was removed; `test.sh <pack>` uses the pack's business API and the
  backend's `X-JWT-Assertion` log instead.

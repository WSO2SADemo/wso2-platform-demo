#!/usr/bin/env bash
# configure-is-key-manager.sh
#
# Register WSO2 Identity Server 7.4.0-SNAPSHOT (is740, the demo's only IdP — deployed by
# scripts/deployment/02.1-deploy-is740.sh) as the third-party Key Manager "WSO2IS740"
# (type WSO2-IS-7) in APIM AIO.
#
# Follows docs-apim .../third-party-key-managers/configure-wso2is7-connector.md:
#   IS side (already baked into the IS deployment, nothing to do here):
#     - [oauth] authorize_all_scopes = true                  (chart values: deploymentToml.oauth)
#     - [[resource.access_control]] (.*)/scim2/Me, secure, no scopes   (chart confs/deployment.toml)
#     - [[event_listener]] token_revocation -> ApimOauthEventInterceptor, notification_endpoint
#       = https://aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:9443/internal/data/v1/notify,
#       header X-WSO2-KEY-MANAGER=WSO2-IS (the IS7 connector's notification handler registers
#       under type "WSO2-IS" — confirmed from wso2is7.key.manager_2.1.3.1.jar)
#     - wso2is.notification.event.handlers-2.1.3.jar in dropins (baked into the image by
#       image_builders/is-arm-image-builder)
#     - certificate exchange: IS and APIM both serve/trust the same new_keys wso2carbon cert.
#   APIM side (this script, Admin REST API POST /api/am/admin/v4/key-managers, admin:admin):
#     endpoints, grant types and JWKS exactly as the doc's table; UserInfo = /scim2/Me (the doc
#     warns the well-known import gets this wrong); connector auth = Basic (IS admin user);
#     additionalProperties keys taken from the connector itself
#     (WSO2IS7KeyManagerConstants$ConnectorConfigurationConstants): Authentication=BasicAuth,
#     Username, Password, api_resource_management_endpoint, is7_roles_endpoint.
#     "Create roles in WSO2 Identity Server 7" is left OFF (doc default; the roles IS needs are
#     provisioned by setup-is-identity-resources.sh).
#
# Tenant sharing (docs: tenant-sharing-with-wso2is7.md) is NOT configured — only needed for
# multi-tenant sync; this demo uses the super tenant only, where a manually registered KM is
# the documented path.
#
# Every URL uses IdentityServer740.baseUrl. Inside the cluster CoreDNS resolves that host to the IS
# Service (is740 TLS cert, imported into APIM's truststore by 02.1), so APIM's server-side calls
# (DCR, introspect, JWKS, API resources, roles) work and the issuer matches what clients see.
# The connector manages APIM's shared scopes in IS's User-defined-oauth2-resource.
#
# Idempotent: an existing Key Manager with the same name is updated (PUT) in place.
# Saves IdentityServer740.keyManager {name,id,type} into credentials.json.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
source "$ROOT_DIR/scripts/lib/idp.sh"
IS_SEC=$(idp_is_section); DEF_IS_URL=$(idp_base_url); DEF_KM=WSO2IS740
KM_DISPLAY="WSO2 Identity Server 7.4.0"; IS_DESC="7.4.0-SNAPSHOT"
IS_URL="${IS_URL:-$DEF_IS_URL}"
APIM_URL="${APIM_URL:-https://aio.demo.choreolabs.com}"
APIM_USER="${APIM_USER:-admin}"
APIM_PASS="${APIM_PASS:-admin}"
KM_NAME="${KM_NAME:-$DEF_KM}"
# Enabled by default, but ONLY if APIM's shared scopes already exist in IS's
# "User-defined-oauth2-resource" (setup-is-identity-resources.sh puts them there). That resource
# is where the IS7 connector looks shared scopes up; if one is missing, the connector NPEs in
# validateScopes on EVERY API publish/update — failing publishing for all key managers (hit
# 2026-09-26). The pre-flight check below registers the KM disabled instead, with a warning.
# KM_ENABLED=false forces disabled.
KM_ENABLED="${KM_ENABLED:-true}"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

command -v jq >/dev/null || fail "jq not found (brew install jq)"
[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"
IS_ADMIN_USER=$(jq -r ".$IS_SEC.admin.username // \"admin\"" "$CREDENTIALS_FILE")
IS_ADMIN_PASS=$(jq -r ".$IS_SEC.admin.password // \"admin\"" "$CREDENTIALS_FILE")

RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
apim() {  # METHOD PATH [JSON] -> HTTP code, body in $RESP
  if [[ -n "${3:-}" ]]; then
    curl -sk -o "$RESP" -w "%{http_code}" -u "$APIM_USER:$APIM_PASS" -X "$1" -H "Content-Type: application/json" -d "$3" "$APIM_URL$2"
  else
    curl -sk -o "$RESP" -w "%{http_code}" -u "$APIM_USER:$APIM_PASS" -X "$1" "$APIM_URL$2"
  fi
}

echo "================================================"
echo "  Configure WSO2 IS 7 ($IS_URL) as an APIM Key Manager"
echo "================================================"

log "Checking IS is reachable and its issuer"
ISSUER=$(curl -s "$IS_URL/oauth2/token/.well-known/openid-configuration" | jq -r '.issuer // empty')
[[ "$ISSUER" == "$IS_URL/oauth2/token" ]] || fail "Unexpected/no issuer from IS well-known: '$ISSUER'"
ok "IS issuer: $ISSUER"

if [[ "$KM_ENABLED" == true ]]; then
  log "Pre-flight: APIM shared scopes must exist in IS User-defined-oauth2-resource"
  SHARED=$(curl -sk -u "$APIM_USER:$APIM_PASS" "$APIM_URL/api/am/publisher/v4/scopes?limit=500" | jq -r '[.list[]?.name]|join(" ")')
  UDR=$(curl -s -u "$IS_ADMIN_USER:$IS_ADMIN_PASS" -G "$IS_URL/api/server/v1/api-resources" \
        --data-urlencode "filter=identifier eq User-defined-oauth2-resource" | jq -r '.apiResources[0].id // empty')
  HAVE=""; [[ -n "$UDR" ]] && HAVE=$(curl -s -u "$IS_ADMIN_USER:$IS_ADMIN_PASS" "$IS_URL/api/server/v1/api-resources/$UDR" | jq -r '[.scopes[]?.name]|join(" ")')
  MISSING=""; for sc in $SHARED; do [[ " $HAVE " == *" $sc "* ]] || MISSING+="$sc "; done
  if [[ -n "$MISSING" ]]; then
    KM_ENABLED=false
    echo "[WARN]  Shared scope(s) not in IS User-defined-oauth2-resource: $MISSING— registering the KM DISABLED" >&2
    echo "[WARN]  (enabled, every API publish would 500). Run setup-is-identity-resources.sh, then re-run this." >&2
  else
    ok "All ${SHARED:+$(wc -w <<<"$SHARED" | tr -d ' ') }APIM shared scope(s) present in IS"
  fi
fi

KM_BODY=$(jq -nc --arg en "$KM_ENABLED" --arg n "$KM_NAME" --arg b "$IS_URL" --arg u "$IS_ADMIN_USER" --arg p "$IS_ADMIN_PASS" \
  --arg dn "$KM_DISPLAY" --arg desc "On-prem WSO2 Identity Server $IS_DESC as a third-party Key Manager" '{
  name:$n, displayName:$dn, type:"WSO2-IS-7",
  description:$desc,
  enabled:($en=="true"),
  wellKnownEndpoint:($b+"/oauth2/token/.well-known/openid-configuration"),
  issuer:($b+"/oauth2/token"),
  scopeManagementEndpoint:($b+"/api/identity/oauth2/v1.0/scopes"),
  # The "deprecated" top-level endpoint fields are what APIM 4.7 actually PERSISTS — the
  # endpoints[] array alone is accepted (201) but silently dropped (AM_KEY_MANAGER.CONFIGURATION
  # ends up with no token/DCR/introspection endpoints; confirmed 2026-09-26). Send both.
  clientRegistrationEndpoint:($b+"/api/identity/oauth2/dcr/v1.1/register"),
  introspectionEndpoint:($b+"/oauth2/introspect"),
  tokenEndpoint:($b+"/oauth2/token"), displayTokenEndpoint:($b+"/oauth2/token"),
  revokeEndpoint:($b+"/oauth2/revoke"), displayRevokeEndpoint:($b+"/oauth2/revoke"),
  userInfoEndpoint:($b+"/scim2/Me"), authorizeEndpoint:($b+"/oauth2/authorize"),
  endpoints:[
    {name:"client_registration_endpoint", value:($b+"/api/identity/oauth2/dcr/v1.1/register")},
    {name:"introspection_endpoint",       value:($b+"/oauth2/introspect")},
    {name:"token_endpoint",               value:($b+"/oauth2/token")},
    {name:"display_token_endpoint",       value:($b+"/oauth2/token")},
    {name:"revoke_endpoint",              value:($b+"/oauth2/revoke")},
    {name:"display_revoke_endpoint",      value:($b+"/oauth2/revoke")},
    {name:"userinfo_endpoint",            value:($b+"/scim2/Me")},
    {name:"authorize_endpoint",           value:($b+"/oauth2/authorize")}
  ],
  availableGrantTypes:["password","client_credentials","refresh_token","urn:ietf:params:oauth:grant-type:saml2-bearer",
    "iwa:ntlm","urn:ietf:params:oauth:grant-type:device_code","authorization_code",
    "urn:ietf:params:oauth:grant-type:jwt-bearer","urn:ietf:params:oauth:grant-type:token-exchange"],
  certificates:{type:"JWKS", value:($b+"/oauth2/jwks")},
  enableTokenGeneration:true, enableMapOAuthConsumerApps:true, enableOAuthAppCreation:true,
  enableSelfValidationJWT:true, enableTokenEncryption:false, enableTokenHashing:false,
  consumerKeyClaim:"azp", scopesClaim:"scope",
  tokenType:"DIRECT",
  additionalProperties:{
    Authentication:"BasicAuth", Username:$u, Password:$p,
    api_resource_management_endpoint:($b+"/api/server/v1/api-resources"),
    is7_roles_endpoint:($b+"/scim2/v2/Roles")
  }
}')

log "Registering Key Manager '$KM_NAME' in APIM ($APIM_URL)"
CODE=$(apim GET /api/am/admin/v4/key-managers); [[ "$CODE" == 200 ]] || fail "List key managers: HTTP $CODE $(head -c 300 "$RESP")"
KM_ID=$(jq -r --arg n "$KM_NAME" '.list[]|select(.name==$n)|.id' "$RESP")
if [[ -z "$KM_ID" ]]; then
  CODE=$(apim POST /api/am/admin/v4/key-managers "$KM_BODY")
  [[ "$CODE" == 201 ]] || fail "Create key manager: HTTP $CODE $(head -c 600 "$RESP")"
  KM_ID=$(jq -r .id "$RESP"); ok "Created Key Manager $KM_NAME ($KM_ID)"
else
  CODE=$(apim PUT "/api/am/admin/v4/key-managers/$KM_ID" "$(jq -c --arg id "$KM_ID" '. + {id:$id}' <<<"$KM_BODY")")
  [[ "$CODE" == 200 ]] || fail "Update key manager: HTTP $CODE $(head -c 600 "$RESP")"
  ok "Updated Key Manager $KM_NAME ($KM_ID)"
fi

CODE=$(apim GET "/api/am/admin/v4/key-managers/$KM_ID"); [[ "$CODE" == 200 ]] || fail "Verify: HTTP $CODE"
jq -c '{name,type,enabled,issuer,tokenEndpoint,clientRegistrationEndpoint,userInfoEndpoint,auth:.additionalProperties.Authentication}' "$RESP" >&2
[[ "$(jq -r .clientRegistrationEndpoint "$RESP")" == "$IS_URL/"* ]] || fail "Key Manager saved without its DCR endpoint — key generation would fail"


T=$(mktemp)
jq --arg s "$IS_SEC" --arg n "$KM_NAME" --arg id "$KM_ID" '.[$s] = ((.[$s] // {}) * {keyManager:{name:$n,id:$id,type:"WSO2-IS-7",apim:"'"$APIM_URL"'"}})' \
  "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
ok "Saved $IS_SEC.keyManager into credentials.json"

echo ""
echo "  Done. In the Developer Portal, generate keys for an application with Key Manager"
echo "  '$KM_DISPLAY' — APIM creates the OAuth client in IS via DCR as $IS_ADMIN_USER."
echo "================================================"

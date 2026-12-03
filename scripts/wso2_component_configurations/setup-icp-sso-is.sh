#!/usr/bin/env bash
# setup-icp-sso-is.sh
#
# IS side of "ICP Console SSO with WSO2 IS 7.4.0 (is740)". Idempotent.
#
#   1. OIDC scope `groups` (claim `groups`) — created only if no existing scope already
#      carries the `groups` claim. ICP asks for ssoScopes = openid email profile groups and
#      reads group membership from the ID token's `groups` claim (SSO group mapping).
#   2. Group `icp-platform-admins` with admin@demo.choreolabs.com — ICP grants Super Admin to any SSO
#      user whose ID token carries it (ssoAdminClaim/ssoAdminValues in ICP's deployment.toml).
#      Use-case users get ICP roles through their own is740 groups: the use case's manifest
#      icp.accessControl (configure-icp-access-control.sh; insurance: insu_employee -> ClaimsAdjuster,
#      insu_manager -> ClaimsFinance).
#   3. A SEPARATE OIDC application "ICP Console" (confidential, authorization_code +
#      refresh_token, callbacks https://icp.demo.choreolabs.com/sso/callback + /login (post-logout)), requesting username,
#      email, given/family name and groups, login consent skipped (IS 7 otherwise drops
#      attributes the user does not tick — see setup-is-identity-resources.sh).
#   4. credentials.json -> ICP.sso {issuer, endpoints, clientId, clientSecret, ...} — read by
#      scripts/deployment/06-deploy-icp.sh to render ICP's SSO config.
#
# Uses is740's public ngrok hostname (credentials.json IdentityServer740.baseUrl) for
# everything: it is the issuer, the browser reaches it via the ingress, and inside the
# cluster CoreDNS points it at the IS Service, whose TLS cert (is740-tls.crt) lists it in
# its SAN — 06-deploy-icp.sh imports that cert into ICP's truststore.
#
# Exception to the "configure IS only via the Console" rule: the user explicitly asked
# Claude to do this ICP SSO setup (2026-10-19).
#
# Usage: ./setup-icp-sso-is.sh
# Requires: curl, jq; is740 running and reachable at IdentityServer740.baseUrl.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

command -v jq >/dev/null || fail "jq not found (brew install jq)"
[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"

IS_URL=$(jq -r '.IdentityServer740.baseUrl // empty' "$CREDENTIALS_FILE")
IS_ADMIN_USER=$(jq -r '.IdentityServer740.admin.username // "admin"' "$CREDENTIALS_FILE")
IS_ADMIN_PASS=$(jq -r '.IdentityServer740.admin.password // "admin"' "$CREDENTIALS_FILE")
[[ -n "$IS_URL" ]] || fail "credentials.json IdentityServer740.baseUrl is empty"

APP_NAME="ICP Console"
ICP_URL=$(jq -r '.ICP.baseUrl // "https://icp.demo.choreolabs.com"' "$CREDENTIALS_FILE")
CALLBACK="$ICP_URL/sso/callback"
# ICP's logout sends post_logout_redirect_uri=$ICP_URL/login, which IS only accepts when it matches a registered
# callback ("Provided Post logout redirect URL does not match the registered callback url" → OAuth Processing
# Error page, 2026-11-24). So the app registers both, as one regexp callback.
LOGOUT_REDIRECT="$ICP_URL/login"
CALLBACK_REGEXP="regexp=($(sed 's/[.]/\\./g' <<<"$CALLBACK")|$(sed 's/[.]/\\./g' <<<"$LOGOUT_REDIRECT"))"
ADMIN_GROUP="icp-platform-admins"
ADMIN_GROUP_MEMBERS=("admin@demo.choreolabs.com")
WEB_TEMPLATE="b9c5e11e-fc78-484b-9bec-015d247561b8"   # same template id as the other web apps

RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
api() {  # METHOD PATH [JSON] [content-type] -> HTTP code; body in $RESP
  local method=$1 url=$2 body=${3:-} ct=${4:-application/json}
  [[ "$url" == http* ]] || url="$IS_URL$url"
  if [[ -n "$body" ]]; then
    curl -s -o "$RESP" -w "%{http_code}" -X "$method" -u "$IS_ADMIN_USER:$IS_ADMIN_PASS" -H "Content-Type: $ct" -d "$body" "$url"
  else
    curl -s -o "$RESP" -w "%{http_code}" -X "$method" -u "$IS_ADMIN_USER:$IS_ADMIN_PASS" "$url"
  fi
}
must() { [[ "$CODE" =~ ^($1)$ ]] || fail "$2: HTTP $CODE — $(head -c 400 "$RESP")"; }
enc() { jq -rn --arg v "$1" '$v|@uri'; }

echo "================================================"
echo "  ICP Console SSO — IS side ($IS_URL)"
echo "================================================"

WELL_KNOWN=$(curl -sf "$IS_URL/oauth2/token/.well-known/openid-configuration") \
  || fail "is740 not reachable at $IS_URL (is Colima/is740 up?)"
ISSUER=$(jq -r .issuer <<<"$WELL_KNOWN")
ok "is740 reachable, issuer $ISSUER"

# ─── 1. OIDC scope carrying the `groups` claim ──────────────────────────────
log "Phase 1: OIDC scope with the groups claim"
CODE=$(api GET /api/server/v1/oidc/scopes); must 200 "list OIDC scopes"
GROUPS_SCOPE=$(jq -r '[.[] | select((.claims // []) | index("groups"))][0].name // empty' "$RESP")
if [[ -z "$GROUPS_SCOPE" ]]; then
  CODE=$(api POST /api/server/v1/oidc/scopes '{"name":"groups","displayName":"Groups","description":"User group membership","claims":["groups"]}')
  must '201' "create OIDC scope groups"
  GROUPS_SCOPE=groups
  ok "Created OIDC scope 'groups' (claim groups)"
else
  ok "OIDC scope '$GROUPS_SCOPE' already carries the groups claim"
fi

# ─── 2. icp-platform-admins group ───────────────────────────────────────────
log "Phase 2: group $ADMIN_GROUP"
MEMBERS='[]'
for u in "${ADMIN_GROUP_MEMBERS[@]}"; do
  CODE=$(api GET "/scim2/Users?filter=$(enc "userName eq $u")&attributes=id,userName"); must 200 "lookup user $u"
  uid=$(jq -r '.Resources[0].id // empty' "$RESP")
  if [[ -z "$uid" ]]; then warn "user $u not found — skipped"; continue; fi
  MEMBERS=$(jq -c --arg id "$uid" --arg d "$u" '. + [{value:$id,display:$d}]' <<<"$MEMBERS")
done
CODE=$(api GET "/scim2/Groups?filter=$(enc "displayName eq $ADMIN_GROUP")"); must 200 "lookup group"
GID=$(jq -r '.Resources[0].id // empty' "$RESP")
if [[ -z "$GID" ]]; then
  CODE=$(api POST /scim2/Groups "$(jq -nc --arg n "$ADMIN_GROUP" --argjson m "$MEMBERS" \
    '{schemas:["urn:ietf:params:scim:schemas:core:2.0:Group"],displayName:$n,members:$m}')" application/scim+json)
  must 201 "create group $ADMIN_GROUP"
  GID=$(jq -r .id "$RESP"); ok "Created group $ADMIN_GROUP ($GID)"
else
  CODE=$(api PATCH "/scim2/Groups/$GID" "$(jq -nc --argjson m "$MEMBERS" \
    '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"add",value:{members:$m}}]}')" application/scim+json)
  must '200|204' "add members to $ADMIN_GROUP"
  ok "Group $ADMIN_GROUP exists ($GID); members ensured"
fi

# ─── 3. "ICP Console" application ───────────────────────────────────────────
log "Phase 3: application '$APP_NAME'"
CODE=$(api GET "/api/server/v1/applications?filter=$(enc "name eq $APP_NAME")"); must 200 "lookup app"
APP_ID=$(jq -r '.applications[0].id // empty' "$RESP")
if [[ -z "$APP_ID" ]]; then
  CODE=$(api POST /api/server/v1/applications "$(jq -nc --arg n "$APP_NAME" --arg t "$WEB_TEMPLATE" --arg cb "$CALLBACK" '{
      name:$n, templateId:$t,
      description:"OIDC SSO for the WSO2 Integration Control Plane console (icp.demo.choreolabs.com) — setup-icp-sso-is.sh",
      inboundProtocolConfiguration:{oidc:{grantTypes:["authorization_code","refresh_token"],callbackURLs:[$cb],publicClient:false}}}')")
  must '201|202' "create app $APP_NAME"
  CODE=$(api GET "/api/server/v1/applications?filter=$(enc "name eq $APP_NAME")"); must 200 "re-lookup app"
  APP_ID=$(jq -r '.applications[0].id // empty' "$RESP"); [[ -n "$APP_ID" ]] || fail "created $APP_NAME but cannot find it"
  ok "Created app $APP_NAME ($APP_ID)"
else
  ok "App $APP_NAME exists ($APP_ID)"
fi
# OIDC settings: GET full object, overlay, PUT back (IS wants the full resource)
CODE=$(api GET "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc"); must 200 "get oidc"
MERGED=$(jq -c --arg cb "$CALLBACK_REGEXP" --arg o "$ICP_URL" '
  .grantTypes=["authorization_code","refresh_token"] | .callbackURLs=[$cb] | .allowedOrigins=[$o]
  | .publicClient=false | .pkce={mandatory:false,supportPlainTransformAlgorithm:false}' "$RESP")
CODE=$(api PUT "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc" "$MERGED"); must 200 "update oidc"
# Requested attributes + no consent page
CODE=$(api PATCH "/api/server/v1/applications/$APP_ID" '{
  "advancedConfigurations":{"skipLoginConsent":true,"skipLogoutConsent":true},
  "claimConfiguration":{"dialect":"LOCAL","requestedClaims":[
    {"claim":{"uri":"http://wso2.org/claims/username"},"mandatory":false},
    {"claim":{"uri":"http://wso2.org/claims/emailaddress"},"mandatory":false},
    {"claim":{"uri":"http://wso2.org/claims/givenname"},"mandatory":false},
    {"claim":{"uri":"http://wso2.org/claims/lastname"},"mandatory":false},
    {"claim":{"uri":"http://wso2.org/claims/groups"},"mandatory":false}]}}')
must '200|204' "update claims/consent"
CODE=$(api GET "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc"); must 200 "re-read oidc"
CLIENT_ID=$(jq -r '.clientId // empty' "$RESP"); CLIENT_SECRET=$(jq -r '.clientSecret // empty' "$RESP")
[[ -n "$CLIENT_ID" && -n "$CLIENT_SECRET" ]] || fail "$APP_NAME has no client id/secret"
ok "OIDC: authorization_code+refresh_token, callback $CALLBACK, claims username/email/name/groups"

# ─── 4. credentials.json -> ICP.sso ─────────────────────────────────────────
log "Phase 4: credentials.json -> ICP.sso"
T=$(mktemp)
jq --arg app "$APP_NAME" --arg appId "$APP_ID" --arg cid "$CLIENT_ID" --arg cs "$CLIENT_SECRET" \
   --arg iss "$ISSUER" --argjson wk "$WELL_KNOWN" --arg cb "$CALLBACK" --arg scope "$GROUPS_SCOPE" \
   --arg ag "$ADMIN_GROUP" '
  .ICP.sso = {
    _comment: "ICP Console SSO via is740 — written by setup-icp-sso-is.sh, read by 06-deploy-icp.sh",
    idp: "is740", application: $app, appId: $appId, clientId: $cid, clientSecret: $cs,
    issuer: $iss, authorizationEndpoint: $wk.authorization_endpoint, tokenEndpoint: $wk.token_endpoint,
    logoutEndpoint: ($wk.end_session_endpoint // ($iss | sub("/oauth2/token$"; "/oidc/logout"))),
    jwksUrl: $wk.jwks_uri, redirectUri: $cb, usernameClaim: "email",
    scopes: (["openid","email","profile"] + (if $scope == "" then [] else [$scope] end) | unique),
    adminClaim: "groups", adminValues: [$ag]
  }' "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
ok "Saved ICP.sso (client secret included)"

echo ""
echo "================================================"
echo "  Done. Next: ./scripts/deployment/06-deploy-icp.sh (renders the SSO config,"
echo "  imports is740's TLS cert into ICP's truststore), then"
echo "  ./scripts/wso2_component_configurations/configure-icp-access-control.sh"
echo "================================================"

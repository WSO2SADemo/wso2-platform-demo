#!/usr/bin/env bash
# setup-is-identity-resources.sh [--platform | --usecase <id>]
#
# Creates / converges the demo's identity resources in WSO2 IS 7.4.0-SNAPSHOT (is740, the demo's ONLY
# identity provider — scripts/deployment/02.1-deploy-is740.sh; public hostname = credentials.json
# IdentityServer740.baseUrl), using only IS REST APIs, and records everything in credentials.json.
#
# Two layers (split 2026-11-20, Phase 0b of the use-case packs):
#   PLATFORM  — always the same, survives use-case switches (defined in this script):
#               fullflowManagementApp (M2M, the token every later phase uses), API resources
#               apiportal-resource + platform-ai-api, the platform user admin@demo.choreolabs.com, the org_ref claim,
#               the Google connection, apps API-Portal + AI-Workspace, roles ap_admin / ap_subscriber /
#               ai_workspace_admin. Written to credentials.json IdentityServer740.
#   USE CASE  — read from use_cases/<id>/identity.json: APIM shared scopes (they live in IS's
#               User-defined-oauth2-resource), the use case's own API resources, users, groups, SCIM2
#               agents, applications, login branding, app-audience roles, B2B partner organizations.
#               Written to identity.json credentialsSection (insurance: IdentityServer740).
#
# Usage:
#   ./setup-is-identity-resources.sh                 platform + the active use case (credentials.json useCase.active)
#   ./setup-is-identity-resources.sh --platform      platform only
#   ./setup-is-identity-resources.sh --usecase <id>  platform + use case <id>
#
# Phases (all idempotent: look up by name first, converge config, never duplicate):
#   0. Bootstrap with the IS super admin (credentials.json IdentityServer740.admin, Basic auth) — ONLY to create
#      "fullflowManagementApp": an M2M (client_credentials) app authorized for 21 management APIs
#      with ALL of their scopes — including the Application Authentication Script Management API
#      (internal_application_script_update), without which the PATCH of an app that carries an
#      adaptive login script fails with 403 APP-60520. Every later phase uses that app's token.
#   1. API resources. APIM *shared* scopes must live in IS's "User-defined-oauth2-resource" — the
#      resource APIM's WSO2-IS-7 Key Manager connector reads/writes APIM scopes in. Anywhere else the
#      connector NPEs in validateScopes on every API publish (breaking publishing for ALL key
#      managers — hit 2026-09-26), and IS scope names are tenant-unique, so they can't be in both
#      (move_scope migrates a scope found in another resource).
#   2. Users (password = credentials.json demoUsers.password), groups, SCIM2 Agents; org_ref claim.
#   2b. Google connection (only if credentials.json google.clientId/clientSecret are set):
#      redirect URI <IS>/commonauth, JIT with associateLocalUser + lookup Google `email` -> local
#      `username` (demo usernames ARE emails). An app that offers Google also needs
#      useMappedLocalSubject=true ("$ifGoogle" in identity.json): otherwise the token is issued to the
#      federated identity (no app roles -> Platform GW jwt-auth 401). Hit 2026-09-26.
#   2c. "Personal Wallet" (OpenID4VP) connection, if it exists (setup-is-verifiable-credentials.sh).
#   3. Applications. Role audience = APPLICATION on all of them; login consent skipped. identity.json
#      placeholders: "$google"/"$wallet" in authSteps, "$ifGoogle", "$walletSkipsTotp", "$defaultClaims".
#      Login branding: scripts/lib/is-branding/build-login-branding.py from identity.json branding.
#   4. Roles (application audience) + permissions + group/user/agent bindings; retiredRoles removed.
#   5. B2B organizations (identity.json b2b): portal app shared with SELECTED roles per org, partner
#      users created inside each org via an organization_switch token, org login branding, roles
#      assigned to org users; the root admin is shared into each org as Console Administrator.
#   6. credentials.json.
#
# Secrets: IS returns app client secrets on GET, so they are always re-synced. Agent secrets are only
# returned on create — an existing agent keeps the secret already saved in credentials.json.
#
# Requires: curl, jq, python3; IS reachable at IdentityServer740.baseUrl (trusted TLS).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
source "$ROOT_DIR/scripts/lib/idp.sh"
IS_SEC=$(idp_is_section); DEF_IS_URL=$(idp_base_url)
IS_URL="${IS_URL:-$DEF_IS_URL}"
# super admin: credentials.json IdentityServer740.admin (the password is no longer the chart's admin:admin —
# changed 2026-11-20 because IS is public on ngrok); env vars still override
IS_ADMIN_USER="${IS_ADMIN_USER:-$(jq -r ".$IS_SEC.admin.username // \"admin\"" "$CREDENTIALS_FILE")}"
IS_ADMIN_PASS="${IS_ADMIN_PASS:-$(jq -r ".$IS_SEC.admin.password // \"admin\"" "$CREDENTIALS_FILE")}"
MGMT_APP="fullflowManagementApp"
WEB_TEMPLATE="b9c5e11e-fc78-484b-9bec-015d247561b8"   # same template id Asgardeo reports for these apps
M2M_TEMPLATE="m2m-application"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

command -v jq >/dev/null || fail "jq not found (brew install jq)"
[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"
USER_PASSWORD=$(jq -r '.demoUsers.password // empty' "$CREDENTIALS_FILE")
[[ -n "$USER_PASSWORD" ]] || fail "demoUsers.password is empty in credentials.json (the demo users' password)"
existing() { jq -r "$1 // empty" "$CREDENTIALS_FILE"; }   # read the current $IS_SEC block


MODE=all; UC=""
case "${1:-}" in
  --platform) MODE=platform ;;
  --usecase)  UC=${2:?--usecase needs an id} ;;
  "")         UC=$(jq -r '.useCase.active // empty' "$CREDENTIALS_FILE") ;;
  *)          fail "usage: $0 [--platform | --usecase <id>]" ;;
esac
[[ "$MODE" == platform ]] && UC=""
IDF=""
if [[ -n "$UC" ]]; then
  IDF="$ROOT_DIR/use_cases/$UC/identity.json"
  [[ -f "$IDF" ]] || fail "no $IDF — a use case needs an identity.json (or run --platform)"
  jq -e . "$IDF" >/dev/null || fail "$IDF is not valid JSON"
  UC_SEC=$(jq -r '.credentialsSection // "IdentityServer740"' "$IDF")
fi
idf() { jq -c "$1" "$IDF"; }          # read identity.json
has_uc() { [[ -n "$UC" ]]; }

RESP="$(mktemp)"; PL_STATE="$(mktemp)"; UC_STATE="$(mktemp)"; trap 'rm -f "$RESP" "$PL_STATE" "$UC_STATE" "${BFILE:-}"' EXIT
echo '{}' > "$PL_STATE"; echo '{}' > "$UC_STATE"; STATE=$PL_STATE
state_set() { local t; t=$(mktemp); jq --arg p "$1" --argjson v "$2" 'setpath($p|split("."); $v)' "$STATE" > "$t" && mv "$t" "$STATE"; }
on_platform() { STATE=$PL_STATE; }
on_usecase()  { STATE=$UC_STATE; }

AUTH=(-u "$IS_ADMIN_USER:$IS_ADMIN_PASS")
# api METHOD PATH_OR_URL [JSON] [content-type] -> prints HTTP code, body in $RESP
api() {
  local method=$1 url=$2 body=${3:-} ct=${4:-application/json}
  [[ "$url" == http* ]] || url="$IS_URL$url"
  if [[ -n "$body" ]]; then
    curl -s -o "$RESP" -w "%{http_code}" -X "$method" "${AUTH[@]}" -H "Content-Type: $ct" -d "$body" "$url"
  else
    curl -s -o "$RESP" -w "%{http_code}" -X "$method" "${AUTH[@]}" "$url"
  fi
}
must() {  # expected-code-regex description  (reads $CODE)
  [[ "$CODE" =~ ^($1)$ ]] || fail "$2: HTTP $CODE — $(head -c 400 "$RESP")"
}
enc() { jq -rn --arg v "$1" '$v|@uri'; }

echo "================================================"
echo "  Demo identities in WSO2 IS 7.4.0 ($IS_URL)"
echo "  layers: platform${UC:+ + use case $UC}"
echo "================================================"

# ─── helpers: API resources / applications ───────────────────────────────────
api_resource_id() {  # identifier -> id
  CODE=$(api GET "/api/server/v1/api-resources?filter=$(enc "identifier eq $1")"); must 200 "lookup API resource $1"
  local rid; rid=$(jq -r '.apiResources[0].id // empty' "$RESP")
  # The filter doesn't match identifiers with regex characters (e.g. the Application Authentication
  # Script Management API, "/api/server/v1/applications/(.*)/authenticationSequence/script"):
  # fall back to listing every resource and matching the identifier exactly.
  if [[ -z "$rid" ]]; then
    CODE=$(api GET "/api/server/v1/api-resources?limit=500"); must 200 "list API resources"
    rid=$(jq -r --arg i "$1" '[.apiResources[]?|select(.identifier==$i)][0].id // empty' "$RESP")
  fi
  echo "$rid"
}
app_id() {  # name -> id
  CODE=$(api GET "/api/server/v1/applications?filter=$(enc "name eq $1")"); must 200 "lookup app $1"
  jq -r '.applications[0].id // empty' "$RESP"
}

# authorize APP_ID for {identifier: [scopes]} ; "*" = every scope the resource has
authorize_apis() {
  local app=$1 spec=$2 ident scopes rid want have add
  CODE=$(api GET "/api/server/v1/applications/$app/authorized-apis"); must 200 "list authorized APIs"
  local current; current=$(cat "$RESP")
  for ident in $(jq -r 'keys[]' <<<"$spec"); do
    rid=$(api_resource_id "$ident"); [[ -n "$rid" ]] || fail "API resource '$ident' not found in IS"
    scopes=$(jq -c --arg i "$ident" '.[$i]' <<<"$spec")
    if [[ "$scopes" == '"*"' ]]; then
      CODE=$(api GET "/api/server/v1/api-resources/$rid"); must 200 "get API resource $ident"
      want=$(jq -c '[.scopes[]?.name]' "$RESP")
    else
      want=$scopes
    fi
    have=$(jq -c --arg r "$rid" '[.[]|select(.id==$r)][0] // null' <<<"$current")
    if [[ "$have" == "null" ]]; then
      CODE=$(api POST "/api/server/v1/applications/$app/authorized-apis" \
        "$(jq -nc --arg r "$rid" --argjson s "$want" '{id:$r,policyIdentifier:"RBAC",scopes:$s}')")
      # 409 APP-60509: IS authorizes some resources as a side effect of another (e.g. the
      # /api/server/v2/users sharing API) — re-read and top up its scopes instead.
      if [[ "$CODE" == 409 ]]; then
        CODE=$(api GET "/api/server/v1/applications/$app/authorized-apis"); must 200 "list authorized APIs"
        current=$(cat "$RESP")
        have=$(jq -c --arg r "$rid" '[.[]|select(.id==$r)][0]' <<<"$current")
      else
        must '200|201|204' "authorize $ident"
        continue
      fi
    fi
    if true; then
      add=$(jq -c --argjson h "$have" '[.[]|select(. as $x|[$h.authorizedScopes[]?.name]|index($x)|not)]' <<<"$want")
      if [[ "$add" != "[]" ]]; then
        CODE=$(api PATCH "/api/server/v1/applications/$app/authorized-apis/$rid" "$(jq -nc --argjson a "$add" '{addedScopes:$a,removedScopes:[]}')")
        must '200|204' "add scopes to $ident"
      fi
    fi
  done
}

# ensure_app SPEC_JSON -> sets APP_UUID CLIENT_ID CLIENT_SECRET ; converges OIDC + app settings
ensure_app() {
  local spec=$1 name tmpl oidc id
  name=$(jq -r .name <<<"$spec"); tmpl=$(jq -r '.template // "'"$WEB_TEMPLATE"'"' <<<"$spec")
  oidc=$(jq -c .oidc <<<"$spec")
  id=$(app_id "$name")
  if [[ -z "$id" ]]; then
    CODE=$(api POST /api/server/v1/applications "$(jq -nc --arg n "$name" --arg t "$tmpl" --arg d "$(jq -r '.description // ""' <<<"$spec")" \
      --argjson o "$oidc" '{name:$n,description:$d,templateId:$t,inboundProtocolConfiguration:{oidc:{grantTypes:$o.grantTypes,callbackURLs:($o.callbackURLs // []),publicClient:($o.publicClient // false)}}}')")
    must '201|202' "create app $name"
    id=$(app_id "$name"); [[ -n "$id" ]] || fail "created $name but cannot find it"
    ok "Created app $name ($id)"
  fi
  # OIDC: GET the full object, overlay the desired fields, PUT it back (IS wants the full resource)
  CODE=$(api GET "/api/server/v1/applications/$id/inbound-protocols/oidc"); must 200 "get oidc for $name"
  local merged; merged=$(jq -c --argjson o "$oidc" '
    .grantTypes=$o.grantTypes
    | .callbackURLs=($o.callbackURLs // [])
    | .allowedOrigins=($o.allowedOrigins // [])
    | .publicClient=($o.publicClient // false)
    | .pkce=($o.pkce // {mandatory:false,supportPlainTransformAlgorithm:false})
    | .accessToken.type=($o.accessTokenType // "Default")
    | (if $o.accessTokenAttributes then .accessToken.accessTokenAttributes=$o.accessTokenAttributes else . end)' "$RESP")
  CODE=$(api PUT "/api/server/v1/applications/$id/inbound-protocols/oidc" "$merged"); must 200 "update oidc for $name"
  # App-level: role audience APPLICATION, app-native auth, requested claims.
  # associatedRoles is only sent when the audience must change, and then WITH the current
  # roles: PATCHing associatedRoles.roles=[] DELETES every role bound to the app (hit
  # 2026-09-26 — each re-run recreated all 12 roles with new ids).
  CODE=$(api GET "/api/server/v1/applications/$id"); must 200 "get app $name"
  local cur_app; cur_app=$(cat "$RESP")
  # skipLoginConsent: IS 7 shows an attribute-consent page by default and, if the user approves it
  # without ticking attributes, silently drops roles/org_ref/etc. from the ID token FOREVER (the
  # decision is remembered). Asgardeo shows no such page for these first-party apps; mirror that.
  # (Hit 2026-09-26: API Portal login worked but the user wasn't admin — no roles in the ID token.)
  local patch; patch=$(jq -c --argjson cur "$cur_app" '{
      advancedConfigurations:{enableAPIBasedAuthentication:(.aba // false), skipLoginConsent:true, skipLogoutConsent:true}
    } + (if ($cur.associatedRoles.allowedAudience // "") != "APPLICATION"
         then {associatedRoles:{allowedAudience:"APPLICATION",roles:($cur.associatedRoles.roles // [])}} else {} end)
      + (if .claims then {claimConfiguration:({dialect:"LOCAL",
          requestedClaims:[.claims[]|{claim:{uri:.},mandatory:false}]}
          + (if .mappedLocalSubject then {subject:{claim:{uri:"http://wso2.org/claims/userid"},includeUserDomain:false,
              includeTenantDomain:false,useMappedLocalSubject:true,mappedLocalSubjectMandatory:false}} else {} end))} else {} end)
      + (if .authSteps then {authenticationSequence:({type:"USER_DEFINED",subjectStepId:1,attributeStepId:1,
          steps:[.authSteps|to_entries[]|{id:(.key+1),options:[.value[]|split("/")|{idp:.[0],authenticator:.[1]}]}]}
          + (if .authScript then {script:.authScript} else {} end))} else {} end)' <<<"$spec")
  if [[ -n "$(jq -r '.authScript // empty' <<<"$spec")" ]]; then
    # IS 7.x refuses adaptive-script changes from an M2M (client_credentials) token: APP-60520 403.
    # Use the super admin (a user) for this one PATCH (hit on a fresh install).
    local saved_auth=("${AUTH[@]}"); AUTH=(-u "$IS_ADMIN_USER:$IS_ADMIN_PASS")
    CODE=$(api PATCH "/api/server/v1/applications/$id" "$patch"); AUTH=("${saved_auth[@]}")
  else
    CODE=$(api PATCH "/api/server/v1/applications/$id" "$patch")
  fi
  must '200|204' "update settings for $name"
  [[ "$(jq -c '.apis // {}' <<<"$spec")" == "{}" ]] || authorize_apis "$id" "$(jq -c .apis <<<"$spec")"
  CODE=$(api GET "/api/server/v1/applications/$id/inbound-protocols/oidc"); must 200 "re-read oidc for $name"
  APP_UUID=$id
  CLIENT_ID=$(jq -r '.clientId // empty' "$RESP")
  CLIENT_SECRET=$(jq -r 'if .publicClient then "" else (.clientSecret // "") end' "$RESP")
}

record_app() {  # key spec
  state_set "applications.$1" "$(jq -nc --arg id "$APP_UUID" --arg c "$CLIENT_ID" --arg s "$CLIENT_SECRET" --argjson spec "$2" \
    '{appId:$id,clientId:$c,clientSecret:$s,publicClient:($spec.oidc.publicClient//false),grantTypes:$spec.oidc.grantTypes,callbackURLs:($spec.oidc.callbackURLs//[])}
     | if .clientSecret=="" then del(.clientSecret) else . end')"
}

# ─── Phase 0: management app (bootstrap with the super admin) ───────────────
log "Phase 0: $MGMT_APP (M2M) — bootstrapped with $IS_ADMIN_USER Basic auth"
MGMT_APIS='{
  "/api/server/v1/branding-preference":"*", "/o/api/server/v1/branding-preference":"*",
  "/api/server/v1/organizations":"*",       "/o/api/server/v1/organizations":"*",
  "/scim2/Users":"*", "/o/scim2/Users":"*", "/scim2/Roles":"*", "/o/scim2/Roles":"*",
  "/scim2/Groups":"*", "/scim2/Agents":"*",
  "/api/server/v1/applications":"*", "/api/server/v1/applications/share":"*",
  "/api/server/v1/applications/(.*)/authenticationSequence/script":"*",
  "/api/server/v1/api-resources":"*",
  "/api/server/v1/users":"*", "/o/api/server/v1/users":"*",
  "/api/server/v2/users":"*", "/o/api/server/v2/users":"*",
  "/api/server/v1/claim-dialects":"*", "/api/server/v1/oidc/scopes":"*",
  "/api/server/v1/identity-providers":"*"
}'
MGMT_SPEC=$(jq -nc --arg t "$M2M_TEMPLATE" --argjson a "$MGMT_APIS" '{name:"fullflowManagementApp",template:$t,
  description:"M2M app used by the demo automation scripts to call IS management APIs",
  oidc:{grantTypes:["client_credentials"],publicClient:false},apis:$a}')
ensure_app "$MGMT_SPEC"
MGMT_ID=$CLIENT_ID; MGMT_SECRET=$CLIENT_SECRET
[[ -n "$MGMT_ID" && -n "$MGMT_SECRET" ]] || fail "$MGMT_APP has no client id/secret"
record_app managementApp "$MGMT_SPEC"; state_set "applications.managementApp.name" '"fullflowManagementApp"'
CODE=$(api GET "/api/server/v1/applications/$APP_UUID/authorized-apis"); must 200 "list mgmt scopes"
MGMT_SCOPES=$(jq -r '[.[].authorizedScopes[]?.name]|unique|join(" ")' "$RESP")
ok "$MGMT_APP authorized for $(jq length "$RESP") APIs / $(wc -w <<<"$MGMT_SCOPES" | tr -d ' ') scopes"

TOKEN_RESP=$(curl -s -u "$MGMT_ID:$MGMT_SECRET" "$IS_URL/oauth2/token" -d grant_type=client_credentials --data-urlencode "scope=$MGMT_SCOPES")
ROOT_TOKEN=$(jq -r '.access_token // empty' <<<"$TOKEN_RESP")
[[ -n "$ROOT_TOKEN" ]] || fail "No token for $MGMT_APP: $TOKEN_RESP"
GRANTED=$(jq -r .scope <<<"$TOKEN_RESP")
for s in internal_application_mgt_create internal_user_mgt_create internal_role_mgt_create internal_agent_mgt_create internal_organization_create; do
  [[ " $GRANTED " == *" $s "* ]] || fail "$MGMT_APP token lacks $s (granted: $GRANTED)"
done
AUTH=(-H "Authorization: Bearer $ROOT_TOKEN")
ok "Switched to $MGMT_APP token (client_credentials) for everything below"

# ─── Phase 1: API resources ──────────────────────────────────────────────────
log "Phase 1: API resources"
ensure_api_resource() {  # name identifier type(BUSINESS|MCP) scopes-json
  local rid; rid=$(api_resource_id "$2")
  if [[ -z "$rid" ]]; then
    local body; body=$(jq -nc --arg n "$1" --arg i "$2" --arg t "$3" --argjson s "$4" \
      '{name:$n,identifier:$i,requiresAuthorization:true,scopes:[$s[]|{name:.[0],displayName:.[1],description:.[1]}]}
       + (if $t=="MCP" then {resourceType:"MCP"} else {} end)')
    CODE=$(api POST /api/server/v1/api-resources "$body"); must 201 "create API resource $1"
    rid=$(jq -r .id "$RESP"); ok "Created API resource $1 ($3)"
  else
    # add any missing scopes
    CODE=$(api GET "/api/server/v1/api-resources/$rid"); must 200 "get $1"
    local add; add=$(jq -c --slurpfile c "$RESP" '[.[]|select(.[0] as $n|[$c[0].scopes[]?.name]|index($n)|not)|{name:.[0],displayName:.[1],description:.[1]}]' <<<"$4")
    if [[ "$add" != "[]" ]]; then
      CODE=$(api PATCH "/api/server/v1/api-resources/$rid" "$(jq -nc --argjson a "$add" '{addedScopes:$a}')"); must '200|204' "add scopes to $1"
      ok "Added scopes to $1"
    else ok "API resource $1 up to date"; fi
  fi
  state_set "apiResources.$(jq -rn --arg n "$1" '$n|gsub("[^A-Za-z0-9]";"_")')" \
    "$(jq -nc --arg id "$rid" --arg i "$2" --arg t "$3" --argjson s "$4" '{id:$id,identifier:$i,type:$t,scopes:[$s[][0]]}')"
}
# Resource APIM's WSO2-IS-7 connector keeps APIM scopes in (its own constants:
# identifier "User-defined-oauth2-resource", name "User-defined OAuth2 Resource").
APIM_SCOPES_RESOURCE="User-defined-oauth2-resource"


# move_scope SCOPE TARGET_IDENTIFIER — if SCOPE lives in another (non-system) API resource,
# detach it from every role and app there and delete it, so it can be re-created in TARGET
# (IS scope names are unique per tenant). Roles/apps are re-bound by name in Phases 3/4.
move_scope() {
  local scope=$1 target=$2 owner rid ident id perms app
  owner=""
  CODE=$(api GET "/api/server/v1/api-resources?limit=200"); must 200 "list API resources"
  for rid in $(jq -r '.apiResources[]|select(.type=="BUSINESS" or .type=="MCP")|.id' "$RESP"); do
    CODE=$(api GET "/api/server/v1/api-resources/$rid"); must 200 "get API resource $rid"
    if jq -e --arg s "$scope" '[.scopes[]?.name]|index($s)' "$RESP" >/dev/null; then
      ident=$(jq -r .identifier "$RESP"); owner=$rid; break
    fi
  done
  [[ -z "$owner" || "$ident" == "$target" ]] && return 0
  log "Moving scope $scope: $ident -> $target"
  # roles holding it as a permission
  CODE=$(api GET "/scim2/v2/Roles?count=500"); must 200 "list roles"
  for id in $(jq -r '.Resources[]?|select(.audience.type=="application")|.id' "$RESP"); do
    CODE=$(api GET "/scim2/v2/Roles/$id"); must 200 "get role $id"
    if jq -e --arg s "$scope" '[.permissions[]?.value]|index($s)' "$RESP" >/dev/null; then
      perms=$(jq -c --arg s "$scope" '[.permissions[]|select(.value!=$s)|{value}]' "$RESP")
      local rname; rname=$(jq -r .displayName "$RESP")
      CODE=$(api PATCH "/scim2/v2/Roles/$id" "$(jq -nc --argjson p "$perms" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"replace",path:"permissions",value:$p}]}')" application/scim+json)
      must '200|204' "drop $scope from role $rname"; ok "  role $rname: $scope detached"
    fi
  done
  # apps authorized for it on the old resource. IS's own Console/My Account are skipped: IS
  # auto-authorizes MCP-type resources to the Console and refuses edits to it ("Patching
  # authorized APIs of the console application is not allowed"); the scope DELETE below
  # still succeeds with that binding in place (verified 2026-09-26).
  CODE=$(api GET "/api/server/v1/applications?limit=200"); must 200 "list apps"
  for app in $(jq -r '.applications[]|select(.name!="Console" and .name!="My Account")|.id' "$RESP"); do
    CODE=$(api GET "/api/server/v1/applications/$app/authorized-apis") || true
    [[ "$CODE" == 200 ]] || continue
    if jq -e --arg r "$owner" --arg s "$scope" '[.[]|select(.id==$r)|.authorizedScopes[]?.name]|index($s)' "$RESP" >/dev/null; then
      CODE=$(api PATCH "/api/server/v1/applications/$app/authorized-apis/$owner" "$(jq -nc --arg s "$scope" '{addedScopes:[],removedScopes:[$s]}')")
      must '200|204' "unauthorize $scope on app $app"; ok "  app $app: $scope unauthorized"
    fi
  done
  CODE=$(api DELETE "/api/server/v1/api-resources/$owner/scopes/$scope"); must '200|204' "delete $scope from $ident"
  ok "  $scope deleted from $ident"
}

# platform API resources
on_platform
ensure_api_resource APIPortalResouce apiportal-resource BUSINESS \
  '[["dp:api:read","Read API"],["dp:api:create","Create API"],["dp:api:update","Update API"],["dp:api:delete","Delete API"],["dp:api:manage","Manage API"],["dp:mcp_server:read","Read MCP server"],["dp:mcp_server:create","Create MCP server"],["dp:mcp_server:update","Update MCP server"],["dp:mcp_server:delete","Delete MCP server"],["dp:mcp_server:manage","Manage MCP server"]]'
ensure_api_resource platform-ai-api platform-ai-api BUSINESS \
  '[["ap:subscription:manage","Manage subscriptions"],["ap:organization:manage","Manage organization"],["ap:gateway:manage","Manage gateways"],["ap:rest_api:manage","Manage REST APIs"],["ap:project:manage","Manage projects"],["ap:llm_template:manage","Manage LLM templates"],["ap:secret:manage","Manage secrets"],["ap:gateway_custom_policy:manage","Manage gateway custom policies"],["ap:subscription_plan:manage","Manage subscription plans"],["ap:mcp_proxy:manage","Manage MCP proxies"],["ap:application:manage","Manage applications"],["ap:api_key:all:manage","Manage all API keys"],["ap:llm_proxy:manage","Manage LLM proxies"],["ap:llm_provider:manage","Manage LLM providers"],["ap:api_key:read","Read API keys"]]'
# use case: APIM shared scopes (into the shared User-defined-oauth2-resource) + its own API resources
if has_uc; then
  on_usecase
  APIM_SHARED_SCOPES_J=$(idf '.apimSharedScopes // []')
  for sc in $(jq -r '.[][0]' <<<"$APIM_SHARED_SCOPES_J"); do move_scope "$sc" "$APIM_SCOPES_RESOURCE"; done
  [[ "$APIM_SHARED_SCOPES_J" != "[]" ]] && ensure_api_resource "User-defined OAuth2 Resource" "$APIM_SCOPES_RESOURCE" BUSINESS "$APIM_SHARED_SCOPES_J"
  for (( i=0; i<$(idf '.apiResources // [] | length'); i++ )); do  # (BSD `seq 0 -1` yields 0 -1)
    r=$(idf ".apiResources[$i]")
    ensure_api_resource "$(jq -r .name <<<"$r")" "$(jq -r .identifier <<<"$r")" "$(jq -r '.type // "BUSINESS"' <<<"$r")" "$(jq -c .scopes <<<"$r")"
  done
fi

# ─── Phase 2: users, groups, agents ──────────────────────────────────────────
log "Phase 2: users, groups, agents"
user_id() {
  CODE=$(api GET "/scim2/Users?filter=$(enc "userName eq $1")"); must 200 "lookup user $1"
  jq -r '.Resources[0].id // empty' "$RESP"
}
# key|username|given|family|layer
USERS=("adminwso2|admin@demo.choreolabs.com|admin|admin|platform")   # Asgardeo's org owner: AI Workspace / API Portal admin
if has_uc; then
  # "$googleDemoUser" = the demo presenter's own Gmail (credentials.json demoUsers.googleUser): a local customer
  # that "Sign in with Google" links to (Google JIT looks the account up by email = username). The mock backend
  # re-keys its "$googleDemoUser" dataset to the same address. Skipped when demoUsers.googleUser is empty.
  GOOGLE_DEMO_USER=$(jq -r '.demoUsers.googleUser // "" | ascii_downcase | gsub("^\\s+|\\s+$"; "")' "$CREDENTIALS_FILE")
  GOOGLE_DEMO_NAME=$(jq -r '.demoUsers.googleUserName // ""' "$CREDENTIALS_FILE")
  [[ -n "$GOOGLE_DEMO_USER" ]] && log "Google demo user: $GOOGLE_DEMO_USER" \
    || warn "credentials.json demoUsers.googleUser not set: no Google-login customer with demo data"
  while IFS= read -r l; do [[ -n "$l" ]] && USERS+=("$l|usecase"); done < <(jq -r --arg g "$GOOGLE_DEMO_USER" --arg n "$GOOGLE_DEMO_NAME" '
    .users // [] | .[]
    | if .username == "$googleDemoUser" then
        if $g == "" then empty
        else .username = $g
             | if ($n | test("\\S")) then ($n | split(" ") | map(select(. != ""))) as $w
                 | .given = $w[0] | .family = (if ($w | length) > 1 then ($w[1:] | join(" ")) else .family end)
               else . end
        end
      else . end
    | "\(.key)|\(.username)|\(.given)|\(.family)"' "$IDF")
fi
for u in "${USERS[@]}"; do
  IFS='|' read -r key un given family layer <<<"$u"
  [[ "$layer" == platform ]] && on_platform || on_usecase
  id=$(user_id "$un")
  if [[ -z "$id" ]]; then
    CODE=$(api POST /scim2/Users "$(jq -nc --arg u "$un" --arg p "$USER_PASSWORD" --arg g "$given" --arg f "$family" \
      '{userName:$u,password:$p,name:{givenName:$g,familyName:$f},emails:[{primary:true,value:$u}]}')" application/scim+json)
    must 201 "create user $un"; id=$(jq -r .id "$RESP"); ok "Created user $un"
  else ok "User $un exists"; fi
  printf -v "UID_$key" '%s' "$id"
  state_set "users.$key" "$(jq -nc --arg u "$un" --arg p "$USER_PASSWORD" --arg id "$id" '{username:$u,password:$p,id:$id}')"
done
on_platform
ADMIN_UID=$(user_id "$IS_ADMIN_USER"); [[ -n "$ADMIN_UID" ]] || fail "IS admin user not found"
state_set "admin" "$(jq -nc --arg u "$IS_ADMIN_USER" --arg p "$IS_ADMIN_PASS" --arg id "$ADMIN_UID" '{username:$u,password:$p,id:$id}')"

# Organization reference for the API Platform (AI Workspace / API Portal). Its organization is
# "fullfloworg" (Platform API DB organizations.handle — originally the Asgardeo org name). The API
# Portal requires a token claim EQUAL to that handle; Asgardeo's org_name happened to match, IS's
# (org_name "Super", org_handle "carbon.super") can't. So users carry the standard local claim
# http://wso2.org/claims/organization = the handle, exposed as OIDC claim "org_ref" (added below)
# and put into the API-Portal app's access tokens; the portal maps its organization claim to
# org_ref when IS is the active IdP (scripts/deployment/14-deploy-api-portal.sh).
PLATFORM_ORG_HANDLE=$(jq -r '.identityProvider.platformOrgHandle // empty' "$CREDENTIALS_FILE")
[[ -n "$PLATFORM_ORG_HANDLE" ]] || fail "identityProvider.platformOrgHandle missing in credentials.json"
OIDC_DIALECT="aHR0cDovL3dzbzIub3JnL29pZGMvY2xhaW0"   # base64url("http://wso2.org/oidc/claim")
CODE=$(api GET "/api/server/v1/claim-dialects/$OIDC_DIALECT/claims"); must 200 "list OIDC claims"
if ! jq -e '[.[]|select(.claimURI=="org_ref")]|length>0' "$RESP" >/dev/null; then
  CODE=$(api POST "/api/server/v1/claim-dialects/$OIDC_DIALECT/claims" '{"claimURI":"org_ref","mappedLocalClaimURI":"http://wso2.org/claims/organization"}')
  must 201 "create OIDC claim org_ref"; ok "Created OIDC claim org_ref -> http://wso2.org/claims/organization"
fi
for uid in $ADMIN_UID $(for u in "${USERS[@]}"; do k=${u%%|*}; v="UID_$k"; echo "${!v}"; done); do
  CODE=$(api PATCH "/scim2/Users/$uid" "$(jq -nc --arg o "$PLATFORM_ORG_HANDLE" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"replace",value:{"urn:ietf:params:scim:schemas:extension:enterprise:2.0:User":{organization:$o}}}]}')" application/scim+json)
  must '200|204' "set organization on user $uid"
done
ok "organization=$PLATFORM_ORG_HANDLE set on all users (OIDC claim org_ref)"
# IS only emits a claim (even one listed in an app's accessTokenAttributes) when it belongs to a
# requested OIDC scope. The API Portal requests "openid profile email roles" -> add org_ref to
# "profile" (verified 2026-09-26: without this the portal's access token had no org_ref).
CODE=$(api GET "/api/server/v1/oidc/scopes/profile"); must 200 "get OIDC scope profile"
if ! jq -e '.claims|index("org_ref")' "$RESP" >/dev/null; then
  CODE=$(api PUT "/api/server/v1/oidc/scopes/profile" "$(jq -c '{displayName,description,claims:(.claims+["org_ref"])}' "$RESP")")
  must '200|204' "add org_ref to OIDC scope profile"; ok "OIDC scope 'profile' now includes org_ref"
fi

# group|member keys (use case)
GROUPS_SPEC=()
has_uc && while IFS= read -r l; do [[ -n "$l" ]] && GROUPS_SPEC+=("$l"); done < <(jq -r '.groups // [] | .[] | "\(.name)|\(.members|join(" "))"' "$IDF")
on_usecase
for g in ${GROUPS_SPEC[@]+"${GROUPS_SPEC[@]}"}; do
  IFS='|' read -r gname members <<<"$g"
  CODE=$(api GET "/scim2/Groups?filter=$(enc "displayName eq $gname")"); must 200 "lookup group $gname"
  gid=$(jq -r '.Resources[0].id // empty' "$RESP"); have=$(jq -c '[.Resources[0].members[]?.value]' "$RESP")
  want='[]'
  for m in $members; do v="UID_$m"; [[ -n "${!v:-}" ]] || continue   # e.g. "google" when demoUsers.googleUser is empty
    want=$(jq -c --arg id "${!v}" '. + [$id]' <<<"$want"); done
  if [[ -z "$gid" ]]; then
    CODE=$(api POST /scim2/Groups "$(jq -nc --arg n "$gname" --argjson w "$want" '{displayName:$n,members:[$w[]|{value:.}]}')" application/scim+json)
    must 201 "create group $gname"; gid=$(jq -r .id "$RESP"); ok "Created group $gname"
  else
    add=$(jq -c --argjson h "$have" '[.[]|select(. as $x|$h|index($x)|not)]' <<<"$want")
    if [[ "$add" != "[]" ]]; then
      CODE=$(api PATCH "/scim2/Groups/$gid" "$(jq -nc --argjson a "$add" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"add",value:{members:[$a[]|{value:.}]}}]}')" application/scim+json)
      must '200|204' "add members to $gname"; ok "Added $(jq length <<<"$add") member(s) to $gname"
    else ok "Group $gname up to date"; fi
  fi
  printf -v "GID_$gname" '%s' "$gid"
  state_set "groups.$gname" "$(jq -nc --arg id "$gid" --arg m "$members" '{id:$id,members:($m|split(" "))}')"
done

# key|display name|description (use case)
AGENTS=()
has_uc && while IFS= read -r l; do [[ -n "$l" ]] && AGENTS+=("$l"); done < <(jq -r '.agents // [] | .[] | "\(.key)|\(.displayName)|\(.description)"' "$IDF")
CODE=$(api GET "/scim2/Agents?count=200"); must 200 "list agents"; ALL_AGENTS=$(cat "$RESP")
for a in ${AGENTS[@]+"${AGENTS[@]}"}; do
  IFS='|' read -r key dname desc <<<"$a"
  aid=$(jq -r --arg d "$dname" '[.Resources[]?|select(.["urn:scim:wso2:agent:schema"].DisplayName==$d)][0].id // empty' <<<"$ALL_AGENTS")
  secret=$(existing ".$UC_SEC.agents.$key.agentSecret")
  if [[ -z "$aid" ]]; then
    CODE=$(api POST /scim2/Agents "$(jq -nc --arg d "$dname" --arg x "$desc" --arg o "$ADMIN_UID" \
      '{"urn:scim:wso2:agent:schema":{DisplayName:$d,Description:$x,Owner:$o}}')" application/scim+json)
    must 201 "create agent $dname"; aid=$(jq -r .id "$RESP"); secret=$(jq -r '.password // empty' "$RESP")
    ok "Created agent '$dname' ($aid)"
  else
    ok "Agent '$dname' exists ($aid)"
    [[ -n "$secret" ]] || warn "  no saved secret for '$dname' — IS only returns it on create (delete the agent and re-run to get a new one)"
  fi
  printf -v "AID_$key" '%s' "$aid"
  state_set "agents.$key" "$(jq -nc --arg id "$aid" --arg s "$secret" --arg d "$dname" '{displayName:$d,agentId:$id,agentUsername:("AGENT/"+$id),agentSecret:$s}')"
done
on_platform
# ─── Phase 2b: Google connection (optional) ──────────────────────────────────
GOOGLE_IDP="Google"; GOOGLE_OPTIONS='[]'
G_CLIENT_ID=$(jq -r '.google.clientId // empty' "$CREDENTIALS_FILE")
G_CLIENT_SECRET=$(jq -r '.google.clientSecret // empty' "$CREDENTIALS_FILE")
# google.redirectUri only applies when it is on IS's own host; otherwise <IS>/commonauth (the Google
# OAuth client must list it as an authorized redirect URI).
G_REDIRECT=$(jq -r --arg d "$IS_URL/commonauth" --arg b "$IS_URL/" '.google.redirectUri // "" | if startswith($b) then . else $d end' "$CREDENTIALS_FILE")
if [[ -n "$G_CLIENT_ID" && -n "$G_CLIENT_SECRET" ]]; then
  log "Phase 2b: $GOOGLE_IDP connection"
  G_AUTHN=$(jq -nc --arg id "$G_CLIENT_ID" --arg sec "$G_CLIENT_SECRET" --arg cb "$G_REDIRECT" '{
    authenticatorId:"R29vZ2xlT0lEQ0F1dGhlbnRpY2F0b3I", isEnabled:true, isDefault:true,
    properties:[{key:"ClientId",value:$id},{key:"ClientSecret",value:$sec},{key:"callbackUrl",value:$cb},
                {key:"AdditionalQueryParameters",value:"scope=email openid profile"}]}')
  G_JIT='{"isEnabled":true,"scheme":"PROVISION_SILENTLY","userstore":"PRIMARY","associateLocalUser":true,
    "attributeSyncMethod":"PRESERVE_LOCAL",
    "accountLookupAttributeMappings":[{"federatedAttribute":"email","localAttribute":"http://wso2.org/claims/username"}]}'
  CODE=$(api GET "/api/server/v1/identity-providers?filter=$(enc "name eq $GOOGLE_IDP")"); must 200 "list identity providers"
  G_IDP_ID=$(jq -r '.identityProviders[0].id // empty' "$RESP")
  if [[ -z "$G_IDP_ID" ]]; then
    CODE=$(api POST /api/server/v1/identity-providers "$(jq -nc --arg n "$GOOGLE_IDP" --argjson a "$G_AUTHN" --argjson j "$G_JIT" '{
      name:$n, description:"Login users with existing Google accounts.", templateId:"google-idp",
      image:"assets/images/logos/google.svg", isPrimary:false, isFederationHub:false,
      claims:{userIdClaim:{uri:"http://wso2.org/claims/username"},roleClaim:{uri:"http://wso2.org/claims/role"},provisioningClaims:[]},
      federatedAuthenticators:{defaultAuthenticatorId:$a.authenticatorId, authenticators:[$a]},
      provisioning:{jit:$j}}')")
    must 201 "create $GOOGLE_IDP connection"
    ok "Created $GOOGLE_IDP connection ($(jq -r .id "$RESP"))"
  else
    CODE=$(api PUT "/api/server/v1/identity-providers/$G_IDP_ID/federated-authenticators/R29vZ2xlT0lEQ0F1dGhlbnRpY2F0b3I" "$(jq -c 'del(.authenticatorId)' <<<"$G_AUTHN")")
    must 200 "update $GOOGLE_IDP authenticator"
    CODE=$(api PUT "/api/server/v1/identity-providers/$G_IDP_ID/provisioning/jit" "$G_JIT"); must 200 "update $GOOGLE_IDP JIT"
    ok "$GOOGLE_IDP connection converged ($G_IDP_ID)"
  fi
  GOOGLE_OPTIONS=$(jq -nc --arg n "$GOOGLE_IDP" '[$n+"/GoogleOIDCAuthenticator"]')
else
  warn "Phase 2b skipped: credentials.json google.clientId/clientSecret not set — apps get no Google login option"
fi
# ─── Phase 2c: Digital Wallet (OpenID4VP) connection, if one exists ──────────
# Not created here — setup-is-verifiable-credentials.sh makes the "Personal Wallet" connection. If it
# exists, apps whose identity.json authSteps contain "$wallet" keep it as a step-1 option, so re-running
# this script doesn't drop it.
WALLET_IDP="Personal Wallet"; WALLET_OPTIONS='[]'
CODE=$(api GET "/api/server/v1/identity-providers?filter=$(enc "name eq $WALLET_IDP")"); must 200 "list identity providers"
W_IDP_ID=$(jq -r '.identityProviders[0].id // empty' "$RESP")
if [[ -n "$W_IDP_ID" ]]; then
  CODE=$(api GET "/api/server/v1/identity-providers/$W_IDP_ID/federated-authenticators"); must 200 "read $WALLET_IDP authenticators"
  W_AUTHN=$(jq -r '.defaultAuthenticatorId as $d | (.authenticators[]? | select(.authenticatorId==$d) | .name) // empty' "$RESP")
  [[ -n "$W_AUTHN" ]] && WALLET_OPTIONS=$(jq -nc --arg o "$WALLET_IDP/$W_AUTHN" '[$o]') \
    && ok "$WALLET_IDP connection found — offered where identity.json says \"\$wallet\""
fi
# Wallet login is already two factors (device-bound key + wallet PIN/biometric), so TOTP (step 2)
# runs only after username/password or Google.
# NOTE (2026-10-06): no role assignment here. assignUserRolesV2 acts on the federated wallet subject,
# not the local (JIT) account, so it never gave wallet users a role on 7.4.0-SNAPSHOT
# (docs/README_verifiable_credentials.md, Step 9). Wallet-created users need admin activation (group).
# Shared with setup-is-verifiable-credentials.sh (C4), so both write the identical script.
WALLET_SKIPS_TOTP_SCRIPT=$(sed "s/__WALLET_IDP__/$WALLET_IDP/" "$ROOT_DIR/scripts/lib/is-login-scripts/wallet-skips-totp.js")

# ─── Phase 3: applications ───────────────────────────────────────────────────
log "Phase 3: applications"
CLAIMS='["http://wso2.org/claims/emailaddress","http://wso2.org/claims/givenname","http://wso2.org/claims/lastname","http://wso2.org/claims/groups","http://wso2.org/claims/roles"]'
PLATFORM_APPS=$(jq -nc '[
 {key:"APIPortal", name:"API-Portal", aba:false, claims:["http://wso2.org/claims/roles","http://wso2.org/claims/organization"],
  oidc:{grantTypes:["authorization_code","client_credentials","refresh_token","password"], publicClient:false, accessTokenType:"JWT",
        accessTokenAttributes:["roles","org_ref"], pkce:{mandatory:true,supportPlainTransformAlgorithm:false},
        callbackURLs:["regexp=(http://localhost:3000|https://apiportal\\.demo\\.choreolabs\\.com/api\\-portal/fullfloworg/callback|https://apiportal\\.demo\\.choreolabs\\.com/api\\-portal/fullfloworg)"],
        allowedOrigins:["https://apiportal.demo.choreolabs.com","http://localhost:3000"]},
  apis:{"apiportal-resource":"*"}},
 {key:"AIWorkspace", name:"AI-Workspace", aba:false,
  claims:["http://wso2.org/claims/emailaddress","http://wso2.org/claims/givenname","http://wso2.org/claims/lastname","http://wso2.org/claims/fullname","http://wso2.org/claims/displayName","http://wso2.org/claims/username","http://wso2.org/claims/organization"],
  oidc:{grantTypes:["refresh_token","authorization_code","password","client_credentials"], publicClient:false, accessTokenType:"JWT",
        accessTokenAttributes:["org_ref"], pkce:{mandatory:true,supportPlainTransformAlgorithm:false},
        callbackURLs:["regexp=(https://aiworkspace\\.demo\\.choreolabs\\.com/ai\\-workspace/api/auth/callback|https://aiworkspace\\.demo\\.choreolabs\\.com/ai\\-workspace/login)"],
        allowedOrigins:["https://aiworkspace.demo.choreolabs.com"]},
  apis:{"platform-ai-api":"*"}}
]')
# expand identity.json placeholders in an app spec
expand_app() {
  jq -c --argjson c "$CLAIMS" --argjson g "$GOOGLE_OPTIONS" --argjson w "$WALLET_OPTIONS" --arg s "$WALLET_SKIPS_TOTP_SCRIPT" '
    (if .claims=="$defaultClaims" then .claims=$c else . end)
    | (if .mappedLocalSubject=="$ifGoogle" then .mappedLocalSubject=($g|length>0) else . end)
    | (if .authScript=="$walletSkipsTotp" then .authScript=$s else . end)
    | (if .authSteps then .authSteps |= map([.[] as $o | if $o=="$google" then $g[] elif $o=="$wallet" then $w[] else $o end]) else . end)
    | del(._doc)' <<<"$1"
}
converge_apps() {  # JSON array of specs
  local apps=$1 i spec key
  for (( i=0; i<$(jq length <<<"$apps"); i++ )); do  # (BSD `seq 0 -1` yields 0 -1 -> app "null")
    spec=$(expand_app "$(jq -c ".[$i]" <<<"$apps")"); key=$(jq -r .key <<<"$spec")
    ensure_app "$spec"
    printf -v "APPID_$key" '%s' "$APP_UUID"
    record_app "$key" "$spec"; state_set "applications.$key.name" "$(jq -c .name <<<"$spec")"
    ok "App $(jq -r .name <<<"$spec") converged (clientId=$CLIENT_ID)"
  done
}
on_platform; converge_apps "$PLATFORM_APPS"
UC_APPS='[]'; has_uc && UC_APPS=$(idf '.applications // []')
on_usecase; converge_apps "$UC_APPS"

# PUT (update) or POST (create) a branding preference; $1 = path prefix ("" or "/o"), $2 = payload file
# (curl -d @file: the payload embeds the hero image, ~250 KB — too big to pass around as an argument)
apply_branding() {
  CODE=$(api PUT "$1/api/server/v1/branding-preference" "@$2")
  [[ "$CODE" =~ ^2 ]] || CODE=$(api POST "$1/api/server/v1/branding-preference" "@$2")
  [[ "$CODE" =~ ^2 ]]
}
# Login page = shared layout scripts/lib/is-branding/login-page/ filled from identity.json branding
# (palette, page texts, heroImage file embedded as data: URI, else fallbackUrl) by build-login-branding.py
BRANDING_PY="$ROOT_DIR/scripts/lib/is-branding/build-login-branding.py"; BRANDING_ON=0; BFILE=$(mktemp)
if has_uc && jq -e '.branding.page' "$IDF" >/dev/null 2>&1; then
  BRANDING_ON=1
  for bapp in $(jq -r '.branding.apps // [] | .[]' "$IDF"); do
    bv="APPID_$bapp"
    if ! python3 "$BRANDING_PY" "$IDF" --name "${!bv}" > "$BFILE"; then warn "$bapp: login branding payload failed — skipped"; continue; fi
    if apply_branding "" "$BFILE"; then ok "$bapp login branding applied ($(( $(wc -c < "$BFILE") / 1024 )) KB)"
    else warn "$bapp branding failed (HTTP $CODE): $(head -c 300 "$RESP")"; fi
  done
fi

# ─── Phase 4: roles (application audience) ───────────────────────────────────
log "Phase 4: roles"
# role|audience app key|permissions (space)|groups (space)|users: user keys, agent:<key>, admin|layer
ROLES=(
  "ap_admin|APIPortal|||admin adminwso2|platform"
  "ap_subscriber|APIPortal||||platform"
  "ai_workspace_admin|AIWorkspace|ap:subscription:manage ap:organization:manage ap:gateway:manage ap:rest_api:manage ap:project:manage ap:llm_template:manage ap:secret:manage ap:gateway_custom_policy:manage ap:subscription_plan:manage ap:mcp_proxy:manage ap:application:manage ap:api_key:all:manage ap:llm_proxy:manage ap:llm_provider:manage ap:api_key:read||admin adminwso2|platform"
)
has_uc && while IFS= read -r l; do [[ -n "$l" ]] && ROLES+=("$l|usecase"); done < <(jq -r '.roles // [] | .[] | "\(.name)|\(.app)|\((.permissions // [])|join(" "))|\((.groups // [])|join(" "))|\((.users // [])|join(" "))"' "$IDF")
PATCHOP='urn:ietf:params:scim:api:messages:2.0:PatchOp'
# Roles that MOVED to another app: the lookup below matches name+audience, so the copy on the old app
# would otherwise stay bound forever. role|old audience app key
RETIRED_ROLES=()
has_uc && while IFS= read -r l; do [[ -n "$l" ]] && RETIRED_ROLES+=("$l"); done < <(jq -r '.retiredRoles // [] | .[] | "\(.name)|\(.app)"' "$IDF")
for r in ${RETIRED_ROLES[@]+"${RETIRED_ROLES[@]}"}; do
  IFS='|' read -r rname appkey <<<"$r"; v="APPID_$appkey"; aud=${!v}
  CODE=$(api GET "/scim2/v2/Roles?filter=$(enc "displayName eq $rname")&count=50"); must 200 "lookup role $rname"
  rid=$(jq -r --arg a "$aud" '[.Resources[]?|select(.audience.value==$a)][0].id // empty' "$RESP")
  [[ -z "$rid" ]] && continue
  CODE=$(api DELETE "/scim2/v2/Roles/$rid"); must '204|200' "delete retired role $rname ($appkey)"
  # IS leaves the deleted role's id in the app's associatedRoles (seen on 7.4.0, 2026-10-04) — drop it.
  # Never PATCH an EMPTY roles list: that deletes every role of the app.
  CODE=$(api GET "/api/server/v1/applications/$aud"); must 200 "get app $appkey"
  keep=$(jq -c --arg r "$rid" '[.associatedRoles.roles[]?|select(.id!=$r)|{id}]' "$RESP")
  if [[ "$keep" != "[]" ]] && jq -e --arg r "$rid" 'any(.associatedRoles.roles[]?; .id==$r)' "$RESP" >/dev/null; then
    CODE=$(api PATCH "/api/server/v1/applications/$aud" "$(jq -nc --argjson k "$keep" '{associatedRoles:{allowedAudience:"APPLICATION",roles:$k}}')")
    must '200|204' "drop dangling $rname from $appkey"
  fi
  ok "Removed retired role $rname from $appkey"
done
for r in "${ROLES[@]}"; do
  IFS='|' read -r rname appkey perms groups users layer <<<"$r"
  [[ "$layer" == platform ]] && on_platform || on_usecase
  v="APPID_$appkey"; aud=${!v}
  perms_j=$(jq -nc --arg p "$perms" '$p|split(" ")|map(select(.!=""))|map({value:.})')
  CODE=$(api GET "/scim2/v2/Roles?filter=$(enc "displayName eq $rname")&count=50"); must 200 "lookup role $rname"
  rid=$(jq -r --arg a "$aud" '[.Resources[]?|select(.audience.value==$a)][0].id // empty' "$RESP")
  if [[ -z "$rid" ]]; then
    CODE=$(api POST /scim2/v2/Roles "$(jq -nc --arg n "$rname" --arg a "$aud" --argjson p "$perms_j" \
      '{schemas:["urn:ietf:params:scim:schemas:extension:2.0:Role"],displayName:$n,audience:{type:"application",value:$a},permissions:$p}')" application/scim+json)
    must 201 "create role $rname"; rid=$(jq -r .id "$RESP"); ok "Created role $rname (audience $appkey)"
  else
    CODE=$(api PATCH "/scim2/v2/Roles/$rid" "$(jq -nc --argjson p "$perms_j" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"replace",path:"permissions",value:$p}]}')" application/scim+json)
    must '200|204' "set permissions on $rname"; ok "Role $rname exists — permissions re-synced"
  fi
  CODE=$(api GET "/scim2/v2/Roles/$rid"); must 200 "get role $rname"; cur=$(cat "$RESP")
  add_g='[]'; for g in $groups; do gv="GID_$g"; add_g=$(jq -c --arg id "${!gv}" '. + [$id]' <<<"$add_g"); done
  add_u='[]'
  for u in $users; do
    case "$u" in
      agent:*) av="AID_${u#agent:}"; id=${!av} ;;
      admin)   id=$ADMIN_UID ;;
      *)       uv="UID_$u"; id=${!uv:-} ;;
    esac
    [[ -n "$id" ]] || continue
    add_u=$(jq -c --arg id "$id" '. + [$id]' <<<"$add_u")
  done
  add_g=$(jq -c --argjson c "$cur" '[.[]|select(. as $x|[$c.groups[]?.value]|index($x)|not)]' <<<"$add_g")
  add_u=$(jq -c --argjson c "$cur" '[.[]|select(. as $x|[$c.users[]?.value]|index($x)|not)]' <<<"$add_u")
  if [[ "$add_g" != "[]" ]]; then
    CODE=$(api PATCH "/scim2/v2/Roles/$rid/Groups" "$(jq -nc --argjson a "$add_g" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"groups",value:[$a[]|{value:.}]}]}')" application/scim+json)
    [[ "$CODE" =~ ^(200|204)$ ]] || { CODE=$(api PATCH "/scim2/v2/Roles/$rid" "$(jq -nc --argjson a "$add_g" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"groups",value:[$a[]|{value:.}]}]}')" application/scim+json); }
    must '200|204' "bind groups to $rname"; ok "  bound groups: $groups"
  fi
  if [[ "$add_u" != "[]" ]]; then
    CODE=$(api PATCH "/scim2/v2/Roles/$rid/Users" "$(jq -nc --argjson a "$add_u" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"users",value:[$a[]|{value:.}]}]}')" application/scim+json)
    [[ "$CODE" =~ ^(200|204)$ ]] || { CODE=$(api PATCH "/scim2/v2/Roles/$rid" "$(jq -nc --argjson a "$add_u" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"users",value:[$a[]|{value:.}]}]}')" application/scim+json); }
    must '200|204' "bind users to $rname"; ok "  bound users: $users"
  fi
  state_set "roles.$rname" "$(jq -nc --arg id "$rid" --arg a "$appkey" --arg p "$perms" --arg g "$groups" --arg u "$users" \
    '{id:$id,audienceApp:$a,permissions:($p|split(" ")|map(select(.!=""))),groups:($g|split(" ")|map(select(.!=""))),users:($u|split(" ")|map(select(.!="")))}')"
done
# ─── Phase 5: organizations (B2B) ────────────────────────────────────────────
log "Phase 5: organizations"
on_usecase
# key|name|description|users|primary|accent|light tint|page tint (identity.json b2b.organizations)
PARTNERS=()
has_uc && while IFS= read -r l; do [[ -n "$l" ]] && PARTNERS+=("$l"); done < <(jq -r '.b2b.organizations // [] | .[] | "\(.key)|\(.name)|\(.description)|\(.users|join(" "))|\(.palette.primary)|\(.palette.accent)|\(.palette.light)|\(.palette.tint)"' "$IDF")
if [[ ${#PARTNERS[@]} -gt 0 ]]; then
B2B_PORTAL=$(jq -r '.b2b.portalApp' "$IDF"); B2B_PROV=$(jq -r '.b2b.provisionerApp' "$IDF")
ORG_IDS='[]'
for p in "${PARTNERS[@]}"; do
  IFS='|' read -r key name desc _ <<<"$p"
  CODE=$(api GET "/api/server/v1/organizations?filter=$(enc "name eq $name")&limit=5"); must 200 "lookup org $name"
  oid=$(jq -r '.organizations[0].id // empty' "$RESP")
  if [[ -z "$oid" ]]; then
    CODE=$(api POST /api/server/v1/organizations "$(jq -nc --arg n "$name" --arg d "$desc" '{name:$n,description:$d}')")
    must 201 "create org $name"; oid=$(jq -r .id "$RESP"); ok "Created org '$name' ($oid)"
  else ok "Org '$name' exists ($oid)"; fi
  printf -v "OID_$key" '%s' "$oid"; ORG_IDS=$(jq -c --arg o "$oid" '. + [$o]' <<<"$ORG_IDS")
done

share_app() {  # app uuid, name
  local body; body=$(jq -nc --argjson o "$ORG_IDS" '{shareWithAllChildren:false,sharedOrganizations:$o}')
  CODE=$(api POST "/api/server/v1/applications/$1/share" "$body"); must '200|202|204' "share $2"
  local i n
  for i in $(seq 1 20); do
    CODE=$(api GET "/api/server/v1/applications/$1/shared-apps")
    n=$(jq '.sharedApplications|length' "$RESP" 2>/dev/null || echo 0)
    [[ "$n" -ge $(jq length <<<"$ORG_IDS") ]] && break; sleep 3
  done
  ok "$2 shared with $n org(s)"
}
v="APPID_$B2B_PROV"; share_app "${!v}" "$B2B_PROV"
# The B2B portal app: shared with SELECTED app roles per org (POST /applications/share), and
# roles missing from an existing share are added incrementally (PATCH). orgKey|roles (space)
B2B_SHARED_ROLES=(); B2B_ROLE_USERS=()
while IFS= read -r l; do [[ -n "$l" ]] && B2B_SHARED_ROLES+=("$l"); done < <(jq -r '.b2b.organizations[] | "\(.key)|\((.sharedRoles // [])|join(" "))"' "$IDF")
# Org users given those shared roles inside each org (after the users exist). orgKey|role|users (space)
while IFS= read -r l; do [[ -n "$l" ]] && B2B_ROLE_USERS+=("$l"); done < <(jq -r '.b2b.organizations[] | .key as $k | (.roleUsers // {}) | to_entries[] | "\($k)|\(.key)|\(.value|join(" "))"' "$IDF")
share_app_with_roles() {  # app uuid, app name
  local app=$1 aname=$2 r key roles oid want have miss body
  CODE=$(api GET "/api/server/v1/applications/$app/share"); must 200 "get sharing of $aname"
  local cur; cur=$(cat "$RESP")
  for r in "${B2B_SHARED_ROLES[@]}"; do
    IFS='|' read -r key roles <<<"$r"; v="OID_$key"; oid=${!v}
    want=$(jq -nc --arg r "$roles" --arg a "$aname" '$r|split(" ")|map(select(.!="")|{displayName:.,audience:{display:$a,type:"application"}})')
    if ! jq -e --arg o "$oid" 'any(.organizations[]?; .id==$o)' <<<"$cur" >/dev/null; then
      body=$(jq -nc --arg app "$app" --arg o "$oid" --argjson w "$want" \
        '{applicationId:$app,organizations:[{orgId:$o,policy:"SELECTED_ORG_ONLY",roleSharing:{mode:"SELECTED",roles:$w}}]}')
      CODE=$(api POST /api/server/v1/applications/share "$body"); must '200|202|204' "share $aname with $key"
      ok "$aname shared with $key (roles: $roles)"
    else
      have=$(jq -c --arg o "$oid" '[.organizations[]|select(.id==$o)|.roles[]?.displayName]' <<<"$cur")
      miss=$(jq -c --argjson h "$have" '[.[]|select(.displayName as $n|$h|index($n)|not)]' <<<"$want")
      if [[ "$miss" != "[]" ]]; then
        body=$(jq -nc --arg app "$app" --arg o "$oid" --argjson m "$miss" \
          '{applicationId:$app,Operations:[{op:"add",path:("organizations[orgId eq "+$o+"].roles"),value:$m}]}')
        CODE=$(api PATCH /api/server/v1/applications/share "$body"); must '200|202|204' "add roles to $aname in $key"
        ok "$aname in $key: added roles $(jq -r 'map(.displayName)|join(" ")' <<<"$miss")"
      else ok "$aname already shared with $key (roles: $roles)"; fi
    fi
  done
}
v="APPID_$B2B_PORTAL"; share_app_with_roles "${!v}" "$B2B_PORTAL"

PROV_ID=$(jq -r --arg k "$B2B_PROV" '.applications[$k].clientId' "$UC_STATE")
PROV_SECRET=$(jq -r --arg k "$B2B_PROV" '.applications[$k].clientSecret' "$UC_STATE")
ORG_SCOPES="internal_org_user_mgt_create internal_org_user_mgt_list internal_org_user_mgt_view internal_org_role_mgt_view internal_org_role_mgt_users_update internal_org_branding_preference_update"
for p in "${PARTNERS[@]}"; do
  IFS='|' read -r key name _ users primary accent light tint <<<"$p"
  v="OID_$key"; oid=${!v}
  OT_RESP=$(curl -s -u "$PROV_ID:$PROV_SECRET" "$IS_URL/oauth2/token" -d grant_type=organization_switch \
    --data-urlencode "token=$ROOT_TOKEN" -d "switching_organization=$oid" --data-urlencode "scope=$ORG_SCOPES")
  OTOKEN=$(jq -r '.access_token // empty' <<<"$OT_RESP")
  [[ -n "$OTOKEN" ]] || fail "No org-level token for $name: $OT_RESP"
  SAVED=("${AUTH[@]}"); AUTH=(-H "Authorization: Bearer $OTOKEN")
  for email in $users; do
    first=$(tr '[:lower:]' '[:upper:]' <<<"${email:0:1}")${email:1}; first=${first%%@*}
    CODE=$(api GET "/o/scim2/Users?filter=$(enc "userName eq $email")"); must 200 "lookup $email in $name"
    if [[ -z "$(jq -r '.Resources[0].id // empty' "$RESP")" ]]; then
      CODE=$(api POST /o/scim2/Users "$(jq -nc --arg e "$email" --arg f "$first" --arg o "$name" --arg p "$USER_PASSWORD" \
        '{userName:$e,password:$p,name:{givenName:$f,familyName:$o},emails:[{primary:true,value:$e}]}')" application/scim+json)
      must 201 "create $email in $name"; ok "  [$name] created user $email"
    else ok "  [$name] user $email exists"; fi
  done
  # Org login branding: the use case's login page in the org's palette and texts (identity.json branding.page.org)
  if [[ $BRANDING_ON == 1 ]]; then
    if python3 "$BRANDING_PY" "$IDF" --org "$key" --name "$oid" > "$BFILE" && apply_branding /o "$BFILE"; then
      ok "  [$name] login branding applied ($primary)"
    else warn "  [$name] branding failed (HTTP ${CODE:-n/a}): $(head -c 300 "$RESP")"; fi
  fi
  # Shared app roles -> org users (sharing is async: wait for the role to appear in the org)
  for ru in "${B2B_ROLE_USERS[@]}"; do
    IFS='|' read -r rkey rname rusers <<<"$ru"; [[ "$rkey" == "$key" ]] || continue
    rid=""
    for i in $(seq 1 20); do
      CODE=$(api GET "/o/scim2/v2/Roles?filter=$(enc "displayName eq $rname")&count=10")
      rid=$(jq -r --arg a "$B2B_PORTAL" '[.Resources[]?|select(.audience.display==$a)][0].id // empty' "$RESP" 2>/dev/null)
      [[ -n "$rid" ]] && break; sleep 3
    done
    [[ -n "$rid" ]] || { warn "  [$name] role $rname not shared into the org yet — users not assigned"; continue; }
    CODE=$(api GET "/o/scim2/v2/Roles/$rid"); must 200 "get org role $rname in $name"; cur=$(cat "$RESP")
    add_u='[]'
    for email in $rusers; do
      CODE=$(api GET "/o/scim2/Users?filter=$(enc "userName eq $email")"); must 200 "lookup $email in $name"
      uid=$(jq -r '.Resources[0].id // empty' "$RESP"); [[ -n "$uid" ]] || continue
      jq -e --arg u "$uid" 'any(.users[]?; .value==$u)' <<<"$cur" >/dev/null || add_u=$(jq -c --arg id "$uid" '. + [$id]' <<<"$add_u")
    done
    if [[ "$add_u" != "[]" ]]; then
      CODE=$(api PATCH "/o/scim2/v2/Roles/$rid/Users" "$(jq -nc --argjson a "$add_u" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"users",value:[$a[]|{value:.}]}]}')" application/scim+json)
      [[ "$CODE" =~ ^(200|204)$ ]] || CODE=$(api PATCH "/o/scim2/v2/Roles/$rid" "$(jq -nc --argjson a "$add_u" --arg s "$PATCHOP" '{schemas:[$s],Operations:[{op:"add",path:"users",value:[$a[]|{value:.}]}]}')" application/scim+json)
      must '200|204' "assign $rname in $name"; ok "  [$name] $rname -> $rusers"
    else ok "  [$name] $rname already assigned ($rusers)"; fi
  done
  AUTH=("${SAVED[@]}")
  state_set "organizations.$key" "$(jq -nc --arg id "$oid" --arg n "$name" --arg u "$users" --arg p "$USER_PASSWORD" \
    '{orgId:$id,orgName:$n,users:($u|split(" ")),password:$p,tokenEndpoint:("'"$IS_URL"'/o/"+$id+"/oauth2/token")}')"
done

# Console access to the partner orgs: the orgs are created by an M2M app, so no human is a member and
# the Console hides "Switch". Share the root admin with each org + the org's Console "Administrator"
# role (the Console's Shared Access UI does not offer that system role; the API does).
CONSOLE_ADMIN_ROLE='[{"displayName":"Administrator","audience":{"display":"Console","type":"application"}}]'
CODE=$(api GET "/api/server/v2/users/$ADMIN_UID/share?attributes=roles"); must 200 "get admin sharing"
ADMIN_SHARE=$(cat "$RESP")
for p in "${PARTNERS[@]}"; do
  IFS='|' read -r key name _ <<<"$p"; v="OID_$key"; oid=${!v}
  if ! jq -e --arg o "$oid" 'any(.organizations[]?; .orgId==$o)' <<<"$ADMIN_SHARE" >/dev/null; then
    CODE=$(api POST /api/server/v2/users/share "$(jq -nc --arg u "$ADMIN_UID" --arg o "$oid" --argjson r "$CONSOLE_ADMIN_ROLE" \
      '{userCriteria:{userIds:[$u]},organizations:[{orgId:$o,policy:"SELECTED_ORG_ONLY",roleAssignment:{mode:"SELECTED",roles:$r}}]}')")
    must '200|202' "share $IS_ADMIN_USER with $name"; ok "$IS_ADMIN_USER shared with $name (Console Administrator)"
  elif ! jq -e --arg o "$oid" 'any(.organizations[]?|select(.orgId==$o)|.roles[]?; .displayName=="Administrator" and .audience.display=="Console")' <<<"$ADMIN_SHARE" >/dev/null; then
    CODE=$(api PATCH /api/server/v2/users/share "$(jq -nc --arg u "$ADMIN_UID" --arg o "$oid" --argjson r "$CONSOLE_ADMIN_ROLE" \
      '{userCriteria:{userIds:[$u]},Operations:[{op:"add",path:("organizations[orgId eq "+$o+"].roles"),value:$r}]}')")
    must '200|202' "give $IS_ADMIN_USER Console Administrator in $name"; ok "$IS_ADMIN_USER: Console Administrator added in $name"
  else ok "$IS_ADMIN_USER already Console Administrator in $name"; fi
done
fi   # B2B organizations


# ─── Phase 6: credentials.json ───────────────────────────────────────────────
log "Phase 6: writing credentials.json -> $IS_SEC${UC:+ (use case $UC -> $UC_SEC)}"
on_platform
state_set "baseUrl" "\"$IS_URL\""
state_set "endpoints" "$(jq -nc --arg b "$IS_URL" '{
  wellKnown:($b+"/oauth2/token/.well-known/openid-configuration"), issuer:($b+"/oauth2/token"),
  authorize:($b+"/oauth2/authorize"), token:($b+"/oauth2/token"), jwks:($b+"/oauth2/jwks"),
  introspect:($b+"/oauth2/introspect"), revoke:($b+"/oauth2/revoke"), userinfo:($b+"/oauth2/userinfo"),
  scim2Me:($b+"/scim2/Me"), logout:($b+"/oidc/logout"), console:($b+"/console"), myAccount:($b+"/myaccount"),
  dcr:($b+"/api/identity/oauth2/dcr/v1.1/register"), apiResources:($b+"/api/server/v1/api-resources"), roles:($b+"/scim2/v2/Roles")}')"
state_set "notes" "\"${IS_URL#https://} resolves to the IS Service ClusterIP inside the cluster (is740 TLS cert, trusted by APIM/ballerina truststores) and to the ingress (mkcert cert) from the Mac. Written by scripts/wso2_component_configurations/setup-is-identity-resources.sh.\""
T=$(mktemp)
# keep keys owned by other scripts (e.g. keyManager from configure-is-key-manager.sh): deep-merge
jq --arg sec "$IS_SEC" --slurpfile s "$PL_STATE" '.[$sec] = ((.[$sec] // {}) * $s[0])' "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
if has_uc; then
  jq --arg p "$UC_SEC" --slurpfile s "$UC_STATE" '($p|split(".")) as $k | setpath($k; ((getpath($k) // {}) * $s[0]))' "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
fi
chmod 600 "$CREDENTIALS_FILE"
ok "credentials.json updated ($IS_SEC: $(jq -r --arg sec "$IS_SEC" '.[$sec]|keys|join(", ")' "$CREDENTIALS_FILE"))"

# site_passwords.json (repo root, git-ignored): every demo site's logins, from the credentials just written
python3 "$ROOT_DIR/scripts/usecase/generate-site-passwords.py" ${UC:+"$UC"} || echo "[WARN] site_passwords.json not regenerated"

echo ""
echo "================================================"
echo "  Done. IS console: $IS_URL/console (admin / credentials.json IdentityServer740.admin.password)"
echo "  Management app  : $MGMT_APP (clientId=$MGMT_ID)"
echo "  Layers          : platform${UC:+ + $UC}"
echo "  Users           : ${#USERS[@]} (+ admin) | groups: ${#GROUPS_SPEC[@]} | agents: ${#AGENTS[@]}"
echo "  Apps            : $(( $(jq length <<<"$PLATFORM_APPS") + $(jq length <<<"$UC_APPS") )) (+ $MGMT_APP) | roles: ${#ROLES[@]} | orgs: ${#PARTNERS[@]}"
echo "================================================"

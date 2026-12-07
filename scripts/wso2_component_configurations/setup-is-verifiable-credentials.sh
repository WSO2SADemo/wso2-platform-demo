#!/bin/bash
set -euo pipefail
# ========================================
# Verifiable credentials (OpenID4VCI / OpenID4VP) on WSO2 IS 7.4.0-SNAPSHOT (is740) — idempotent.
#
# Two sides (split 2026-11-20, Phase 0b of the use-case packs):
#  ISSUER  — from the catalog vc_issuers/<id>/issuer.json (the use case's manifest vc.issuer). Its own ROOT
#            ORGANIZATION (tenant). Created on first use and never torn down: its signing keys back the
#            credentials already in people's wallets.
#    G0  root organization (+ admin from credentials.json IdentityServer740.<tenant.credentialsKey>.admin)
#    G1  custom attribute (local claim exactly as the Console creates it + SCIM custom / OIDC mappings +
#        VC-dialect entry with a SHORT name — Console bug: it stores the full URL)
#    G2  holders (issuer.holders + the use case's vc.holders; attribute = attribute.holderValue)
#    G3  holder group (issuer.holderGroup)
#    G4  credential template (+ its offer, generated ONCE and then reused)
#    G5  Heidi Wallet app (fixed client id, Console can't set it) + authorized for the credential (No Policy)
#    G6  issuer portal app (SPA)
#  VERIFIER — carbon.super, per use case (manifest vc):
#    C1  the issuer's VC signing certificate (PEM, from /t/<tenant>/oauth2/jwks x5c) — trusted issuer is PEM,
#        NOT a JWKS URI: IS's SSRF check blocks the JWKS fetch (the public name resolves to a ClusterIP)
#    C2  presentation definition vc.presentationDefinition (+ trusted issuer)
#    C3  Digital Wallet connection "Personal Wallet" (shared; pointed at this use case's presentation
#        definition; subject email, JIT associate-by-email, attribute sync PRESERVE_LOCAL — OVERRIDE_ALL
#        deletes local roles at every wallet login). Kept on teardown: wallet-created users are linked to it.
#    C4  vc.loginApps: Personal Wallet as a step-1 option + the TOTP-skip login script
#        (scripts/lib/is-login-scripts/wallet-skips-totp.js, shared with setup-is-identity-resources.sh)
#    C5  vc.holderGroupRole: carbon.super group -> app role (admin activation: add wallet-created users)
#  PLATFORM
#    C6  Verifier Portal M2M app (VC Verification API create/view)  C7  Heidi Wallet app in carbon.super
#
# Prerequisites: is740 deployed with its public hostname + OpenID4VP enabled + EC request-signing key +
# presentation tables (scripts/deployment/02.1-deploy-is740.sh), tunnel (02.2-deploy-is740-ngrok-tunnel.sh),
# setup-is-identity-resources.sh (the loginApps and the role in holderGroupRole).
# Not here: wallet-created users get NO role automatically on this build (README, Step 9).
#
# Usage: ./setup-is-verifiable-credentials.sh [--usecase <id>]   (default: credentials.json useCase.active; re-runnable)
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
source "$ROOT_DIR/scripts/lib/idp.sh"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
command -v jq >/dev/null || fail "jq required"


IS_SEC=$(idp_is_section)
IS_URL=$(idp_base_url)
cj() { jq -r "$1 // empty" "$CREDENTIALS_FILE"; }
SUPER="$(cj ".$IS_SEC.admin.username"):$(cj ".$IS_SEC.admin.password")"   # user:password (bash 3.2: no namerefs)
UC=""; [[ "${1:-}" == --usecase ]] && UC=${2:?--usecase needs an id}
UC=${UC:-$(cj '.useCase.active')}
[[ -n "$UC" ]] || fail "no use case (pass --usecase <id> or set credentials.json useCase.active)"
MANIFEST="$ROOT_DIR/use_cases/$UC/usecase.json"; [[ -f "$MANIFEST" ]] || fail "no $MANIFEST"
mf() { jq -r "$1 // empty" "$MANIFEST"; }
ISSUER=$(mf .vc.issuer); [[ -n "$ISSUER" ]] || { ok "use case $UC has no vc section — nothing to do"; exit 0; }
ISF="$ROOT_DIR/vc_issuers/$ISSUER/issuer.json"; [[ -f "$ISF" ]] || fail "no issuer $ISF"
isj() { jq -r "$1 // empty" "$ISF"; }
GOV=$(isj .tenant.domain)
GOV_NAME=$(isj .tenant.name)
CK=$(isj .tenant.credentialsKey); CK=${CK:-$GOV}               # credentials.json IdentityServer740.<CK>
GOV_ADMIN=$(cj ".$IS_SEC.$CK.admin.username"); GOV_ADMIN_PW=$(cj ".$IS_SEC.$CK.admin.password")
GOV_ADMIN_EMAIL=$(cj ".$IS_SEC.$CK.admin.email"); GOV_ADMIN_EMAIL=${GOV_ADMIN_EMAIL:-$GOV_ADMIN@$GOV.example}
# Fresh install: default the issuer tenant admin to govadmin / demoUsers.password and save it back, so
# nobody has to fill credentials.json by hand (set admin.{username,password} there to override).
if [[ -z "$GOV_ADMIN" || -z "$GOV_ADMIN_PW" ]]; then
  GOV_ADMIN=${GOV_ADMIN:-govadmin}; GOV_ADMIN_PW=${GOV_ADMIN_PW:-$(cj '.demoUsers.password')}
  GOV_ADMIN_EMAIL=$(cj ".$IS_SEC.$CK.admin.email"); GOV_ADMIN_EMAIL=${GOV_ADMIN_EMAIL:-$GOV_ADMIN@$GOV.example}
  [[ -n "$GOV_ADMIN_PW" ]] || fail "set $IS_SEC.$CK.admin.password (or demoUsers.password) in credentials.json"
  GOV_SET_ADMIN=1
fi
GOVA="$GOV_ADMIN@$GOV:$GOV_ADMIN_PW"
CITIZEN_PW=$(cj '.demoUsers.password'); [[ -n "$CITIZEN_PW" ]] || fail "demoUsers.password (holder password) missing"
# username|given|family — the issuer's own holders + the ones this use case needs (their emails must match
# the use case's customers / mock backend). Holders are only ever added.
CITIZENS=()
while IFS= read -r l; do [[ -n "$l" ]] && CITIZENS+=("$l"); done < <(jq -rn --slurpfile i "$ISF" --slurpfile m "$MANIFEST" \
  '(($i[0].holders // []) + ($m[0].vc.holders // [])) | unique_by(.username) | .[] | "\(.username)|\(.given)|\(.family)"')
HEIDI_CLIENT_ID="c3ce7a6c-2bbb-4abe-909c-41bc9463d3c5"; HEIDI_CALLBACK="ch.ubique.funke://issuance"
SPA_TEMPLATE_ID="6a90e4b0-fbff-42d7-bfde-1efd98f07cd7"
WALLET_IDP="Personal Wallet"
# The wallet (OpenID4VP) authenticator: VPAuthenticator up to the 2026-11 builds, PresentationAuthenticator
# ("Wallet (OpenID4VP)") in the product-is master build (image -cds, 2026-12-03). Detected in C3; same property
# presentationDefinitionId in both.
VP_AUTHN_NAME="VPAuthenticator"; VP_AUTHN_ID="VlBBdXRoZW50aWNhdG9y"   # base64url of the name  # gitleaks:allow (base64 of the authenticator name)
PD_ID_NAME=$(mf .vc.presentationDefinition.identifier); PD_DISPLAY=$(mf .vc.presentationDefinition.displayName)
TEMPLATE_ID_NAME=$(isj .credential.identifier)
[[ "$(mf .vc.credential)" == "$TEMPLATE_ID_NAME" ]] || fail "manifest vc.credential '$(mf .vc.credential)' is not issuer $ISSUER's credential '$TEMPLATE_ID_NAME'"
CUSTOM_SCIM="urn:scim:schemas:extension:custom:User"
D_SCIM=$(printf '%s' "$CUSTOM_SCIM" | base64 | tr -d '=\n' | tr '+/' '-_')
D_OIDC="aHR0cDovL3dzbzIub3JnL29pZGMvY2xhaW0"; D_VC="aHR0cDovL3dzbzIub3JnL3ZjL2NsYWlt"
CITIZENSHIP=$(isj .attribute.name); CITIZENSHIP_URI="http://wso2.org/claims/$CITIZENSHIP"
HOLDER_VALUE=$(isj .attribute.holderValue); HOLDER_GROUP=$(isj .holderGroup)
GOV_PEM="$ROOT_DIR/generic_keystores_secrets/is740/$ISSUER-vc-issuer-signing-cert.pem"
PORTAL_APP=$(isj .portalApp.name); PORTAL_HOST=$(isj .portalApp.host)
LOGIN_SCRIPT=$(sed "s/__WALLET_IDP__/$WALLET_IDP/" "$ROOT_DIR/scripts/lib/is-login-scripts/wallet-skips-totp.js")

RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
# api USER:PASSWORD METHOD URL [JSON] [content-type] -> HTTP code; body in $RESP
api() {
  local auth=$1 method=$2 url=$3 body=${4:-} ct=${5:-application/json}
  if [[ -n "$body" ]]; then curl -s -o "$RESP" -w '%{http_code}' -X "$method" -u "$auth" -H "Content-Type: $ct" -d "$body" "$url"
  else curl -s -o "$RESP" -w '%{http_code}' -X "$method" -u "$auth" "$url"; fi
}
must() { [[ "$CODE" =~ ^($1)$ ]] || fail "$2: HTTP $CODE — $(head -c 400 "$RESP")"; }
b64u() { printf '%s' "$1" | base64 | tr -d '=\n' | tr '+/' '-_'; }
cred_set() { local t; t=$(mktemp); jq --arg p "$1" --argjson v "$2" 'setpath($p|split("."); $v)' "$CREDENTIALS_FILE" > "$t" && mv "$t" "$CREDENTIALS_FILE"; }
# The portals (gov-id-portal/deploy.sh) read the tenant domain/name from credentials.json — keep them in sync.
cred_set "$IS_SEC.$CK.domain" "$(jq -nc --arg v "$GOV" '$v')"
cred_set "$IS_SEC.$CK.name" "$(jq -nc --arg v "$GOV_NAME" '$v')"
if [[ "${GOV_SET_ADMIN:-0}" == 1 ]]; then
  cred_set "$IS_SEC.$CK.admin" "$(jq -nc --arg u "$GOV_ADMIN" --arg p "$GOV_ADMIN_PW" --arg e "$GOV_ADMIN_EMAIL" '{username:$u,password:$p,email:$e}')"
  ok "gov tenant admin defaulted to $GOV_ADMIN (password = demoUsers.password), saved to credentials.json"
fi
scim_user_id() {  # AUTH base username
  CODE=$(api "$1" GET "$2/scim2/Users?filter=$(jq -rn --arg u "userName eq $3" '$u|@uri')&attributes=id"); must 200 "lookup user $3"
  jq -r '.Resources[0].id // empty' "$RESP"
}
scim_group_id() {  # AUTH base name
  CODE=$(api "$1" GET "$2/scim2/Groups?filter=$(jq -rn --arg g "displayName eq $3" '$g|@uri')"); must 200 "lookup group $3"
  jq -r '.Resources[0].id // empty' "$RESP"
}
app_id() {  # AUTH base name
  CODE=$(api "$1" GET "$2/api/server/v1/applications?filter=$(jq -rn --arg n "name eq $3" '$n|@uri')"); must 200 "lookup app $3"
  jq -r '.applications[0].id // empty' "$RESP"
}
ensure_group() {  # USER:PASSWORD base name members(json [{value,display}]) -> group id on stdout
  local auth=$1 base=$2 name=$3 members=$4 gid missing
  gid=$(scim_group_id "$auth" "$base" "$name")
  if [[ -z "$gid" ]]; then
    CODE=$(api "$auth" POST "$base/scim2/Groups" "$(jq -nc --arg n "$name" --argjson m "$members" '{schemas:["urn:ietf:params:scim:schemas:core:2.0:Group"],displayName:$n,members:$m}')" application/scim+json)
    must 201 "create group $name"; gid=$(jq -r .id "$RESP")
  else
    CODE=$(api "$auth" GET "$base/scim2/Groups/$gid"); must 200 "read group $name"
    missing=$(jq -c --argjson m "$members" '[.members[]?.value] as $have | [$m[] | select(.value as $v | $have | index($v) | not)]' "$RESP")
    if [[ "$(jq length <<<"$missing")" -gt 0 ]]; then   # add only new members (re-adding existing ones is rejected)
      CODE=$(api "$auth" PATCH "$base/scim2/Groups/$gid" "$(jq -nc --argjson m "$missing" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"add",value:{members:$m}}]}')" application/scim+json)
      must 200 "add members to group $name"
    fi
  fi
  echo "$gid"
}

echo "================================================"
echo "  Verifiable credentials on $IS_URL  (use case $UC; issuer $ISSUER = root org $GOV; verifier: carbon.super)"
echo "================================================"
G="$IS_URL/t/$GOV"; GV1="$G/api/server/v1"; S="$IS_URL"; SV1="$S/api/server/v1"

# ─── G0: gov root organization ───────────────────────────────────────────────
log "G0: root organization '$GOV'"
CODE=$(api "$SUPER" GET "$SV1/tenants?limit=100"); must 200 "list root organizations"
if jq -e --arg d "$GOV" '.tenants[]? | select(.domain==$d)' "$RESP" >/dev/null; then ok "root organization $GOV exists"
else
  CODE=$(api "$SUPER" POST "$SV1/tenants" "$(jq -nc --arg d "$GOV" --arg n "$GOV_NAME" --arg u "$GOV_ADMIN" --arg p "$GOV_ADMIN_PW" --arg e "$GOV_ADMIN_EMAIL" \
    '{name:$n,domain:$d,owners:[{username:$u,password:$p,email:$e,firstname:($d|ascii_upcase),lastname:"Admin",provisioningMethod:"inline-password"}]}')")
  must '201|202' "create root organization $GOV"; ok "created root organization $GOV"
fi
for i in $(seq 1 30); do [[ "$(api "$GOVA" GET "$G/scim2/Users?count=1")" == 200 ]] && break; sleep 4; done
[[ "$(api "$GOVA" GET "$G/scim2/Users?count=1")" == 200 ]] || fail "$ISSUER admin can't reach /t/$GOV/scim2 (check $IS_SEC.$CK.admin)"

# ─── G1: custom attribute citizenship_status (Console-identical) ─────────────
log "G1: attribute $CITIZENSHIP"
ATTR_DESC=$(isj .attribute.description); ATTR_DISPLAY=$(isj .attribute.displayName)
CODE=$(api "$GOVA" GET "$GV1/claim-dialects/local/claims/$(b64u "$CITIZENSHIP_URI")")
if [[ "$CODE" != 200 ]]; then
  # Exactly the Console's shape. USER_CUSTOM_ATTRIBUTE + profiles matter: a bare local claim + custom SCIM
  # mapping broke /t/<tenant>/scim2/Users (SCIMCustomSchemaProcessor ArrayIndexOutOfBounds) until restart.
  CODE=$(api "$GOVA" POST "$GV1/claim-dialects/local/claims" "$(jq -nc --arg u "$CITIZENSHIP_URI" --arg n "$CITIZENSHIP" --arg dn "$ATTR_DISPLAY" --arg ds "$ATTR_DESC" '{claimURI:$u,displayName:$dn,
    description:$ds,displayOrder:20,readOnly:false,regEx:"",required:false,supportedByDefault:true,
    dataType:"string",multiValued:false,sharedProfileValueResolvingMethod:"FromOrigin",attributeMapping:[{mappedAttribute:$n,userstore:"PRIMARY"}],
    properties:[{key:"ExcludedUserStores",value:""},{key:"USER_CUSTOM_ATTRIBUTE",value:"TRUE"}],profiles:{console:{supportedByDefault:true},endUser:{supportedByDefault:true}},
    inputFormat:{inputType:"text_input"}}')")
  must 201 "create local claim $CITIZENSHIP_URI"; ok "local claim $CITIZENSHIP_URI created"
fi
CODE=$(api "$GOVA" GET "$GV1/claim-dialects/$D_SCIM")
[[ "$CODE" == 200 ]] || { CODE=$(api "$GOVA" POST "$GV1/claim-dialects" "{\"dialectURI\":\"$CUSTOM_SCIM\"}"); must 201 "create SCIM custom dialect"; }
ensure_ext_claim() {  # dialect-id claimURI
  CODE=$(api "$GOVA" GET "$GV1/claim-dialects/$1/claims"); must 200 "list dialect claims"
  local bad; for bad in $(jq -r --arg l "$CITIZENSHIP_URI" --arg c "$2" '.[]|select(.mappedLocalClaimURI==$l and .claimURI!=$c)|.id' "$RESP"); do
    CODE=$(api "$GOVA" DELETE "$GV1/claim-dialects/$1/claims/$bad"); must 204 "remove wrong mapping"; done   # e.g. the VC full-URL bug
  jq -e --arg c "$2" '.[]|select(.claimURI==$c)' "$RESP" >/dev/null && return 0
  CODE=$(api "$GOVA" POST "$GV1/claim-dialects/$1/claims" "$(jq -nc --arg c "$2" --arg l "$CITIZENSHIP_URI" '{claimURI:$c,mappedLocalClaimURI:$l}')"); must 201 "map $2"
}
ensure_ext_claim "$D_SCIM" "$CUSTOM_SCIM:$CITIZENSHIP"
ensure_ext_claim "$D_OIDC" "$CITIZENSHIP"
ensure_ext_claim "$D_VC" "$CITIZENSHIP"          # SHORT name: the credential claim is "citizenship_status"
[[ "$(api "$GOVA" GET "$G/scim2/Users?count=1")" == 200 && -s "$RESP" ]] \
  || fail "/t/$GOV/scim2/Users broke after the custom attribute — remove the custom SCIM claim, restart IS (rollout restart)"
ok "$CITIZENSHIP: local + SCIM + OIDC + VC (short name)"
# Release it in ID tokens: OIDC only returns claims that belong to a requested scope -> add to gov's `profile` scope.
CODE=$(api "$GOVA" GET "$GV1/oidc/scopes/profile"); must 200 "read profile scope"
if ! jq -e --arg c "$CITIZENSHIP" '.claims|index($c)' "$RESP" >/dev/null; then
  CODE=$(api "$GOVA" PUT "$GV1/oidc/scopes/profile" "$(jq -c --arg c "$CITIZENSHIP" '{displayName,description,claims:(.claims+[$c])}' "$RESP")"); must '200|204' "add $CITIZENSHIP to profile scope"
fi

# ─── G2/G3: citizens + group citizen ─────────────────────────────────────────
log "G2: holders (${#CITIZENS[@]})"
MEMBERS='[]'
for c in "${CITIZENS[@]}"; do
  IFS='|' read -r u g f <<<"$c"; uid=$(scim_user_id "$GOVA" "$G" "$u")
  if [[ -z "$uid" ]]; then
    CODE=$(api "$GOVA" POST "$G/scim2/Users" "$(jq -nc --arg u "$u" --arg g "$g" --arg f "$f" --arg p "$CITIZEN_PW" --arg s "$CUSTOM_SCIM" --arg a "$CITIZENSHIP" \
      '{schemas:["urn:ietf:params:scim:schemas:core:2.0:User",$s],userName:$u,password:$p,name:{givenName:$g,familyName:$f},emails:[{value:$u,primary:true}],($s):{($a):$v}}' --arg v "$HOLDER_VALUE")" application/scim+json)
    must 201 "create holder $u"; uid=$(jq -r .id "$RESP"); ok "citizen $u created"
  else
    CODE=$(api "$GOVA" PATCH "$G/scim2/Users/$uid" "$(jq -nc --arg s "$CUSTOM_SCIM" --arg a "$CITIZENSHIP" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"replace",value:{($s):{($a):$v}}}]}' --arg v "$HOLDER_VALUE")" application/scim+json)
    must 200 "set $CITIZENSHIP for $u"
  fi
  MEMBERS=$(jq -c --arg i "$uid" --arg u "$u" '. + [{value:$i,display:$u}]' <<<"$MEMBERS")
done
GOV_CITIZEN_GID=$(ensure_group "$GOVA" "$G" "$HOLDER_GROUP" "$MEMBERS"); ok "holders + group $HOLDER_GROUP ($(jq length <<<"$MEMBERS") members)"

# ─── G4: credential template person-identity + offer (once) ──────────────────
log "G4: credential template $TEMPLATE_ID_NAME"
TPL_CLAIMS=$(jq -c --arg a "$CITIZENSHIP" '[.credential.claims[] | (if .=="$attribute" then $a else . end) | {name:.,type:"LOCAL",claimUri:.}]' "$ISF")
TPL_DISPLAY=$(isj .credential.displayName); TPL_DESC=$(isj .credential.description); TPL_FORMAT=$(isj .credential.format); TPL_EXP=$(isj .credential.expiresIn)
CODE=$(api "$GOVA" GET "$GV1/vc-templates"); must 200 "list templates"
TPL_ID=$(jq -r --arg i "$TEMPLATE_ID_NAME" '.VCTemplates[]?|select(.identifier==$i)|.id' "$RESP")
if [[ -z "$TPL_ID" ]]; then
  CODE=$(api "$GOVA" POST "$GV1/vc-templates" "$(jq -nc --arg i "$TEMPLATE_ID_NAME" --argjson c "$TPL_CLAIMS" --arg dn "$TPL_DISPLAY" --arg ds "$TPL_DESC" --arg f "$TPL_FORMAT" --argjson e "$TPL_EXP" \
    '{identifier:$i,displayName:$dn,description:$ds,format:$f,claims:$c,expiresIn:$e}')")
  must 201 "create template"; TPL_ID=$(jq -r .id "$RESP")
else   # update model: no identifier
  CODE=$(api "$GOVA" PUT "$GV1/vc-templates/$TPL_ID" "$(jq -nc --argjson c "$TPL_CLAIMS" --arg dn "$TPL_DISPLAY" --arg f "$TPL_FORMAT" --argjson e "$TPL_EXP" '{displayName:$dn,format:$f,expiresIn:$e,claims:$c}')")
  must 200 "update template"
fi
CODE=$(api "$GOVA" GET "$GV1/vc-templates/$TPL_ID"); must 200 "read template"; OFFER_ID=$(jq -r '.offerId // empty' "$RESP")
if [[ -z "$OFFER_ID" ]]; then   # generate ONCE — regenerating would invalidate QR codes already handed out
  CODE=$(api "$GOVA" POST "$GV1/vc-templates/$TPL_ID/offer" '{}'); must 200 "generate offer"; OFFER_ID=$(jq -r .offerId "$RESP")
fi
OFFER="openid-credential-offer://?credential_offer_uri=$G/oid4vci/credential-offer/$OFFER_ID"
cred_set "$IS_SEC.$CK.vc" "$(jq -nc --arg k "$TEMPLATE_ID_NAME" --arg t "$TPL_ID" --arg o "$OFFER" '{templates:{($k):$t},offers:{($k):$o}}')"
ok "template $TEMPLATE_ID_NAME ($TPL_ID), offer $OFFER_ID"

# ─── G5: Heidi Wallet app in gov (fixed client id) + authorize the credential ─
ensure_heidi() {  # USER:PASSWORD base -> app id on stdout
  local id; id=$(app_id "$1" "$2" "Heidi Wallet")
  if [[ -z "$id" ]]; then
    CODE=$(api "$1" POST "$2/api/server/v1/applications" "$(jq -nc --arg c "$HEIDI_CLIENT_ID" --arg cb "$HEIDI_CALLBACK" '{name:"Heidi Wallet",
      description:"Heidi Wallet (OID4VCI) - fixed client id required by the wallet",templateId:"digital-wallet-application",
      inboundProtocolConfiguration:{oidc:{clientId:$c,grantTypes:["authorization_code","refresh_token"],callbackURLs:[$cb],publicClient:true,
      pkce:{mandatory:true,supportPlainTransformAlgorithm:false}}},advancedConfigurations:{skipLoginConsent:true,skipLogoutConsent:true}}')")
    must 201 "create Heidi Wallet app"; id=$(app_id "$1" "$2" "Heidi Wallet")
  fi
  echo "$id"
}
log "G5: Heidi Wallet app ($GOV)"
GOV_HEIDI=$(ensure_heidi "$GOVA" "$G")
CODE=$(api "$GOVA" GET "$GV1/api-resources?filter=$(jq -rn --arg f "identifier eq $TEMPLATE_ID_NAME" '$f|@uri')"); must 200 "lookup VC resource"
VC_RES=$(jq -r '.apiResources[0].id // empty' "$RESP"); [[ -n "$VC_RES" ]] || fail "VC resource $TEMPLATE_ID_NAME not found"
CODE=$(api "$GOVA" GET "$GV1/applications/$GOV_HEIDI/authorized-apis"); must 200 "list Heidi authorized APIs"
if ! jq -e --arg r "$VC_RES" '.[]|select(.id==$r)' "$RESP" >/dev/null; then
  # "No Policy": RBAC on VC resources can't be satisfied on this build (no VC resources in the role permission picker)
  CODE=$(api "$GOVA" POST "$GV1/applications/$GOV_HEIDI/authorized-apis" "$(jq -nc --arg r "$VC_RES" --arg s "$TEMPLATE_ID_NAME" '{id:$r,policyIdentifier:"No Policy",scopes:[$s]}')")
  must '200|201' "authorize $TEMPLATE_ID_NAME for Heidi"
fi
cred_set "$IS_SEC.$CK.applications.HeidiWallet" "$(jq -nc --arg a "$GOV_HEIDI" --arg c "$HEIDI_CLIENT_ID" '{appId:$a,clientId:$c}')"
ok "Heidi Wallet ($GOV): $GOV_HEIDI, authorized for $TEMPLATE_ID_NAME"

# ─── G6: GovIdPortalApp ──────────────────────────────────────────────────────
log "G6: $PORTAL_APP"
GOV_APP=$(app_id "$GOVA" "$G" "$PORTAL_APP")
GOV_CLAIMS=$(jq -nc --arg a "$CITIZENSHIP_URI" '[{"claim":{"uri":"http://wso2.org/claims/givenname"},"mandatory":false},{"claim":{"uri":"http://wso2.org/claims/lastname"},"mandatory":false},{"claim":{"uri":"http://wso2.org/claims/emailaddress"},"mandatory":false},{"claim":{"uri":$a},"mandatory":false}]')
if [[ -z "$GOV_APP" ]]; then
  CODE=$(api "$GOVA" POST "$GV1/applications" "$(jq -nc --arg t "$SPA_TEMPLATE_ID" --argjson c "$GOV_CLAIMS" --arg n "$PORTAL_APP" --arg d "$(isj .portalApp.description)" --arg h "https://$PORTAL_HOST" '{name:$n,
    description:$d,templateId:$t,
    inboundProtocolConfiguration:{oidc:{grantTypes:["authorization_code","refresh_token"],callbackURLs:[$h],
    allowedOrigins:[$h],publicClient:true,pkce:{mandatory:true,supportPlainTransformAlgorithm:false}}},
    claimConfiguration:{dialect:"LOCAL",requestedClaims:$c},advancedConfigurations:{skipLoginConsent:true,skipLogoutConsent:true}}')")
  must 201 "create $PORTAL_APP"; GOV_APP=$(app_id "$GOVA" "$G" "$PORTAL_APP")
else
  CODE=$(api "$GOVA" PATCH "$GV1/applications/$GOV_APP" "$(jq -nc --argjson c "$GOV_CLAIMS" '{claimConfiguration:{dialect:"LOCAL",requestedClaims:$c}}')"); must '200|204' "update $PORTAL_APP claims"
fi
CODE=$(api "$GOVA" GET "$GV1/applications/$GOV_APP/inbound-protocols/oidc"); must 200 "read $PORTAL_APP oidc"
# Converge the redirect URL / allowed origin to the portal host (the hostname moved *.demo.choreolabs.com ->
# *.demo.choreolabs.com on 2026-11-23; an existing app kept the old callback, breaking its login).
if ! jq -e --arg h "https://$PORTAL_HOST" '(.callbackURLs == [$h]) and (.allowedOrigins == [$h])' "$RESP" >/dev/null; then
  MERGED=$(jq -c --arg h "https://$PORTAL_HOST" '.callbackURLs=[$h] | .allowedOrigins=[$h]' "$RESP")
  CODE=$(api "$GOVA" PUT "$GV1/applications/$GOV_APP/inbound-protocols/oidc" "$MERGED"); must 200 "update $PORTAL_APP callback"
  ok "$PORTAL_APP callback/origin -> https://$PORTAL_HOST"
  CODE=$(api "$GOVA" GET "$GV1/applications/$GOV_APP/inbound-protocols/oidc"); must 200 "re-read $PORTAL_APP oidc"
fi
cred_set "$IS_SEC.$CK.applications.$PORTAL_APP" "$(jq -nc --arg a "$GOV_APP" --arg c "$(jq -r .clientId "$RESP")" '{appId:$a,clientId:$c}')"
ok "$PORTAL_APP: $GOV_APP"

# ─── C1: gov signing certificate (PEM) ───────────────────────────────────────
log "C1: $ISSUER VC signing certificate"
X5C=$(curl -s "$G/oauth2/jwks" | jq -r '[.keys[]|select(.kty=="RSA")][0].x5c[0] // empty'); [[ -n "$X5C" ]] || fail "no RSA x5c in $G/oauth2/jwks"
{ echo "-----BEGIN CERTIFICATE-----"; fold -w 64 <<<"$X5C"; echo "-----END CERTIFICATE-----"; } > "$GOV_PEM"
openssl x509 -in "$GOV_PEM" -noout >/dev/null || fail "invalid $ISSUER PEM"; ok "$(openssl x509 -in "$GOV_PEM" -noout -subject -enddate | tr '\n' ' ')"

# ─── C2: presentation definition + trusted issuer (gov, PEM) ─────────────────
log "C2: presentation definition $PD_ID_NAME"
PD_CRED=$(jq -c --arg t "$TEMPLATE_ID_NAME" --arg f "$TPL_FORMAT" '[{id:$t,type:$t,format:$f,claims:[.vc.presentationDefinition.claims[]|{path,mandatory}]}]' "$MANIFEST")
# The management API moved from $SV1/openid4vp/presentation-definitions to $SV1/presentation-definitions in the
# product-is master build (image -cds, 2026-12-03); the old path is unmapped there and answers 403. Use whichever works.
PD_API="$SV1/presentation-definitions"
CODE=$(api "$SUPER" GET "$PD_API")
if [[ "$CODE" != 200 ]]; then PD_API="$SV1/openid4vp/presentation-definitions"; CODE=$(api "$SUPER" GET "$PD_API"); fi
must 200 "list presentation definitions"
PD_ID=$(jq -r --arg i "$PD_ID_NAME" '.presentationDefinitions[]?|select(.identifier==$i)|.id' "$RESP")
if [[ -z "$PD_ID" ]]; then
  CODE=$(api "$SUPER" POST "$PD_API" "$(jq -nc --arg i "$PD_ID_NAME" --arg dn "$PD_DISPLAY" --argjson c "$PD_CRED" '{identifier:$i,displayName:$dn,credentials:$c}')")
  must 201 "create presentation definition"; PD_ID=$(jq -r .id "$RESP")
else
  CODE=$(api "$SUPER" PATCH "$PD_API/$PD_ID" "$(jq -nc --arg dn "$PD_DISPLAY" --argjson c "$PD_CRED" '{displayName:$dn,credentials:$c}')")
  must 200 "update presentation definition"
fi
CODE=$(api "$SUPER" PUT "$PD_API/$PD_ID/credentials/$TEMPLATE_ID_NAME/issuer-configs" \
  "$(jq -nc --arg u "$G/oid4vci" --arg k "$(base64 < "$GOV_PEM" | tr -d '\n')" '{issuerConfigs:[{keySourceType:"pem",issuerUrl:$u,keySource:$k}]}')")
must 200 "set trusted issuer"; ok "$PD_ID_NAME ($PD_ID) trusts $G/oid4vci (PEM)"

# ─── C3: Personal Wallet connection ──────────────────────────────────────────
log "C3: connection $WALLET_IDP"
CODE=$(api "$SUPER" GET "$SV1/identity-providers/meta/federated-authenticators"); must 200 "list authenticator types"
if jq -e '.[]?|select(.name=="PresentationAuthenticator")' "$RESP" >/dev/null; then
  VP_AUTHN_NAME="PresentationAuthenticator"; VP_AUTHN_ID="UHJlc2VudGF0aW9uQXV0aGVudGljYXRvcg"  # gitleaks:allow
fi
log "    wallet authenticator: $VP_AUTHN_NAME"
CODE=$(api "$SUPER" GET "$SV1/identity-providers?filter=$(jq -rn --arg n "name eq $WALLET_IDP" '$n|@uri')"); must 200 "lookup connection"
W_ID=$(jq -r '.identityProviders[0].id // empty' "$RESP")
if [[ -z "$W_ID" ]]; then
  CODE=$(api "$SUPER" POST "$SV1/identity-providers" "$(jq -nc --arg n "$WALLET_IDP" --arg a "$VP_AUTHN_ID" --arg pd "$PD_ID" '{name:$n,
    description:"Enable users to sign in or register using verifiable credentials.",templateId:"digital-wallet",
    federatedAuthenticators:{defaultAuthenticatorId:$a,authenticators:[{authenticatorId:$a,isEnabled:true,isDefault:true,properties:[{key:"presentationDefinitionId",value:$pd}]}]}}')")
  must 201 "create connection"
  CODE=$(api "$SUPER" GET "$SV1/identity-providers?filter=$(jq -rn --arg n "name eq $WALLET_IDP" '$n|@uri')"); W_ID=$(jq -r '.identityProviders[0].id' "$RESP")
else
  CODE=$(api "$SUPER" GET "$SV1/identity-providers/$W_ID/federated-authenticators"); must 200 "read connection authenticators"
  if jq -e --arg a "$VP_AUTHN_ID" '.authenticators[]?|select(.authenticatorId==$a)' "$RESP" >/dev/null; then
    CODE=$(api "$SUPER" PUT "$SV1/identity-providers/$W_ID/federated-authenticators/$VP_AUTHN_ID" "$(jq -nc --arg a "$VP_AUTHN_ID" --arg pd "$PD_ID" \
      '{authenticatorId:$a,isEnabled:true,isDefault:true,properties:[{key:"presentationDefinitionId",value:$pd}]}')"); must 200 "update VP authenticator"
  else
    # Connection created on an older build still carries the old authenticator: ADD the new one as default and KEEP
    # the old one (non-default). Apps whose login steps still name the old authenticator (setup-is-identity-resources
    # adds "$WALLET_IDP/<default authenticator>") otherwise fail to load at all — IS NPE in
    # ApplicationDAOImpl.getLocalAndOutboundAuthenticationConfig (HTTP 500, login → retry.do; hit 2026-12-07).
    # C4 below then points the login apps at the new authenticator.
    OLD_AUTHNS=$(jq -c --arg pd "$PD_ID" '[.authenticators[]? | {authenticatorId, isEnabled:true, isDefault:false, properties:[{key:"presentationDefinitionId",value:$pd}]}]' "$RESP")
    CODE=$(api "$SUPER" PUT "$SV1/identity-providers/$W_ID/federated-authenticators" "$(jq -nc --arg a "$VP_AUTHN_ID" --arg pd "$PD_ID" --argjson old "$OLD_AUTHNS" \
      '{defaultAuthenticatorId:$a,authenticators:([{authenticatorId:$a,isEnabled:true,isDefault:true,properties:[{key:"presentationDefinitionId",value:$pd}]}] + $old)}')")
    must 200 "add $VP_AUTHN_NAME to $WALLET_IDP"; ok "$WALLET_IDP: $VP_AUTHN_NAME added as default (old authenticator kept for existing apps)"
  fi
fi
# No group claim (roleClaim) — with one, JIT re-syncs and wipes local roles; groups can't be mapped anyway on this build.
CODE=$(api "$SUPER" PUT "$SV1/identity-providers/$W_ID/claims" '{"userIdClaim":{"uri":"email"},"roleClaim":{"uri":""},"mappings":[
  {"idpClaim":"email","localClaim":{"uri":"http://wso2.org/claims/emailaddress"}},{"idpClaim":"given_name","localClaim":{"uri":"http://wso2.org/claims/givenname"}},
  {"idpClaim":"family_name","localClaim":{"uri":"http://wso2.org/claims/lastname"}}],"provisioningClaims":[]}'); must 200 "set connection claims"
CODE=$(api "$SUPER" PUT "$SV1/identity-providers/$W_ID/provisioning/jit" '{"isEnabled":true,"scheme":"PROVISION_SILENTLY","userstore":"PRIMARY",
  "associateLocalUser":true,"skipJITForLookupFailure":false,"accountLookupAttributeMappings":[{"localAttribute":"http://wso2.org/claims/username","federatedAttribute":"email"}],
  "attributeSyncMethod":"PRESERVE_LOCAL","idpGroupSyncMethod":"MERGE_WITH_EXISTING"}'); must 200 "set connection JIT"
ok "$WALLET_IDP ($W_ID): subject email, JIT associate-by-email, PRESERVE_LOCAL"

# ─── C4: vc.loginApps (wallet option + TOTP-skip script) ─────────────────────
for LAPP in $(jq -r '.vc.loginApps // [] | .[]' "$MANIFEST"); do
  log "C4: $LAPP login flow"
  CUST_APP=$(app_id "$SUPER" "$S" "$LAPP"); [[ -n "$CUST_APP" ]] || fail "$LAPP missing — run setup-is-identity-resources.sh --usecase $UC"
  CODE=$(api "$SUPER" GET "$SV1/applications/$CUST_APP"); must 200 "read $LAPP"
  BODY=$(jq -c --arg s "$LOGIN_SCRIPT" --arg w "$WALLET_IDP" --arg va "$VP_AUTHN_NAME" '.authenticationSequence | {authenticationSequence:{type:"USER_DEFINED",subjectStepId:(.subjectStepId//1),
    attributeStepId:(.attributeStepId//1),steps:[.steps[]|if .id==1 then (.options |= (map(select(.idp!=$w)) + [{idp:$w,authenticator:$va}])) else . end],script:$s}}' "$RESP")
  CODE=$(api "$SUPER" PATCH "$SV1/applications/$CUST_APP" "$BODY"); must '200|204' "update login flow of $LAPP"
  ok "$LAPP: step 1 + $WALLET_IDP, TOTP skipped after wallet logins"
done

# ─── C5: vc.holderGroupRole: carbon.super group -> app role ──────────────────
HG=$(mf .vc.holderGroupRole.group); HR=$(mf .vc.holderGroupRole.role)
if [[ -n "$HG" && -n "$HR" ]]; then
  log "C5: group $HG -> $HR"
  SUP_CITIZEN_GID=$(ensure_group "$SUPER" "$S" "$HG" '[]')
  CODE=$(api "$SUPER" GET "$S/scim2/v2/Roles?filter=$(jq -rn --arg r "displayName eq $HR" '$r|@uri')"); must 200 "lookup $HR"
  ROLE_ID=$(jq -r '.Resources[0].id // empty' "$RESP"); [[ -n "$ROLE_ID" ]] || fail "$HR missing — run setup-is-identity-resources.sh --usecase $UC"
  CODE=$(api "$SUPER" GET "$S/scim2/v2/Roles/$ROLE_ID"); must 200 "read $HR"
  if ! jq -e --arg g "$SUP_CITIZEN_GID" '.groups[]?|select(.value==$g)' "$RESP" >/dev/null; then
    CODE=$(api "$SUPER" PATCH "$S/scim2/v2/Roles/$ROLE_ID" "$(jq -nc --arg g "$SUP_CITIZEN_GID" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"add",path:"groups",value:[{value:$g}]}]}')" application/scim+json)
    must 200 "assign group $HG to $HR"
  fi
  ok "carbon.super group $HG -> $HR (admin activation: add wallet-created users to it)"
fi

# ─── C6: Verifier Portal M2M app ─────────────────────────────────────────────
log "C6: Verifier Portal M2M app"
VP_APP=$(app_id "$SUPER" "$S" "Verifier Portal")
if [[ -z "$VP_APP" ]]; then
  CODE=$(api "$SUPER" POST "$SV1/applications" '{"name":"Verifier Portal","description":"OpenID4VP verifier portal (https://vc-verifier.demo.choreolabs.com)","templateId":"m2m-application",
    "inboundProtocolConfiguration":{"oidc":{"grantTypes":["client_credentials"],"publicClient":false}}}'); must 201 "create Verifier Portal"
  VP_APP=$(app_id "$SUPER" "$S" "Verifier Portal")
fi
CODE=$(api "$SUPER" GET "$SV1/api-resources?filter=$(jq -rn '"identifier eq /api/server/v1/openid4vp/vc-verifications"|@uri')"); must 200 "lookup VC Verification API"
VER_RES=$(jq -r '.apiResources[0].id // empty' "$RESP"); [[ -n "$VER_RES" ]] || fail "VC Verification API resource not found"
CODE=$(api "$SUPER" GET "$SV1/applications/$VP_APP/authorized-apis"); must 200 "list Verifier Portal APIs"
jq -e --arg r "$VER_RES" '.[]|select(.id==$r)' "$RESP" >/dev/null || {
  CODE=$(api "$SUPER" POST "$SV1/applications/$VP_APP/authorized-apis" "$(jq -nc --arg r "$VER_RES" '{id:$r,policyIdentifier:"RBAC",scopes:["internal_vc_verification_create","internal_vc_verification_view"]}')")
  must '200|201' "authorize VC Verification API"; }
CODE=$(api "$SUPER" GET "$SV1/applications/$VP_APP/inbound-protocols/oidc"); must 200 "read Verifier Portal oidc"
cred_set "$IS_SEC.applications.VerifierPortal" "$(jq -nc --arg a "$VP_APP" --arg c "$(jq -r .clientId "$RESP")" --arg s "$(jq -r '.clientSecret // ""' "$RESP")" \
  '{name:"Verifier Portal",appId:$a,clientId:$c,clientSecret:$s,grantTypes:["client_credentials"]}')"
ok "Verifier Portal: $VP_APP (VC Verification API create/view)"

# ─── C7: Heidi Wallet app in carbon.super (Policy Card, later) ────────────────
log "C7: Heidi Wallet app (carbon.super)"
SUP_HEIDI=$(ensure_heidi "$SUPER" "$S"); ok "Heidi Wallet (carbon.super): $SUP_HEIDI"

echo ""
echo "================================================"
echo "  Verifiable credentials configured."
echo "  Issuer ($ISSUER)   : $G/oid4vci   (credential offer saved in credentials.json -> $IS_SEC.$CK.vc.offers)"
echo "  $UC trusts : $G/oid4vci (PEM $GOV_PEM, expires $(openssl x509 -in "$GOV_PEM" -noout -enddate | cut -d= -f2))"
echo "  Next              : use_cases/sample_ui_apps/gov-id-portal/deploy.sh ; use_cases/sample_ui_apps/verifier-portal/deploy.sh"
echo "  Wallet-created users (JIT) need admin activation: add them to group '${HG:-<none>}' in carbon.super."
echo "================================================"

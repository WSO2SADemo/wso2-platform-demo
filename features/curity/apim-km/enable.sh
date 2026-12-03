#!/usr/bin/env bash
# features/curity/apim-km/enable.sh — plug Curity into WSO2 API Manager (AIO) as a key manager.
#
# Add-on feature, NOT part of any industry use-case pack. Needs the Curity add-on container (see
# ../README.md) and the APIM AIO release (scripts/deployment/03-deploy-apim-aio.sh). Idempotent.
#
#   1. Curity (RESTCONF, additive; backup first in ~/k8s-backups):
#      - client apim-km-client (client_credentials + introspection), secret from credentials.json
#        Curity.apimKmClient (created there if missing)
#      - non-templatized DCR on profile token-service, authenticated by apim-km-client, with client management
#        (apim-km-client is also a management client); endpoint /oauth/v2/oauth-dynamic-client-registration
#      - opaque access-token issuer "apim-opaque" + client-credentials token procedure
#        (curity/apim-km-client-credentials.js): DCR clients (UUID client_id) get opaque tokens, the
#        named static clients (Platform GW, portals) keep JWTs
#   2. APIM: ConfigMap curity-km-connector (the connector jar, built if missing) mounted into dropins/,
#      backend JWT on — helm upgrade --reuse-values -f apim/helm-values.yaml (restarts the AIO pod)
#   3. APIM Admin REST: key manager "Curity" (type Curity) — DCR, token, introspection (opaque tokens,
#      matched by regex) and JWKS (JWT tokens, matched by issuer)
#
# Usage: enable.sh [--skip-curity] [--skip-apim-deploy] [--skip-km]
# Undo:  disable.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$HERE/../../.." && pwd)"
CREDS="$ROOT_DIR/credentials.json"
JAR_NAME="curity.key.manager-1.0.0.jar"
JAR="$HERE/connector/target/$JAR_NAME"
NS=apim-aio; RELEASE=aio; DEPLOY=aio-wso2am-all-in-one-am-deployment-1
APIM_URL="${APIM_URL:-https://aio.demo.choreolabs.com}"; APIM_USER="${APIM_USER:-admin}"; APIM_PASS="${APIM_PASS:-admin}"
KM_NAME="${KM_NAME:-Curity}"
OPAQUE_REGEX='^_[A-Za-z0-9]{7}_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
DO_CURITY=1; DO_DEPLOY=1; DO_KM=1
for a in "$@"; do case "$a" in
  --skip-curity) DO_CURITY=0;; --skip-apim-deploy) DO_DEPLOY=0;; --skip-km) DO_KM=0;;
  *) echo "Unknown option $a" >&2; exit 2;; esac; done

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
command -v jq >/dev/null || fail "jq not found"
[[ -f "$CREDS" ]] || fail "credentials.json not found"

C() { jq -r ".Curity.$1 // empty" "$CREDS"; }
CURITY_BASE=$(C baseUrl); ISSUER=$(C issuer); ADMIN_PW=$(C adminPassword)
ADMIN_URL="https://localhost:6749/admin/api/restconf/data"
PROF="$ADMIN_URL/base:profiles/profile=token-service,profile-oauth%3Aoauth-service"
[[ -n "$CURITY_BASE" && -n "$ADMIN_PW" ]] || fail "credentials.json Curity.baseUrl/adminPassword missing"

# APIM's client in Curity: create the secret once, keep it in credentials.json
if [[ -z "$(jq -r '.Curity.apimKmClient.clientSecret // empty' "$CREDS")" ]]; then
  T=$(mktemp); jq --arg s "$(openssl rand -hex 16)" '.Curity.apimKmClient = {clientId:"apim-km-client", clientSecret:$s,
    _note:"APIM key manager connector (features/curity/apim-km): client_credentials for DCR + introspection"}' "$CREDS" > "$T" && mv "$T" "$CREDS"
  ok "Generated Curity.apimKmClient secret in credentials.json"
fi
KM_CLIENT=$(jq -r '.Curity.apimKmClient.clientId' "$CREDS"); KM_SECRET=$(jq -r '.Curity.apimKmClient.clientSecret' "$CREDS")

docker ps --format '{{.Names}}' | grep -qx curity || fail "Curity container 'curity' is not running (docker start curity)"
curl -sf "$CURITY_BASE/oauth/v2/oauth-anonymous/.well-known/openid-configuration" >/dev/null \
  || fail "Curity not reachable at $CURITY_BASE (check /etc/hosts and the container)"

rc() {  # METHOD PATH-or-URL [JSON] -> fails on non-2xx
  local url="$2"; [[ "$url" == http* ]] || url="$ADMIN_URL/$url"
  local out code; out=$(mktemp)
  code=$(curl -sk -o "$out" -w '%{http_code}' -u "admin:$ADMIN_PW" -X "$1" -H 'Content-Type: application/yang-data+json' \
         -H 'Accept: application/yang-data+json' ${3:+--data "$3"} "$url")
  [[ "$code" == 2* ]] || { cat "$out" >&2; rm -f "$out"; fail "RESTCONF $1 $url -> HTTP $code"; }
  rm -f "$out"
}

# ------------------------------------------------------------------ 1. Curity
if (( DO_CURITY )); then
  echo "== 1. Curity: APIM client, DCR, opaque issuer, client-credentials procedure"
  mkdir -p ~/k8s-backups; B=~/k8s-backups/curity-config-$(date +%Y%m%d-%H%M%S)-pre-apim-km-enable.json
  curl -sk -u "admin:$ADMIN_PW" -H 'Accept: application/yang-data+json' "$ADMIN_URL" -o "$B"; ok "Backup $B"

  HASH=$(openssl passwd -5 "$KM_SECRET")
  rc PATCH "$PROF" "$(jq -nc --arg h "$HASH" --arg c "$KM_CLIENT" '{"base:profile":[{id:"token-service",type:"profile-oauth:oauth-service",
    settings:{"profile-oauth:authorization-server":{
      "client-store":{"config-backed":{client:[{id:$c,"client-name":"WSO2 API Manager key manager",secret:$h,
                      capabilities:{"client-credentials":[null],introspection:{}}}]}},
      "dynamic-client-registration":{"client-data-source":"default-datasource",
        "non-templatized":{capabilities:{"client-credentials":[null],code:{}},authenticators:{authenticator:["username-password"]},
          "client-authentication-method":{secret:{"credential-manager":"default-credential-manager"}},
          "authenticate-client-by":[$c], scopes:{all:[null]}},
        "client-management":{"management-clients":{"management-client":[$c]}}}}},
    endpoints:{endpoint:[{id:"token-service-dynamic-client-registration",uri:"/oauth/v2/oauth-dynamic-client-registration",
                          "endpoint-kind":"oauth-dynamic-client-registration"}]},
    "token-issuers":{"custom-token-issuer":[{id:"apim-opaque","issuer-type":"opaque","purpose-type":"access_token",
                     "data-sources":{"tokens-data-source-id":"default-datasource"}}]}}]}')"
  ok "Client $KM_CLIENT, DCR, endpoint, issuer apim-opaque"

  B64=$(base64 < "$HERE/curity/apim-km-client-credentials.js" | tr -d '\n')
  rc PATCH base:processing/procedures "{\"base:procedures\":{\"token-procedure\":[{\"id\":\"apim-km-client-credentials\",\"flow\":\"base:oauth-token-client-credentials\",\"script\":\"$B64\"}]}}"
  rc PATCH "$PROF/endpoints/endpoint=token-service-token" '{"base:endpoint":[{"id":"token-service-token","token-endpoint-procedures":[{"flow":"base:oauth-token-client-credentials","procedure":"apim-km-client-credentials"}]}]}'
  rc PATCH base:environments/environment/services/service-role=default '{"base:service-role":[{"id":"default","endpoints":["token-service-dynamic-client-registration"]}]}'
  ok "Procedure apim-km-client-credentials mapped; DCR endpoint on service-role default"

  sleep 3
  AT=$(curl -s -u "$KM_CLIENT:$KM_SECRET" -d grant_type=client_credentials -d scope=dcr "$CURITY_BASE/oauth/v2/oauth-token" | jq -r '.access_token // empty')
  [[ -n "$AT" ]] && ok "apim-km-client gets a DCR token" || fail "apim-km-client could not get a dcr token"
fi

# ------------------------------------------------------------------ 2. APIM deploy
if (( DO_DEPLOY )); then
  echo "== 2. APIM: connector jar + backend JWT (helm upgrade, AIO restarts)"
  [[ -f "$JAR" ]] || { log "Building connector"; "$HERE/connector/build.sh"; }
  # jar already in the ConfigMap (empty on first enable): a jar-only change leaves the pod spec as it is, so
  # helm upgrade would not restart APIM and the old connector would keep running.
  OLD_SUM=$(kubectl -n "$NS" get cm curity-km-connector -o json 2>/dev/null \
    | jq -r '.binaryData // {} | to_entries[0].value // empty' | base64 -d 2>/dev/null | shasum | cut -d' ' -f1 || true)
  [[ "$OLD_SUM" == "$(printf '' | shasum | cut -d' ' -f1)" ]] && OLD_SUM=""
  NEW_SUM=$(shasum < "$JAR" | cut -d' ' -f1)
  kubectl -n "$NS" create configmap curity-km-connector --from-file="$JAR" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$NS" label cm curity-km-connector feature=curity-apim-km --overwrite >/dev/null
  helm upgrade "$RELEASE" "$ROOT_DIR/k8_deployments/am-all-in-one" -n "$NS" --reuse-values -f "$HERE/apim/helm-values.yaml" >/dev/null
  if [[ -n "$OLD_SUM" && "$OLD_SUM" != "$NEW_SUM" ]]; then
    kubectl -n "$NS" rollout restart "deploy/$DEPLOY" >/dev/null
    ok "Connector jar changed: APIM AIO restarted to load it"
  fi
  ok "helm upgrade done; waiting for rollout (several minutes)"
  kubectl -n "$NS" rollout status "deploy/$DEPLOY" --timeout=900s >/dev/null
  POD=$(kubectl -n "$NS" get pod -l app=wso2am-all-in-one -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  ok "APIM AIO ready ${POD:+($POD)}"
fi

# ------------------------------------------------------------------ 3. APIM key manager
if (( DO_KM )); then
  echo "== 3. APIM: key manager '$KM_NAME'"
  RESP=$(mktemp); trap 'rm -f "$RESP"' EXIT
  apim() { curl -sk -o "$RESP" -w '%{http_code}' -u "$APIM_USER:$APIM_PASS" -X "$1" -H 'Content-Type: application/json' ${3:+-d "$3"} "$APIM_URL$2"; }
  for i in $(seq 1 30); do
    CODE=$(apim GET /api/am/admin/v4/key-managers/connectors 2>/dev/null || true)
    [[ "$CODE" == 200 ]] && jq -e '.[]?|select(.type=="Curity")' "$RESP" >/dev/null 2>&1 && break
    CODE=$(apim GET /api/am/admin/v4/settings); [[ "$CODE" == 200 ]] && jq -e '.keyManagerConfiguration[]?|select(.type=="Curity")' "$RESP" >/dev/null && break
    sleep 10
  done
  jq -e '.keyManagerConfiguration[]?|select(.type=="Curity")' "$RESP" >/dev/null 2>&1 \
    || fail "APIM does not list a 'Curity' key manager type — is the jar in dropins? (kubectl logs ... | grep -i curity)"
  ok "Connector type 'Curity' is loaded in APIM"

  b="$CURITY_BASE/oauth/v2"
  BODY=$(jq -nc --arg n "$KM_NAME" --arg b "$b" --arg iss "$ISSUER" --arg cid "$KM_CLIENT" --arg cs "$KM_SECRET" --arg rx "$OPAQUE_REGEX" '{
    name:$n, displayName:"Curity Identity Server", type:"Curity", enabled:true,
    description:"Curity Identity Server 11.6 (add-on, features/curity/apim-km): DCR + introspection, opaque or JWT tokens",
    wellKnownEndpoint:($iss+"/.well-known/openid-configuration"), issuer:$iss,
    clientRegistrationEndpoint:($b+"/oauth-dynamic-client-registration"),
    introspectionEndpoint:($b+"/oauth-introspect"),
    tokenEndpoint:($b+"/oauth-token"), displayTokenEndpoint:($b+"/oauth-token"),
    revokeEndpoint:($b+"/oauth-revoke"), displayRevokeEndpoint:($b+"/oauth-revoke"),
    userInfoEndpoint:($b+"/oauth-userinfo"), authorizeEndpoint:($b+"/oauth-authorize"),
    endpoints:[
      {name:"client_registration_endpoint", value:($b+"/oauth-dynamic-client-registration")},
      {name:"introspection_endpoint", value:($b+"/oauth-introspect")},
      {name:"token_endpoint", value:($b+"/oauth-token")}, {name:"display_token_endpoint", value:($b+"/oauth-token")},
      {name:"revoke_endpoint", value:($b+"/oauth-revoke")}, {name:"display_revoke_endpoint", value:($b+"/oauth-revoke")},
      {name:"userinfo_endpoint", value:($b+"/oauth-userinfo")}, {name:"authorize_endpoint", value:($b+"/oauth-authorize")}],
    availableGrantTypes:["client_credentials","authorization_code","refresh_token"],
    certificates:{type:"JWKS", value:($iss+"/jwks")},
    enableTokenGeneration:true, enableMapOAuthConsumerApps:true, enableOAuthAppCreation:true,
    enableSelfValidationJWT:true, enableTokenEncryption:false, enableTokenHashing:false,
    consumerKeyClaim:"client_id", scopesClaim:"scope", tokenType:"DIRECT",
    tokenValidation:[
      {enable:true, type:"REFERENCE", value:$rx},
      {enable:true, type:"JWT", value:{body:{iss:$iss}}}],
    additionalProperties:{client_id:$cid, client_secret:$cs, dcr_scope:"dcr", default_app_scopes:""}}')
  CODE=$(apim GET /api/am/admin/v4/key-managers); [[ "$CODE" == 200 ]] || fail "List key managers: HTTP $CODE"
  KM_ID=$(jq -r --arg n "$KM_NAME" '.list[]|select(.name==$n)|.id' "$RESP")
  if [[ -z "$KM_ID" ]]; then
    CODE=$(apim POST /api/am/admin/v4/key-managers "$BODY"); [[ "$CODE" == 201 ]] || fail "Create KM: HTTP $CODE $(head -c 600 "$RESP")"
    KM_ID=$(jq -r .id "$RESP"); ok "Created key manager $KM_NAME ($KM_ID)"
  else
    CODE=$(apim PUT "/api/am/admin/v4/key-managers/$KM_ID" "$(jq -c --arg id "$KM_ID" '. + {id:$id}' <<<"$BODY")")
    [[ "$CODE" == 200 ]] || fail "Update KM: HTTP $CODE $(head -c 600 "$RESP")"; ok "Updated key manager $KM_NAME ($KM_ID)"
  fi
  T=$(mktemp); jq --arg n "$KM_NAME" --arg id "$KM_ID" '.Curity.apimKeyManager = {name:$n, id:$id, type:"Curity"}' "$CREDS" > "$T" && mv "$T" "$CREDS"
  ok "Saved Curity.apimKeyManager in credentials.json"
fi

echo
echo "Done. Try it: $HERE/test.sh   (DCR app -> opaque token -> API on the AIO gateway -> backend JWT)"

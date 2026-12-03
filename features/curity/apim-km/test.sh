#!/usr/bin/env bash
# features/curity/apim-km/test.sh <usecase> — end-to-end check of the Curity key manager in APIM (run after enable.sh).
#
#   The pack's classic business API (features/curity/portal-login/usecases/<usecase>.json -> demoUi.classicApi /
#   classicRequest) with Dev Portal app CurityKmTestApp: Generate Keys with Curity (DCR), subscribe,
#   opaque token from Curity -> 200 through the AIO gateway (introspection) -> the backend logs X-JWT-Assertion
#   (use_cases/*/mock_*_backend/jwt_assertion_log.bal). Also: Dev Portal "Generate Access Token", no token -> 401,
#   unknown opaque token -> 401, a token without the API's scope -> 403, a JWT of an unsubscribed client -> 401/403.
# Keeps the app (re-runs reuse it); disable.sh removes it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT_DIR="$(cd "$HERE/../../.." && pwd)"; CREDS="$ROOT_DIR/credentials.json"
ID="${1:-}"; F="$HERE/../portal-login/usecases/$ID.json"
[[ -n "$ID" && -f "$F" ]] || { echo "Usage: test.sh <usecase>   ($(ls "$HERE/../portal-login/usecases" | sed 's/.json//' | tr '\n' ' '))"; exit 2; }
APIM_URL="${APIM_URL:-https://aio.demo.choreolabs.com}"; AUTH="${APIM_USER:-admin}:${APIM_PASS:-admin}"; GW="https://aio.demo.choreolabs.com"
PUB="$APIM_URL/api/am/publisher/v4"; DEV="$APIM_URL/api/am/devportal/v3"
CURITY=$(jq -r .Curity.baseUrl "$CREDS"); APP=CurityKmTestApp
API_NAME=$(jq -r .demoUi.classicApi "$F"); SCOPE=$(jq -r '.demoUi.classicRequest.scope // empty' "$F")
API_PATH=$(jq -r .demoUi.classicRequest.path "$F"); BACKEND=$(jq -r '.demoUi.backendDeployment // empty' "$F")
PASS=0; FAILS=0
ok()   { echo "[PASS]  $*"; PASS=$((PASS+1)); }
bad()  { echo "[FAIL]  $*"; FAILS=$((FAILS+1)); }
log()  { echo "[INFO]  $*"; }
j()    { curl -sk -u "$AUTH" "$@"; }

API_ID=$(j "$PUB/apis?query=name:$API_NAME" | jq -r --arg n "$API_NAME" '.list[]?|select(.name==$n)|.id' | head -1)
[[ -n "$API_ID" ]] || { echo "$API_NAME not in APIM: deploy the $ID use case first"; exit 1; }

log "Dev Portal app $APP"
APP_ID=$(j "$DEV/applications?query=$APP" | jq -r --arg n "$APP" '.list[]?|select(.name==$n)|.applicationId' | head -1)
if [[ -z "$APP_ID" ]]; then
  APP_ID=$(j -X POST "$DEV/applications" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$APP\",\"throttlingPolicy\":\"Unlimited\",\"description\":\"Feature curity/apim-km test app\",\"tokenType\":\"JWT\"}" | jq -r .applicationId)
fi
KEYS=$(j "$DEV/applications/$APP_ID/oauth-keys" | jq -c '[.list[]?|select(.keyManager=="Curity" and .keyType=="PRODUCTION")][0] // empty')
SAVED=$(jq -r '.Curity.apimKmTestApp.consumerKey // empty' "$CREDS")
if [[ -n "$KEYS" && "$(jq -r '.consumerKey // empty' <<<"$KEYS")" != "$SAVED" ]]; then
  j -o /dev/null -X POST "$DEV/applications/$APP_ID/oauth-keys/$(jq -r .keyMappingId <<<"$KEYS")/clean-up" || true
  log "Cleaned up Curity keys without a saved secret"; KEYS=""
fi
if [[ -n "$KEYS" && -n "$SCOPE" ]] && ! curl -s -u "$SAVED:$(jq -r .Curity.apimKmTestApp.consumerSecret "$CREDS")" \
     -d grant_type=client_credentials -d "scope=$SCOPE" "$CURITY/oauth/v2/oauth-token" | jq -e .access_token >/dev/null; then
  # client registered before the API's scope existed in Curity (invalid_scope): remove the keys, register again
  j -o /dev/null -X DELETE "$DEV/applications/$APP_ID/oauth-keys/$(jq -r .keyMappingId <<<"$KEYS")"
  log "Saved Curity keys can't get scope $SCOPE: removed, registering again"; KEYS=""
fi
if [[ -z "$KEYS" ]]; then
  ADD=$(jq -nc --arg s "$SCOPE" '{token_endpoint_auth_method:"client_secret_basic"} + (if $s != "" then {scope:$s} else {} end)')
  KEYS=$(j -X POST "$DEV/applications/$APP_ID/generate-keys" -H 'Content-Type: application/json' -d "$(jq -nc --argjson a "$ADD" '{
    keyType:"PRODUCTION", keyManager:"Curity", grantTypesToBeSupported:["client_credentials"], callbackUrl:"",
    scopes:["default"], validityTime:3600, additionalProperties:$a}')")
  CK=$(jq -r '.consumerKey // empty' <<<"$KEYS")
  [[ -n "$CK" ]] && ok "Generate Keys via Curity DCR: client_id $CK" || { bad "Generate Keys: $(head -c 400 <<<"$KEYS")"; exit 1; }
  # Curity stores the secret hashed: it is shown once, keep it for re-runs
  T=$(mktemp); jq --argjson k "$KEYS" '.Curity.apimKmTestApp = {consumerKey:$k.consumerKey, consumerSecret:$k.consumerSecret}' "$CREDS" > "$T" && mv "$T" "$CREDS"
else
  ok "App already has Curity keys: $SAVED"
fi
CK=$(jq -r .Curity.apimKmTestApp.consumerKey "$CREDS"); CS=$(jq -r .Curity.apimKmTestApp.consumerSecret "$CREDS")

if ! j "$DEV/subscriptions?applicationId=$APP_ID" | jq -e --arg a "$API_ID" '.list[]?|select(.apiId==$a)' >/dev/null; then
  j -o /dev/null -X POST "$DEV/subscriptions" -H 'Content-Type: application/json' \
    -d "{\"applicationId\":\"$APP_ID\",\"apiId\":\"$API_ID\",\"throttlingPolicy\":\"Unlimited\"}"
  log "Subscribed to $API_NAME"; sleep 5
fi

log "Dev Portal key listing must not rotate the secret (Curity rotates it on every RFC 7592 read)"
j "$DEV/applications/$APP_ID/oauth-keys" >/dev/null; j "$DEV/applications/$APP_ID/oauth-keys" >/dev/null

log "Token from Curity with the generated keys"
TOK=$(curl -s -u "$CK:$CS" -d grant_type=client_credentials ${SCOPE:+-d scope=$SCOPE} "$CURITY/oauth/v2/oauth-token" | jq -r '.access_token // empty')
if [[ "$TOK" == _* && "$TOK" != *.*.* ]]; then ok "Opaque token ${TOK:0:20}..."; else bad "Expected an opaque token, got '${TOK:0:40}'"; fi

SINCE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOK" "$GW$API_PATH")
[[ "$CODE" == 200 ]] && ok "Gateway accepted the opaque token (introspection) -> $API_NAME 200" || bad "Gateway: $API_NAME -> HTTP $CODE"
if [[ -n "$BACKEND" ]]; then
  sleep 2
  L=$(kubectl -n ballerina logs "deploy/$BACKEND" --since-time="$SINCE" 2>/dev/null | grep "X-JWT-Assertion from the API gateway" | tail -1)
  if [[ "$L" == *"$APP"* ]]; then ok "Backend logged X-JWT-Assertion (application $APP)"
  else bad "No X-JWT-Assertion log line for $APP in $BACKEND (backend built with jwt_assertion_log.bal?)"; fi
fi

CODE=$(curl -sk -o /dev/null -w '%{http_code}' "$GW$API_PATH")
[[ "$CODE" == 401 ]] && ok "No token -> 401" || bad "No token -> $CODE"
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer _0AAAAAA_00000000-0000-0000-0000-000000000000" "$GW$API_PATH")
[[ "$CODE" == 401 ]] && ok "Unknown opaque token -> 401" || bad "Unknown opaque token -> $CODE"
if [[ -n "$SCOPE" ]]; then
  NT=$(curl -s -u "$CK:$CS" -d grant_type=client_credentials "$CURITY/oauth/v2/oauth-token" | jq -r '.access_token // empty')
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $NT" "$GW$API_PATH")
  [[ "$CODE" == 403 ]] && ok "Token without scope $SCOPE -> 403" || bad "Token without scope $SCOPE -> $CODE (expected 403)"
fi
PS=$(jq -r .Curity.platformGwDemoClient.clientSecret "$CREDS")
JT=$(curl -s -u "platform-gw-demo-client:$PS" -d grant_type=client_credentials "$CURITY/oauth/v2/oauth-token" | jq -r .access_token)
# platform-gw-demo-client is a valid Curity client, but no app subscribed to this API holds it as a key
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $JT" "$GW$API_PATH")
[[ "$CODE" == 401 || "$CODE" == 403 ]] && ok "Valid Curity JWT, client not subscribed to $API_NAME -> $CODE" || bad "Unsubscribed Curity JWT -> $CODE"

log "Dev Portal 'Generate Access Token' (connector token call)"
KMAP=$(j "$DEV/applications/$APP_ID/oauth-keys" | jq -r '[.list[]?|select(.keyManager=="Curity" and .keyType=="PRODUCTION")][0].keyMappingId')
R=$(j -X POST "$DEV/applications/$APP_ID/oauth-keys/$KMAP/generate-token" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg cs "$CS" --arg s "$SCOPE" '{consumerSecret:$cs, validityPeriod:3600, scopes:(if $s != "" then [$s] else [] end), grantType:"client_credentials"}')")
DT=$(jq -r '.accessToken // empty' <<<"$R")
if [[ -n "$DT" ]]; then
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $DT" "$GW$API_PATH")
  [[ "$CODE" == 200 ]] && ok "Dev Portal token works on the gateway -> 200" || bad "Dev Portal token -> $CODE"
else bad "Dev Portal generate-token: $(head -c 300 <<<"$R")"; fi
echo; echo "Result: $PASS passed, $FAILS failed"; (( FAILS == 0 ))

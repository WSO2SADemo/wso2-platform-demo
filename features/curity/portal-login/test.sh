#!/usr/bin/env bash
# features/curity/portal-login/test.sh <usecase> — checks the Curity side and the API path; the interactive login
# itself (username/password page) is a browser step.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
ID="${1:-}"; [[ -n "$ID" ]] || fail "Usage: test.sh <usecase>"
F=$(usecase_file "$ID"); CID=$(jq -r .clientId "$F"); ORIGIN="https://$(jq -r .portalHost "$F")"
GW="https://platform.gw.demo.choreolabs.com:8443"; SC=$(jq -r .testRequest.scope "$F"); P=$(jq -r .testRequest.path "$F")
PASS=0; FAILS=0; pass() { echo "[PASS]  $*"; PASS=$((PASS+1)); }; bad() { echo "[FAIL]  $*"; FAILS=$((FAILS+1)); }

rget "$AS/client-store/config-backed/client=$CID" | jq -e '.["profile-oauth:client"][0]."redirect-uris"[0]' >/dev/null \
  && pass "Client $CID exists" || bad "Client $CID missing"
VER=$(openssl rand -hex 32); CH=$(printf '%s' "$VER" | openssl dgst -binary -sha256 | openssl base64 | tr '+/' '-_' | tr -d '=')
LOC=$(curl -s -o /dev/null -w '%{redirect_url}' -G "$CURITY_BASE/oauth/v2/oauth-authorize" --data-urlencode "client_id=$CID" \
  --data-urlencode response_type=code --data-urlencode "redirect_uri=$ORIGIN/curity-callback" \
  --data-urlencode "scope=openid profile $(jq -r '.scopes|keys|join(" ")' "$F")" --data-urlencode "code_challenge=$CH" \
  --data-urlencode code_challenge_method=S256 --data-urlencode state=t)
[[ "$LOC" == *"/authn/"* ]] && pass "Authorize request accepted -> login page" || bad "Authorize -> '$LOC'"
ACAO=$(curl -s -o /dev/null -D - -X OPTIONS -H "Origin: $ORIGIN" -H 'Access-Control-Request-Method: POST' "$CURITY_BASE/oauth/v2/oauth-token" | tr -d '\r' | awk -F': ' 'tolower($1)=="access-control-allow-origin"{print $2}')
[[ "$ACAO" == "$ORIGIN" ]] && pass "CORS: token endpoint allows $ORIGIN" || bad "CORS allow-origin '$ACAO'"

PS=$(jq -r .Curity.platformGwDemoClient.clientSecret "$CREDS")
TOK=$(curl -s -u "platform-gw-demo-client:$PS" -d grant_type=client_credentials -d "scope=$SC" "$CURITY_BASE/oauth/v2/oauth-token" | jq -r '.access_token // empty')
[[ -n "$TOK" ]] && pass "Curity JWT with scope $SC" || bad "No Curity token for scope $SC"
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOK" "$GW$P")
[[ "$CODE" == 200 ]] && pass "Platform GW $P with the Curity token -> 200" || bad "Platform GW $P -> $CODE"
CODE=$(curl -sk -o /dev/null -w '%{http_code}' "$GW$P")
[[ "$CODE" == 401 ]] && pass "Platform GW without a token -> 401" || bad "Platform GW without a token -> $CODE"
CTP=$(jq -r '.classicTestPath // empty' "$F")
if [[ -n "$CTP" ]] && [[ -n "$(apim_curity_km)" ]]; then
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOK" "https://aio.demo.choreolabs.com$CTP")
  [[ "$CODE" == 200 ]] && pass "Classic gateway $CTP with the Curity token -> 200 (Dev Portal app $(classic_app_name "$F"))" || bad "Classic gateway $CTP -> $CODE"
fi
echo; echo "Result: $PASS passed, $FAILS failed"; (( FAILS == 0 ))

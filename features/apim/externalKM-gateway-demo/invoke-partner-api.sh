#!/usr/bin/env bash
# Part 3 of the demo: PartnerApp calls PartnerTariffAPI with a Curity token.
#
#   1. Generate Keys in the Developer Portal (key manager: Curity, grant type: Client Credentials)
#   2. Paste the two values below, save
#   3. Run:  /Users/ramindu/Desktop/DemoResources/invoke-partner-api.sh
#
# ---------------------------------------------------------------- paste here
CLIENT_KEY=""
CLIENT_SECRET=""
# ---------------------------------------------------------------------------

TOKEN_URL="https://curity.demo.choreolabs.com:8444/oauth/v2/oauth-token"
API_URL="https://aio.demo.choreolabs.com/partnertariffapi/1.0.0/energy/customer/tariffs"

B=$'\033[1m'; G=$'\033[32m'; R=$'\033[31m'; D=$'\033[2m'; N=$'\033[0m'
step() { echo; echo "${B}== $*${N}"; }
show() { echo "${D}\$ $*${N}"; }
code_colour() { [[ "$1" == 2* ]] && echo "${G}HTTP $1${N}" || echo "${R}HTTP $1${N}"; }

if [[ -z "$CLIENT_KEY" || -z "$CLIENT_SECRET" ]]; then
  echo "${R}Paste the consumer key and secret at the top of this script first:${N} $0"; exit 1
fi
MASKED="${CLIENT_SECRET:0:4}****"

step "1. Get an access token from Curity (client credentials)"
show "curl -s -u \"$CLIENT_KEY:$MASKED\" -d grant_type=client_credentials $TOKEN_URL"
RESP=$(curl -s -w $'\n%{http_code}' -u "$CLIENT_KEY:$CLIENT_SECRET" -d grant_type=client_credentials "$TOKEN_URL")
CODE=$(tail -n1 <<<"$RESP"); BODY=$(sed '$d' <<<"$RESP")
echo "$(code_colour "$CODE")"; echo "$BODY" | jq . 2>/dev/null || echo "$BODY"
TOKEN=$(jq -r '.access_token // empty' <<<"$BODY" 2>/dev/null)
[[ -n "$TOKEN" ]] || { echo "${R}No token: check the key and secret (the secret is shown only once, at Generate Keys).${N}"; exit 1; }
if [[ "$TOKEN" == *.*.* ]]; then KIND="JWT"; else KIND="opaque: means nothing outside Curity"; fi
echo "Token: ${B}$TOKEN${N}  ($KIND, ${#TOKEN} characters)"

step "2. Call the API through the gateway with the token"
show "curl -sk -H \"Authorization: Bearer $TOKEN\" $API_URL"
RESP=$(curl -sk -w $'\n%{http_code}' -H "Authorization: Bearer $TOKEN" "$API_URL")
CODE=$(tail -n1 <<<"$RESP"); BODY=$(sed '$d' <<<"$RESP")
echo "$(code_colour "$CODE")"; echo "$BODY" | jq . 2>/dev/null || echo "$BODY"

step "3. Same call without a token"
show "curl -sk $API_URL"
RESP=$(curl -sk -w $'\n%{http_code}' "$API_URL")
CODE=$(tail -n1 <<<"$RESP"); BODY=$(sed '$d' <<<"$RESP")
echo "$(code_colour "$CODE")"; echo "$BODY" | jq -c . 2>/dev/null || echo "$BODY"
echo
echo "The gateway checked the opaque token with Curity (introspection), found PartnerApp's subscription, then called the backend."

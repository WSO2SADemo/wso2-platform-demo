#!/usr/bin/env bash
# configure-api-portal-key-manager.sh
# Registers IS 7.4.0 (is740) as a Key Manager in the API Portal (14-deploy-api-portal.sh), via the
# portal REST API (POST /api-portal/api/v0.9/key-managers). Idempotent: creates it, or updates the
# token endpoint / display name if it already exists.
#
# What a portal Key Manager is: only a token endpoint. The portal never creates OAuth apps — a
# developer creates an app in IS, pastes its client ID into the portal app's "Manage Keys", and
# the portal proxies a client_credentials request to this endpoint (secret entered per request,
# never stored). The resulting IS JWT is what the Platform Gateway's jwt-auth policy validates:
# its WSO2IS740 keymanager (platform-gw-min.yaml) has issuer = this same <IS base>/oauth2/token.
#
# In-cluster the portal pod reaches the IS public hostname via CoreDNS -> IS Service (self-signed
# cert); 14-deploy-api-portal.sh already bundles the IS CA into the pod's NODE_EXTRA_CA_CERTS.
#
# Requires: curl, jq; an ap_admin token (get_api_portal_token.sh, run automatically).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/../lib/idp.sh"

KM_ID="${KM_ID:-wso2is740}"
KM_NAME="${KM_NAME:-WSO2 Identity Server}"
AP_HOST="${AP_HOST:-apiportal.demo.choreolabs.com}"
TOKEN_ENDPOINT="$(idp_token_url)"
API="https://${AP_HOST}/api-portal/api/v0.9"

export TOKEN_FILE="${TOKEN_FILE:-$(mktemp)}"
trap 'rm -f "$TOKEN_FILE"' EXIT
"$SCRIPT_DIR/get_api_portal_token.sh"
AUTH="Authorization: Bearer $(cat "$TOKEN_FILE")"

BODY=$(jq -n --arg id "$KM_ID" --arg n "$KM_NAME" --arg t "$TOKEN_ENDPOINT" \
  '{id:$id, displayName:$n, enabled:true, tokenEndpoint:$t}')

CODE=$(curl -sk -o /dev/null -w '%{http_code}' "$API/key-managers/$KM_ID" -H "$AUTH")
if [[ "$CODE" == 200 ]]; then
  echo "Key manager '$KM_ID' exists — updating."
  RESP=$(curl -sk -w '\n%{http_code}' -X PUT "$API/key-managers/$KM_ID" -H "$AUTH" -H 'Content-Type: application/json' -d "$BODY")
else
  echo "Creating key manager '$KM_ID'."
  RESP=$(curl -sk -w '\n%{http_code}' -X POST "$API/key-managers" -H "$AUTH" -H 'Content-Type: application/json' -d "$BODY")
fi
HTTP=$(tail -n1 <<< "$RESP"); OUT=$(sed '$d' <<< "$RESP")
[[ "$HTTP" == 200 || "$HTTP" == 201 ]] || { echo "[ERROR] HTTP $HTTP: $OUT" >&2; exit 1; }
jq . <<< "$OUT"
echo "[OK] Key manager '$KM_NAME' ($KM_ID) -> $TOKEN_ENDPOINT"

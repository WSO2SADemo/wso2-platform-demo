#!/usr/bin/env bash
# features/curity/apim-km/set-claim.sh [value] — sets the demo claim partner_tier that Curity puts in the tokens of
# DCR (Dev Portal) clients, live (RESTCONF, no restart). Without a value it prints the current one.
#
# Demo: set a value, get a NEW token, call the API -> the backend's X-JWT-Assertion log / X-Verified-Caller header
# shows it (APIM copies Curity's claims into the backend JWT: connector getUserClaims + enable_user_claims).
# The same edit by hand: Curity admin UI > System > Procedures > apim-km-client-credentials > PARTNER_TIER, commit.
# The repo's curity/apim-km-client-credentials.js keeps the default ("silver"); enable.sh resets to it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; CREDS="$HERE/../../../credentials.json"
ADMIN_PW=$(jq -r .Curity.adminPassword "$CREDS")
URL="https://localhost:6749/admin/api/restconf/data/base:processing/procedures/token-procedure=apim-km-client-credentials,base%3Aoauth-token-client-credentials"
current() {
  curl -sk -u "admin:$ADMIN_PW" -H 'Accept: application/yang-data+json' "$URL" \
    | jq -r '.["base:token-procedure"][0].script' | base64 -d | sed -n 's/^var PARTNER_TIER = "\(.*\)";/\1/p'
}
VALUE="${1:-}"
if [[ -z "$VALUE" ]]; then echo "partner_tier in Curity: $(current)"; exit 0; fi
[[ "$VALUE" =~ ^[A-Za-z0-9_.-]{1,40}$ ]] || { echo "Value: letters, digits, _ . - only (max 40)"; exit 2; }
B64=$(sed "s/^var PARTNER_TIER = \".*\";/var PARTNER_TIER = \"$VALUE\";/" "$HERE/curity/apim-km-client-credentials.js" | base64 | tr -d '\n')
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -u "admin:$ADMIN_PW" -X PATCH -H 'Content-Type: application/yang-data+json' \
  "https://localhost:6749/admin/api/restconf/data/base:processing/procedures" \
  -d "{\"base:procedures\":{\"token-procedure\":[{\"id\":\"apim-km-client-credentials\",\"flow\":\"base:oauth-token-client-credentials\",\"script\":\"$B64\"}]}}")
[[ "$CODE" == 2* ]] || { echo "RESTCONF PATCH -> HTTP $CODE"; exit 1; }
echo "partner_tier in Curity: $(current)   (get a new token to see it)"

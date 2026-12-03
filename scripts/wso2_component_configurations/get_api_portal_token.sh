#!/usr/bin/env bash
# get_api_portal_token.sh [--browser]
# Obtains a user access token for the API Portal REST API (/api-portal/api/v0.9/*) from the
# API-Portal app in IS 7.4.0 and writes it to $TOKEN_FILE (default: ${TMPDIR:-/tmp}/api-portal-token).
#
# WHY a user token: the portal runs authorization.mode = "role", so it ignores the token's scope
# claim and reads the "roles" claim (ap_admin). A client-credentials token has no user and no
# roles claim -> 403.
#
# Default (no browser): password grant as the IS admin (IdentityServer740.admin, holds ap_admin).
#   The API-Portal app allows the password grant since 2026-11-19 (setup-is-identity-resources.sh).
# --browser: Authorization Code + PKCE, log in as an ap_admin user in a browser. Redirect URI is
#   http://localhost:3000 (in the app's callback regex; this script listens there for the redirect).
# Requires: curl, python3 (browser mode), openssl, jq
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CREDENTIALS_FILE="$SCRIPT_DIR/../../credentials.json"
PORT=3000
REDIRECT_URI="http://localhost:${PORT}"
TOKEN_FILE="${TOKEN_FILE:-${TMPDIR:-/tmp}/api-portal-token}"

# API-Portal app of the ACTIVE identity provider (credentials.json identityProvider.active).
source "$SCRIPT_DIR/../lib/idp.sh"
idp_app_client apiportal
CLIENT_ID="$IDP_CLIENT_ID"
CLIENT_SECRET="$IDP_CLIENT_SECRET"
BASE="$(idp_base_url)"

if [[ "${1:-}" != --browser ]]; then
  RESP=$(curl -sk -u "${CLIENT_ID}:${CLIENT_SECRET}" "${BASE}/oauth2/token" --data-urlencode grant_type=password \
    --data-urlencode "username=$(jq -r .IdentityServer740.admin.username "$CREDENTIALS_FILE")" \
    --data-urlencode "password=$(jq -r .IdentityServer740.admin.password "$CREDENTIALS_FILE")" -d "scope=openid roles")
  TOKEN=$(jq -r '.access_token // empty' <<< "$RESP")
  [[ -n "$TOKEN" ]] || { echo "[ERROR] password grant failed: $RESP (is the password grant enabled on API-Portal? or use --browser)" >&2; exit 1; }
  umask 077; printf '%s' "$TOKEN" > "$TOKEN_FILE"
  echo "[OK] token saved to $TOKEN_FILE (expires in $(jq -r .expires_in <<< "$RESP")s)" >&2
  exit 0
fi

VERIFIER=$(openssl rand -base64 64 | tr -d '=+/\n' | cut -c1-64)
CHALLENGE=$(printf '%s' "$VERIFIER" | openssl dgst -sha256 -binary | base64 | tr '+/' '-_' | tr -d '=\n')
STATE=$(openssl rand -hex 16)

AUTH_URL="${BASE}/oauth2/authorize?response_type=code&client_id=${CLIENT_ID}&redirect_uri=${REDIRECT_URI}&scope=openid%20profile%20email%20roles&code_challenge=${CHALLENGE}&code_challenge_method=S256&state=${STATE}"

echo "Open this URL and log in as a user holding ap_admin (admin@demo.choreolabs.com):" >&2
echo "$AUTH_URL" >&2

# One-shot listener: prints the code, validates state.
CODE=$(python3 - "$PORT" "$STATE" <<'EOF'
import sys, http.server, urllib.parse
port, state = int(sys.argv[1]), sys.argv[2]
result = {}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if "code" in q and q.get("state", [""])[0] == state:
            result["code"] = q["code"][0]
            body = b"Login complete - you can close this tab."
        else:
            result["err"] = str(q)
            body = b"No valid code in callback."
        self.send_response(200); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", port), H)
while not result:
    s.handle_request()
if "code" not in result:
    sys.exit("callback error: " + result["err"])
print(result["code"])
EOF
)

RESP=$(curl -s -X POST "${BASE}/oauth2/token" -u "${CLIENT_ID}:${CLIENT_SECRET}" \
  -d grant_type=authorization_code -d "code=${CODE}" \
  -d "redirect_uri=${REDIRECT_URI}" -d "code_verifier=${VERIFIER}")
TOKEN=$(jq -r '.access_token // empty' <<< "$RESP")
[[ -n "$TOKEN" ]] || { echo "[ERROR] token exchange failed: $RESP" >&2; exit 1; }

umask 077
printf '%s' "$TOKEN" > "$TOKEN_FILE"
echo "[OK] token saved to $TOKEN_FILE (expires in $(jq -r .expires_in <<< "$RESP")s)" >&2

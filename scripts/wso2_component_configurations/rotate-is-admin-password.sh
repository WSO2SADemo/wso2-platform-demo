#!/usr/bin/env bash
# rotate-is-admin-password.sh [--tenant <credentials key, e.g. gov>] [--password <new>]
#
# Default: the carbon.super super admin (IdentityServer740.admin). --tenant gov: the admin of a root
# organization (tenant) — IdentityServer740.<key>.admin, logging in as <username>@<domain> against /t/<domain>/
# (e.g. the VC issuer tenant gov, read by setup-is-verifiable-credentials.sh, gov-id-portal/deploy.sh, audit).
#
# Changes the IS 7.4.0 super admin's password (IS is public on its ngrok host, so never leave the chart's
# admin:admin) and keeps every consumer in step:
#   1. backup credentials.json to ~/k8s-backups/
#   2. SCIM PATCH the admin user's password, authenticated with the CURRENT IdentityServer740.admin.password
#   3. save the new one in credentials.json IdentityServer740.admin.password
#   4. verify: new password 200, old one 401
#   5. re-run configure-is-key-manager.sh — APIM's "IS 7.4.0" key manager stores the admin login for DCR
# Everything else reads the password from credentials.json at run time (setup-is-identity-resources.sh,
# setup-is-verifiable-credentials.sh, setup-icp-sso-is.sh, get_api_portal_token.sh, scripts/usecase/*), and
# 02.1-deploy-is740.sh passes it to the chart for a fresh database.
# Without --password a random 20-character one is generated (letters, digits, one of -_@.).
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"; CREDS="$ROOT_DIR/credentials.json"
ok() { echo "[OK]    $*"; }; fail() { echo "[ERROR] $*" >&2; exit 1; }
NEWPW=""; TEN=""
while [[ $# -gt 0 ]]; do case $1 in --password) NEWPW=${2:?--password needs a value}; shift 2;; --tenant) TEN=${2:?}; shift 2;;
  *) fail "usage: $0 [--tenant <key>] [--password <new>]";; esac; done
IS=$(jq -r .IdentityServer740.baseUrl "$CREDS")
SEC=".IdentityServer740.admin"; LOGIN_SUFFIX=""; BASE="$IS"
if [[ -n "$TEN" ]]; then
  DOM=$(jq -r ".IdentityServer740.$TEN.domain // empty" "$CREDS"); [[ -n "$DOM" ]] || fail "no IdentityServer740.$TEN.domain in credentials.json"
  SEC=".IdentityServer740.$TEN.admin"; LOGIN_SUFFIX="@$DOM"; BASE="$IS/t/$DOM"
fi
U=$(jq -r "$SEC.username // \"admin\"" "$CREDS"); OLD=$(jq -r "$SEC.password // \"admin\"" "$CREDS")
LU="$U$LOGIN_SUFFIX"; AID=$(jq -r "$SEC.id // empty" "$CREDS")
[[ -n "$AID" ]] || AID=$(curl -s -u "$LU:$OLD" -G "$BASE/scim2/Users" --data-urlencode "filter=userName eq $U" | jq -r '.Resources[0].id // empty')
[[ -n "$AID" ]] || fail "cannot find the $U user (is the current password in credentials.json right?)"
[[ -n "$NEWPW" ]] || NEWPW=$(python3 -c "
import secrets,string
a=string.ascii_letters+string.digits
while True:
    p=''.join(secrets.choice(a) for _ in range(18))+secrets.choice('-_@.')+secrets.choice(string.digits)
    if any(c.isupper() for c in p) and any(c.islower() for c in p): print(p); break")

mkdir -p "$HOME/k8s-backups"; BK="$HOME/k8s-backups/credentials.json.pre-is-admin-pw-$(date +%Y%m%d-%H%M%S)"
cp "$CREDS" "$BK"; chmod 600 "$BK"; ok "backup: $BK"
RESP=$(mktemp); trap 'rm -f "$RESP"' EXIT
CODE=$(curl -s -o "$RESP" -w '%{http_code}' -u "$LU:$OLD" -X PATCH -H 'Content-Type: application/scim+json' "$BASE/scim2/Users/$AID" \
  -d "$(jq -nc --arg p "$NEWPW" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"replace",value:{password:$p}}]}')")
[[ $CODE == 200 ]] || fail "password change: HTTP $CODE $(head -c 300 "$RESP")"
t=$(mktemp); jq --arg p "$NEWPW" --arg id "$AID" "$SEC.password=\$p | $SEC.id=\$id" "$CREDS" > "$t" \
  && mv "$t" "$CREDS" && chmod 600 "$CREDS"; ok "$LU password changed and saved (credentials.json ${SEC#.}.password)"
n=$(curl -s -o /dev/null -w '%{http_code}' -u "$LU:$NEWPW" "$BASE/scim2/Users?count=1"); o=$(curl -s -o /dev/null -w '%{http_code}' -u "$LU:$OLD" "$BASE/scim2/Users?count=1")
[[ $n == 200 && $o == 401 ]] && ok "verified: new password 200, old 401" || fail "verify: new=$n old=$o"
# APIM's key manager stores only the carbon.super admin
[[ -z "$TEN" ]] && "$ROOT_DIR/scripts/wso2_component_configurations/configure-is-key-manager.sh" | tail -3
# keep site_passwords.json (every demo site's logins) in step with the new password
python3 "$ROOT_DIR/scripts/usecase/generate-site-passwords.py" || echo "[WARN] site_passwords.json not regenerated"
exit 0

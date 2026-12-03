#!/usr/bin/env bash
# features/curity/portal-login/enable.sh <usecase> — "Login to workspace via Curity" for a pack's employee portal.
#
# Add-on (features/README.md): the pack's portal already carries the optional Curity login code; this script
# makes Curity accept it. Per-pack values live in usecases/<usecase>.json (client, portal host, scope->roles).
# Curity (RESTCONF, backup first):
#   - the pack's scopes on profile token-service
#   - public client <clientId> (code + PKCE, aud platform-gw, username-password, redirect /curity-callback),
#     REPLACED as a whole so stale redirect URIs/origins go away
#   - the portal origin in the CORS zone
#   - the scopes on platform-gw-demo-client (client_credentials, for test.sh and API demos)
#   - role->scope procedures (code + refresh) rebuilt for every enabled pack (employee/manager roles of the
#     Curity users emp@insu.com / manager@insu.com, password in credentials.json Curity.demoUsers)
# The API side needs nothing: Curity is a Platform GW key manager (scripts/deployment/platform-gw-min.yaml) and the
# pack's Platform*InternalAPI jwt-auth checks these scopes.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
ID="${1:-}"; [[ -n "$ID" ]] || fail "Usage: enable.sh <usecase>   (descriptors: $(ls "$HERE/usecases" | sed 's/.json//' | tr '\n' ' '))"
F=$(usecase_file "$ID")
CID=$(jq -r .clientId "$F"); HOST=$(jq -r .portalHost "$F"); ORIGIN="https://$HOST"
docker ps --format '{{.Names}}' | grep -qx curity || fail "Curity container 'curity' is not running"

echo "== Curity portal login: $ID ($CID, $ORIGIN)"
backup "pre-portal-login-$ID"

rc PATCH "$PROF" "$(jq -c '{"base:profile":[{id:"token-service",type:"profile-oauth:oauth-service",
  settings:{"profile-oauth:authorization-server":{scopes:{scope:[.scopes|to_entries[]|{id:.key,description:.value.description}]}}}}]}' "$F")"
ok "Scopes: $(jq -r '.scopes|keys|join(" ")' "$F")"

rc PUT "$AS/client-store/config-backed/client=$CID" "$(jq -c --arg o "$ORIGIN" '{"profile-oauth:client":[{
  id:.clientId, "client-name":.clientName, "no-authentication":true,
  "redirect-uris":[$o+"/curity-callback"], "proof-key":{"require-proof-key":true},
  "access-token-ttl":3600, audience:["platform-gw"],
  scope:(["openid","profile","email"] + (.scopes|keys)),
  "user-authentication":{"allowed-authenticators":["username-password"],"allowed-post-logout-redirect-uris":[$o+"/"]},
  "allowed-origins":[$o], capabilities:{code:{}}}]}' "$F")"
ok "Client $CID"

rc PATCH "$ADMIN_URL/base:environments/environment/services/zones/default-zone" "{\"base:default-zone\":{\"allowed-origins-for-cors\":[\"$ORIGIN\"]}}"
ok "CORS origin $ORIGIN"

rc PATCH "$AS/client-store/config-backed/client=platform-gw-demo-client" \
  "$(jq -c '{"profile-oauth:client":[{id:"platform-gw-demo-client",scope:(.scopes|keys)}]}' "$F")"
ok "platform-gw-demo-client may request $(jq -r '.scopes|keys|join(" ")' "$F")"

sync_classic_app "$F"

PACKS=$( (enabled_list; echo "$ID") | awk 'NF && !s[$0]++' | tr '\n' ' ')
sync_procedures $PACKS
set_enabled "$PACKS"
T=$(mktemp); jq --arg id "$ID" --arg c "$CID" --arg o "$ORIGIN" '.Curity.portalLogin.clients[$id] = {clientId:$c, redirectUri:($o+"/curity-callback")}' "$CREDS" > "$T" && mv "$T" "$CREDS"
ok "credentials.json Curity.portalLogin: enabled = $PACKS"
ACTIVE=$(jq -r '.useCase.active // empty' "$CREDS")
echo "The portal button is compiled in (VITE_CURITY_ENABLED from Curity.portalLogin.enabled): rebuild the pack's UIs:"
echo "  scripts/usecase/deploy-usecase.sh $ID --only ui-apps --reuse-images$( [[ "$ACTIVE" == "$ID" ]] && echo "   # $ID is live now" || echo "   # or at its next deploy" )"
echo "Done. Check: $HERE/test.sh $ID ; then in a browser: $ORIGIN -> 'Login to workspace via Curity' (emp@insu.com / manager@insu.com)"

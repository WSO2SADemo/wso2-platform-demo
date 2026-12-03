#!/usr/bin/env bash
# features/curity/portal-login/disable.sh <usecase> — reverses enable.sh for one pack: its client, CORS origin,
# scopes (on the profile and on platform-gw-demo-client) and its entries in the role->scope procedures.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
ID="${1:-}"; [[ -n "$ID" ]] || fail "Usage: disable.sh <usecase>"
F=$(usecase_file "$ID")
CID=$(jq -r .clientId "$F"); ORIGIN="https://$(jq -r .portalHost "$F")"
enc() { jq -rn --arg s "$1" '$s|@uri'; }

echo "== Curity portal login OFF: $ID"
backup "pre-portal-login-off-$ID"
REST=$(enabled_list | grep -vx "$ID" | tr '\n' ' ' || true)
sync_procedures $REST
remove_classic_app "$F"
rc DELETE "$AS/client-store/config-backed/client=$CID"; ok "Client $CID removed"
rc DELETE "$CORS_URL=$(enc "$ORIGIN")"; ok "CORS origin $ORIGIN removed"
for s in $(jq -r '.scopes|keys[]' "$F"); do
  rc DELETE "$AS/client-store/config-backed/client=platform-gw-demo-client/scope=$s"
  rc DELETE "$AS/scopes/scope=$s"
done
ok "Scopes removed: $(jq -r '.scopes|keys|join(" ")' "$F")"
set_enabled "$REST"
T=$(mktemp); jq --arg id "$ID" 'del(.Curity.portalLogin.clients[$id])' "$CREDS" > "$T" && mv "$T" "$CREDS"
ACTIVE=$(jq -r '.useCase.active // empty' "$CREDS")
echo "The portal button is compiled in (VITE_CURITY_ENABLED from Curity.portalLogin.enabled): rebuild the pack's UIs:"
echo "  scripts/usecase/deploy-usecase.sh $ID --only ui-apps --reuse-images$( [[ "$ACTIVE" == "$ID" ]] && echo "   # $ID is live now" || echo "   # or at its next deploy" )"
echo "Done. Enabled packs now: ${REST:-none}"

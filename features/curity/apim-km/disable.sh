#!/usr/bin/env bash
# features/curity/apim-km/disable.sh — unplug Curity from WSO2 API Manager; reverses enable.sh (and test.sh).
#
#   1. APIM: test API/app (the app's Curity client is deleted at Curity by the connector), key manager "Curity"
#   2. APIM: helm upgrade --reuse-values -f apim/helm-values-off.yaml (jar unmounted, backend JWT off; AIO
#      restarts), ConfigMap curity-km-connector and the test echo backend deleted
#   3. Curity: DCR endpoint, client-credentials procedure + mapping, opaque issuer, DCR, apim-km-client removed
#      (backup first). The Platform GW key manager setup (clients, scopes, JWT issuer) is not touched.
#
# Usage: disable.sh [--skip-apim] [--skip-apim-deploy] [--skip-curity]
# Note: backend JWT was OFF before enable.sh; if something else needs it, use --skip-apim-deploy and edit by hand.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT_DIR="$(cd "$HERE/../../.." && pwd)"; CREDS="$ROOT_DIR/credentials.json"
NS=apim-aio; RELEASE=aio; DEPLOY=aio-wso2am-all-in-one-am-deployment-1
APIM_URL="${APIM_URL:-https://aio.demo.choreolabs.com}"; AUTH="${APIM_USER:-admin}:${APIM_PASS:-admin}"
PUB="$APIM_URL/api/am/publisher/v4"; DEV="$APIM_URL/api/am/devportal/v3"; ADM="$APIM_URL/api/am/admin/v4"
KM_NAME="${KM_NAME:-Curity}"
DO_APIM=1; DO_DEPLOY=1; DO_CURITY=1
for a in "$@"; do case "$a" in
  --skip-apim) DO_APIM=0;; --skip-apim-deploy) DO_DEPLOY=0;; --skip-curity) DO_CURITY=0;;
  *) echo "Unknown option $a" >&2; exit 2;; esac; done
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
j()    { curl -sk -u "$AUTH" "$@"; }

if (( DO_APIM )); then
  echo "== 1. APIM: test app/API, key manager '$KM_NAME'"
  APP_ID=$(j "$DEV/applications?query=CurityKmTestApp" | jq -r '.list[]?|select(.name=="CurityKmTestApp")|.applicationId' | head -1)
  [[ -n "$APP_ID" ]] && { j -X DELETE "$DEV/applications/$APP_ID" -o /dev/null; ok "Deleted app CurityKmTestApp"; }
  API_ID=$(j "$PUB/apis?query=name:CurityKmEchoAPI" | jq -r '.list[]?|select(.name=="CurityKmEchoAPI")|.id' | head -1)
  if [[ -n "$API_ID" ]]; then
    for r in $(j "$PUB/apis/$API_ID/revisions?query=deployed:true" | jq -r '.list[]?.id'); do
      j -X POST "$PUB/apis/$API_ID/undeploy-revision?revisionId=$r&allEnvironments=true" -H 'Content-Type: application/json' -d '[]' -o /dev/null
    done
    j -X DELETE "$PUB/apis/$API_ID" -o /dev/null; ok "Deleted API CurityKmEchoAPI"
  fi
  # The demo UI's app holds Curity keys too (features/apim/externalKM-gateway-demo/demo-ui)
  "$HERE/../../apim/externalKM-gateway-demo/demo-ui/undeploy.sh" >/dev/null 2>&1 && ok "Curity demo UI removed" || true
  # Other apps with Curity keys block the key manager delete; list them
  KM_ID=$(j "$ADM/key-managers" | jq -r --arg n "$KM_NAME" '.list[]?|select(.name==$n)|.id')
  if [[ -n "$KM_ID" ]]; then
    CODE=$(j -o /tmp/.km-del.$$ -w '%{http_code}' -X DELETE "$ADM/key-managers/$KM_ID")
    [[ "$CODE" == 200 ]] && ok "Deleted key manager $KM_NAME" || warn "Key manager delete HTTP $CODE: $(head -c 300 /tmp/.km-del.$$) — remove apps' Curity keys first"
    rm -f /tmp/.km-del.$$
  fi
fi

if (( DO_DEPLOY )); then
  echo "== 2. APIM: unmount jar, backend JWT off (helm upgrade, AIO restarts)"
  helm upgrade "$RELEASE" "$ROOT_DIR/k8_deployments/am-all-in-one" -n "$NS" --reuse-values -f "$HERE/apim/helm-values-off.yaml" >/dev/null \
    && ok "helm upgrade done" || warn "helm upgrade failed"
  kubectl -n "$NS" delete cm curity-km-connector --ignore-not-found >/dev/null
  kubectl -n "$NS" delete deploy,svc -l feature=curity-apim-km --ignore-not-found >/dev/null
  kubectl -n "$NS" rollout status "deploy/$DEPLOY" --timeout=900s >/dev/null && ok "APIM AIO ready"
fi

if (( DO_CURITY )); then
  echo "== 3. Curity: remove DCR, procedure, issuer, apim-km-client"
  PW=$(jq -r .Curity.adminPassword "$CREDS"); R="https://localhost:6749/admin/api/restconf/data"
  PROF="$R/base:profiles/profile=token-service,profile-oauth%3Aoauth-service"
  B=~/k8s-backups/curity-config-$(date +%Y%m%d-%H%M%S)-pre-apim-km-disable.json
  curl -sk -u "admin:$PW" -H 'Accept: application/yang-data+json' "$R" -o "$B" && ok "Backup $B"
  del() { local code; code=$(curl -sk -o /dev/null -w '%{http_code}' -u "admin:$PW" -X DELETE "$1")
          [[ "$code" == 204 || "$code" == 404 ]] && ok "removed ${1##*/data/} ($code)" || warn "DELETE $1 -> $code"; }
  del "$R/base:environments/environment/services/service-role=default/endpoints=token-service-dynamic-client-registration"
  del "$PROF/endpoints/endpoint=token-service-token/token-endpoint-procedures=base%3Aoauth-token-client-credentials"
  del "$R/base:processing/procedures/token-procedure=apim-km-client-credentials"
  del "$PROF/endpoints/endpoint=token-service-dynamic-client-registration"
  del "$PROF/settings/profile-oauth:authorization-server/dynamic-client-registration"
  del "$PROF/token-issuers/custom-token-issuer=apim-opaque,opaque,access_token"
  del "$PROF/settings/profile-oauth:authorization-server/client-store/config-backed/client=apim-km-client"
fi

T=$(mktemp); jq 'del(.Curity.apimKeyManager, .Curity.apimKmTestApp)' "$CREDS" > "$T" && mv "$T" "$CREDS"
echo "Done. (Curity.apimKmClient secret kept in credentials.json for a later enable.sh)"

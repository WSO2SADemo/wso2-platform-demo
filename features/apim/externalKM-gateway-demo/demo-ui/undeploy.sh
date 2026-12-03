#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/demo-ui/undeploy.sh [--keep-app] — removes the Curity demo UI (Deployment, Service, Ingress,
# ConfigMaps, Secret) and, unless --keep-app, the Dev Portal app CurityDemoUiApp (its Curity client is deleted by
# the connector) and credentials.json Curity.demoUiApp. The Curity scope added for the classic API stays.
set -euo pipefail
UI="$(cd "$(dirname "$0")" && pwd)"
source "$(cd "$UI/../../../curity/portal-login" && pwd)/lib.sh"
NS=sample-ui-apps; NAME=curity-demo-ui; APP=CurityDemoUiApp
kubectl -n "$NS" delete deploy,svc,ingress,configmap,secret -l feature=curity-demo-ui --ignore-not-found >/dev/null
kubectl -n "$NS" delete configmap "$NAME-site" "$NAME-nginx" --ignore-not-found >/dev/null
kubectl -n "$NS" delete secret "$NAME-creds" --ignore-not-found >/dev/null
ok "Kubernetes objects removed"
if [[ "${1:-}" != --keep-app ]]; then
  APP_ID=$(dj "$DEVP/applications?query=$APP" | jq -r --arg n "$APP" '.list[]?|select(.name==$n)|.applicationId' | head -1)
  [[ -n "$APP_ID" ]] && dj -o /dev/null -X DELETE "$DEVP/applications/$APP_ID" && ok "Dev Portal app $APP removed"
  T=$(mktemp); jq 'del(.Curity.demoUiApp)' "$CREDS" > "$T" && mv "$T" "$CREDS"
fi

#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/demo-ui/deploy.sh <usecase> — one-page Curity demo at https://curity-demo.demo.choreolabs.com
#
#   1. Phantom token on the classic gateway, on the pack's business API (descriptor demoUi.classicApi):
#      step 1 opaque token from Curity (Dev Portal app CurityDemoUiApp, keys by DCR), step 2 introspection at
#      Curity + the gateway JWKS, step 3 the API call, step 4 the backend's X-JWT-Assertion log (tail command).
#      Every step shows its curl command.
#   2. Platform gateway with Curity JWTs of platform-gw-demo-client: read vs write scope
#      (descriptor demoUi.platformRead / platformWrite).
#
# Needs: features/curity/apim-km enabled (key manager "Curity") and, for card 2, features/curity/portal-login enabled
# for the pack. Per-pack values: features/curity/portal-login/usecases/<usecase>.json -> demoUi. Idempotent.
# Static page + nginx:alpine from ConfigMaps (no image build). nginx adds the demo clients' credentials (Secret
# curity-demo-ui-creds), so the browser never holds a secret unless you paste your own Dev Portal keys.
set -euo pipefail
UI="$(cd "$(dirname "$0")" && pwd)"
source "$(cd "$UI/../../../curity/portal-login" && pwd)/lib.sh"
ID="${1:-}"; [[ -n "$ID" ]] || fail "Usage: deploy.sh <usecase>   (descriptors: $(ls "$HERE/usecases" | sed 's/.json//' | tr '\n' ' '))"
F=$(usecase_file "$ID")
NS=sample-ui-apps; NAME=curity-demo-ui; HOST=curity-demo.demo.choreolabs.com; APP=CurityDemoUiApp
PUBL="$APIM_URL/api/am/publisher/v4"; GW_BASE="https://aio.demo.choreolabs.com"
docker ps --format '{{.Names}}' | grep -qx curity || fail "Curity container 'curity' is not running"
[[ -n "$(apim_curity_km)" ]] || fail "APIM key manager 'Curity' not found: run features/curity/apim-km/enable.sh first"

CL_API=$(jq -r '.demoUi.classicApi // empty' "$F"); CL_SCOPE=$(jq -r '.demoUi.classicRequest.scope // empty' "$F")
[[ -n "$CL_API" ]] || fail "$F has no demoUi.classicApi"
CL_ID=$(dj "$PUBL/apis?query=name:$CL_API" | jq -r --arg n "$CL_API" '.list[]?|select(.name==$n)|.id' | head -1)
[[ -n "$CL_ID" ]] || fail "$CL_API is not in APIM (deploy the $ID use case first)"
BACKEND=$(jq -r '.demoUi.backendDeployment // empty' "$F")

echo "== Curity demo UI: $ID -> https://$HOST"

# ---- 1. Curity: the API's scope must exist in the token profile, or DCR with it fails (invalid_client_metadata)
if [[ -n "$CL_SCOPE" ]]; then
  if rget "$AS/scopes" | jq -e --arg s "$CL_SCOPE" '[..|objects|select(.id?==$s)]|length>0' >/dev/null; then
    ok "Curity scope $CL_SCOPE exists"
  else
    backup "pre-demo-ui-scope-$CL_SCOPE"
    rc PATCH "$PROF" "$(jq -nc --arg s "$CL_SCOPE" '{"base:profile":[{id:"token-service",type:"profile-oauth:oauth-service",
      settings:{"profile-oauth:authorization-server":{scopes:{scope:[{id:$s,description:"APIM classic API scope (features/apim/externalKM-gateway-demo/demo-ui)"}]}}}}]}')"
    ok "Curity scope $CL_SCOPE added"
  fi
fi

# ---- 2. Dev Portal app with Curity keys (DCR), subscribed to the business API
APP_ID=$(dj "$DEVP/applications?query=$APP" | jq -r --arg n "$APP" '.list[]?|select(.name==$n)|.applicationId' | head -1)
if [[ -z "$APP_ID" ]]; then
  APP_ID=$(dj -X POST "$DEVP/applications" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$APP\",\"throttlingPolicy\":\"Unlimited\",\"description\":\"Curity demo UI (features/apim/externalKM-gateway-demo/demo-ui)\",\"tokenType\":\"JWT\"}" | jq -r .applicationId)
  [[ -n "$APP_ID" && "$APP_ID" != null ]] || fail "Could not create Dev Portal app $APP"
fi
KEYS=$(dj "$DEVP/applications/$APP_ID/oauth-keys" | jq -c '[.list[]?|select(.keyManager=="Curity" and .keyType=="PRODUCTION")][0] // empty')
SAVED=$(jq -r '.Curity.demoUiApp.consumerKey // empty' "$CREDS")
if [[ -n "$KEYS" && "$(jq -r '.consumerKey // empty' <<<"$KEYS")" != "$SAVED" ]]; then
  # a failed Generate Keys leaves an empty mapping; keys whose secret we don't hold are useless (Curity hashes it)
  dj -o /dev/null -X POST "$DEVP/applications/$APP_ID/oauth-keys/$(jq -r .keyMappingId <<<"$KEYS")/clean-up" || true
  warn "Cleaned up Curity keys of $APP without a saved secret"; KEYS=""
fi
if [[ -z "$KEYS" ]]; then
  ADD=$(jq -nc --arg s "$CL_SCOPE" '{token_endpoint_auth_method:"client_secret_basic"} + (if $s != "" then {scope:$s} else {} end)')
  R=$(dj -X POST "$DEVP/applications/$APP_ID/generate-keys" -H 'Content-Type: application/json' -d "$(jq -nc --argjson a "$ADD" '{
    keyType:"PRODUCTION", keyManager:"Curity", grantTypesToBeSupported:["client_credentials"], callbackUrl:"",
    scopes:["default"], validityTime:3600, additionalProperties:$a}')")
  [[ -n "$(jq -r '.consumerKey // empty' <<<"$R")" ]] || fail "Generate Keys (Curity DCR) failed: $(head -c 300 <<<"$R")"
  T=$(mktemp); jq --argjson k "$R" --arg a "$APP_ID" '.Curity.demoUiApp={appId:$a, consumerKey:$k.consumerKey, consumerSecret:$k.consumerSecret}' "$CREDS" > "$T" && mv "$T" "$CREDS"
  ok "Generate Keys via Curity DCR: $(jq -r .consumerKey <<<"$R") (secret saved in credentials.json Curity.demoUiApp)"
else
  ok "$APP already has Curity keys $SAVED"
fi
dj "$DEVP/subscriptions?applicationId=$APP_ID" | jq -e --arg a "$CL_ID" '.list[]?|select(.apiId==$a)' >/dev/null || {
  dj -o /dev/null -X POST "$DEVP/subscriptions" -H 'Content-Type: application/json' \
    -d "{\"applicationId\":\"$APP_ID\",\"apiId\":\"$CL_ID\",\"throttlingPolicy\":\"Unlimited\"}"; ok "Subscribed $APP to $CL_API"; }

# ---- 3. Kubernetes: creds Secret, site + nginx ConfigMaps, Deployment, Service, Ingress
basic() { printf '%s:%s' "$1" "$2" | base64 | tr -d '\n'; }
hdr() { echo "proxy_set_header Authorization \"Basic $(basic "$1" "$2")\";"; }
APP_CK=$(jq -r .Curity.demoUiApp.consumerKey "$CREDS")
KM_CK=$(jq -r .Curity.apimKmClient.clientId "$CREDS")
kubectl -n "$NS" create secret generic "$NAME-creds" \
  --from-literal=app.conf="$(hdr "$APP_CK" "$(jq -r .Curity.demoUiApp.consumerSecret "$CREDS")")" \
  --from-literal=jwt.conf="$(hdr platform-gw-demo-client "$(jq -r .Curity.platformGwDemoClient.clientSecret "$CREDS")")" \
  --from-literal=km.conf="$(hdr "$KM_CK" "$(jq -r .Curity.apimKmClient.clientSecret "$CREDS")")" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NS" label secret "$NAME-creds" feature=curity-demo-ui --overwrite >/dev/null

CONF=$(mktemp -d); trap 'rm -rf "$CONF"' EXIT
LOGCMD="kubectl -n ballerina logs -f --tail=0 deploy/${BACKEND:-<backend-deployment>} | grep --line-buffered X-JWT-Assertion"
jq --arg u "$ID" --arg c "$CURITY_BASE" --arg gw "$GW_BASE" --arg ck "$APP_CK" --arg km "$KM_CK" --arg log "$LOGCMD" '{
  usecase: $u,
  curity: {tokenEndpoint: ($c+"/oauth/v2/oauth-token"), introspectionEndpoint: ($c+"/oauth/v2/oauth-introspect"),
           jwks: ($c+"/oauth/v2/oauth-anonymous/jwks"), introspectClient: $km,
           introspectSecretHint: "jq -r .Curity.apimKmClient.clientSecret credentials.json"},
  app: {clientId: $ck, secretHint: "jq -r .Curity.demoUiApp.consumerSecret credentials.json"},
  gateway: {base: $gw, jwks: ($gw+"/jwks")},
  api: .demoUi.classicRequest,
  backendLog: $log,
  setClaim: "features/curity/apim-km/set-claim.sh gold     # or: Curity admin UI > System > Procedures > apim-km-client-credentials",
  validation: (.demoUi.validation // []),
  platformRead: .demoUi.platformRead, platformWrite: .demoUi.platformWrite}' "$F" > "$CONF/config.json"
kubectl -n "$NS" create configmap "$NAME-site" --from-file="$UI/site/index.html" --from-file="$CONF/config.json" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NS" create configmap "$NAME-nginx" --from-file=default.conf="$UI/nginx.conf" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NS" label configmap "$NAME-site" "$NAME-nginx" feature=curity-demo-ui --overwrite >/dev/null

kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $NAME, labels: {feature: curity-demo-ui}}
spec:
  replicas: 1
  selector: {matchLabels: {app: $NAME}}
  template:
    metadata: {labels: {app: $NAME, feature: curity-demo-ui}}
    spec:
      containers:
        - name: nginx
          image: nginx:alpine
          imagePullPolicy: IfNotPresent
          ports: [{containerPort: 80}]
          resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}
          volumeMounts:
            - {name: site, mountPath: /usr/share/nginx/html}
            - {name: conf, mountPath: /etc/nginx/conf.d}
            - {name: creds, mountPath: /etc/nginx/creds, readOnly: true}
      volumes:
        - {name: site, configMap: {name: $NAME-site}}
        - {name: conf, configMap: {name: $NAME-nginx}}
        - {name: creds, secret: {secretName: $NAME-creds}}
---
apiVersion: v1
kind: Service
metadata: {name: $NAME, labels: {feature: curity-demo-ui}}
spec: {selector: {app: $NAME}, ports: [{port: 80, targetPort: 80}]}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: $NAME-ingress, labels: {feature: curity-demo-ui}}
spec:
  ingressClassName: nginx
  tls: [{hosts: [$HOST], secretName: sample-ui-apps-tls}]
  rules:
    - host: $HOST
      http: {paths: [{path: /, pathType: Prefix, backend: {service: {name: $NAME, port: {number: 80}}}}]}
EOF
kubectl -n "$NS" rollout restart deploy/"$NAME" >/dev/null
kubectl -n "$NS" rollout status deploy/"$NAME" --timeout=120s >/dev/null
ok "Deployed $NAME in $NS"

# ---- 4. Smoke check through the ingress (no /etc/hosts needed for this)
U="https://$HOST"; RES=(--resolve "$HOST:443:127.0.0.1"); API_PATH=$(jq -r .demoUi.classicRequest.path "$F")
sleep 2
[[ "$(curl -sk "${RES[@]}" -o /dev/null -w '%{http_code}' "$U/")" == 200 ]] && ok "Page served" || warn "Page not served yet"
TOK=$(curl -sk "${RES[@]}" -d grant_type=client_credentials ${CL_SCOPE:+-d scope=$CL_SCOPE} "$U/api/token/app" | jq -r '.access_token // empty')
[[ "$TOK" == _* ]] && ok "Step 1: opaque token for $APP" || warn "Step 1: no opaque token through the proxy"
[[ "$(curl -sk "${RES[@]}" -d "token=$TOK" "$U/api/introspect" | jq -r .active)" == true ]] && ok "Step 2: introspection active" || warn "Step 2: introspection not active"
[[ "$(curl -sk "${RES[@]}" "$U/api/jwks/gateway" | jq -r '.keys|length' 2>/dev/null)" -ge 1 ]] 2>/dev/null && ok "Step 2: gateway JWKS" || warn "Step 2: gateway JWKS not reachable at $GW_BASE/jwks"
CODE=$(curl -sk "${RES[@]}" -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOK" "$U/api/classic$API_PATH")
[[ "$CODE" == 200 ]] && ok "Step 3: $CL_API -> 200" || warn "Step 3: $CL_API -> $CODE (a new subscription can take a few seconds)"

grep -q "$HOST" /etc/hosts && ok "/etc/hosts has $HOST" || warn "Add to /etc/hosts:  127.0.0.1  $HOST   (sudo), then open $U"
echo "Open: $U"
echo "Step 4 (backend log): $LOGCMD"

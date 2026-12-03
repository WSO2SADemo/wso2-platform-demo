#!/bin/bash
set -e
# ========================================
# Public HTTPS URL for WSO2 IS 7.4.0 (is740) via an in-cluster ngrok agent.
#
# Why: the phone wallet (Heidi) must reach IS for OID4VCI / OpenID4VP, and
# is740.demo.choreolabs.com only exists on this Mac. The agent runs next to IS in ns iam,
# so the tunnel starts/stops with the cluster (survives colima restarts).
#
#   https://<ngrok.domain>  ->  ngrok edge  ->  pod ngrok-is740 (ns iam)
#                           ->  https://wso2is740-identity-server.iam.svc.cluster.local:9443
#
# Reads credentials.json -> ngrok.{authtoken,domain} (free static dev domain).
# Making IS *use* that hostname is a separate step (docs/README_verifiable_credentials.md, Step 3).
#
# Idempotent — safe to re-run.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
NAMESPACE="iam"
NAME="ngrok-is740"
UPSTREAM="https://wso2is740-identity-server.${NAMESPACE}.svc.cluster.local:9443"

AUTHTOKEN=$(jq -r '.ngrok.authtoken // empty' "$CREDENTIALS_FILE")
DOMAIN=$(jq -r '.ngrok.domain // empty' "$CREDENTIALS_FILE")
DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN%/}"
[[ -n "$AUTHTOKEN" && -n "$DOMAIN" ]] || { echo "ERROR: set credentials.json ngrok.authtoken and ngrok.domain"; exit 1; }

echo "================================================"
echo "  ngrok tunnel for is740: https://$DOMAIN"
echo "================================================"

echo "--- Secret $NAME (authtoken) ---"
kubectl -n "$NAMESPACE" create secret generic "$NAME" \
  --from-literal=NGROK_AUTHTOKEN="$AUTHTOKEN" --dry-run=client -o yaml | kubectl apply -f -

echo "--- Deployment $NAME ---"
EXISTED=$(kubectl -n "$NAMESPACE" get deployment "$NAME" -o name 2>/dev/null || true)
kubectl apply -n "$NAMESPACE" -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: $NAME
  labels: {app: $NAME}
spec:
  replicas: 1
  # A free ngrok domain can only be online once: never run two agents side by side.
  strategy: {type: Recreate}
  selector:
    matchLabels: {app: $NAME}
  template:
    metadata:
      labels: {app: $NAME}
    spec:
      containers:
      - name: ngrok
        image: ngrok/ngrok:latest
        args: ["http", "$UPSTREAM", "--url=https://$DOMAIN", "--log=stdout", "--log-format=logfmt"]
        envFrom:
        - secretRef: {name: $NAME}
        resources:
          requests: {cpu: 20m, memory: 32Mi}
          limits: {memory: 128Mi}
EOF
# re-run = reconnect with the current token/domain; first run needs no restart
[[ -n "$EXISTED" ]] && kubectl -n "$NAMESPACE" rollout restart deployment/"$NAME" >/dev/null
# first run pulls ngrok/ngrok (slow on colima)
kubectl -n "$NAMESPACE" rollout status deployment/"$NAME" --timeout=600s

echo "--- Waiting for the tunnel to come online ---"
for i in $(seq 1 20); do
  if kubectl -n "$NAMESPACE" logs deploy/"$NAME" 2>/dev/null | grep -q 'msg="started tunnel"'; then break; fi
  sleep 3
done
kubectl -n "$NAMESPACE" logs deploy/"$NAME" | grep -E 'started tunnel|ERR|err=' | tail -3 || true

echo "--- Public check: https://$DOMAIN/oid4vci/.well-known/openid-credential-issuer ---"
CODE=$(curl -s -o /tmp/ngrok-is740-check.json -w '%{http_code}' -H 'ngrok-skip-browser-warning: 1' \
  "https://$DOMAIN/oid4vci/.well-known/openid-credential-issuer" || true)
echo "HTTP $CODE"
jq -c '{credential_issuer, credential_endpoint}' /tmp/ngrok-is740-check.json 2>/dev/null || head -c 300 /tmp/ngrok-is740-check.json
rm -f /tmp/ngrok-is740-check.json
echo ""
echo "Done. Until IS's hostname is switched (Step 3) the metadata above still says is740.demo.choreolabs.com — expected."

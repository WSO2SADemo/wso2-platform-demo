#!/bin/bash
set -e

# ========================================
# STEP 5.1: Deploy / Upgrade Platform Gateway
# Run AFTER AIO is up (03-deploy-apim-aio.sh)
# Re-running this script upgrades an existing deployment.
# Docs: https://apim.docs.wso2.com/en/4.7.0/api-gateway/platform-gateway/setting-up/
# Chart: oci://ghcr.io/wso2/api-platform/helm-charts/gateway (pulled live, no local vendoring)
# ========================================

# Ensure Homebrew binaries are in PATH (helm on Apple Silicon)
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

# Own dedicated Moesif key for the APIM platform gateway — see
# credentials.json's "APIPlatformMoesif" block (separate from "AIMoesif",
# which 13-deploy-ai-gateway.sh uses for the AI Gateway).
read_moesif_cred() {
  [[ -f "$CREDENTIALS_FILE" ]] || { echo ""; return; }
  python3 -c "
import json
with open('$CREDENTIALS_FILE') as f:
    d = json.load(f)
print(d.get('APIPlatformMoesif', {}).get('key', ''))
"
}
DEFAULT_MOESIF_KEY=$(read_moesif_cred)

# Registration token is one-time-shown in the Admin Portal, so store it in
# credentials.json's "platformGateway.registrationToken" once obtained and
# reuse it on subsequent re-runs (upgrades) instead of going back to the UI.
read_gw_token_cred() {
  [[ -f "$CREDENTIALS_FILE" ]] || { echo ""; return; }
  python3 -c "
import json
with open('$CREDENTIALS_FILE') as f:
    d = json.load(f)
print(d.get('platformGateway', {}).get('registrationToken', ''))
"
}
DEFAULT_GW_TOKEN=$(read_gw_token_cred)

CHART_REF="oci://ghcr.io/wso2/api-platform/helm-charts/gateway"
CHART_VERSION="1.2.2"
# platform-gw-min.yaml carries __IS740_HOST__ placeholders; render them from credentials.json.
source "$ROOT_DIR/scripts/lib/render-values.sh"
VALUES_FILE=$(render_values "$SCRIPT_DIR/platform-gw-min.yaml" "$CREDENTIALS_FILE")
NAMESPACE="selfhosted-gw"
ENCRYPTION_SECRET="platform-gw-encryption-keys"
CERT_MANAGER_VERSION="v1.19.1"
# Gateway runtime service FQDN (derived from fullnameOverride="apim-selfhosted-gw" in platform-gw-min.yaml):
#   apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local:8443
# Use this as the URL when registering the gateway in APIM.

echo "================================================"
echo "5.1. Deploy / Upgrade Platform Gateway (chart $CHART_VERSION)"
echo "================================================"
echo ""

# ── Prompt for gateway registration token ────────────────────────────────────
echo "A gateway registration token is required."
echo "In APIM: Admin Portal > Gateways > Add WSO2 Gateways > Platform Gateway, then copy the token."
echo ""
if [ -n "$DEFAULT_GW_TOKEN" ]; then
  read -r -s -p "Enter gateway registration token [from credentials.json, Enter to reuse]: " GW_TOKEN
  echo ""
  GW_TOKEN="${GW_TOKEN:-$DEFAULT_GW_TOKEN}"
else
  read -r -s -p "Enter gateway registration token: " GW_TOKEN
  echo ""
fi
if [ -z "$GW_TOKEN" ]; then
  echo "ERROR: Gateway token is required. Aborting."
  exit 1
fi

# ── Prompt for Moesif application key ────────────────────────────────────────
echo ""
echo "Moesif application key for analytics (leave blank to skip analytics)."
if [ -n "$DEFAULT_MOESIF_KEY" ]; then
  read -r -s -p "Enter Moesif key [from credentials.json, Enter to reuse]: " MOESIF_KEY
  echo ""
  MOESIF_KEY="${MOESIF_KEY:-$DEFAULT_MOESIF_KEY}"
else
  read -r -s -p "Enter Moesif key [Enter to skip]: " MOESIF_KEY
  echo ""
fi

# ── Show configuration summary and confirm ───────────────────────────────────
TOKEN_PREVIEW="${GW_TOKEN:0:8}...${GW_TOKEN: -4}"
echo ""
echo "================================================"
echo "Gateway configuration:"
echo "  CHART                       = $CHART_REF:$CHART_VERSION"
echo "  GATEWAY_CONTROLPLANE_HOST   = aio.demo.choreolabs.com"
echo "  GATEWAY_CONTROLPLANE_ON_PREM = true"
echo "  GATEWAY_REGISTRATION_TOKEN  = $TOKEN_PREVIEW"
echo "  ENCRYPTION_KEY_SECRET       = $ENCRYPTION_SECRET (created once, reused on upgrade)"
if [ -n "$MOESIF_KEY" ]; then
  MOESIF_PREVIEW="${MOESIF_KEY:0:8}...${MOESIF_KEY: -4}"
  echo "  MOESIF_KEY                  = $MOESIF_PREVIEW"
else
  echo "  MOESIF_KEY                  = (skipped)"
fi
echo "================================================"
echo ""
read -r -p "Proceed with deployment? [y/N]: " CONFIRMED
case "$CONFIRMED" in
  [yY][eE][sS]|[yY]) ;;
  *)
    echo "Aborted."
    exit 1
    ;;
esac

# ── cert-manager: ensure controller is running ───────────────────────────────
echo "Checking cert-manager..."
if kubectl get deployment cert-manager -n cert-manager &>/dev/null; then
  echo "cert-manager already installed, skipping."
else
  echo "Installing cert-manager $CERT_MANAGER_VERSION via Helm OCI chart..."
  helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
    --version "$CERT_MANAGER_VERSION" \
    --namespace cert-manager \
    --create-namespace \
    --set crds.enabled=true \
    --wait --timeout=180s
  echo "cert-manager installed."
fi

# Wait for the cert-manager webhook before helm install/upgrade.
# If the webhook isn't ready, Certificate/Issuer resources get rejected silently.
echo "Waiting for cert-manager webhook to be ready..."
kubectl wait --for=condition=Available deployment/cert-manager-webhook -n cert-manager --timeout=120s

# ── Deploy / upgrade platform gateway ────────────────────────────────────────
echo ""
echo "Creating namespace $NAMESPACE..."
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

# Store registration token in a K8s secret so it can be injected as GATEWAY_REGISTRATION_TOKEN
echo "Creating platform-gw-secrets..."
kubectl create secret generic platform-gw-secrets \
  --from-literal=token="${GW_TOKEN}" \
  -n "$NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

# AES-256 at-rest encryption key (chart 1.2.x+ is fail-closed without this).
# Generated ONCE — re-running this script must not rotate an existing key,
# or anything already encrypted with it becomes unreadable.
if kubectl get secret "$ENCRYPTION_SECRET" -n "$NAMESPACE" &>/dev/null; then
  echo "Encryption key secret $ENCRYPTION_SECRET already exists, leaving it untouched."
else
  echo "Generating AES-256 at-rest encryption key ($ENCRYPTION_SECRET)..."
  KEY_FILE="$(mktemp)"
  openssl rand 32 > "$KEY_FILE"
  kubectl create secret generic "$ENCRYPTION_SECRET" \
    --from-file=default-aesgcm256-v1.bin="$KEY_FILE" \
    -n "$NAMESPACE"
  rm -f "$KEY_FILE"
fi

# Stable TLS cert for gateway-runtime's own client-facing listener (8443) —
# see platform-gw-min.yaml's router.downstream_tls comment for why this is
# needed at all (chart's own bundled default cert has no SAN override and,
# confirmed live, silently regenerates on its own even without a pod
# restart). References the cert-manager Issuer the chart itself creates
# (gateway.controller.tls.certManager.createIssuer: true) — on a genuinely
# fresh cluster that Issuer doesn't exist until the helm upgrade below
# creates it, so skip gracefully here and let the fully idempotent next
# re-run of this script pick it up.
#
# If the browser-trusted mkcert wildcard cert from step 15
# (15-setup-trusted-ingress-tls.sh) exists, use THAT instead. Applying the
# self-signed Certificate would overwrite step 15's cert in the same secret and
# every UI fetch() to platform.gw.demo.choreolabs.com:8443 would then fail with
# ERR_CERT_AUTHORITY_INVALID (hit 2026-11-18).
RUNTIME_TLS_SECRET="apim-selfhosted-gw-runtime-tls"
MKCERT_CRT="$ROOT_DIR/generic_keystores_secrets/ingress-tls/wso2-wildcard.crt"
MKCERT_KEY="$ROOT_DIR/generic_keystores_secrets/ingress-tls/wso2-wildcard.key"
RUNTIME_TLS_CHANGED=0   # mkcert cert newly written while gateway pods were already running
if [[ -f "$MKCERT_CRT" && -f "$MKCERT_KEY" ]]; then
  CURRENT_CRT=$(kubectl -n "$NAMESPACE" get secret "$RUNTIME_TLS_SECRET" -o jsonpath='{.data.tls\.crt}' 2>/dev/null | base64 -d 2>/dev/null || true)
  if [[ "$CURRENT_CRT" == "$(cat "$MKCERT_CRT")" ]] && ! kubectl -n "$NAMESPACE" get certificate "$RUNTIME_TLS_SECRET" &>/dev/null; then
    echo "$RUNTIME_TLS_SECRET already serves the mkcert wildcard cert — leaving it untouched."
  else
    echo "Writing the mkcert wildcard cert into $RUNTIME_TLS_SECRET (instead of the self-signed Certificate)..."
    # Delete the cert-manager Certificate first, otherwise cert-manager re-issues over the secret.
    kubectl -n "$NAMESPACE" delete certificate "$RUNTIME_TLS_SECRET" --ignore-not-found >/dev/null
    CA_ARGS=()
    MKCERT_CA="$(command -v mkcert >/dev/null && mkcert -CAROOT 2>/dev/null)/rootCA.pem"
    [[ -f "$MKCERT_CA" ]] && CA_ARGS=(--from-file=ca.crt="$MKCERT_CA")
    SECRET_JSON=$(kubectl -n "$NAMESPACE" create secret generic "$RUNTIME_TLS_SECRET" --type=kubernetes.io/tls \
      --from-file=tls.crt="$MKCERT_CRT" --from-file=tls.key="$MKCERT_KEY" ${CA_ARGS[@]+"${CA_ARGS[@]}"} \
      --dry-run=client -o json)
    # replace (not apply) so stale cert-manager annotations are dropped
    if kubectl -n "$NAMESPACE" get secret "$RUNTIME_TLS_SECRET" &>/dev/null; then
      echo "$SECRET_JSON" | kubectl replace -f - >/dev/null
    else
      echo "$SECRET_JSON" | kubectl create -f - >/dev/null
    fi
    kubectl -n "$NAMESPACE" get deploy apim-selfhosted-gw-gateway-runtime &>/dev/null && RUNTIME_TLS_CHANGED=1
  fi
elif kubectl get issuer apim-selfhosted-gw-selfsigned-issuer -n "$NAMESPACE" &>/dev/null; then
  kubectl apply -f "$SCRIPT_DIR/platform-gw-runtime-cert.yaml"
  kubectl wait --for=condition=Ready certificate/apim-selfhosted-gw-runtime-tls -n "$NAMESPACE" --timeout=60s
else
  echo "NOTE: apim-selfhosted-gw-selfsigned-issuer not found yet (first-ever run) —"
  echo "skipping the gateway-runtime TLS cert this pass. Re-run this script once"
  echo "the helm upgrade below completes to pick it up."
fi

echo "Deploying platform-gw helm chart (upgrade --install)..."
# platform-gw-min.yaml deploys the custom images (stock 1.2.1 + opa-policy); they only exist
# locally, so build them first (skips when already present).
"$SCRIPT_DIR/05.2-build-custom-platform-gateway-image.sh"

helm upgrade --install platform-gw "$CHART_REF" \
  --version "$CHART_VERSION" \
  -n "$NAMESPACE" \
  -f "$VALUES_FILE" \
  --set "gateway.controller.controlPlane.token.value=${GW_TOKEN}" \
  --set "gateway.gatewayRuntime.deployment.env.moesifKey=${MOESIF_KEY}" \
  --wait --timeout=300s

if [[ "$RUNTIME_TLS_CHANGED" == 1 ]]; then
  # Both pods mount the secret and read it only at startup. Scale the controller
  # 0 -> 1 (two overlapping pods make APIM drop the gateway registration),
  # then repair the cluster_not_found that every cold start causes.
  echo "Restarting Platform Gateway pods to pick up the new TLS cert..."
  kubectl -n "$NAMESPACE" scale deploy/apim-selfhosted-gw-controller --replicas=0
  kubectl -n "$NAMESPACE" wait --for=delete pod -l app.kubernetes.io/component=controller --timeout=120s 2>/dev/null || true
  kubectl -n "$NAMESPACE" scale deploy/apim-selfhosted-gw-controller --replicas=1
  kubectl -n "$NAMESPACE" rollout status deploy/apim-selfhosted-gw-controller --timeout=300s
  kubectl -n "$NAMESPACE" rollout restart deploy/apim-selfhosted-gw-gateway-runtime
  kubectl -n "$NAMESPACE" rollout status deploy/apim-selfhosted-gw-gateway-runtime --timeout=300s
  "$SCRIPT_DIR/fix-platform-gw-after-restart.sh" || echo "WARN: the restart fix failed — redeploy the active use case's Platform Gateway APIs (manifest platformGateway.redeployStep)"
fi

echo ""
# In-cluster DNS: point platform.gw.demo.choreolabs.com at this gateway's (possibly new) Service ClusterIP.
source "$(cd "$(dirname "$0")/.." && pwd)/lib/coredns-host.sh"
coredns_map_host platform.gw.demo.choreolabs.com "$NAMESPACE" apim-selfhosted-gw-gateway-runtime
echo "Platform gateway deployed/upgraded."
echo "  Pods:     kubectl get pods -n $NAMESPACE"
echo "  Services: kubectl get svc -n $NAMESPACE"
echo ""
echo "Gateway URL for APIM self-hosted gateway registration:"
echo "  https://apim-selfhosted-gw-gateway-runtime.${NAMESPACE}.svc.cluster.local:8443"
echo ""
echo "External LoadBalancer IP (for client access from outside cluster):"
echo "  kubectl get svc apim-selfhosted-gw-gateway-runtime -n $NAMESPACE"

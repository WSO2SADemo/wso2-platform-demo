#!/bin/bash
set -e

# ========================================
# STEP 0: Install Routing Controllers
#   - NGINX Ingress  → management console (aio.demo.choreolabs.com)
#   - Envoy Gateway  → API traffic (gw.demo.choreolabs.com, websocket, websub)
# Run ONCE on a fresh cluster, before step 01.
# Safe to re-run — uses helm upgrade --install.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

# ── Detect cluster type ───────────────────────────────────────────────────────
echo "================================================"
echo "0. Installing Routing Controllers"
echo "================================================"
echo ""
echo "Cluster type:"
echo "  1) Local  (Rancher Desktop / Minikube / kind)"
echo "  2) Managed (AKS / GKE / EKS — needs externalTrafficPolicy=Local)"
read -r -p "Select [1/2]: " CLUSTER_TYPE

case "$CLUSTER_TYPE" in
  2)
    NGINX_EXTRA="--set controller.service.externalTrafficPolicy=Local"
    echo "Using managed-cluster flags."
    ;;
  *)
    NGINX_EXTRA=""
    echo "Using local-cluster flags."
    ;;
esac

# ── NGINX Ingress Controller ──────────────────────────────────────────────────
echo ""
echo "--- Installing NGINX Ingress Controller ---"
if ! helm repo list 2>/dev/null | grep -q "^ingress-nginx"; then
  helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
fi
helm repo update ingress-nginx

# shellcheck disable=SC2086
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx \
  --create-namespace \
  --set controller.progressDeadlineSeconds=600 \
  $NGINX_EXTRA

echo "Waiting for NGINX controller to be ready..."
kubectl rollout status deployment ingress-nginx-controller \
  -n ingress-nginx --timeout=180s

NGINX_IP=$(kubectl get svc ingress-nginx-controller -n ingress-nginx \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}{.status.loadBalancer.ingress[0].hostname}')
echo ""
echo "NGINX LoadBalancer IP: ${NGINX_IP}"

# ── Envoy Gateway ─────────────────────────────────────────────────────────────
echo ""
echo "--- Installing Envoy Gateway ---"
if ! helm repo list 2>/dev/null | grep -q "^envoy-gateway"; then
  helm repo add envoy-gateway oci://docker.io/envoyproxy/gateway-helm --pass-credentials 2>/dev/null || true
fi

helm upgrade --install eg oci://docker.io/envoyproxy/gateway-helm \
  --version v1.3.0 \
  --namespace envoy-gateway-system \
  --create-namespace

echo "Waiting for Envoy Gateway controller to be ready..."
kubectl rollout status deployment envoy-gateway \
  -n envoy-gateway-system --timeout=180s

# ── Create Gateway resource for APIM ─────────────────────────────────────────
echo ""
echo "--- Creating wso2-gateway Gateway resource in apim-aio namespace ---"
kubectl create namespace apim-aio 2>/dev/null || true

kubectl apply -f - <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: wso2-gateway
  namespace: apim-aio
spec:
  gatewayClassName: eg
  listeners:
  - name: https
    protocol: HTTPS
    port: 443
    tls:
      mode: Passthrough
    allowedRoutes:
      namespaces:
        from: Same
EOF

echo "Waiting for Gateway to be programmed..."
kubectl wait gateway/wso2-gateway -n apim-aio \
  --for=condition=Programmed --timeout=120s 2>/dev/null || \
  echo "Gateway not yet programmed — it will become ready once APIM is deployed."

EG_IP=$(kubectl get svc -n envoy-gateway-system \
  -l "gateway.envoyproxy.io/owning-gateway-name=wso2-gateway" \
  -o jsonpath='{.items[0].status.loadBalancer.ingress[0].ip}{.items[0].status.loadBalancer.ingress[0].hostname}' 2>/dev/null || echo "pending")

echo ""
echo "================================================"
echo "Routing controllers ready."
echo ""
echo "NGINX IP (for aio.demo.choreolabs.com):      ${NGINX_IP}"
echo "Envoy Gateway IP (for gw.demo.choreolabs.com etc): ${EG_IP:-pending}"
echo ""
echo "Add both IPs to scripts/deployment/coredns-custom.yaml:"
echo "  aio.demo.choreolabs.com        → NGINX IP"
echo "  gw.demo.choreolabs.com        → Envoy Gateway IP"
echo "  websocket.demo.choreolabs.com → Envoy Gateway IP"
echo "  websub.demo.choreolabs.com    → Envoy Gateway IP"
echo "================================================"

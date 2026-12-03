#!/bin/bash
set -e

# ========================================
# STEP 3: Deploy APIM All-in-One
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

CERT_MANAGER_VERSION="v1.19.1"

echo "================================================"
echo "3. Deploying APIM All-in-One"
echo "================================================"

kubectl create namespace apim-aio 2>/dev/null || true

# Moesif analytics key: credentials.json APIMAIOMoesif.key -> Secret apim-moesif-secret, injected as
# env APIM_MOESIF_KEY (aio-min.yaml wso2.deployment.secretEnvs) and read by deployment.toml as
# $env{APIM_MOESIF_KEY}. The pod won't start without this Secret, so create it even if empty.
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
MOESIF_KEY=$(jq -r '.APIMAIOMoesif.key // empty' "$CREDENTIALS_FILE" 2>/dev/null || true)
[[ -n "$MOESIF_KEY" ]] || echo "WARNING: credentials.json APIMAIOMoesif.key is empty; Moesif analytics will not receive events."
kubectl create secret generic apim-moesif-secret -n apim-aio \
  --from-literal=moesifKey="$MOESIF_KEY" --dry-run=client -o yaml | kubectl apply -f -

# Uninstall existing release if any
helm uninstall aio -n apim-aio 2>/dev/null || true

# Install AIO
helm install aio "$ROOT_DIR/k8_deployments/am-all-in-one" \
  -n apim-aio \
  -f "$ROOT_DIR/k8_deployments/am-all-in-one/aio-min.yaml"

echo ""
echo "Waiting for AIO pod to be ready..."
kubectl rollout status deployment -n apim-aio --timeout=300s || {
  echo "AIO not ready yet. Check with: kubectl get pods -n apim-aio"
  echo "Logs: kubectl logs -f -l app=wso2am-all-in-one -n apim-aio"
}

echo ""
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
fi
echo "Waiting for cert-manager webhook to be ready..."
kubectl wait --for=condition=Available deployment/cert-manager-webhook -n cert-manager --timeout=120s

echo ""
echo "Creating self-signed cert-manager Issuer + Certificate for aio.demo.choreolabs.com..."
# The ingress below references secretName: aio-wso2am-all-in-one-am-tls-secret
# but nothing ever created it before this — nginx silently falls back to its
# own generic default cert (CN=Kubernetes Ingress Controller Fake
# Certificate, SAN=ingress.local, not even claiming to be aio.demo.choreolabs.com) when
# a referenced TLS secret is missing, which is invisible until a browser
# actually complains (ERR_CERT_AUTHORITY_INVALID). Hit this for real via the
# insurance use case's portals. Same self-signed Issuer+Certificate pattern
# already used for aiworkspace.demo.choreolabs.com/apiportal.demo.choreolabs.com (see
# 12-deploy-ai-workspace.sh/14-deploy-api-portal.sh) — apim-aio was just the
# one namespace that never got it wired up.
kubectl apply -n apim-aio -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: selfsigned-issuer
  namespace: apim-aio
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: aio-ingress-cert
  namespace: apim-aio
spec:
  secretName: aio-wso2am-all-in-one-am-tls-secret
  commonName: aio.demo.choreolabs.com   # keytool (04) rejects a cert with an empty Subject
  dnsNames:
    - aio.demo.choreolabs.com
  issuerRef:
    name: selfsigned-issuer
    kind: Issuer
EOF
kubectl wait --for=condition=Ready certificate/aio-ingress-cert -n apim-aio --timeout=60s

echo ""
echo "Applying AIO ingress (management → 9443, gateway API traffic → 8243)..."
# Single ingress for aio.demo.choreolabs.com:
#   - Management paths (portals, oauth2, REST APIs) → 9443
#   - Everything else (API invocations) → 8243
# Nginx evaluates more-specific Prefix paths before the catch-all /.
kubectl apply -n apim-aio -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: aio-ingress
  namespace: apim-aio
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
    nginx.ingress.kubernetes.io/affinity: "cookie"
    nginx.ingress.kubernetes.io/session-cookie-name: "route"
    nginx.ingress.kubernetes.io/session-cookie-hash: "sha1"
    # nginx default is 1m; Publisher's validate-openapi for the OpenAI 2.0.0
    # LLM provider spec (~1MB+) otherwise fails with 413 Content Too Large.
    nginx.ingress.kubernetes.io/proxy-body-size: "10m"
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - aio.demo.choreolabs.com
      secretName: aio-wso2am-all-in-one-am-tls-secret
  rules:
    - host: aio.demo.choreolabs.com
      http:
        paths:
          # Needed for apictl login's DCR step (POST /client-registration/v0.17/register).
          # Without this, the request falls through to the catch-all "/" rule below
          # (port 8243, the gateway), which 404s — hit this for real trying to log
          # apictl into aio.demo.choreolabs.com for the first time.
          - path: /client-registration
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /publisher
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /devportal
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /admin
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /carbon
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /oauth2
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /api/am
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /services
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /keymanager-operations
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /authenticationendpoint
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /accountrecoveryendpoint
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /commonauth
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /oidc
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /logincontext
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /internal
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 9443
          - path: /
            pathType: Prefix
            backend:
              service:
                name: aio-wso2am-all-in-one-am-service
                port:
                  number: 8243
EOF

echo ""
echo "AIO deployed. Verify: kubectl get pods -n apim-aio"
echo "Ingress: kubectl get ingress -n apim-aio"

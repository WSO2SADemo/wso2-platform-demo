#!/bin/bash
set -euo pipefail

# ========================================
# STEP 13.2: Browser-facing HTTPS + CORS for the AI Gateway (https://ai.gw.demo.choreolabs.com, port 443)
#
# Why: the API Portal's MCP Playground ("Connect" on an MCP server) runs in the browser and calls the
# MCP proxy directly. The gateway's own listener (ai.gw.demo.choreolabs.com:18443) fails that call on
# two counts:
#   1. Its cert is self-signed with SAN = ai-gw-gateway-runtime.ai-gw.svc.cluster.local only
#      -> net::ERR_CERT_AUTHORITY_INVALID. It can't simply be swapped: the agents/relay pin it
#      (alias 'ai-gw-cert' in generic_keystores_secrets/integration/truststore.p12).
#   2. MCP proxies only get GET/POST/DELETE routes (+ .well-known), no OPTIONS, so every CORS
#      preflight is a bare 404 (LLM proxies: 401), and a proxy definition can't add one.
# So this puts an nginx Ingress in front of the SAME gateway-runtime Service: nginx answers the
# preflight itself (enable-cors) and adds CORS headers to every response (401s included), and the
# Ingress serves a cert the browser trusts once Phase O (15-setup-trusted-ingress-tls.sh) swaps
# ai-gw-ingress-tls for the mkcert wildcard (*.gw.demo.choreolabs.com). Until then it is a
# cert-manager self-signed cert, like every other ingress here.
#
# Browser-only: in-cluster, CoreDNS maps ai.gw.demo.choreolabs.com to the gateway Service
# (13-deploy-ai-gateway.sh), which has no port 443. In-cluster clients keep using :18443.
#
# Called by 13-deploy-ai-gateway.sh; idempotent, safe to run on its own (no gateway restart).
# Add more browser origins with AI_GW_CORS_ORIGINS="https://a,https://b".
# ========================================

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

NS=ai-gw
HOST=ai.gw.demo.choreolabs.com
SVC=ai-gw-gateway-runtime
SVC_PORT=18443
TLS_SECRET=ai-gw-ingress-tls
ORIGINS="${AI_GW_CORS_ORIGINS:-https://apiportal.demo.choreolabs.com}"

kubectl get svc "$SVC" -n "$NS" >/dev/null || { echo "ERROR: $NS/$SVC not found — run 13-deploy-ai-gateway.sh first."; exit 1; }

if kubectl get secret "$TLS_SECRET" -n "$NS" >/dev/null 2>&1; then
  # Don't re-create the self-signed Certificate over an existing (e.g. mkcert, step 15) secret.
  echo "Ingress TLS secret $NS/$TLS_SECRET exists — leaving it untouched."
else
  echo "Creating self-signed cert-manager Issuer + Certificate for $HOST..."
  kubectl apply -n "$NS" -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: selfsigned-issuer
  namespace: $NS
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: ai-gw-ingress-cert
  namespace: $NS
spec:
  secretName: $TLS_SECRET
  dnsNames:
    - $HOST
  issuerRef:
    name: selfsigned-issuer
    kind: Issuer
EOF
fi

echo "Applying ingress https://$HOST/ -> $SVC:$SVC_PORT (CORS: $ORIGINS)..."
kubectl apply -n "$NS" -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ai-gw-browser-ingress
  namespace: $NS
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
    nginx.ingress.kubernetes.io/enable-cors: "true"
    nginx.ingress.kubernetes.io/cors-allow-origin: "$ORIGINS"
    nginx.ingress.kubernetes.io/cors-allow-methods: "GET, POST, DELETE, OPTIONS"
    nginx.ingress.kubernetes.io/cors-allow-headers: "Authorization, Content-Type, Accept, Mcp-Session-Id, Mcp-Protocol-Version, Last-Event-ID"
    nginx.ingress.kubernetes.io/cors-expose-headers: "Mcp-Session-Id, WWW-Authenticate"
    # MCP streamable HTTP may answer with SSE: don't buffer, allow long-lived streams.
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
spec:
  ingressClassName: nginx
  tls:
    - hosts: [$HOST]
      secretName: $TLS_SECRET
  rules:
    - host: $HOST
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $SVC
                port:
                  number: $SVC_PORT
EOF

echo "Done: browsers can use https://$HOST/<proxy context> (preflight answered by nginx)."
echo "Trusted cert: run 15-setup-trusted-ingress-tls.sh (Phase O) after this, as for every ingress."

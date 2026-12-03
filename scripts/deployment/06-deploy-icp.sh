#!/bin/bash
set -e

# ========================================
# STEP 6: Deploy Integration Control Plane (ICP) 2.1.0
# Run AFTER gateways are up (step 5).
# Safe to re-run at any time (idempotent).
#
# This script:
#   a) Installs cert-manager (if not present)
#   b) Deploys ICP 2.1.0 resources to the 'icp' namespace (Nginx Ingress, same IP as all other services)
#   c) Extracts the ICP self-signed backend cert for Ballerina truststore
#   d) Imports the ICP cert into the Ballerina truststore
#   e) Recreates ballerina-integration-secret with the updated truststore
#   f) Restarts Ballerina integrations to pick up the new trust
#
# ICP 2.1.0 (ships with WSO2 Integrator 5.1.0; adds the durable-workflow views):
#   - Config: one publicBaseUrl replaces the per-endpoint backend* URLs (see icp-config.yaml)
#   - DB schema adds 8 tables (BI_WORKFLOW_METADATA etc.) with NO migration from 2.0.0,
#     so it runs on its own fresh PVC (ICP_DB_PVC). The 2.0.0 PVC 'icp-database-pvc' is
#     left untouched for rollback (ICP_VERSION=2.0.0 + ICP_DB_PVC=icp-database-pvc +
#     ICP_K8S_DIR=.../integration-control-plane-2.0.0/kubernetes). Upgraded 2026-10-18.
#
# ICP 2.0.0 changes vs 1.x:
#   - Single HTTPS port 9446 (was 9445/9446/9448 split)
#   - Port 9449 for OpenSearch
#   - No deployment.toml ConfigMap override
#   - Ships NGINX Gateway Fabric manifests — we use Nginx Ingress instead
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ICP_VERSION="2.1.0"
ICP_K8S_DIR="$ROOT_DIR/k8_deployments/integration-control-plane-$ICP_VERSION/kubernetes"
INTEGRATION_DIR="$ROOT_DIR/generic_keystores_secrets/integration"
BALLERINA_KEYSTORE="$INTEGRATION_DIR/keystore.p12"
BALLERINA_TRUSTSTORE="$INTEGRATION_DIR/truststore.p12"
ICP_BACKEND_CERT_FILE="/tmp/icp-backend-cert.pem"
ICP_IMAGE="wso2/wso2-integration-control-plane:$ICP_VERSION"
# WSO2_SERVER_HOME baked into the official image
ICP_HOME="/home/wso2carbon/wso2-integration-control-plane-$ICP_VERSION"
# One PVC per ICP version: H2 schemas are not migrated between versions
ICP_DB_PVC="icp-database-pvc-${ICP_VERSION//./-}"

# ── Preflight checks ──────────────────────────────────────────────────────────
if [ ! -f "$BALLERINA_KEYSTORE" ]; then
  echo "ERROR: Ballerina keystore not found at $BALLERINA_KEYSTORE"
  exit 1
fi
if [ ! -f "$BALLERINA_TRUSTSTORE" ]; then
  echo "ERROR: Ballerina truststore not found at $BALLERINA_TRUSTSTORE"
  exit 1
fi

echo "================================================"
echo "6a. Ensuring cert-manager is installed"
echo "================================================"

if kubectl get deployment cert-manager -n cert-manager &>/dev/null; then
  echo "cert-manager already installed, skipping."
else
  echo "Installing cert-manager v1.14.0..."
  kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.14.0/cert-manager.yaml

  echo "Waiting for cert-manager to be ready..."
  kubectl wait --for=condition=available --timeout=300s deployment/cert-manager -n cert-manager
  kubectl wait --for=condition=available --timeout=300s deployment/cert-manager-webhook -n cert-manager
  kubectl wait --for=condition=available --timeout=300s deployment/cert-manager-cainjector -n cert-manager
  echo "cert-manager is ready."
fi

echo ""
echo "================================================"
echo "6b. Deploying ICP $ICP_VERSION (namespace: icp)"
echo "    Image: $ICP_IMAGE"
echo "    Ingress: icp.demo.choreolabs.com → Nginx Ingress (HTTPS backend, port 9446)"
echo "================================================"

kubectl create namespace icp --dry-run=client -o yaml | kubectl apply -f -

# Clean up any old NGINX Gateway Fabric resources from previous deployments.
# --ignore-not-found only suppresses "object not found", not "CRD not
# installed" — a fresh cluster that never had Gateway API CRDs errors out
# on these, so tolerate that case too.
kubectl delete gateway icp-gateway -n icp --ignore-not-found=true 2>/dev/null || true
kubectl delete httproute icp-route -n icp --ignore-not-found=true 2>/dev/null || true
kubectl delete backendtlspolicy icp-backend-tls -n icp --ignore-not-found=true 2>/dev/null || true
kubectl delete configmap icp-backend-ca -n icp --ignore-not-found=true

# Apply ConfigMap with Ballerina config overrides (BAL_CONFIG_DATA).
# Without this, the server writes localhost:9446 into the frontend's config.json
# at startup and the browser gets ERR_CONNECTION_REFUSED.
#
# The base deployment.toml comes from icp-config.yaml (no secrets in the repo). It is rendered
# into the Secret icp-config-secret, adding credentials.json ICP.sso (written by
# scripts/wso2_component_configurations/setup-icp-sso-is.sh) when present: OIDC SSO with
# is740 + super-admin bootstrap from the IdP `groups` claim. SSO keys are top-level, so they
# go before the first [section] header. Password login stays ON (the repo scripts log in as
# admin/admin); SSO group mappings still apply on every SSO login (they do not need
# federatedAccessControlEnabled, which would force passwordLoginDisabled).
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
RENDERED_TOML="$(mktemp)"
python3 - "$ICP_K8S_DIR/icp-config.yaml" "$CREDENTIALS_FILE" "$RENDERED_TOML" <<'PYEOF'
import json, re, sys
cm_path, cred_path, out_path = sys.argv[1:4]
text = open(cm_path).read()
m = re.search(r"deployment\.toml: \|\n((?:    .*\n|\s*\n)+)", text)
base = "\n".join(l[4:] if l.startswith("    ") else l for l in m.group(1).splitlines()) + "\n"
sso = {}
try:
    sso = json.load(open(cred_path)).get("ICP", {}).get("sso", {}) or {}
except FileNotFoundError:
    pass
if sso.get("clientId"):
    q = lambda v: json.dumps(v)
    block = "\n".join([
        "# --- SSO (OIDC) with is740 — rendered by 06-deploy-icp.sh from credentials.json ICP.sso ---",
        "ssoEnabled = true",
        f"ssoIssuer = {q(sso['issuer'])}",
        f"ssoAuthorizationEndpoint = {q(sso['authorizationEndpoint'])}",
        f"ssoTokenEndpoint = {q(sso['tokenEndpoint'])}",
        f"ssoLogoutEndpoint = {q(sso['logoutEndpoint'])}",
        f"ssoJwksUrl = {q(sso['jwksUrl'])}",
        f"ssoClientId = {q(sso['clientId'])}",
        f"ssoClientSecret = {q(sso['clientSecret'])}",
        f"ssoRedirectUri = {q(sso['redirectUri'])}",
        f"ssoUsernameClaim = {q(sso.get('usernameClaim', 'email'))}",
        f"ssoScopes = {q(sso.get('scopes', ['openid', 'email', 'profile']))}",
        f"ssoAdminClaim = {q(sso.get('adminClaim', 'groups'))}",
        f"ssoAdminValues = {q(sso.get('adminValues', []))}",
        "",
    ]) + "\n"
    idx = re.search(r"^\[", base, re.M)
    base = base[:idx.start()] + block + base[idx.start():] if idx else base + block
    print("SSO: enabled (issuer %s, client %s)" % (sso["issuer"], sso["clientId"]))
else:
    print("SSO: not configured (no credentials.json ICP.sso) — password login only")
open(out_path, "w").write(base)
PYEOF
kubectl create secret generic icp-config-secret -n icp --from-file=deployment.toml="$RENDERED_TOML" \
  --dry-run=client -o yaml | kubectl apply -f -
rm -f "$RENDERED_TOML"
kubectl delete configmap icp-config -n icp --ignore-not-found=true

# ICP's own client truststore (conf/security/client-truststore.jks, used by its outbound HTTPS
# calls incl. the SSO token/JWKS requests) + is740's TLS cert. In the cluster the ngrok
# hostname resolves to the IS Service, which serves is740-tls.crt (SAN lists that hostname),
# so trust it explicitly rather than setting ssoAllowInsecureTLS.
IS740_CERT="$ROOT_DIR/generic_keystores_secrets/is740/is740-tls.crt"
ICP_TRUSTSTORE="$(mktemp -d)/client-truststore.jks"
docker run --rm --entrypoint cat "$ICP_IMAGE" "$ICP_HOME/conf/security/client-truststore.jks" > "$ICP_TRUSTSTORE"
if [ -f "$IS740_CERT" ]; then
  keytool -delete -alias is740-tls -keystore "$ICP_TRUSTSTORE" -storepass wso2carbon -noprompt >/dev/null 2>&1 || true
  keytool -importcert -alias is740-tls -file "$IS740_CERT" -keystore "$ICP_TRUSTSTORE" -storepass wso2carbon -noprompt >/dev/null
  echo "Truststore: image default + is740-tls"
fi
# ICP's OIDC client (modules/auth/oidc.bal: `new (config.tokenEndpoint)`, no secureSocket) and
# its JWKS fetch use Ballerina's DEFAULT trust = the JDK cacerts, NOT client-truststore.jks —
# so is740-tls also goes into a copy of the image's cacerts, mounted over
# $JAVA_HOME/lib/security/cacerts. Without it SSO fails after the IS login with "Failed to
# communicate with OIDC provider" (SSLHandshakeException on the token call; hit 2026-10-19).
ICP_CACERTS="$(dirname "$ICP_TRUSTSTORE")/cacerts"
docker run --rm --entrypoint cat "$ICP_IMAGE" /opt/java/openjdk/lib/security/cacerts > "$ICP_CACERTS"
if [ -f "$IS740_CERT" ]; then
  keytool -delete -alias is740-tls -keystore "$ICP_CACERTS" -storepass changeit -noprompt >/dev/null 2>&1 || true
  keytool -importcert -alias is740-tls -file "$IS740_CERT" -keystore "$ICP_CACERTS" -storepass changeit -noprompt >/dev/null
  echo "JDK cacerts: image default + is740-tls"
fi
# delete + create, not apply: cacerts (~150 KB) would overflow apply's 256 KB last-applied annotation
kubectl delete secret icp-client-truststore -n icp --ignore-not-found >/dev/null
kubectl create secret generic icp-client-truststore -n icp --from-file=client-truststore.jks="$ICP_TRUSTSTORE" \
  --from-file=cacerts="$ICP_CACERTS"
rm -rf "$(dirname "$ICP_TRUSTSTORE")"

# Apply deployment, then patch image (idempotent)
kubectl apply -f "$ICP_K8S_DIR/deployment.yaml" -n icp
kubectl set image deployment/icp-deployment icp-container="$ICP_IMAGE" -n icp 2>/dev/null || true

# Mount the ConfigMap as conf/deployment.toml so bin/icp.sh picks it up via BAL_CONFIG_FILES.
# Path must match WSO2_SERVER_HOME baked into the official image
# (wso2/wso2-integration-control-plane:<version>): /home/wso2carbon/wso2-integration-control-plane-<version>
# (user wso2carbon, no -SNAPSHOT suffix — differs from the old custom ramilu90 image's
# /home/wso2/...-2.0.0-SNAPSHOT layout).
#
# Also override the container command: the official image's docker-entrypoint.sh runs
# `sh bin/icp.sh` (POSIX sh/dash), but icp.sh uses bash array syntax (JAVA_OPTS=(...)) and
# needs bash — under dash it fails with `Syntax error: "(" unexpected` and crash-loops.
# This replicates docker-entrypoint.sh's config-copy step but invokes icp.sh with bash.
#
# Also persists ICP's embedded H2 databases (bin/database/icp_db + credentials_db) on a PVC.
# Without it, any pod/container restart wipes every project, integration and runtime secret,
# and registered runtimes then fail heartbeats with "Unknown key ID". Strategy is Recreate
# because H2 file locking doesn't allow two pods on the same database at once.
# The PVC mount would hide the image's pre-seeded databases (schema + default admin user), so an
# init container copies them into the PVC on first use (marker file /db/.seeded).
kubectl apply -n icp -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: $ICP_DB_PVC
  namespace: icp
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 1Gi
EOF

kubectl patch deployment icp-deployment -n icp --type=strategic -p '{
  "spec": {
    "strategy": {"type": "Recreate", "rollingUpdate": null},
    "template": {
      "spec": {
        "volumes": [
          {"name": "icp-config-vol", "configMap": null, "secret": {"secretName": "icp-config-secret"}},
          {"name": "icp-truststore-vol", "secret": {"secretName": "icp-client-truststore"}},
          {"name": "icp-database-vol", "persistentVolumeClaim": {"claimName": "'"$ICP_DB_PVC"'"}}
        ],
        "initContainers": [{
          "name": "seed-icp-database",
          "image": "'"$ICP_IMAGE"'",
          "command": ["/bin/bash", "-c"],
          "args": ["set -e; if [ ! -f /db/.seeded ]; then rm -rf /db/*; cp -R '"$ICP_HOME"'/bin/database/. /db/; touch /db/.seeded; fi"],
          "volumeMounts": [{"name": "icp-database-vol", "mountPath": "/db"}]
        }],
        "containers": [{
          "name": "icp-container",
          "command": ["/bin/bash", "-c"],
          "args": ["set -e; cfg=\"$WORKING_DIRECTORY/wso2-config-volume\"; if [ -d \"$cfg\" ] && [ -n \"$(ls -A \"$cfg\" 2>/dev/null)\" ]; then cp -RL \"$cfg\"/* \"$WSO2_SERVER_HOME/\"; fi; exec bash \"$WSO2_SERVER_HOME/bin/icp.sh\""],
          "volumeMounts": [
            {"$patch": "replace"},
            {
              "name": "icp-config-vol",
              "mountPath": "'"$ICP_HOME"'/conf/deployment.toml",
              "subPath": "deployment.toml"
            },
            {
              "name": "icp-truststore-vol",
              "mountPath": "'"$ICP_HOME"'/conf/security/client-truststore.jks",
              "subPath": "client-truststore.jks"
            },
            {
              "name": "icp-truststore-vol",
              "mountPath": "/opt/java/openjdk/lib/security/cacerts",
              "subPath": "cacerts"
            },
            {
              "name": "icp-database-vol",
              "mountPath": "'"$ICP_HOME"'/bin/database"
            }
          ]
        }]
      }
    }
  }
}'

kubectl scale deployment/icp-deployment --replicas=1 -n icp

kubectl apply -f "$ICP_K8S_DIR/service.yaml" -n icp

# issuer.yaml and cert.yaml (2.0.0 and 2.1.0) hardcode 'namespace: default' and 'icp.local' — patch on the fly
sed 's/namespace: default/namespace: icp/g' "$ICP_K8S_DIR/issuer.yaml" | kubectl apply -n icp -f -
sed -e 's/namespace: default/namespace: icp/g' \
    -e 's/icp\.local/icp.demo.choreolabs.com/g' \
    "$ICP_K8S_DIR/cert.yaml" | kubectl apply -n icp -f -

# Create Nginx Ingress (replaces NGINX Gateway Fabric gateway/route from the 2.0.0 k8s dir)
# ICP 2.x serves web console + GraphQL + observability all on port 9446
kubectl apply -n icp -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: icp-ingress
  namespace: icp
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
    nginx.ingress.kubernetes.io/affinity: "cookie"
    nginx.ingress.kubernetes.io/session-cookie-name: "route"
    nginx.ingress.kubernetes.io/session-cookie-hash: "sha1"
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - icp.demo.choreolabs.com
      secretName: icp-tls
  rules:
    - host: icp.demo.choreolabs.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: icp-service
                port:
                  number: 9446
EOF

echo "Waiting for ICP pod to be ready..."
# rollout status first: with the Recreate strategy the OLD pod is still Ready for a moment
# after a spec change, so a bare `kubectl wait -l app=icp` matches it and 6c then execs into a
# terminating container ("container not found").
kubectl rollout status deployment/icp-deployment -n icp --timeout=300s || true
kubectl wait --for=condition=ready --timeout=300s pod -l app=icp -n icp || {
  echo "WARNING: ICP pod not ready within timeout. Check: kubectl get pods -l app=icp -n icp"
  echo "Continuing anyway..."
}

echo "Waiting for icp-cert to be ready..."
kubectl wait --for=condition=ready --timeout=60s certificate/icp-cert -n icp || {
  echo "WARNING: icp-cert not ready. Check: kubectl describe certificate icp-cert -n icp"
}

echo ""
echo "================================================"
echo "6c. Extracting ICP backend cert"
echo "     (for Ballerina integrations calling ICP over HTTPS)"
echo "================================================"

echo "Extracting ICP backend self-signed cert from pod..."
# Retry: the pod turns Ready a few seconds before 9446 actually serves TLS
ICP_BACKEND_CERT=""
for _ in $(seq 1 24); do
  ICP_BACKEND_CERT=$(kubectl exec deployment/icp-deployment -n icp -c icp-container -- sh -c \
    'echo | openssl s_client -connect localhost:9446 2>/dev/null | openssl x509 -outform PEM' 2>/dev/null) || true
  [ -n "$ICP_BACKEND_CERT" ] && break
  sleep 5
done

if [ -z "$ICP_BACKEND_CERT" ]; then
  echo "ERROR: Could not extract ICP backend cert. Is the ICP pod running?"
  echo "Check: kubectl get pods -l app=icp -n icp"
  exit 1
fi

echo "$ICP_BACKEND_CERT" > "$ICP_BACKEND_CERT_FILE"
echo "ICP backend cert extracted."

# ICP_SKIP_INTEGRATION_UPDATE=1 skips 6d-6f (truststore import, ballerina-integration-secret
# recreate, restart of EVERY deployment in the ballerina namespace). Use it when upgrading ICP
# while no integration has the ICP runtime bridge enabled (as on 2026-10-18), so the running
# integrations are left alone. Re-run without it once an integration connects to ICP again.
if [ "${ICP_SKIP_INTEGRATION_UPDATE:-0}" = "1" ]; then
  echo ""
  echo "ICP_SKIP_INTEGRATION_UPDATE=1 -> skipping 6d-6f (truststore, ballerina-integration-secret, integration restarts)"
else
echo ""
echo "================================================"
echo "6d. Importing ICP cert into Ballerina truststore"
echo "     (so integrations can call ICP over HTTPS)"
echo "================================================"

# Remove stale alias then re-import fresh cert
keytool -delete \
  -alias icp-backend \
  -keystore "$BALLERINA_TRUSTSTORE" \
  -storetype PKCS12 \
  -storepass ballerina \
  -noprompt 2>/dev/null || true

keytool -importcert \
  -alias icp-backend \
  -file "$ICP_BACKEND_CERT_FILE" \
  -keystore "$BALLERINA_TRUSTSTORE" \
  -storetype PKCS12 \
  -storepass ballerina \
  -noprompt

echo "ICP cert imported into Ballerina truststore."

echo ""
echo "================================================"
echo "6e. Recreating ballerina-integration-secret"
echo "================================================"

kubectl delete secret ballerina-integration-secret -n ballerina --ignore-not-found=true
kubectl create secret generic ballerina-integration-secret \
  --from-file=keystore.p12="$BALLERINA_KEYSTORE" \
  --from-file=truststore.p12="$BALLERINA_TRUSTSTORE" \
  --from-file=ballerinaKeystore.p12="$BALLERINA_KEYSTORE" \
  --from-file=ballerinaTruststore.p12="$BALLERINA_TRUSTSTORE" \
  -n ballerina
echo "ballerina-integration-secret recreated."

echo ""
echo "================================================"
echo "6f. Restarting Ballerina integrations"
echo "================================================"

kubectl rollout restart deployment -n ballerina || true
kubectl rollout status deployment -n ballerina --timeout=120s || true

fi

echo ""
echo "================================================"
echo "6g. Verifying deployment"
echo "================================================"

echo ""
kubectl get pods -l app=icp -n icp
echo ""
kubectl get svc,ingress,certificate -n icp

rm -f "$ICP_BACKEND_CERT_FILE"

echo ""
echo "================================================"
echo "ICP $ICP_VERSION deployment complete."
echo ""
echo "Access:      https://icp.demo.choreolabs.com"
echo "GraphQL:     https://icp.demo.choreolabs.com/graphql"
echo "OpenSearch:  icp-service.icp.svc.cluster.local:9449 (internal only)"
echo ""
echo "Troubleshooting:"
echo "  kubectl logs -l app=icp -n icp --tail=100"
echo "  kubectl describe ingress icp-ingress -n icp"
echo "================================================"

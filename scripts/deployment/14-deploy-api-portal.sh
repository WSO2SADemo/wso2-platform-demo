#!/bin/bash
set -e

# ========================================
# STEP 14: Deploy API Portal & MCP Hub (standalone product)
#
# A DIFFERENT product again from both APIM and AI Workspace: "API Portal &
# MCP Hub" is WSO2's developer-facing catalog UI (APIs, MCP servers,
# applications, subscriptions, API keys). It has NO runtime dependency on a
# control plane — it stores its own catalog in its own database and
# authenticates directly against IS 7.4.0. It reaches gateways only by
# emitting signed webhook events to a registered subscriber.
#
# This script reuses the EXISTING ai-workspace-platform-api control plane as
# that webhook subscriber, and as the chart's (otherwise-unused-in-idp-mode)
# required platformApi.baseUrl, rather than deploying a second platform-api.
# See docs/README_api-platform-deployment.md for the full architecture.
#
# Docs: /Users/ramindu/wso2/libs/rfp-tool/docs/docs-api-platform/en/docs/api-portal/1.0.0/
# Chart (OCI, pulled live, no local vendoring):
#   oci://ghcr.io/wso2/api-platform/helm-charts/api-portal
#
# Prerequisites this script assumes:
#   - Nginx Ingress already installed
#   - cert-manager will be installed by this script if missing
#   - 12-deploy-ai-workspace.sh already run (reuses its Postgres pod + a new
#     "api_portal" database on it, and its platform-api as webhook subscriber)
#   - IS 7.4.0 with the APIPortal app (ap_admin/ap_subscriber roles, roles + org_ref
#     in the access token) — scripts/wso2_component_configurations/setup-is-identity-resources.sh
#
# Re-running this script upgrades an existing deployment (idempotent), except
# where noted (encryption/session keys, DB password).
# ========================================

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

AP_CHART_REF="oci://ghcr.io/wso2/api-platform/helm-charts/api-portal"
AP_CHART_VERSION="1.0.0"
AP_RELEASE="api-portal"
AP_NAMESPACE="api-portal"
AP_VALUES_FILE="$SCRIPT_DIR/api-portal-min.yaml"

# The control plane this portal's webhook events target, and the platformApi
# baseUrl required by the chart's fail-fast guard. Must match 12-'s release.
PLATFORM_API_HOST="ai-workspace-platform-api.ai-workspace.svc.cluster.local:9243"
PLATFORM_API_NAMESPACE="ai-workspace"
PLATFORM_API_SECRET="ai-workspace-platform-api-secrets"

CERT_MANAGER_VERSION="v1.19.1"

echo "================================================"
echo "14. Deploy API Portal & MCP Hub"
echo "================================================"
echo ""

# ── Pre-fill from credentials.json, prompting only for what's missing ────────
# ── Identity provider: IS 7.4.0 (scripts/lib/idp.sh) — app IdentityServer740.applications.APIPortal
# (setup-is-identity-resources.sh). NONINTERACTIVE=1 takes every default without prompting.
source "$ROOT_DIR/scripts/lib/idp.sh"
IDP=$(idp_active)
idp_app_client apiportal
DEFAULT_AP_HOST=apiportal.demo.choreolabs.com
ask() { if [[ "${NONINTERACTIVE:-0}" == 1 ]]; then REPLY=""; else read -r -p "$1" REPLY; fi; }
ask "API Portal hostname [${DEFAULT_AP_HOST:-apiportal.demo.choreolabs.com}]: "; AP_HOST="${REPLY:-${DEFAULT_AP_HOST:-apiportal.demo.choreolabs.com}}"
ask "OIDC application Client ID [$IDP_CLIENT_ID]: "; OIDC_CLIENT_ID="${REPLY:-$IDP_CLIENT_ID}"
OIDC_CLIENT_SECRET="$IDP_CLIENT_SECRET"
[[ -n "$OIDC_CLIENT_ID" && -n "$OIDC_CLIENT_SECRET" ]] || { echo "ERROR: no API-Portal client id/secret in credentials.json — run setup-is-identity-resources.sh."; exit 1; }
OIDC_BASE="$(idp_base_url)"
# The portal's organization = the API Platform org handle (URL path + Platform API link), NOT the
# IdP's own org name. The token claim that must EQUAL it: IS org_ref (setup-is-identity-resources.sh sets it on every user; IS's org_name is "Super").
ORG_HANDLE="$(idp_platform_org_handle)"
ORG_CLAIM="$(idp_portal_org_claim)"
CALLBACK_URL="https://${AP_HOST}/api-portal/${ORG_HANDLE}/callback"
LOGOUT_REDIRECT_URL="https://${AP_HOST}/api-portal/${ORG_HANDLE}"
CLIENT_ID_PREVIEW="${OIDC_CLIENT_ID:0:6}...${OIDC_CLIENT_ID: -4}"

echo ""
echo "================================================"
echo "Configuration:"
echo "  API Portal hostname   = $AP_HOST"
echo "  Identity provider     = $IDP ($OIDC_BASE)"
echo "  Organization          = $ORG_HANDLE (token claim: $ORG_CLAIM)"
echo "  OIDC client ID        = $CLIENT_ID_PREVIEW"
echo "  Callback URL          = $CALLBACK_URL"
echo "  Platform API (reused) = https://${PLATFORM_API_HOST}"
echo "================================================"
echo ""
if [[ "${NONINTERACTIVE:-0}" != 1 ]]; then
  read -r -p "Proceed with deployment? [y/N]: " CONFIRMED
  case "$CONFIRMED" in
    [yY][eE][sS]|[yY]) ;;
    *) echo "Aborted."; exit 1 ;;
  esac
fi

# ── cert-manager: ensure controller is running (same check as 05.1 / 12) ─────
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

# ── Namespace + "api_portal" database on the EXISTING ai-workspace-postgres ──
echo ""
echo "Creating namespace $AP_NAMESPACE..."
kubectl create namespace "$AP_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

if ! kubectl get deployment ai-workspace-postgres -n databases &>/dev/null; then
  echo "ERROR: ai-workspace-postgres (namespace: databases) not found. Run"
  echo "       12-deploy-ai-workspace.sh first — API Portal reuses its Postgres pod."
  exit 1
fi

# Reuse the SAME postgres role ai-workspace already created (ai_workspace),
# just a different database on the same pod — same pattern as the MySQL pod
# hosting both WSO2AM_DB_460 and WSO2AM_SHARED_DB_460 under one 'wso2carbon' user.
PG_PASSWORD=$(kubectl get secret ai-workspace-postgres-credentials -n databases -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 --decode)
POSTGRES_POD=$(kubectl get pods -n databases -l app=ai-workspace-postgres -o jsonpath='{.items[0].metadata.name}')

echo "Ensuring 'api_portal' database exists..."
kubectl exec -n databases "$POSTGRES_POD" -- env PGPASSWORD="$PG_PASSWORD" \
  psql -U ai_workspace -d platform_api -tAc "SELECT 1 FROM pg_database WHERE datname='api_portal'" | grep -q 1 || \
  kubectl exec -n databases "$POSTGRES_POD" -- env PGPASSWORD="$PG_PASSWORD" \
    psql -U ai_workspace -d platform_api -c "CREATE DATABASE api_portal;"

# ── Apply the Postgres schema (the chart ships no migration Job — same
# "not applied automatically" gap as AI Workspace's platform-api, confirmed
# against docs/README_api-platform-deployment.md research. Verified LIVE path
# inside the actual image via a throwaway pod: /app/database/schema.postgres.sql
# — NOT the docs' claimed resources/api-portal/db-scripts/ path. All
# CREATE TABLE/INDEX statements use IF NOT EXISTS, so safe to re-run.
AP_IMAGE="ghcr.io/wso2/api-platform/api-portal:1.0.0" # pinned to AP_CHART_VERSION's api-portal-ui image — bump if AP_CHART_VERSION changes
echo "Ensuring API Portal DB schema is applied to Postgres..."
kubectl delete pod ap-schema-extractor -n databases --ignore-not-found=true --wait=true
kubectl run ap-schema-extractor --image="$AP_IMAGE" -n databases --restart=Never --command -- sleep 120
kubectl wait --for=condition=ready pod/ap-schema-extractor -n databases --timeout=900s   # first pull from ghcr.io can be very slow

SCHEMA_FILE="$(mktemp)"
kubectl cp databases/ap-schema-extractor:/app/database/schema.postgres.sql "$SCHEMA_FILE"
kubectl cp "$SCHEMA_FILE" "databases/${POSTGRES_POD}:/tmp/ap-schema.sql"
kubectl exec -n databases "$POSTGRES_POD" -- psql -U ai_workspace -d api_portal -f /tmp/ap-schema.sql >/dev/null
kubectl exec -n databases "$POSTGRES_POD" -- rm -f /tmp/ap-schema.sql
rm -f "$SCHEMA_FILE"
kubectl delete pod ap-schema-extractor -n databases --ignore-not-found=true
echo "Schema applied."

# ── Secrets (encryption key + session secret generated once; DB/IdP secrets
# always reflect current values, same pattern as 12-'s platform-api secret) ──
AP_SECRET_NAME="${AP_RELEASE}-api-portal-ui-secrets"
if kubectl get secret "$AP_SECRET_NAME" -n "$AP_NAMESPACE" &>/dev/null; then
  echo "API Portal secret already exists — reusing its encryption key + session secret."
  ENCRYPTION_KEY=$(kubectl get secret "$AP_SECRET_NAME" -n "$AP_NAMESPACE" -o jsonpath='{.data.APIP_AP_SECURITY_ENCRYPTION_KEY}' | base64 --decode)
  SESSION_SECRET=$(kubectl get secret "$AP_SECRET_NAME" -n "$AP_NAMESPACE" -o jsonpath='{.data.APIP_AP_SECURITY_SESSION_SECRET}' | base64 --decode)
else
  ENCRYPTION_KEY=$(openssl rand -hex 32)
  SESSION_SECRET=$(openssl rand -hex 32)
fi

kubectl delete secret "$AP_SECRET_NAME" -n "$AP_NAMESPACE" --ignore-not-found=true
kubectl create secret generic "$AP_SECRET_NAME" \
  --from-literal=APIP_AP_SECURITY_ENCRYPTION_KEY="$ENCRYPTION_KEY" \
  --from-literal=APIP_AP_SECURITY_SESSION_SECRET="$SESSION_SECRET" \
  --from-literal=APIP_AP_DATABASE_PASSWORD="$PG_PASSWORD" \
  --from-literal=APIP_AP_AUTH_IDP_CLIENT_SECRET="$OIDC_CLIENT_SECRET" \
  -n "$AP_NAMESPACE"

# ── Deploy API Portal ──────────────────────────────────────────────────────
echo ""
echo "Deploying API Portal (chart $AP_CHART_VERSION)..."
helm upgrade --install "$AP_RELEASE" "$AP_CHART_REF" \
  --version "$AP_CHART_VERSION" \
  -n "$AP_NAMESPACE" \
  -f "$AP_VALUES_FILE" \
  --set "api-portal-ui.secrets.existingSecret=${AP_SECRET_NAME}" \
  --set "api-portal-ui.config.server.baseUrl=https://${AP_HOST}" \
  --set "api-portal-ui.config.auth.idp.issuer=${OIDC_BASE}/oauth2/token" \
  --set "api-portal-ui.config.auth.idp.authorizationUrl=${OIDC_BASE}/oauth2/authorize" \
  --set "api-portal-ui.config.auth.idp.tokenUrl=${OIDC_BASE}/oauth2/token" \
  --set "api-portal-ui.config.auth.idp.userInfoUrl=${OIDC_BASE}/oauth2/userinfo" \
  --set "api-portal-ui.config.auth.idp.jwksUrl=${OIDC_BASE}/oauth2/jwks" \
  --set "api-portal-ui.config.auth.idp.clientId=${OIDC_CLIENT_ID}" \
  --set "api-portal-ui.config.auth.idp.audience=${OIDC_CLIENT_ID}" \
  --set "api-portal-ui.config.auth.idp.callbackUrl=${CALLBACK_URL}" \
  --set "api-portal-ui.config.auth.idp.logoutUrl=${OIDC_BASE}/oidc/logout" \
  --set "api-portal-ui.config.auth.idp.logoutRedirectUri=${LOGOUT_REDIRECT_URL}" \
  --set "api-portal-ui.config.organization.handle=${ORG_HANDLE}" \
  --set "api-portal-ui.config.auth.claimMappings.organization=${ORG_CLAIM}" \
  --set "api-portal-ui.tls.certManager.commonName=${AP_HOST}" \
  --set "api-portal-ui.tls.certManager.dnsNames[0]=${AP_HOST}" \
  --wait --timeout=300s

# ── Trust the Platform API's self-signed cert (webhook deliveries) ──────────
# The portal POSTs webhook events to the Platform API over HTTPS; Node rejects
# its self-signed cert (DEPTH_ZERO_SELF_SIGNED_CERT) so every delivery would
# fail. The chart has no extraEnv/extraVolumes hook, so patch the Deployment
# after helm (re-run on every helm upgrade, which reverts the patch).
echo ""
echo "Trusting the Platform API certificate in the API Portal pod..."
kubectl -n "$PLATFORM_API_NAMESPACE" get secret ai-workspace-platform-api-tls -o jsonpath='{.data.tls\.crt}' | base64 -d > "${TMPDIR:-/tmp}/papi-ca.crt"
# Node reads ONE NODE_EXTRA_CA_CERTS file: bundle the Platform API cert with IS's CA (in-cluster the
# IS host serves the self-signed is740 cert).
IDP_CA_FILE="$(idp_ca_cert_file)"
[[ -n "$IDP_CA_FILE" ]] && { echo; cat "$IDP_CA_FILE"; } >> "${TMPDIR:-/tmp}/papi-ca.crt"
CA_BEFORE=$(kubectl -n "$AP_NAMESPACE" get configmap platform-api-ca -o jsonpath='{.data.ca\.crt}' 2>/dev/null | shasum | cut -c1-12)
kubectl -n "$AP_NAMESPACE" create configmap platform-api-ca --from-file=ca.crt="${TMPDIR:-/tmp}/papi-ca.crt" --dry-run=client -o yaml | kubectl apply -f -
CA_AFTER=$(kubectl -n "$AP_NAMESPACE" get configmap platform-api-ca -o jsonpath='{.data.ca\.crt}' | shasum | cut -c1-12)
AP_DEPLOY=$(kubectl -n "$AP_NAMESPACE" get deploy -o name | head -1)
if ! kubectl -n "$AP_NAMESPACE" get "$AP_DEPLOY" -o jsonpath='{.spec.template.spec.volumes[*].name}' | grep -q platform-api-ca; then
  kubectl -n "$AP_NAMESPACE" patch "$AP_DEPLOY" --type=json -p '[
   {"op":"add","path":"/spec/template/spec/volumes/-","value":{"name":"platform-api-ca","configMap":{"name":"platform-api-ca"}}},
   {"op":"add","path":"/spec/template/spec/containers/0/volumeMounts/-","value":{"name":"platform-api-ca","mountPath":"/app/platform-api-ca","readOnly":true}},
   {"op":"add","path":"/spec/template/spec/containers/0/env/-","value":{"name":"NODE_EXTRA_CA_CERTS","value":"/app/platform-api-ca/ca.crt"}}]'
  kubectl -n "$AP_NAMESPACE" rollout status "$AP_DEPLOY" --timeout=180s
elif [[ "$CA_BEFORE" != "$CA_AFTER" ]]; then
  # CA bundle changed (e.g. IdP switched) — Node only reads NODE_EXTRA_CA_CERTS at startup.
  kubectl -n "$AP_NAMESPACE" rollout restart "$AP_DEPLOY" >/dev/null
  kubectl -n "$AP_NAMESPACE" rollout status "$AP_DEPLOY" --timeout=180s
fi

# ── Ingress for the API Portal UI (chart deploys a Service, not an Ingress) ──
# Portal serves under /api-portal and the session cookie is scoped to that
# exact path — do NOT strip the prefix (confirmed in product docs).
echo ""
if kubectl get secret api-portal-ingress-tls -n "$AP_NAMESPACE" >/dev/null 2>&1; then
  # Don't re-create the self-signed Certificate over an existing (e.g. mkcert, step 15) secret.
  echo "Ingress TLS secret exists — leaving it (and step 15's mkcert cert) untouched."
else
echo "Creating self-signed cert-manager Issuer + Certificate for the ingress..."
kubectl apply -n "$AP_NAMESPACE" -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: selfsigned-issuer
  namespace: $AP_NAMESPACE
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: api-portal-ingress-cert
  namespace: $AP_NAMESPACE
spec:
  secretName: api-portal-ingress-tls
  dnsNames:
    - $AP_HOST
  issuerRef:
    name: selfsigned-issuer
    kind: Issuer
EOF
fi

echo "Applying ingress for $AP_HOST..."
kubectl apply -n "$AP_NAMESPACE" -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: api-portal-ingress
  namespace: $AP_NAMESPACE
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - $AP_HOST
      secretName: api-portal-ingress-tls
  rules:
    - host: $AP_HOST
      http:
        paths:
          - path: /api-portal
            pathType: Prefix
            backend:
              service:
                name: ${AP_RELEASE}-api-portal
                port:
                  number: 9543
          # The app itself redirects "/" -> "/api-portal/<org>/views/default"
          # (per product docs: "The origin root only redirects there"), but
          # that redirect only fires if "/" actually reaches the pod. Without
          # this rule, a request to https://<host>/ never matches the
          # /api-portal-only rule above and Nginx's default backend 404s
          # instead — hit this for real after first deploying without it.
          - path: /
            pathType: Exact
            backend:
              service:
                name: ${AP_RELEASE}-api-portal
                port:
                  number: 9543
EOF

echo ""
echo "================================================"
echo "API Portal deployed."
echo ""
echo "IMPORTANT: add this to /etc/hosts (sudo) and to the Nginx Ingress ClusterIP"
echo "entry in scripts/deployment/coredns-custom.yaml, the same way aio.demo.choreolabs.com etc. are handled:"
echo "  <nginx-ingress-external-ip>  $AP_HOST"
echo ""
echo "Then open: https://${AP_HOST}/api-portal/"
echo "================================================"
echo ""
echo "NEXT (manual, one-time, runtime state not chart config): register the"
echo "webhook subscriber against the reused platform-api so credential/"
echo "subscription changes propagate to gateways. From inside the cluster"
echo "(or port-forward the API Portal Service):"
echo ""
echo "  curl -X POST https://${AP_HOST}/api-portal/api/v0.9/webhook-subscribers \\"
echo "    -H \"Authorization: Bearer \$ACCESS_TOKEN\" \\"
echo "    -H 'Content-Type: application/json' \\"
echo "    -d '{"
echo "      \"id\": \"api-platform-gateway\","
echo "      \"displayName\": \"API Platform Gateway\","
echo "      \"targetUrl\": \"https://${PLATFORM_API_HOST}/api/internal/v0.9/webhook/events\","
echo "      \"secret\": \"<value of APIP_CP_WEBHOOK_SECRET in secret/${PLATFORM_API_SECRET} -n ${PLATFORM_API_NAMESPACE}>\","
echo "      \"events\": [\"apikey.*\", \"subscription.*\"],"
echo "      \"enabled\": true"
echo "    }'"
echo ""
echo "\$ACCESS_TOKEN needs an authenticated API Portal admin session — easiest"
echo "done via Settings -> Webhooks in the UI instead of this curl. See"
echo "docs/README_api-platform-deployment.md."
echo "================================================"

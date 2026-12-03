#!/bin/bash
set -e

# ========================================
# STEP 12: Deploy AI Workspace (control plane only)
#
# This is a DIFFERENT product from APIM: "AI Workspace" is WSO2's standalone
# control plane for managing AI Gateways and LLM providers.
#
# This script deploys ONLY the control plane (Platform API + AI Workspace UI).
# The gateway runtime is a separate script: 13-deploy-ai-gateway.sh — run that
# next, after logging into this control plane to create a gateway entry and
# grab its registration token.
#
# Docs: https://wso2.com/api-platform/docs/ai-workspace/1.0.0/production/deploy/
# Chart (OCI, pulled live, no local vendoring):
#   oci://ghcr.io/wso2/api-platform/helm-charts/ai-workspace
#
# Prerequisites this script assumes:
#   - Nginx Ingress already installed (see README "Install Nginx Ingress")
#   - cert-manager will be installed by this script if missing (same check as 05.1)
#   - IS 7.4.0 with the AIWorkspace app (setup-is-identity-resources.sh) for login
#
# Re-running this script upgrades an existing deployment (idempotent), except
# where noted (encryption keys, Postgres password).
# ========================================

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

# admin@demo.choreolabs.com's login (AI Workspace / API Portal admin) — IdentityServer740.users.adminwso2,
# written by scripts/wso2_component_configurations/setup-is-identity-resources.sh.
read_aiw_admin_cred() { jq -r ".IdentityServer740.users.adminwso2.$1 // empty" "$CREDENTIALS_FILE" 2>/dev/null; }

AIW_CHART_REF="oci://ghcr.io/wso2/api-platform/helm-charts/ai-workspace"
AIW_CHART_VERSION="1.0.0"
AIW_RELEASE="ai-workspace"
AIW_NAMESPACE="ai-workspace"
AIW_VALUES_FILE="$SCRIPT_DIR/ai-workspace-min.yaml"

CERT_MANAGER_VERSION="v1.19.1"

echo "================================================"
echo "12. Deploy AI Workspace (control plane)"
echo "================================================"
echo ""

# ── Pre-fill from credentials.json, prompting only for what's missing ────────
# ── Identity provider: IS 7.4.0 (scripts/lib/idp.sh) — app IdentityServer740.applications.AIWorkspace
# (setup-is-identity-resources.sh). NONINTERACTIVE=1 takes every default without prompting.
source "$ROOT_DIR/scripts/lib/idp.sh"
IDP=$(idp_active)
idp_app_client aiworkspace
DEFAULT_AIW_HOST=aiworkspace.demo.choreolabs.com
DEFAULT_OIDC_CLIENT_ID="$IDP_CLIENT_ID"
DEFAULT_OIDC_CLIENT_SECRET="$IDP_CLIENT_SECRET"
ask() { if [[ "${NONINTERACTIVE:-0}" == 1 ]]; then REPLY=""; else read -r -p "$1" REPLY; fi; }

ask "AI Workspace hostname [${DEFAULT_AIW_HOST:-aiworkspace.demo.choreolabs.com}]: "; AIW_HOST="${REPLY:-${DEFAULT_AIW_HOST:-aiworkspace.demo.choreolabs.com}}"
REDIRECT_URL="https://${AIW_HOST}/ai-workspace/api/auth/callback"
LOGOUT_URL="https://${AIW_HOST}/ai-workspace/login"
ask "OIDC application Client ID [$DEFAULT_OIDC_CLIENT_ID]: "; OIDC_CLIENT_ID="${REPLY:-$DEFAULT_OIDC_CLIENT_ID}"
OIDC_CLIENT_SECRET="$DEFAULT_OIDC_CLIENT_SECRET"
[[ -n "$OIDC_CLIENT_ID" && -n "$OIDC_CLIENT_SECRET" ]] || { echo "ERROR: no AI-Workspace client id/secret in credentials.json — run setup-is-identity-resources.sh."; exit 1; }
OIDC_ISSUER="$(idp_issuer)"
OIDC_JWKS_URL="$(idp_jwks_url)"
PLATFORM_ORG_HANDLE="$(idp_platform_org_handle)"
# IS's org_id (the token claim the Platform API maps organizations from). A fresh credentials.json has none:
# it's read from an IS token below and written back.
PLATFORM_ORG_IDP_REF="$(jq -r '.identityProvider.platformOrgIdpRef.is740 // empty' "$CREDENTIALS_FILE")"

# Extra Helm values for IS. Both the Platform API (JWKS fetch) and the UI BFF (OIDC discovery/code
# exchange) call the IS host from INSIDE the cluster, where it serves the self-signed is740 cert. Both are Go binaries: SSL_CERT_DIR adds our CA dir on top of the
# default bundle (/etc/ssl/certs/ca-certificates.crt keeps working for public hosts).
IDP_VALUES_FILE="$(mktemp)"; trap 'rm -f "$IDP_VALUES_FILE"' EXIT
IDP_CA_FILE="$(idp_ca_cert_file)"
if [[ -n "$IDP_CA_FILE" ]]; then
  kubectl create namespace "$AIW_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl create configmap idp-ca -n "$AIW_NAMESPACE" --from-file=idp-ca.pem="$IDP_CA_FILE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  cat > "$IDP_VALUES_FILE" <<'VALS'
platform-api:
  deployment:
    extraEnv: [{name: SSL_CERT_DIR, value: /etc/ssl/idp-ca}]
    extraVolumes: [{name: idp-ca, configMap: {name: idp-ca}}]
    extraVolumeMounts: [{name: idp-ca, mountPath: /etc/ssl/idp-ca, readOnly: true}]
ai-workspace-ui:
  # IS's own org_handle/org_name are "carbon.super"/"Super"; the Platform org handle rides in the
  # org_ref claim (setup-is-identity-resources.sh). UI side only: management scripts use
  # client_credentials tokens (no user -> no org_ref), and the Platform API maps by org_id anyway.
  config:
    auth:
      claimMappings: {orgHandle: org_ref, orgName: org_ref}
  deployment:
    extraEnv: [{name: SSL_CERT_DIR, value: /etc/ssl/idp-ca}]
    extraVolumes: [{name: idp-ca, configMap: {name: idp-ca}}]
    extraVolumeMounts: [{name: idp-ca, mountPath: /etc/ssl/idp-ca, readOnly: true}]
VALS
else
  echo "{}" > "$IDP_VALUES_FILE"
fi

echo ""
echo "================================================"
echo "Configuration:"
echo "  AI Workspace hostname = $AIW_HOST"
echo "  Identity provider     = $IDP"
echo "  OIDC issuer           = $OIDC_ISSUER"
echo "  OIDC client ID        = ${OIDC_CLIENT_ID:0:6}...${OIDC_CLIENT_ID: -4}"
echo "  Platform organization = $PLATFORM_ORG_HANDLE (IdP org ref $PLATFORM_ORG_IDP_REF)"
echo "  Redirect URL          = $REDIRECT_URL"
echo "================================================"
echo ""
if [[ "${NONINTERACTIVE:-0}" != 1 ]]; then
  read -r -p "Proceed with deployment? [y/N]: " CONFIRMED
  case "$CONFIRMED" in
    [yY][eE][sS]|[yY]) ;;
    *) echo "Aborted."; exit 0 ;;
  esac
fi

# ── cert-manager: ensure controller is running (same check as 05.1) ──────────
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

# ── Namespace + Postgres ──────────────────────────────────────────────────────
echo ""
echo "Creating namespace $AIW_NAMESPACE..."
kubectl create namespace "$AIW_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace databases --dry-run=client -o yaml | kubectl apply -f -

echo "Deploying Postgres for AI Workspace (namespace: databases)..."
if kubectl get secret ai-workspace-postgres-credentials -n databases &>/dev/null; then
  echo "Postgres credentials secret already exists, leaving it untouched."
  PG_PASSWORD=$(kubectl get secret ai-workspace-postgres-credentials -n databases -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 --decode)
else
  PG_PASSWORD=$(openssl rand -hex 20)
  kubectl create secret generic ai-workspace-postgres-credentials \
    --from-literal=POSTGRES_USER=ai_workspace \
    --from-literal=POSTGRES_PASSWORD="$PG_PASSWORD" \
    --from-literal=POSTGRES_DB=platform_api \
    -n databases
fi
kubectl apply -f "$ROOT_DIR/k8_deployments/ai-workspace-database/postgres-deployment.yaml"
echo "Waiting for Postgres to be ready..."
kubectl wait --for=condition=ready pod -l app=ai-workspace-postgres -n databases --timeout=180s

# ── Apply the Postgres schema (the chart ships no migration Job — the binary
# expects Postgres to be pre-seeded, unlike SQLite which it manages itself;
# confirmed by hitting the crash first: "relation \"organizations\" does not
# exist"). The schema file lives inside the platform-api image itself, so pull
# it from there via a throwaway pod rather than vendoring a copy that could
# drift from the actual chart/image version. All CREATE TABLE/INDEX statements
# use IF NOT EXISTS, so this is safe to run again on every re-deploy.
PLATFORM_API_IMAGE="ghcr.io/wso2/api-platform/platform-api:0.16.0" # pinned to ai-workspace chart 1.0.0's platform-api subchart version — bump if AIW_CHART_VERSION changes
echo "Ensuring AI Workspace DB schema is applied to Postgres..."
kubectl delete pod aiw-schema-extractor -n databases --ignore-not-found=true --wait=true
kubectl run aiw-schema-extractor --image="$PLATFORM_API_IMAGE" -n databases --restart=Never --command -- sleep 120
kubectl wait --for=condition=ready pod/aiw-schema-extractor -n databases --timeout=60s

SCHEMA_FILE="$(mktemp)"
kubectl cp databases/aiw-schema-extractor:/app/internal/database/schema.postgres.sql "$SCHEMA_FILE"
POSTGRES_POD=$(kubectl get pods -n databases -l app=ai-workspace-postgres -o jsonpath='{.items[0].metadata.name}')
kubectl cp "$SCHEMA_FILE" "databases/${POSTGRES_POD}:/tmp/aiw-schema.sql"
kubectl exec -n databases "$POSTGRES_POD" -- psql -U ai_workspace -d platform_api -f /tmp/aiw-schema.sql >/dev/null
kubectl exec -n databases "$POSTGRES_POD" -- rm -f /tmp/aiw-schema.sql
rm -f "$SCHEMA_FILE"
kubectl delete pod aiw-schema-extractor -n databases --ignore-not-found=true
echo "Schema applied."

# ── Encryption key (mandatory, fail-closed, generated once) ──────────────────
if kubectl get secret "${AIW_RELEASE}-platform-api-secrets" -n "$AIW_NAMESPACE" &>/dev/null; then
  echo "Platform API secrets already exist, leaving the encryption key untouched."
  ENC_KEY=$(kubectl get secret "${AIW_RELEASE}-platform-api-secrets" -n "$AIW_NAMESPACE" -o jsonpath='{.data.APIP_CP_ENCRYPTION_KEY}' | base64 --decode)
else
  ENC_KEY=$(openssl rand -hex 32 | tr -d '\n')
fi

kubectl delete secret "${AIW_RELEASE}-platform-api-secrets" -n "$AIW_NAMESPACE" --ignore-not-found=true
kubectl create secret generic "${AIW_RELEASE}-platform-api-secrets" \
  --from-literal=APIP_CP_ENCRYPTION_KEY="$ENC_KEY" \
  --from-literal=APIP_CP_DATABASE_PASSWORD="$PG_PASSWORD" \
  -n "$AIW_NAMESPACE"

kubectl delete secret "${AIW_RELEASE}-ai-workspace-ui-secrets" -n "$AIW_NAMESPACE" --ignore-not-found=true
kubectl create secret generic "${AIW_RELEASE}-ai-workspace-ui-secrets" \
  --from-literal=APIP_AIW_AUTH_OIDC_CLIENT_SECRET="$OIDC_CLIENT_SECRET" \
  -n "$AIW_NAMESPACE"

# ── Deploy AI Workspace control plane ─────────────────────────────────────────
echo ""
echo "Deploying AI Workspace (chart $AIW_CHART_VERSION)..."
helm upgrade --install "$AIW_RELEASE" "$AIW_CHART_REF" \
  --version "$AIW_CHART_VERSION" \
  -n "$AIW_NAMESPACE" \
  -f "$AIW_VALUES_FILE" \
  -f "$IDP_VALUES_FILE" \
  --set "platform-api.secrets.existingSecret=${AIW_RELEASE}-platform-api-secrets" \
  --set "platform-api.config.auth.idp.name=${IDP}" \
  --set "platform-api.config.auth.idp.jwksUrl=${OIDC_JWKS_URL}" \
  --set "platform-api.config.auth.idp.issuer[0]=${OIDC_ISSUER}" \
  --set "platform-api.config.auth.idp.audience[0]=${OIDC_CLIENT_ID}" \
  --set "platform-api.tls.certManager.commonName=${AIW_RELEASE}-platform-api.${AIW_NAMESPACE}.svc.cluster.local" \
  --set "platform-api.tls.certManager.dnsNames[0]=${AIW_RELEASE}-platform-api.${AIW_NAMESPACE}.svc.cluster.local" \
  --set "ai-workspace-ui.secrets.existingSecret=${AIW_RELEASE}-ai-workspace-ui-secrets" \
  --set "ai-workspace-ui.config.auth.oidc.authority=${OIDC_ISSUER}" \
  --set "ai-workspace-ui.config.auth.oidc.clientId=${OIDC_CLIENT_ID}" \
  --set "ai-workspace-ui.config.auth.oidc.redirectUrl=${REDIRECT_URL}" \
  --set "ai-workspace-ui.config.auth.oidc.postLogoutRedirectUrl=${LOGOUT_URL}" \
  --set "ai-workspace-ui.tls.certManager.commonName=${AIW_HOST}" \
  --set "ai-workspace-ui.tls.certManager.dnsNames[0]=${AIW_HOST}" \
  --wait --timeout=300s

# ── Ingress for the AI Workspace UI ───────────────────────────────────────────
# ── Register the Platform organization (fresh DB) ────────────────────────────
# Every AI Gateway object (gateway registration, LLM providers/proxies, MCP proxies) belongs to the organization
# identityProvider.platformOrgHandle. The Platform API only creates it on the first AI Workspace UI login, so a
# scripted install (scripts 13, 02.2, 02.4 with client_credentials tokens) found no organization. Register it here
# with the AIWorkspace app's token (ap:organization:manage); 409 ORGANIZATION_EXISTS = already there.
ORG_TOKEN_RESP=$(curl -sk -X POST "$(idp_token_url)" -u "${OIDC_CLIENT_ID}:${OIDC_CLIENT_SECRET}" \
  -d grant_type=client_credentials --data-urlencode "scope=ap:organization:manage")
ORG_TOKEN=$(jq -r '.access_token // empty' <<<"$ORG_TOKEN_RESP")
[[ -n "$ORG_TOKEN" ]] || { echo "ERROR: no Platform API token from IS's AIWorkspace app: $(jq -c 'del(.access_token)' <<<"$ORG_TOKEN_RESP" 2>/dev/null)"; exit 1; }
_p=$(cut -d. -f2 <<<"$ORG_TOKEN" | tr '_-' '/+'); while (( ${#_p} % 4 )); do _p="$_p="; done
TOKEN_ORG_ID=$(base64 -d <<<"$_p" 2>/dev/null | jq -r '.org_id // empty')
[[ -n "$TOKEN_ORG_ID" ]] || { echo "ERROR: the AIWorkspace token has no org_id claim"; exit 1; }
if [[ "$TOKEN_ORG_ID" != "$PLATFORM_ORG_IDP_REF" ]]; then
  _t=$(mktemp); jq --arg r "$TOKEN_ORG_ID" '.identityProvider.platformOrgIdpRef.is740 = $r' "$CREDENTIALS_FILE" > "$_t" && mv "$_t" "$CREDENTIALS_FILE"
  echo "credentials.json identityProvider.platformOrgIdpRef.is740 = IS org_id from the token"
  PLATFORM_ORG_IDP_REF="$TOKEN_ORG_ID"
fi
ORG_PF_PORT=19243
kubectl port-forward -n "$AIW_NAMESPACE" "svc/${AIW_RELEASE}-platform-api" "${ORG_PF_PORT}:9243" >/dev/null 2>&1 &
ORG_PF_PID=$!
for _ in $(seq 1 30); do curl -sk -o /dev/null --max-time 1 "https://localhost:${ORG_PF_PORT}/" && break; sleep 1; done
ORG_CODE=$(curl -sk -o /tmp/aiw-org-$$.json -w '%{http_code}' -X POST "https://localhost:${ORG_PF_PORT}/api/v0.9/organizations" \
  -H "Authorization: Bearer ${ORG_TOKEN}" -H "Content-Type: application/json" \
  -d "{\"id\":\"${PLATFORM_ORG_HANDLE}\",\"displayName\":\"${PLATFORM_ORG_HANDLE}\",\"region\":\"us\"}")
kill "$ORG_PF_PID" 2>/dev/null || true; wait "$ORG_PF_PID" 2>/dev/null || true
case "$ORG_CODE" in
  201) echo "Platform organization '${PLATFORM_ORG_HANDLE}' registered" ;;
  409) echo "Platform organization '${PLATFORM_ORG_HANDLE}' already registered" ;;
  *)   echo "ERROR: registering Platform organization '${PLATFORM_ORG_HANDLE}': HTTP ${ORG_CODE} $(cat /tmp/aiw-org-$$.json 2>/dev/null)"; rm -f /tmp/aiw-org-$$.json; exit 1 ;;
esac
rm -f /tmp/aiw-org-$$.json

# ── Point the Platform organization at the active IdP ────────────────────────
# Every Platform API table references the organization by its INTERNAL uuid; only
# organizations.idp_organization_ref_uuid holds the IdP's org_id (the token claim it maps from).
# Pointing that one column at the active IdP's org_id keeps the SAME organization (projects,
# gateways, providers, proxies, keys) visible after switching IdPs. Fresh DB: the org is created on
# first login and this is a no-op.
POSTGRES_POD=$(kubectl get pods -n databases -l app=ai-workspace-postgres -o jsonpath='{.items[0].metadata.name}')
ORG_UPD=$(kubectl exec -n databases "$POSTGRES_POD" -- psql -q -U ai_workspace -d platform_api -Atc \
  "UPDATE organizations SET idp_organization_ref_uuid='${PLATFORM_ORG_IDP_REF}', updated_at=now() WHERE handle='${PLATFORM_ORG_HANDLE}' AND idp_organization_ref_uuid IS DISTINCT FROM '${PLATFORM_ORG_IDP_REF}' RETURNING handle")
if [[ -n "$ORG_UPD" ]]; then
  echo "Platform organization '$PLATFORM_ORG_HANDLE' re-pointed at the $IDP org ($PLATFORM_ORG_IDP_REF); restarting platform-api"
  kubectl rollout restart deployment/${AIW_RELEASE}-platform-api -n "$AIW_NAMESPACE" >/dev/null
  kubectl rollout status deployment/${AIW_RELEASE}-platform-api -n "$AIW_NAMESPACE" --timeout=180s
else
  echo "Platform organization '$PLATFORM_ORG_HANDLE' already mapped to the $IDP org (or not created yet)."
fi

echo ""
if kubectl get secret ai-workspace-ingress-tls -n "$AIW_NAMESPACE" >/dev/null 2>&1; then
  # Don't re-create the self-signed Certificate over an existing (e.g. mkcert, step 15) secret.
  echo "Ingress TLS secret exists — leaving it (and step 15's mkcert cert) untouched."
else
echo "Creating self-signed cert-manager Issuer + Certificate for the ingress..."
kubectl apply -n "$AIW_NAMESPACE" -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: selfsigned-issuer
  namespace: $AIW_NAMESPACE
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: ai-workspace-ingress-cert
  namespace: $AIW_NAMESPACE
spec:
  secretName: ai-workspace-ingress-tls
  dnsNames:
    - $AIW_HOST
  issuerRef:
    name: selfsigned-issuer
    kind: Issuer
EOF
fi

echo "Applying ingress for $AIW_HOST..."
kubectl apply -n "$AIW_NAMESPACE" -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ai-workspace-ingress
  namespace: $AIW_NAMESPACE
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - $AIW_HOST
      secretName: ai-workspace-ingress-tls
  rules:
    - host: $AIW_HOST
      http:
        paths:
          - path: /ai-workspace
            pathType: Prefix
            backend:
              service:
                name: ${AIW_RELEASE}-ai-workspace
                port:
                  number: 9643
EOF

echo ""
echo "================================================"
echo "AI Workspace deployed."
echo ""
echo "IMPORTANT: add this to /etc/hosts (sudo) and to the Nginx Ingress ClusterIP"
echo "entry in scripts/deployment/coredns-custom.yaml, the same way aio.demo.choreolabs.com etc. are handled:"
echo "  <nginx-ingress-external-ip>  $AIW_HOST"
echo ""
echo "Then open: https://${AIW_HOST}/ai-workspace/"
echo "================================================"
echo ""
echo "────────────────────────────────────────"
echo " AI Workspace login"
echo "────────────────────────────────────────"
ADMIN_LOGIN_USERNAME=$(read_aiw_admin_cred username)
ADMIN_LOGIN_PASSWORD=$(read_aiw_admin_cred password)
echo "  Username: ${ADMIN_LOGIN_USERNAME:-admin@demo.choreolabs.com}"
if [[ -n "$ADMIN_LOGIN_PASSWORD" ]]; then
  echo "  Password: ${ADMIN_LOGIN_PASSWORD}"
else
  echo "  Password: <not in credentials.json — run scripts/wso2_component_configurations/setup-is-identity-resources.sh>"
fi
echo "────────────────────────────────────────"
echo ""
echo "Next: run ./13-deploy-ai-gateway.sh to deploy the actual AI Gateway"
echo "runtime and connect it to this control plane."

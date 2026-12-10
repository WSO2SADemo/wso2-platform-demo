#!/bin/bash
set -euo pipefail
# ========================================
# Build and (re)deploy retail_issue_agent — the employee portal's "Issue management" page (2026-12-11).
# GitHub issues/commits of ramindu90/ai-governance-demo and a chat agent, both ONLY through the AI Gateway:
#   - GitHub via the githubmcp MCP proxy (scripts/usecase/github-mcp-proxy.sh): is740 client_credentials
#     token of the M2M app in credentials.json github.mcpClient; the gateway's mcp-acl-list decides the tools
#   - Claude via the generic Claude Code proxy /retail/claudecodeproxy (scripts/usecase/claude-code-proxy.sh),
#     key credentials.json claude.codeProxy.retail.apiKey
# No Agent Manager tracing, no ICP registration. Published by 02.1 (RetailIssueAPI, classic) and 02.3
# (PlatformRetailIssueAPI); the portal app subscribes in 09; the API Portal lists the Platform one (27).
#
# c2c names (package retail_issue_agent → first 15 chars): Deployment retail-issue-ag-deployment,
# Service and HPA retail-issue-ag. Secret / ConfigMap are created here from credentials.json (nothing
# gitignored to render). Idempotent: rebuilds (REUSE_IMAGES=1 skips an unchanged build), refreshes
# Secret + ConfigMap, rolling restart.
# ========================================
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
PKG_DIR="$USECASE_DIR/integration/retail_issue_agent"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
NAMESPACE="ballerina"
DEPLOY_NAME="retail-issue-ag-deployment"
CONTAINER_NAME="retail-issue-ag-deployment"
HPA_NAME="retail-issue-ag"
SECRET_NAME="ballerina-retail-issue-agent-secrets"
CONFIGMAP_NAME="ballerina-values-retail-issue-agent"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"
cred() { jq -r "$1 // empty" "$CREDENTIALS_FILE"; }

MCP_ID=$(cred .github.mcpClient.clientId); MCP_SECRET=$(cred .github.mcpClient.clientSecret)
CLAUDE_KEY=$(cred .claude.codeProxy.retail.apiKey)
IS_BASE=$(cred '.IdentityServer740.baseUrl // (if .ngrok.domain then "https://" + .ngrok.domain else empty end)')
[[ -n "$MCP_ID" && -n "$MCP_SECRET" ]] || fail "credentials.json github.mcpClient missing — run scripts/usecase/github-mcp-proxy.sh retail first"
[[ -n "$CLAUDE_KEY" ]] || fail "credentials.json claude.codeProxy.retail.apiKey missing — run scripts/usecase/claude-code-proxy.sh retail first"
[[ -n "$IS_BASE" ]] || fail "is740 base URL missing (IdentityServer740.baseUrl / ngrok.domain)"

echo "================================================"
echo "  Retail use case — Build & deploy retail_issue_agent"
echo "================================================"

log "Step 1: build"
BAL_BIN="/Library/Ballerina/bin/bal"; [[ -x "$BAL_BIN" ]] || BAL_BIN="bal"
source "$ROOT_DIR/scripts/lib/build-cache.sh"
BC_KEY=$(basename "$PKG_DIR")
if ! bc_reuse "$BC_KEY" "$(bc_cloud_image "$PKG_DIR")" "$(bc_bal_hash "$PKG_DIR")" "$PKG_DIR/target/kubernetes"; then
  (cd "$PKG_DIR" && "$BAL_BIN" clean && "$BAL_BIN" build)
  bc_record "$BC_KEY" "$(bc_bal_hash "$PKG_DIR")"
  ok "Build complete"
fi
IMAGE=$(grep -h "image:" "$PKG_DIR"/target/kubernetes/*/*.yaml 2>/dev/null | head -1 | awk '{print $2}' | tr -d '"'"'"'')
[[ -n "$IMAGE" ]] || fail "no image in $PKG_DIR/target/kubernetes/"
ok "Image: $IMAGE (local; Colima runs it without a registry)"

log "Step 2: Secret $SECRET_NAME and ConfigMap $CONFIGMAP_NAME from credentials.json"
kubectl create secret generic "$SECRET_NAME" -n "$NAMESPACE" \
  --from-literal=mcpClientId="$MCP_ID" --from-literal=mcpClientSecret="$MCP_SECRET" \
  --from-literal=claudeProxyKey="$CLAUDE_KEY" --from-literal=truststorePassword=ballerina \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
CONFIG_DATA="isBaseUrl = \"$IS_BASE\"
githubMcpUrl = \"http://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18080/githubmcp/mcp\"
claudeProxyUrl = \"http://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18080/retail/claudecodeproxy\"
truststorePath = \"./bre/security/truststore.p12\""
kubectl create configmap "$CONFIGMAP_NAME" -n "$NAMESPACE" --from-literal=BAL_CONFIG_DATA="$CONFIG_DATA" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "Secret and ConfigMap applied"

log "Step 3: deploy"
kubectl apply -f "$PKG_DIR"/target/kubernetes/*/*.yaml -n "$NAMESPACE"
kubectl patch deployment "$DEPLOY_NAME" -n "$NAMESPACE" --type strategic -p "{
  \"spec\": {\"template\": {\"spec\": {
    \"volumes\": [{\"name\":\"keystore-vol\",\"secret\":{\"secretName\":\"ballerina-integration-secret\"}}],
    \"containers\": [{\"name\":\"${CONTAINER_NAME}\",\"imagePullPolicy\":\"IfNotPresent\",
      \"volumeMounts\":[{\"name\":\"keystore-vol\",\"mountPath\":\"/home/ballerina/bre/security\",\"readOnly\":true}]}]
  }}}}" >/dev/null
kubectl patch hpa "$HPA_NAME" -n "$NAMESPACE" --type merge -p '{"spec":{"maxReplicas":1}}' >/dev/null 2>&1 || true
kubectl rollout restart deployment "$DEPLOY_NAME" -n "$NAMESPACE" >/dev/null
kubectl rollout status deployment "$DEPLOY_NAME" -n "$NAMESPACE" --timeout=180s

log "Step 4: smoke test inside the cluster"
POD=$(kubectl get pod -n "$NAMESPACE" -l "app=retail_issue_agent" -o name 2>/dev/null | head -1)
if [[ -n "$POD" ]]; then
  kubectl exec -n "$NAMESPACE" "$POD" -- sh -c 'wget -qO- http://localhost:9090/retail_issues/commits 2>/dev/null | head -c 160' \
    && echo && ok "commits read through githubmcp" || warn "smoke test inconclusive (no wget in the image?) — try the API"
fi
echo ""
echo "  Backend for the APIs: http://retail-issue-ag.ballerina.svc.cluster.local:9090/retail_issues"

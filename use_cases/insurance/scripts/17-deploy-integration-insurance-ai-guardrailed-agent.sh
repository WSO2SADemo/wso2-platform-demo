#!/bin/bash
set -e
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/render-local-config.py" insurance --quiet   # fresh clone: gitignored Config.toml/config-maps/secrets from *.tmpl + credentials.json

# ========================================
# Build and (re)deploy insurance_ai_guardrailed_agent — a plain HTTP
# passthrough to the AI Gateway's dedicated guardrail LLM proxy
# (insurance-guardrail-proxy / "InsuranceGuardrailProxy"), so AI Gateway
# guardrail policies can be evaluated on it independently of the
# customer/employee flows. Renamed 2026-09-13 from ai_guardrail_for_insurance
# (same package, clearer name), then SIMPLIFIED the same day — RAG (Pinecone)
# and MCP tool-calling (submitClaim/updatePolicyStatus/list policies) were
# removed entirely, since this package doesn't need insurance-specific
# logic to do its actual job (letting AI Gateway guardrail policies be
# exercised/demoed). guardrail_service.bal now just forwards the request
# body as-is to the proxy and mirrors the real response back verbatim —
# see use_cases/insurance/TODO.md's 2026-09-13 entry for the full account.
#
# Ballerina package name is "insurance_ai_guardrailed_agent" — k8s codegen
# truncates to "insurance-ai-gu-deployment"/"insurance-ai-gu" (confirmed
# via a real `bal build`, see
# target/kubernetes/insurance_ai_guardrailed_agent/). This means
# PlatformInsuranceGuardrailChatAPI's backend URL changed too — see that
# artefact's api.yaml/swagger.yaml, redeployed via 02.3-...sh alongside
# this script.
#
# Prerequisites:
#   - setup-is-identity-resources.sh already run (agent identity + InsuranceGuardrailApp)
#     (InsuranceGuardrailApp — its client_credentials grant is what
#     ai_ui_guardrail_app_insurance's browser button authenticates with
#     now, this agent's own identity/role provisioning from that script is
#     otherwise vestigial post-simplification, kept for now, unused)
#   - 16-create-guardrail-llm-proxy-in-ai-gw.sh already run
#     (credentials.json's openAI.insurnce_app_guardrail_llm_proxy(_url) populated)
#   - Ballerina (`bal`) and Docker installed locally
#
# Idempotent: re-running rebuilds, re-pushes, and does a rolling restart
# every time. Agent Manager (AMP) tracing sync (Step 2b) is skipped with a
# warning if credentials.json has no agentManagerCredentials.insurance_guardrail_agent
# entry yet — that's a manual console step (see
# .claude/skills/icp-integration-registration/SKILL.md) not yet completed;
# everything else in this script proceeds regardless.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
AGENT_DIR="$USECASE_DIR/integration/insurance_ai_guardrailed_agent"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
KEYSTORE_DIR="$ROOT_DIR/generic_keystores_secrets/integration"
NEW_KEYS_DIR="$AGENT_DIR/new_keys"
NAMESPACE="ballerina"
DEPLOY_NAME="insurance-ai-gu-deployment"
CONTAINER_NAME="insurance-ai-gu-deployment"
HPA_NAME="insurance-ai-gu"

GW_HOST="ai-gw-gateway-runtime.ai-gw.svc.cluster.local"
GW_PORT="18443"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"

read_cred() {
  python3 -c "
import json
d = json.load(open('$CREDENTIALS_FILE'))
node = d
for key in '$1'.split('.'):
    node = node.get(key, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')
"
}

echo "================================================"
echo "  Insurance use case — Build & deploy insurance_ai_guardrailed_agent"
echo "================================================"

# ─── Step 1: fetch + import the AI Gateway's self-signed TLS cert ───────────
log "Step 1: Fetching AI Gateway's self-signed TLS cert"
mkdir -p "$NEW_KEYS_DIR"
if getent hosts ai.gw.demo.choreolabs.com >/dev/null 2>&1 || python3 -c "import socket; socket.gethostbyname('ai.gw.demo.choreolabs.com')" 2>/dev/null; then
  echo | openssl s_client -connect "ai.gw.demo.choreolabs.com:${GW_PORT}" -servername "$GW_HOST" 2>/dev/null \
    | openssl x509 -outform PEM > "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt"
  [[ -s "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt" ]] || fail "Failed to fetch AI Gateway cert via ai.gw.demo.choreolabs.com:${GW_PORT}"
  ok "Fetched AI Gateway cert -> $NEW_KEYS_DIR/ai-gw-gateway-runtime.crt"
else
  fail "ai.gw.demo.choreolabs.com doesn't resolve from this machine — add it via scripts/deployment/coredns-custom.yaml + /etc/hosts before running this script."
fi

log "Importing AI Gateway cert into truststore.p12 (alias: ai-gw-cert)"
keytool -delete -alias ai-gw-cert -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina 2>/dev/null || true
keytool -importcert -noprompt -alias ai-gw-cert \
  -file "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt" \
  -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina
ok "AI Gateway cert imported into truststore.p12"

# ─── Step 2: re-import apim-aio's own certs (kept current by script 09) ────
log "Step 2: Re-importing apim-aio certs into truststore.p12"
for pair in "gw-internal-cert:gw_internal.crt" "gw-ingress-cert:gw_ingress.crt"; do
  alias="${pair%%:*}"; file="${pair##*:}"
  if [[ -f "$NEW_KEYS_DIR/$file" ]]; then
    keytool -delete -alias "$alias" -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina 2>/dev/null || true
    keytool -importcert -noprompt -alias "$alias" -file "$NEW_KEYS_DIR/$file" \
      -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina
    ok "Re-imported $alias"
  else
    warn "$NEW_KEYS_DIR/$file not found — skipping $alias (expected if apim-aio certs haven't changed since last export)"
  fi
done

# ─── Step 2b: sync Agent Manager tracing credentials (skip if not registered yet) ──
AM_ENTRY=$(read_cred "agentManagerCredentials.insurance_guardrail_agent.AMP_OTEL_ENDPOINT")
# no pack-specific entry: the generic guardrail_agent one (shared by every pack) is used
[[ -n "$AM_ENTRY" ]] || AM_ENTRY=$(read_cred "agentManagerCredentials.guardrail_agent.AMP_OTEL_ENDPOINT")
if [[ -n "$AM_ENTRY" ]]; then
  log "Step 2b: Syncing Agent Manager tracing credentials into Config.toml/config-map"
  "$ROOT_DIR/scripts/wso2_component_configurations/configure-agent-manager-integration.sh" \
    "$AGENT_DIR" insurance_guardrail_agent \
    "$AGENT_DIR/config-map-insurance_ai_guardrailed_agent.yaml"
else
  warn "Step 2b: credentials.json has no agentManagerCredentials.insurance_guardrail_agent entry yet — skipping AMP tracing sync. Register 'insurance_guardrail_agent' as an Externally-Hosted Agent in the Agent Manager console, paste AMP_OTEL_ENDPOINT/AMP_AGENT_API_KEY into credentials.json, then re-run this script to enable tracing."
fi

# ─── Step 3: build insurance_ai_guardrailed_agent ────────────────────────────
log "Step 3: Building insurance_ai_guardrailed_agent (bal clean && bal build)"
BAL_BIN="/Library/Ballerina/bin/bal"
[[ -x "$BAL_BIN" ]] || BAL_BIN="bal"
# REUSE_IMAGES=1 skips the build when sources + bal version are unchanged (scripts/lib/build-cache.sh)
source "$ROOT_DIR/scripts/lib/build-cache.sh"
BC_KEY=$(basename "$AGENT_DIR")
if ! bc_reuse "$BC_KEY" "$(bc_cloud_image "$AGENT_DIR")" "$(bc_bal_hash "$AGENT_DIR")" "$AGENT_DIR/target/kubernetes"; then
  (
    cd "$AGENT_DIR"
    "$BAL_BIN" clean
    "$BAL_BIN" build
  )
  bc_record "$BC_KEY" "$(bc_bal_hash "$AGENT_DIR")"
  ok "Build complete"
fi

IMAGE=$(grep -h "image:" "$AGENT_DIR"/target/kubernetes/*/*.yaml 2>/dev/null | head -1 | awk '{print $2}' | tr -d '"'"'"'')
[[ -n "$IMAGE" ]] || fail "Could not determine built image name from generated k8s yaml under $AGENT_DIR/target/kubernetes/"
ok "Built image: $IMAGE"

# ─── Step 4: push image (if a registry is logged in) ─────────────────────────
log "Step 4: Pushing image (if Docker registry credentials are available)"
if [[ -f "$HOME/.docker/config.json" ]] && grep -q "auths" "$HOME/.docker/config.json" 2>/dev/null && [[ "$(python3 -c "import json; print(len(json.load(open('$HOME/.docker/config.json')).get('auths',{})))" 2>/dev/null)" != "0" ]]; then
  docker push "$IMAGE" || echo "[WARN]  docker push $IMAGE failed — continuing with the local image (Colima runs it without a registry)" >&2
  ok "Pushed $IMAGE"
else
  warn "No Docker registry login found in ~/.docker/config.json — skipping push, relying on the local image (fine for a single-node k3s/Colima cluster)"
fi

# ─── Step 5: secrets + configmap ─────────────────────────────────────────────
log "Step 5: Recreating ballerina-integration-secret from truststore.p12"
kubectl delete secret ballerina-integration-secret -n "$NAMESPACE" --ignore-not-found
kubectl create secret generic ballerina-integration-secret -n "$NAMESPACE" \
  --from-file=truststore.p12="$KEYSTORE_DIR/truststore.p12"
ok "ballerina-integration-secret recreated"

# wso2aigw_llmGuardrailProxyURL lives inside
# config-map-insurance_ai_guardrailed_agent.yaml's BAL_CONFIG_DATA TOML blob —
# rewritten in the checked-in file itself, in place, before applying, same
# reasoning as script 13's equivalent step. (pineconeURL and the evaluation
# agent identity fields were removed 2026-09-13 along with RAG/MCP — no
# longer synced here.)
GUARDRAIL_PROXY_URL=$(read_cred "openAI.insurnce_app_guardrail_llm_proxy_url")
[[ -n "$GUARDRAIL_PROXY_URL" ]] || fail "openAI.insurnce_app_guardrail_llm_proxy_url is missing/empty in $CREDENTIALS_FILE"
log "Setting wso2aigw_llmGuardrailProxyURL from credentials.json"
python3 -c "
import re
path = '$AGENT_DIR/config-map-insurance_ai_guardrailed_agent.yaml'
with open(path) as f:
    content = f.read()
new_content, count = re.subn(
    r'wso2aigw_llmGuardrailProxyURL = \"[^\"]*\"',
    'wso2aigw_llmGuardrailProxyURL = \"$GUARDRAIL_PROXY_URL\"',
    content
)
if count == 0:
    raise SystemExit('wso2aigw_llmGuardrailProxyURL line not found in ' + path)
with open(path, 'w') as f:
    f.write(new_content)
"
ok "wso2aigw_llmGuardrailProxyURL set to ${GUARDRAIL_PROXY_URL}"

log "Applying ballerina-insurance-guardrail-agent-secrets.yaml and config-map-insurance_ai_guardrailed_agent.yaml"
kubectl apply -f "$AGENT_DIR/ballerina-insurance-guardrail-agent-secrets.yaml"
kubectl apply -f "$AGENT_DIR/config-map-insurance_ai_guardrailed_agent.yaml"

GUARDRAIL_PROXY_KEY=$(read_cred "openAI.insurnce_app_guardrail_llm_proxy")
[[ -n "$GUARDRAIL_PROXY_KEY" ]] || fail "openAI.insurnce_app_guardrail_llm_proxy is missing/empty in $CREDENTIALS_FILE"
GUARDRAIL_PROXY_KEY_B64=$(printf '%s' "$GUARDRAIL_PROXY_KEY" | base64)
log "Patching guardrailLlmProxyAccessToken with a freshly-encoded key from credentials.json"
kubectl patch secret ballerina-insurance-guardrail-agent-secrets -n "$NAMESPACE" --type merge \
  -p "{\"data\":{\"guardrailLlmProxyAccessToken\":\"${GUARDRAIL_PROXY_KEY_B64}\"}}"
ok "guardrailLlmProxyAccessToken refreshed"

# ─── Step 6: deploy ───────────────────────────────────────────────────────────
log "Step 6: Applying generated k8s Deployment"
kubectl apply -f "$AGENT_DIR"/target/kubernetes/*/*.yaml -n "$NAMESPACE"

log "Patching $DEPLOY_NAME to mount keystore-vol (truststore.p12) at ./bre/security"
kubectl patch deployment "$DEPLOY_NAME" -n "$NAMESPACE" --type strategic -p "{
  \"spec\": {
    \"template\": {
      \"spec\": {
        \"volumes\": [{\"name\":\"keystore-vol\",\"secret\":{\"secretName\":\"ballerina-integration-secret\"}}],
        \"containers\": [{\"name\":\"${CONTAINER_NAME}\",\"volumeMounts\":[{\"name\":\"keystore-vol\",\"mountPath\":\"/home/ballerina/bre/security\",\"readOnly\":true}],\"imagePullPolicy\":\"IfNotPresent\"}]
      }
    }
  }
}"

log "Capping HPA maxReplicas at 1 (single-node demo cluster)"
kubectl patch hpa "$HPA_NAME" -n "$NAMESPACE" --type merge -p '{"spec":{"maxReplicas":1}}' 2>/dev/null || true

log "Restarting and waiting for rollout"
kubectl rollout restart deployment "$DEPLOY_NAME" -n "$NAMESPACE"
kubectl rollout status deployment "$DEPLOY_NAME" -n "$NAMESPACE" --timeout=180s

echo ""
echo "================================================"
echo "  Done. insurance_ai_guardrailed_agent built and deployed."
echo ""
echo "  Check logs:"
echo "  kubectl logs -n $NAMESPACE \$(kubectl get pod -n $NAMESPACE -o name | grep insurance-ai-gu) --tail=50"
echo "================================================"

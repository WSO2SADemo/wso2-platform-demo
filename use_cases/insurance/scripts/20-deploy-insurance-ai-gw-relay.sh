#!/bin/bash
set -e
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/render-local-config.py" insurance --quiet   # fresh clone: gitignored Config.toml/config-maps/secrets from *.tmpl + credentials.json

# ========================================
# Build and (re)deploy insurance_ai_gw_relay — a plain HTTP passthrough to
# the AI Gateway's customer/semantic-guard OpenAI LLM proxies, run
# server-side so ai_ui_guardrail_app_insurance's browser-side "Send AI Gw
# Request" buttons don't call ai-gw directly (CORS preflight against
# ai-gw's LLM proxies always 401s — see use_cases/insurance/TODO.md's
# "ai_ui_guardrail_app_insurance's direct-to-ai-gw buttons" entry for the
# full story).
#
# The guardrail-proxy path (POST /guardrail) was REMOVED 2026-09-12 —
# initially replaced by PlatformInsuranceGuardrailProxyAPI, a dedicated
# Platform Gateway API pointed directly at insurance-guardrail-proxy. That
# API was itself removed 2026-09-13 once insurance_ai_guardrailed_agent was
# simplified into a plain passthrough (RAG/MCP stripped) — the guardrail
# button now goes through PlatformInsuranceGuardrailChatAPI ->
# insurance_ai_guardrailed_agent -> the proxy instead. See
# use_cases/insurance/TODO.md's 2026-09-13 entry for the full story.
#
# Much simpler than this use case's other integrations: no Asgardeo
# identity, no MCP toolkit, no vector DB — just an http:Client per proxy
# holding its Bearer key, forwarding whatever JSON body it's given to
# /chat/completions and mirroring the status code + body back exactly.
#
# Ballerina package name is "insurance_ai_gw_relay" — k8s codegen truncates
# to "insurance-ai-gw-deployment"/"insurance-ai-gw" (confirmed via a real
# `bal build`, see target/kubernetes/insurance_ai_gw_relay/).
#
# Prerequisites:
#   - scripts/02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh and
#     scripts/23-create-semantic-guard-llm-proxy-in-ai-gw.sh already run
#     (credentials.json's openAI.insurnce_app_customer_llm_proxy and
#     openAI.insurnce_app_semantic_guard_llm_proxy populated)
#   - The `ballerina` namespace's shared `ballerina-integration-secret`
#     already exists with the ai-gw cert imported into truststore.p12 (every
#     other insurance integration deploy script maintains this — this
#     script does NOT recreate it, only mounts it)
#   - Ballerina (`bal`) and Docker installed locally
#
# Idempotent — safe to re-run: rebuilds, re-pushes (if a registry is
# configured), refreshes the Secret's two proxy keys from credentials.json,
# and does a rolling restart every time.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
RELAY_DIR="$USECASE_DIR/integration/insurance_ai_gw_relay"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
NAMESPACE="ballerina"
DEPLOY_NAME="insurance-ai-gw-deployment"
CONTAINER_NAME="insurance-ai-gw-deployment"
HPA_NAME="insurance-ai-gw"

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
echo "  Insurance use case — Build & deploy insurance_ai_gw_relay"
echo "================================================"

# ─── Step 1: sync proxy URLs into config-map (non-secret) ────────────────────
log "Step 1: Setting customerProxyBaseUrl/semanticGuardProxyBaseUrl from credentials.json"
CUSTOMER_PROXY_URL=$(read_cred "openAI.insurnce_app_customer_llm_proxy_url")
SEMANTIC_GUARD_PROXY_URL=$(read_cred "openAI.insurnce_app_semantic_guard_llm_proxy_url")
[[ -n "$CUSTOMER_PROXY_URL" ]] || fail "openAI.insurnce_app_customer_llm_proxy_url is missing/empty in $CREDENTIALS_FILE"
[[ -n "$SEMANTIC_GUARD_PROXY_URL" ]] || fail "openAI.insurnce_app_semantic_guard_llm_proxy_url is missing/empty in $CREDENTIALS_FILE — run 23-create-semantic-guard-llm-proxy-in-ai-gw.sh first."
python3 -c "
import re
path = '$RELAY_DIR/config-map-insurance_ai_gw_relay.yaml'
with open(path) as f:
    content = f.read()
content, n1 = re.subn(r'customerProxyBaseUrl = \"[^\"]*\"', 'customerProxyBaseUrl = \"$CUSTOMER_PROXY_URL\"', content)
content, n3 = re.subn(r'semanticGuardProxyBaseUrl = \"[^\"]*\"', 'semanticGuardProxyBaseUrl = \"$SEMANTIC_GUARD_PROXY_URL\"', content)
if n1 == 0 or n3 == 0:
    raise SystemExit('customerProxyBaseUrl/semanticGuardProxyBaseUrl line(s) not found in ' + path)
with open(path, 'w') as f:
    f.write(content)
"
ok "Proxy URLs set (customer=${CUSTOMER_PROXY_URL}, semanticguard=${SEMANTIC_GUARD_PROXY_URL})"

# Policy-lab proxies (2026-10-21): credentials.json aiGatewayLabProxies = {labName: {proxyId, url|urlRef, key|keyRef}}
# (*Ref = dotted path to the value, normally openAI.insurnce_app_guardrailN_llm_proxy[_url], next to the other proxy keys),
# one dedicated ai-gw proxy per guardrail-UI policy page, served at POST /insurance_ai_gw_relay/lab/{labName}.
# Entries without a key yet (proxy created in the AI Workspace console, key not pasted back) are skipped.
LAB_URLS_TOML=$(python3 -c "
import json
def ref(d, path):
    for k in path.split('.'): d = d.get(k, {}) if isinstance(d, dict) else {}
    return d if isinstance(d, str) else ''
creds = json.load(open('$CREDENTIALS_FILE'))
labs = {n: v for n, v in creds.get('aiGatewayLabProxies', {}).items() if isinstance(v, dict)}
res = {n: (v.get('url') or ref(creds, v.get('urlRef', '')), v.get('key') or ref(creds, v.get('keyRef', ''))) for n, v in labs.items()}
ok = {n: u for n, (u, k) in res.items() if u and k}
print('{' + ', '.join('%s = \"%s\"' % (n, u) for n, u in sorted(ok.items())) + '}')
")
python3 -c "
import re
path = '$RELAY_DIR/config-map-insurance_ai_gw_relay.yaml'
content = open(path).read()
content, n = re.subn(r'labProxyBaseUrls = .*', lambda m: 'labProxyBaseUrls = ' + '''$LAB_URLS_TOML''', content)
if n == 0:
    raise SystemExit('labProxyBaseUrls line not found in ' + path)
open(path, 'w').write(content)
"
ok "Lab proxies: ${LAB_URLS_TOML}"

# ─── Step 2: build ────────────────────────────────────────────────────────────
log "Step 2: Building insurance_ai_gw_relay (bal clean && bal build)"
BAL_BIN="/Library/Ballerina/bin/bal"
[[ -x "$BAL_BIN" ]] || BAL_BIN="bal"
# REUSE_IMAGES=1 skips the build when sources + bal version are unchanged (scripts/lib/build-cache.sh)
source "$ROOT_DIR/scripts/lib/build-cache.sh"
BC_KEY=$(basename "$RELAY_DIR")
if ! bc_reuse "$BC_KEY" "$(bc_cloud_image "$RELAY_DIR")" "$(bc_bal_hash "$RELAY_DIR")" "$RELAY_DIR/target/kubernetes"; then
  (
    cd "$RELAY_DIR"
    "$BAL_BIN" clean
    "$BAL_BIN" build
  )
  bc_record "$BC_KEY" "$(bc_bal_hash "$RELAY_DIR")"
  ok "Build complete"
fi

IMAGE=$(grep -h "image:" "$RELAY_DIR"/target/kubernetes/*/*.yaml 2>/dev/null | head -1 | awk '{print $2}' | tr -d '"'"'"'')
[[ -n "$IMAGE" ]] || fail "Could not determine built image name from generated k8s yaml under $RELAY_DIR/target/kubernetes/"
ok "Built image: $IMAGE"

# ─── Step 3: push image (if a registry is logged in) ─────────────────────────
log "Step 3: Pushing image (if Docker registry credentials are available)"
if [[ -f "$HOME/.docker/config.json" ]] && grep -q "auths" "$HOME/.docker/config.json" 2>/dev/null && [[ "$(python3 -c "import json; print(len(json.load(open('$HOME/.docker/config.json')).get('auths',{})))" 2>/dev/null)" != "0" ]]; then
  docker push "$IMAGE" || echo "[WARN]  docker push $IMAGE failed — continuing with the local image (Colima runs it without a registry)" >&2
  ok "Pushed $IMAGE"
else
  warn "No Docker registry login found in ~/.docker/config.json — skipping push, relying on the local image (fine for a single-node k3s/Colima cluster)"
fi

# ─── Step 4: secrets + configmap ─────────────────────────────────────────────
log "Step 4: Applying ballerina-insurance-ai-gw-relay-secrets.yaml and config-map-insurance_ai_gw_relay.yaml"
kubectl apply -f "$RELAY_DIR/ballerina-insurance-ai-gw-relay-secrets.yaml"
kubectl apply -f "$RELAY_DIR/config-map-insurance_ai_gw_relay.yaml"

CUSTOMER_KEY=$(read_cred "openAI.insurnce_app_customer_llm_proxy")
SEMANTIC_GUARD_KEY=$(read_cred "openAI.insurnce_app_semantic_guard_llm_proxy")
[[ -n "$CUSTOMER_KEY" ]] || fail "openAI.insurnce_app_customer_llm_proxy is missing/empty in $CREDENTIALS_FILE"
[[ -n "$SEMANTIC_GUARD_KEY" ]] || fail "openAI.insurnce_app_semantic_guard_llm_proxy is missing/empty in $CREDENTIALS_FILE — run 23-create-semantic-guard-llm-proxy-in-ai-gw.sh first."
CUSTOMER_KEY_B64=$(printf '%s' "$CUSTOMER_KEY" | base64)
SEMANTIC_GUARD_KEY_B64=$(printf '%s' "$SEMANTIC_GUARD_KEY" | base64)
log "Patching customerProxyKey/semanticGuardProxyKey with freshly-encoded keys from credentials.json"
LAB_KEYS_B64=$(python3 -c "
import json, base64
def ref(d, path):
    for k in path.split('.'): d = d.get(k, {}) if isinstance(d, dict) else {}
    return d if isinstance(d, str) else ''
creds = json.load(open('$CREDENTIALS_FILE'))
labs = {n: v for n, v in creds.get('aiGatewayLabProxies', {}).items() if isinstance(v, dict)}
res = {n: (v.get('url') or ref(creds, v.get('urlRef', '')), v.get('key') or ref(creds, v.get('keyRef', ''))) for n, v in labs.items()}
keys = {n: k for n, (u, k) in res.items() if u and k}
print(base64.b64encode(json.dumps(keys).encode()).decode())
")
kubectl patch secret ballerina-insurance-ai-gw-relay-secrets -n "$NAMESPACE" --type merge \
  -p "{\"data\":{\"customerProxyKey\":\"${CUSTOMER_KEY_B64}\",\"semanticGuardProxyKey\":\"${SEMANTIC_GUARD_KEY_B64}\",\"labProxyKeys\":\"${LAB_KEYS_B64}\"}}"
ok "Proxy keys refreshed"

# ─── Step 5: deploy ───────────────────────────────────────────────────────────
log "Step 5: Applying generated k8s Deployment"
kubectl apply -f "$RELAY_DIR"/target/kubernetes/*/*.yaml -n "$NAMESPACE"

log "Patching $DEPLOY_NAME to mount keystore-vol (truststore.p12) at ./bre/security"
kubectl patch deployment "$DEPLOY_NAME" -n "$NAMESPACE" --type strategic -p "{
  \"spec\": {
    \"template\": {
      \"spec\": {
        \"volumes\": [{\"name\":\"keystore-vol\",\"secret\":{\"secretName\":\"ballerina-integration-secret\"}}],
        \"containers\": [{\"name\":\"${CONTAINER_NAME}\",\"volumeMounts\":[{\"name\":\"keystore-vol\",\"mountPath\":\"/home/ballerina/bre/security\",\"readOnly\":true}]}]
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
echo "  Done. insurance_ai_gw_relay built and deployed."
echo "  Backend for APIM: http://insurance-ai-gw.ballerina.svc.cluster.local:9090/"
echo ""
echo "  Check logs:"
echo "  kubectl logs -n $NAMESPACE \$(kubectl get pod -n $NAMESPACE -o name | grep insurance-ai-gw) --tail=50"
echo "================================================"

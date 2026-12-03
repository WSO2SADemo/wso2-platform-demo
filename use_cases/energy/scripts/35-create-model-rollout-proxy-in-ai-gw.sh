#!/bin/bash
# ========================================
# Create EnergyGuardrailProxy4 (id energyguardrailproxy4, context /energy/guardrailllmproxy4) — the dedicated
# OpenAI LLM proxy for the guardrail UI's "Model Weighted Round Robin" page: model-weighted-round-robin
# (gpt-4o-mini weight 4, gpt-4.1-mini weight 1, suspend 30 s) + llm-cost. Served to the browser by
# energy_ai_gw_relay at POST /energy_ai_gw_relay/lab/rollout (credentials.json aiGatewayLabProxies.rollout,
# rendered by 20-deploy-energy-ai-gw-relay.sh).
#
# In insurance this proxy was hand-made in AI Workspace (InsuranceGuardrailProxy4, same policy values) and only
# came back via the teardown snapshot, so a pack's first deploy lacked it. Routing policies conflict with
# each other and with the Safety pages' policies, hence a proxy of its own (see features/ModelRollout.jsx).
#
# Idempotent (same engine as 32-create-prompt-compression-proxy-in-ai-gw.sh): converges provider auth,
# security and globalPolicies, always redeploys; mints the proxy API key only once into credentials.json
# openAI.energy_app_guardrail4_llm_proxy (+ _url), referenced from aiGatewayLabProxies.rollout.
# Next: 20-deploy-energy-ai-gw-relay.sh (picks up aiGatewayLabProxies.rollout).
# ========================================
set -e

# ========================================
# Create EnergySemanticGuardProxy — a dedicated LLM proxy carrying ONLY
# semantic-prompt-guard, built on the ALREADY-LIVE fullflow-ai-api-openai
# provider (created by 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh).
# Exact sibling pattern to 16-create-guardrail-llm-proxy-in-ai-gw.sh — see
# that script's header for the ensure_llm_proxy()/ensure_llm_proxy_api_key()
# root-cause story.
#
# WHY A SEPARATE PROXY (2026-09-11): energy-guardrail-proxy already runs
# semantic-cache (see 22-attach-semantic-cache-to-guardrail-proxy.sh) in the
# same globalPolicies[] chain semantic-prompt-guard used to share with it.
# The two collided in practice: SemanticCaching.jsx's demo payloads go
# through prompt-template first, which expands them into a long
# billing-specialist-style instruction ("You are a Solara Energía billing
# specialist...") — that expanded text scored only ~0.55-0.61 similarity
# against semantic-prompt-guard's 5 short customer-question allowedPhrases
# (threshold 0.65), so every semantic-cache demo call got blocked with a
# 422 before cache lookup even mattered. Splitting the two onto separate
# proxies removes the interference entirely — globalPolicies apply to
# every request through a proxy uniformly, so there's no way to make one
# policy apply only to "guard-panel" calls and not "cache-panel" calls on
# a shared proxy.
#
# Creates:
#   - LLM proxy "EnergySemanticGuardProxy" (energy project, context
#     /energy/semanticguardllmproxy), provider fullflow-ai-api-openai.
#     Key -> credentials.json's openAI.energy_app_semantic_guard_llm_proxy
#     (+ its full URL, openAI.energy_app_semantic_guard_llm_proxy_url) —
#     openAI.* namespace for consistency with the other OpenAI-backed proxy
#     keys (this proxy is OpenAI-backed like
#     the customer/employee proxies).
#
# Prerequisites:
#   - scripts/02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh
#     already run (fullflow-ai-api-openai deployed, with an API key saved
#     to credentials.json's openAI.fullflow_ai_api_llm_provider_key)
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#
# Idempotent: re-running converges the proxy to the desired config and
# always redeploys (control-plane push, not a pod restart), but never
# re-mints an existing key.
#
# Run 24-attach-semantic-prompt-guard-to-semantic-guard-proxy.sh next.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api-openai"
CRED_PROVIDER_KEY_NAME="openAI.fullflow_ai_api_llm_provider_key"

PROJECT_ID="energy"
LLM_PROXY_ID="energyguardrailproxy4"
# Renamed 2026-10-21 in the AI Workspace console: display name EnergyGuardrailProxy2, context
# /energy/guardrailllmproxy2 (id unchanged). Also carries token-based-ratelimit now (script 29).
LLM_PROXY_CONTEXT="/energy/guardrailllmproxy4"
LAB_NAME="rollout"   # relay route /energy_ai_gw_relay/lab/rollout
CRED_PROXY_KEY_NAME="openAI.energy_app_guardrail4_llm_proxy"   # next to the other proxy keys

GATEWAY_ID="onprem-ai-gw"
GLOBAL_POLICIES_JSON='[{"name":"model-weighted-round-robin","version":"v1","params":{"models":[{"model":"gpt-4o-mini","weight":4},{"model":"gpt-4.1-mini","weight":1}],"requestModel":{"identifier":"$.model","location":"payload"},"suspendDuration":30}},{"name":"llm-cost","version":"v1","params":null}]'
GW_PORT="18443"
PF_LOCAL_PORT="9243"
PLATFORM_API_NAMESPACE="ai-workspace"
PLATFORM_API_SVC="ai-workspace-platform-api"
PLATFORM_API_URL="https://localhost:${PF_LOCAL_PORT}/api/v0.9"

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

save_cred() {
  local key=$1 value=$2
  python3 -c "
import json
path = '$CREDENTIALS_FILE'
with open(path) as f:
    d = json.load(f)
node = d
keys = '$key'.split('.')
for k in keys[:-1]:
    node = node.setdefault(k, {})
node[keys[-1]] = '$value'
with open(path, 'w') as f:
    json.dump(d, f, indent=2)
    f.write('\n')
"
}

# Platform API (AI Workspace) tokens come from IS 7.4.0's AIWorkspace app (scripts/lib/idp.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"
AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
FULLFLOW_OPENAI_PROVIDER_KEY=$(read_cred "$CRED_PROVIDER_KEY_NAME")
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret" "FULLFLOW_OPENAI_PROVIDER_KEY:${CRED_PROVIDER_KEY_NAME}"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE — run 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh first."
done

BASE_URL="$(idp_base_url)"
TOKEN_URL="${BASE_URL}/oauth2/token"

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

api_get() {
  local url=$1 auth=$2
  local resp http_code body_out
  resp=$(curl -sk -H "Authorization: Bearer ${auth}" "${url}" -w "\n__HTTP_STATUS__:%{http_code}")
  http_code=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  body_out=$(echo "$resp" | grep -v "__HTTP_STATUS__:")
  echo "${http_code}|${body_out}"
}

api_send() {
  local method=$1 url=$2 auth=$3 body=$4
  local resp http_code body_out
  resp=$(curl -sk -X "${method}" -H "Authorization: Bearer ${auth}" -H "Content-Type: application/json" \
    -d "${body}" "${url}" -w "\n__HTTP_STATUS__:%{http_code}")
  http_code=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  body_out=$(echo "$resp" | grep -v "__HTTP_STATUS__:")
  echo "${http_code}|${body_out}"
}

echo "================================================"
echo "  Energy use case — Create EnergyGuardrailProxy4 (model weighted round robin) on the AI Gateway"
echo "================================================"

log "Phase 1: Requesting a Platform API access token (client_credentials)"
AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage"
TOKEN_RESP=$(curl -sk -X POST "${TOKEN_URL}" \
  -u "${AIW_CLIENT_ID}:${AIW_CLIENT_SECRET}" \
  -d "grant_type=client_credentials" \
  --data-urlencode "scope=${AP_SCOPES}")
PA_TOKEN=$(json_field "access_token" <<< "$TOKEN_RESP")
[[ -n "$PA_TOKEN" && "$PA_TOKEN" != "None" ]] || fail "Could not obtain a Platform API token. Response: ${TOKEN_RESP}"
ok "Obtained Platform API token"

log "Phase 2: Opening port-forward to ${PLATFORM_API_SVC}:${PF_LOCAL_PORT}"
if curl -sk -o /dev/null -w "" --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null; then
  ok "Platform API already reachable on localhost:${PF_LOCAL_PORT} (reusing existing port-forward)"
  OWN_PORT_FORWARD=false
else
  kubectl port-forward "svc/${PLATFORM_API_SVC}" "${PF_LOCAL_PORT}:${PF_LOCAL_PORT}" -n "$PLATFORM_API_NAMESPACE" >/dev/null 2>&1 &
  PF_PID=$!
  OWN_PORT_FORWARD=true
  cleanup() { [[ "${OWN_PORT_FORWARD:-false}" == "true" ]] && kill "$PF_PID" 2>/dev/null || true; }
  trap cleanup EXIT
  for i in $(seq 1 15); do
    curl -sk -o /dev/null --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null && break
    sleep 1
  done
  curl -sk -o /dev/null --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null || fail "Platform API port-forward did not become ready"
  ok "Port-forward ready (pid=${PF_PID})"
fi

log "Phase 3: Confirming LLM provider '${PROVIDER_ID}' exists"
result=$(api_get "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
[[ "$http_code" == "200" ]] || fail "LLM provider '${PROVIDER_ID}' not found (HTTP ${http_code}) — run 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh first."
ok "Provider '${PROVIDER_ID}' confirmed"

log "Phase 4: Confirming project '${PROJECT_ID}' exists"
result=$(api_get "${PLATFORM_API_URL}/projects/${PROJECT_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
[[ "$http_code" == "200" ]] || fail "Project '${PROJECT_ID}' not found (HTTP ${http_code}) — run 02.2/02.4 first."
ok "Project '${PROJECT_ID}' confirmed"

ensure_llm_proxy_api_key() {
  local proxy_id=$1 key_name=$2 key_display_name=$3 cred_key_name=$4
  local result http_code body_out already
  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/api-keys?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to list API keys for '${proxy_id}': HTTP ${http_code} — ${body_out}"
  already=$(python3 -c "
import sys, json
d = json.loads(sys.argv[1])
print('yes' if d.get('count', len(d.get('list', []))) > 0 else 'no')
" "$body_out")
  if [[ "$already" == "yes" ]]; then
    warn "API key '${key_name}' already exists on '${proxy_id}' — Platform API never returns a key's plain value again, so credentials.json's ${cred_key_name} is left as-is (delete the key via the Platform API first to force a fresh one)"
    return
  fi
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/api-keys?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${key_name}\",\"displayName\":\"${key_display_name}\"}")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to create API key for '${proxy_id}': HTTP ${http_code} — ${body_out}"
  local api_key
  api_key=$(json_field "apiKey" <<< "$body_out")
  [[ -n "$api_key" ]] || fail "API key created for '${proxy_id}' but no apiKey in response: ${body_out}"
  save_cred "$cred_key_name" "$api_key"
  ok "Generated API key '${key_name}' for '${proxy_id}' and saved into credentials.json (${cred_key_name})"
}

ensure_llm_proxy() {
  local proxy_id=$1 context=$2 display_name=$3 description=$4
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  local desired_body="$(python3 -c "
import json
print(json.dumps(dict(
    id='$proxy_id',
    displayName='$display_name',
    description='$description',
    version='v1.0',
    projectId='$PROJECT_ID',
    context='$context',
    provider=dict(id='$PROVIDER_ID', auth=dict(type='api-key', header='Authorization', value='$FULLFLOW_OPENAI_PROVIDER_KEY')),
    security=dict(enabled=True, apiKey=dict(enabled=True, **{'in': 'header'}, key='Authorization', valuePrefix='Bearer')),
    globalPolicies=json.loads('''$GLOBAL_POLICIES_JSON''')
)))
")"

  if [[ "$http_code" == "200" ]]; then
    log "LLM proxy '${proxy_id}' already exists — re-applying provider.auth + security (converge, not skip)"
    result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
    ok "LLM proxy '${proxy_id}' converged"
  elif [[ "$http_code" == "404" ]]; then
    log "Creating LLM proxy '${proxy_id}' (context ${context}, provider ${PROVIDER_ID})..."
    result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies" "$PA_TOKEN" "$desired_body")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" == "201" ]] || fail "Failed to create LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
    ok "LLM proxy '${proxy_id}' created"
  else
    fail "Unexpected response checking LLM proxy '${proxy_id}': HTTP ${http_code}"
  fi

  log "Deploying LLM proxy '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "LLM proxy '${proxy_id}' deployed"
}

log "Phase 5: Ensuring LLM proxy '${LLM_PROXY_ID}' exists with model-weighted-round-robin + llm-cost, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID" "$LLM_PROXY_CONTEXT" "EnergyGuardrailProxy4" \
  "Guardrail UI lab proxy: model-weighted-round-robin (gpt-4o-mini 4 : gpt-4.1-mini 1) + llm-cost. Provider: fullflow-ai-api-openai."
ensure_llm_proxy_api_key "$LLM_PROXY_ID" "guardrail-proxy-4-key" "Energy Guardrail Proxy 4 Key" "$CRED_PROXY_KEY_NAME"
save_cred "${CRED_PROXY_KEY_NAME}_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}/v1"
save_cred "aiGatewayLabProxies.${LAB_NAME}.proxyId" "$LLM_PROXY_ID"
save_cred "aiGatewayLabProxies.${LAB_NAME}.keyRef" "$CRED_PROXY_KEY_NAME"
save_cred "aiGatewayLabProxies.${LAB_NAME}.urlRef" "${CRED_PROXY_KEY_NAME}_url"

echo ""
echo "================================================"
echo "  Done. ${LLM_PROXY_ID} (EnergyGuardrailProxy4, context ${LLM_PROXY_CONTEXT}) deployed to ${GATEWAY_ID}"
echo "  with model-weighted-round-robin + llm-cost. Key + URL saved to credentials.json ${CRED_PROXY_KEY_NAME}(_url)."
echo "  Next: ./20-deploy-energy-ai-gw-relay.sh  (exposes it at /energy_ai_gw_relay/lab/${LAB_NAME})"
echo "================================================"

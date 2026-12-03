#!/bin/bash
set -e

# ========================================
# Create InsuranceGuardrailProxy — an LLM proxy for the evaluation agent
# (insurance_ai_guardrailed_agent), built on the ALREADY-LIVE
# fullflow-ai-api-openai provider (created by
# 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh, displayName
# "Fullflow AI API (OpenAI)"). This script does NOT create or touch the
# provider — only a third, dedicated proxy in the "insurance" project, so
# AI Gateway guardrail policies can be attached to/evaluated on this proxy
# independently of insurance-llmproxy-openai / insurance-llmproxy-openai-internal.
#
# Sibling of 02.4's Phase 7/7b — same ensure_llm_proxy()/
# ensure_llm_proxy_api_key() logic (see that script's header for the full
# root-cause story on why provider.auth.value must carry the provider's
# raw key directly, and why security.apiKey needs valuePrefix: Bearer).
#
# Creates:
#   - LLM proxy "InsuranceGuardrailProxy" (insurance project, context
#     /insurance/guardrailllmproxy), provider fullflow-ai-api-openai.
#     Key -> credentials.json's openAI.insurnce_app_guardrail_llm_proxy
#     (+ its full URL, openAI.insurnce_app_guardrail_llm_proxy_url).
#
# Prerequisites:
#   - scripts/02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh
#     already run (fullflow-ai-api-openai deployed, with an API key saved
#     to credentials.json's openAI.fullflow_ai_api_llm_provider_key)
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#     populated
#
# Idempotent: re-running converges the proxy to the desired config and
# always redeploys (control-plane push, not a pod restart), but never
# re-mints an existing key.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api-openai"
CRED_PROVIDER_KEY_NAME="openAI.fullflow_ai_api_llm_provider_key"

PROJECT_ID="insurance"
# id must be lowercase alphanumeric/hyphens/dots (gateway-side
# metadata.name constraint, confirmed live: a mixed-case id like
# "InsuranceGuardrailProxy" 201s at the Platform API layer but then fails
# gateway-side deployment with "GATEWAY_PROCESSING_ERROR" /
# "metadata.name must consist of lowercase alphanumeric characters,
# hyphens, or dots" — same convention every other proxy in this project
# already follows, e.g. insurance-llmproxy-openai). displayName below
# carries the user-facing "InsuranceGuardrailProxy" name instead.
LLM_PROXY_ID="insurance-guardrail-proxy"
LLM_PROXY_CONTEXT="/insurance/guardrailllmproxy"
CRED_PROXY_KEY_NAME="openAI.insurnce_app_guardrail_llm_proxy"

GATEWAY_ID="onprem-ai-gw"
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
echo "  Insurance use case — Create InsuranceGuardrailProxy on the AI Gateway"
echo "================================================"

# ─── Phase 1: Platform API access token ──────────────────────────────────────
log "Phase 1: Requesting a Platform API access token (client_credentials)"

AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage"
TOKEN_RESP=$(curl -sk -X POST "${TOKEN_URL}" \
  -u "${AIW_CLIENT_ID}:${AIW_CLIENT_SECRET}" \
  -d "grant_type=client_credentials" \
  --data-urlencode "scope=${AP_SCOPES}")
PA_TOKEN=$(json_field "access_token" <<< "$TOKEN_RESP")
[[ -n "$PA_TOKEN" && "$PA_TOKEN" != "None" ]] || fail "Could not obtain a Platform API token. Response: ${TOKEN_RESP}"
ok "Obtained Platform API token"

# ─── Phase 2: port-forward to Platform API (no external Ingress) ────────────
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

# ─── Phase 3: confirm the provider is live ───────────────────────────────────
log "Phase 3: Confirming LLM provider '${PROVIDER_ID}' exists"
result=$(api_get "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
[[ "$http_code" == "200" ]] || fail "LLM provider '${PROVIDER_ID}' not found (HTTP ${http_code}) — run 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh first."
ok "Provider '${PROVIDER_ID}' confirmed"

# ─── Phase 4: "insurance" project — confirm it exists ────────────────────────
log "Phase 4: Confirming project '${PROJECT_ID}' exists"
result=$(api_get "${PLATFORM_API_URL}/projects/${PROJECT_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
[[ "$http_code" == "200" ]] || fail "Project '${PROJECT_ID}' not found (HTTP ${http_code}) — run 02.2/02.4 first."
ok "Project '${PROJECT_ID}' confirmed"

# Mints a proxy-scoped API key for an LLM proxy if it doesn't already have
# ANY key — see 02.2's ensure_llm_proxy_api_key() for the full rationale.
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

# Creates (or converges, if it already exists) the LLM proxy against the
# OpenAI provider, then always pushes a fresh deployment.
ensure_llm_proxy() {
  local proxy_id=$1 context=$2 display_name=$3 description=$4
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  # dict(...) rather than a {...} literal — bash 3.2 (macOS default
  # /bin/bash) brace-expands a {...} dict literal in this exact nested-
  # command-substitution pattern when run from a script FILE — see 02.2's
  # ensure_llm_proxy() header comment for the full story.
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
    security=dict(enabled=True, apiKey=dict(enabled=True, **{'in': 'header'}, key='Authorization', valuePrefix='Bearer'))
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

# ─── Phase 5: InsuranceGuardrailProxy — create/converge + deploy ────────────
log "Phase 5: Ensuring LLM proxy '${LLM_PROXY_ID}' exists, is correctly configured, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID" "$LLM_PROXY_CONTEXT" "InsuranceGuardrailProxy" \
  "OpenAI LLM proxy for the evaluation agent (insurance_ai_guardrailed_agent), dedicated so AI Gateway guardrail policies can be evaluated on it independently of the customer/employee proxies. Provider: fullflow-ai-api-openai."
ensure_llm_proxy_api_key "$LLM_PROXY_ID" "guardrail-llm-proxy-key" "Insurance Guardrail LLM Proxy Key" "$CRED_PROXY_KEY_NAME"
save_cred "openAI.insurnce_app_guardrail_llm_proxy_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}/v1"

echo ""
echo "================================================"
echo "  Done."
echo "  Provider (existing) : ${PROVIDER_ID}"
echo "  Proxy                : ${LLM_PROXY_ID} (insurance project, context ${LLM_PROXY_CONTEXT})"
echo "  Gateway               : ${GATEWAY_ID}"
echo "  Keys saved to credentials.json:"
echo "    ${CRED_PROXY_KEY_NAME} (+ ${CRED_PROXY_KEY_NAME}_url)"
echo "================================================"

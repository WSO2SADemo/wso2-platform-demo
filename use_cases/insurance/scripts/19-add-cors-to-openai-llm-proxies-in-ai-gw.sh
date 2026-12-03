#!/bin/bash
set -e

# ========================================
# 19-add-cors-to-openai-llm-proxies-in-ai-gw.sh
#
# Adds the built-in `cors` global policy (name: cors, version: v1 — see
# docs-api-platform's gateway-controller-management-api/schemas.md
# LLMProxyConfigData.globalPolicies, and
# https://github.com/wso2/gateway-controllers/blob/main/docs/cors/v1.0/docs/cors.md)
# to every OpenAI-backed LLM proxy a browser calls directly:
#   - insurance-llmproxy-openai          (customeropenaillmproxy)
#   - insurance-llmproxy-openai-internal (insuranceinternalopenaillmproxy)
#   - insurance-guardrail-proxy          (guardrailllmproxy)
#
# Why this is needed: ai_ui_guardrail_app_insurance's browser-side "Send AI
# Gw Request"/"Send Guardrailed AI Gw Request" buttons (src/config.js,
# src/api.js's callAIGw) call these proxies directly from the browser.
# Confirmed live via a HAR capture: the browser's CORS preflight (OPTIONS)
# hit the proxy's `security.apiKey` check BEFORE any CORS policy ran, got
# rejected with a bare 401 and zero Access-Control-* headers, and Chrome
# reported this as an opaque "CORS error" (not the real 401) — the actual
# POST never even reached the network (status 0 in the HAR). Same root
# cause 02.3-deploy-apis-to-platform-gw.sh's header comment already
# documents for classic APIM APIs: an auth-rejected request doesn't carry
# CORS headers, so preflight needs to be handled BEFORE auth, not after.
# Adding this proxy-level `cors` globalPolicy is the AI Gateway's answer to
# that same problem (it ships specifically for "Security, AI, MCP"
# resources per docs-api-platform's policies/overview.md).
#
# Idempotent: GETs each proxy's current globalPolicies, drops any existing
# `cors` entry and re-adds the current desired one (so re-running upgrades
# an earlier version of this policy instead of freezing it) — every other
# existing policy (e.g. insurance-guardrail-proxy's prompt-template/
# prompt-decorator/content-length-guardrail/url-guardrail/
# token-based-ratelimit) is preserved untouched, and the proxy is always
# redeployed.
#
# Prerequisites: 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh
# and 16-create-guardrail-llm-proxy-in-ai-gw.sh already run.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api-openai"
CRED_PROVIDER_KEY_NAME="openAI.fullflow_ai_api_llm_provider_key"
PROJECT_ID="insurance"
GATEWAY_ID="onprem-ai-gw"
PF_LOCAL_PORT="9243"
PLATFORM_API_NAMESPACE="ai-workspace"
PLATFORM_API_SVC="ai-workspace-platform-api"
PLATFORM_API_URL="https://localhost:${PF_LOCAL_PORT}/api/v0.9"

# Same three sample-UI-app origins scripts/02.3-deploy-apis-to-platform-gw.sh
# already allowlists for the Platform Gateway's own cors policy — kept in
# sync so any of the three portals could call an ai-gw proxy directly in
# the future without needing this list touched again.
ALLOWED_ORIGINS_JSON='["https://insurance-customer.demo.choreolabs.com","https://insurance-employee.demo.choreolabs.com","https://insurance-guardrail.demo.choreolabs.com"]'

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

# Platform API (AI Workspace) tokens come from IS 7.4.0's AIWorkspace app (scripts/lib/idp.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"
AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
FULLFLOW_OPENAI_PROVIDER_KEY=$(read_cred "$CRED_PROVIDER_KEY_NAME")
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret" "FULLFLOW_OPENAI_PROVIDER_KEY:${CRED_PROVIDER_KEY_NAME}"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE"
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
echo "  Add cors global policy to OpenAI-backed LLM proxies (ai-gw)"
echo "================================================"

log "Phase 1: Requesting a Platform API access token (client_credentials)"
AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage"
TOKEN_RESP=$(curl -sk -X POST "${TOKEN_URL}" -u "${AIW_CLIENT_ID}:${AIW_CLIENT_SECRET}" \
  -d "grant_type=client_credentials" --data-urlencode "scope=${AP_SCOPES}")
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

# Merges a `cors` globalPolicy into a proxy's existing globalPolicies (if
# not already present) and PUTs the full desired config back, then
# redeploys. $1=proxy_id $2=context $3=display_name $4=description
add_cors_to_proxy() {
  local proxy_id=$1 context=$2 display_name=$3 description=$4
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" ]] || fail "LLM proxy '${proxy_id}' not found (HTTP ${http_code}) — ${body_out}"

  # Always converge (drop any existing cors entry and re-add the current
  # desired one) rather than skip-if-present — this upgrades an
  # already-added cors policy to match this script's current config
  # instead of freezing whatever was added by an earlier, possibly
  # incomplete, run.
  local desired_body
  desired_body="$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
existing_global_policies = [p for p in d.get('globalPolicies', []) if p.get('name') != 'cors']
cors_policy = dict(
    name='cors',
    version='v1',
    # NO executionCondition. docs-api-platform example expression
    # request.metadata[authenticated] != true does NOT compile on this
    # gateway build (confirmed via the ai-gw-gateway-runtime pod logs:
    # policy cors:v1 CEL compile error, undeclared reference to
    # authenticated) and that compile failure was hard-failing EVERY
    # request on this proxy with a bare 500, not just OPTIONS. Do not
    # re-add it without confirming the gateway's actual supported CEL
    # vocabulary first.
    params=dict(
        allowedOrigins=json.loads('$ALLOWED_ORIGINS_JSON'),
        allowedMethods=['GET', 'POST', 'OPTIONS'],
        allowedHeaders=['Content-Type', 'Authorization'],
        allowCredentials=False,
    ),
)
print(json.dumps(dict(
    id='$proxy_id',
    displayName='$display_name',
    description='$description',
    version='v1.0',
    projectId='$PROJECT_ID',
    context='$context',
    provider=dict(id='$PROVIDER_ID', auth=dict(type='api-key', header='Authorization', value='$FULLFLOW_OPENAI_PROVIDER_KEY')),
    security=dict(enabled=True, apiKey=dict(enabled=True, **{'in': 'header'}, key='Authorization', valuePrefix='Bearer')),
    globalPolicies=existing_global_policies + [cors_policy],
)))
" "$body_out")"

  log "Adding cors globalPolicy to '${proxy_id}' (preserving ${proxy_id}'s existing globalPolicies)"
  result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "'${proxy_id}' converged with cors globalPolicy"

  log "Deploying '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "'${proxy_id}' deployed"
}

log "Phase 3: insurance-llmproxy-openai (customer)"
add_cors_to_proxy "insurance-llmproxy-openai" "/insurance/customeropenaillmproxy" \
  "Insurance Customer OpenAI LLM Proxy" "OpenAI LLM proxy for insurance_customer_agent, in the insurance project"

log "Phase 4: insurance-llmproxy-openai-internal (employee)"
add_cors_to_proxy "insurance-llmproxy-openai-internal" "/insurance/insuranceinternalopenaillmproxy" \
  "Insurance Employee OpenAI LLM Proxy" "OpenAI LLM proxy for insurance_internal_agent, in the insurance project"

log "Phase 5: insurance-guardrail-proxy (evaluation agent + guardrail UI)"
add_cors_to_proxy "insurance-guardrail-proxy" "/insurance/guardrailllmproxy" \
  "InsuranceGuardrailProxy" \
  "OpenAI LLM proxy for the evaluation agent (insurance_ai_guardrailed_agent), dedicated so AI Gateway guardrail policies can be evaluated on it independently of the customer/employee proxies. Provider: fullflow-ai-api-openai."

echo ""
echo "================================================"
echo "  Done. cors globalPolicy added (allowedOrigins: insurance-customer/"
echo "  employee/guardrail.demo.choreolabs.com) to all three OpenAI-backed LLM proxies."
echo "================================================"

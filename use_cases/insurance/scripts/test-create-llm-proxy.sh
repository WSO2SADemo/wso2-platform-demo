#!/bin/bash
set -e

# ========================================
# TEST SCRIPT: create a throwaway "test-proxy" LLM proxy in the "insurance"
# Platform API project, on the fullflow-ai-api LLM provider
#
# NOT part of the numbered use-case pipeline (01-13) — this is an ad-hoc
# script for manually exercising/poking the AI Gateway's LLM proxy object,
# separate from insurance-llmproxy/insurance-llmproxy-internal (the real
# proxies insurance_customer_agent/insurance_internal_agent actually use —
# see scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh). Same
# project/provider/gateway, own id/context/key so it can be deleted or
# redeployed freely without touching anything live.
#
# Mirrors scripts/02.2-...sh's Phase 1-4 pattern exactly (auth, port-forward,
# project-exists check, create+deploy LLM proxy) — see that script's header
# for the fuller rationale behind each step (dict(...) vs {...} literal to
# dodge bash 3.2's brace-expansion bug, the "deploy is a control-plane push,
# not a pod restart" gotcha, etc.).
#
# Prerequisites:
#   - scripts/deployment/13-deploy-ai-gateway.sh already run (onprem-ai-gw
#     Active)
#   - scripts/02-create-and-deploy-ai-api.sh already run (fullflow-ai-api
#     LLM provider exists)
#   - scripts/02.2-...sh already run at least once (creates the "insurance"
#     project) — this script also creates it if missing, so not a hard
#     dependency, just usually already true
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#
# Idempotent: re-running skips creating the proxy if it already exists
# (does NOT re-apply config changes — delete it via the Platform API first
# to force a redefinition), and always re-checks/re-deploys if missing.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="insurance"
LLM_PROXY_ID="test-proxy"
LLM_PROXY_CONTEXT="/insurance/testproxy"
LLM_PROVIDER_ID="fullflow-ai-api"
GATEWAY_ID="onprem-ai-gw"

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

# Platform API (AI Workspace) tokens come from IS 7.4.0's AIWorkspace app (scripts/lib/idp.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"
AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret"; do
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
echo "  Insurance use case — TEST: create '${LLM_PROXY_ID}' LLM proxy"
echo "================================================"

# ─── Phase 1: Platform API access token ──────────────────────────────────────
log "Phase 1: Requesting a Platform API access token (client_credentials)"

AP_SCOPES="ap:project:manage ap:llm_proxy:manage ap:gateway:manage"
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

# ─── Phase 3: "insurance" project — create if missing ────────────────────────
log "Phase 3: Ensuring project '${PROJECT_ID}' exists"

result=$(api_get "${PLATFORM_API_URL}/projects/${PROJECT_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
if [[ "$http_code" == "200" ]]; then
  ok "Project '${PROJECT_ID}' already exists"
elif [[ "$http_code" == "404" ]]; then
  log "Creating project '${PROJECT_ID}'..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/projects" "$PA_TOKEN" \
    "{\"id\":\"${PROJECT_ID}\",\"displayName\":\"${PROJECT_ID}\"}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to create project: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "Project '${PROJECT_ID}' created"
else
  fail "Unexpected response checking project '${PROJECT_ID}': HTTP ${http_code}"
fi

# ─── Phase 4: test LLM proxy — create + deploy if missing ───────────────────
log "Phase 4: Ensuring LLM proxy '${LLM_PROXY_ID}' exists and is deployed"

result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
if [[ "$http_code" == "200" ]]; then
  ok "LLM proxy '${LLM_PROXY_ID}' already exists — leaving its config as-is (delete it via the Platform API first if you need to redefine it)"
elif [[ "$http_code" == "404" ]]; then
  log "Creating LLM proxy '${LLM_PROXY_ID}' (context ${LLM_PROXY_CONTEXT}, provider ${LLM_PROVIDER_ID})..."
  # dict(...) rather than a {...} literal — bash 3.2 (macOS default
  # /bin/bash) brace-expands a {...} dict literal in this exact nested-
  # command-substitution pattern when run from a script FILE, silently
  # shredding the JSON — see scripts/02.2-...sh's Phase 4 comment for the
  # full story on this one.
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies" "$PA_TOKEN" "$(python3 -c "
import json
print(json.dumps(dict(
    id='$LLM_PROXY_ID',
    displayName='Test Proxy',
    description='Throwaway test LLM proxy on the fullflow-ai-api provider, insurance project',
    version='v1.0',
    projectId='$PROJECT_ID',
    context='$LLM_PROXY_CONTEXT',
    provider=dict(id='$LLM_PROVIDER_ID')
)))
")")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to create LLM proxy: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "LLM proxy '${LLM_PROXY_ID}' created"
else
  fail "Unexpected response checking LLM proxy '${LLM_PROXY_ID}': HTTP ${http_code}"
fi

result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN")
body_out=$(cut -d'|' -f2- <<< "$result")
DEPLOYED_COUNT=$(python3 -c "
import sys, json
d = json.loads(sys.argv[1])
print(sum(1 for x in d.get('list', []) if x.get('gatewayId') == '$GATEWAY_ID' and x.get('status') == 'DEPLOYED'))
" "$body_out")
if [[ "$DEPLOYED_COUNT" -gt 0 ]]; then
  ok "LLM proxy '${LLM_PROXY_ID}' already deployed to ${GATEWAY_ID}"
else
  log "Deploying LLM proxy '${LLM_PROXY_ID}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy LLM proxy: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 3
  ok "LLM proxy '${LLM_PROXY_ID}' deployed"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  LLM proxy   : ${LLM_PROXY_ID} (context ${LLM_PROXY_CONTEXT})"
echo "  Provider    : ${LLM_PROVIDER_ID} (Fullflow AI API)"
echo "  Project     : ${PROJECT_ID}"
echo "  Gateway     : ${GATEWAY_ID}"
echo "  Data-plane URL (in-cluster): https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443${LLM_PROXY_CONTEXT}/v1/chat/completions"
echo ""
echo "  This proxy has no API key minted yet — generate one via the AI"
echo "  Workspace UI or POST ${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/api-keys?projectId=${PROJECT_ID}"
echo "  before calling it (see scripts/02.2-...sh's header for why a"
echo "  proxy-scoped key, not the underlying provider's own, is what's"
echo "  actually meant to be used here)."
echo "================================================"

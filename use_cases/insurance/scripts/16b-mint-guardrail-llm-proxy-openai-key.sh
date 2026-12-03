#!/bin/bash
set -e

# ========================================
# 16b-mint-guardrail-llm-proxy-openai-key.sh
#
# Mints an ADDITIONAL API key on the already-live "insurance-guardrail-proxy"
# LLM proxy (created by 16-create-guardrail-llm-proxy-in-ai-gw.sh) and saves
# it into credentials.json under openAI.insurnce_app_guardrail_llm_proxy —
# this proxy is OpenAI-backed (provider fullflow-ai-api-openai, same as
# openAI.insurnce_app_customer_llm_proxy), so its credential lives alongside
# that one. 16 already saves a key there on first run; use this script to
# rotate/regenerate it (the Platform API allows multiple keys per proxy).
# After rotating, re-run 17-deploy-integration-insurance-ai-guardrailed-agent.sh
# and 20-deploy-insurance-ai-gw-relay.sh so their Secrets pick it up.
#
# Unlike 16-...sh's ensure_llm_proxy_api_key(), this always mints a new key —
# no "skip if the proxy already has any key" check — since the point here is
# specifically to generate a fresh one.
#
# Saves:
#   - openAI.insurnce_app_guardrail_llm_proxy      (new API key)
#   - openAI.insurnce_app_guardrail_llm_proxy_url  (bare context + /v1, same
#     convention as openAI.insurnce_app_customer_llm_proxy_url — an internal
#     cluster hostname for server-side callers; the browser-facing UI app
#     uses the external ai.gw.demo.choreolabs.com host directly in its own config.js)
#
# Prerequisites: 16-create-guardrail-llm-proxy-in-ai-gw.sh already run
# (proxy "insurance-guardrail-proxy" exists in the "insurance" project).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="insurance"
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
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE"
done

BASE_URL="$(idp_base_url)"
TOKEN_URL="${BASE_URL}/oauth2/token"

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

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
echo "  Mint a fresh key on insurance-guardrail-proxy -> openAI.* namespace"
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

log "Phase 3: Minting a new API key on '${LLM_PROXY_ID}' (no skip-if-exists check)"
result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/api-keys?projectId=${PROJECT_ID}" "$PA_TOKEN" \
  "{\"name\":\"guardrail-llm-proxy-key-openai\",\"displayName\":\"Insurance Guardrail LLM Proxy Key (openAI ns)\"}")
http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
[[ "$http_code" == "201" ]] || fail "Failed to create API key for '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
NEW_KEY=$(json_field "apiKey" <<< "$body_out")
[[ -n "$NEW_KEY" ]] || fail "API key created but no apiKey in response: ${body_out}"
ok "Minted new API key for '${LLM_PROXY_ID}'"

save_cred "$CRED_PROXY_KEY_NAME" "$NEW_KEY"
save_cred "${CRED_PROXY_KEY_NAME}_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}/v1"
ok "Saved to credentials.json: ${CRED_PROXY_KEY_NAME} (+ _url)"

echo ""
echo "================================================"
echo "  Done. New key saved under ${CRED_PROXY_KEY_NAME} (+ _url)."
echo "  Re-run 17-deploy-integration-insurance-ai-guardrailed-agent.sh so the"
echo "  agent's Secret picks up this key."
echo "================================================"

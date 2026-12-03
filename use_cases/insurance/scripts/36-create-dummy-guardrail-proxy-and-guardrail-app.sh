#!/bin/bash
# ========================================
# Guardrail lab (Phase R) — the two AI Workspace pieces that used to be made by hand in the console
# (README Step 38, runbook Phase R steps 4 and 6), scripted 2026-12-01 against the AI Workspace API
# (ai-workspace-platform-api = the AI Gateway's control plane; nothing here touches the Platform Gateway):
#
#   1. InsuranceDUMMYGuardrailProxy (id insurance-dummy-guardrail-proxy, context /insurance/dummyguardrailllmproxy):
#      granite-guardian-prompt-injection v0 + azure-content-safety-content-moderation v1 (block at severity >= 2
#      in every category) + llm-cost. SAVED ONLY, NEVER DEPLOYED: the demo has no Granite Guardian or Azure
#      Content Safety backend; features/PromptInjection.jsx and AzureContentSafety.jsx only display its config.
#   2. GenAI application "GuardrailApp" (id guardrailapp) in project insurance, with the client API key of
#      InsuranceGuardrailProxy, InsuranceGuardrailProxy2, InsuranceGuardrailProxy3 and InsuranceGuardrailProxy4
#      attached (the first key of each proxy, created by 16/23/32/35).
#
# Idempotent: the dummy proxy is converged (PUT) when present; the app and each key mapping are only added
# when missing. Run after 16, 23, 32 and 35. Prompt-free.
# ========================================
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api-openai"
CRED_PROVIDER_KEY_NAME="openAI.fullflow_ai_api_llm_provider_key"

PROJECT_ID="insurance"
LLM_PROXY_ID="insurance-dummy-guardrail-proxy"   # id shown in features/PromptInjection.jsx
LLM_PROXY_CONTEXT="/insurance/dummyguardrailllmproxy"
APP_ID="guardrailapp"
APP_NAME="GuardrailApp"
APP_PROXIES="insurance-guardrail-proxy insurance-semantic-guard-proxy insurance-guardrail-proxy-3 insurance-guardrail-proxy-4"

GATEWAY_ID="onprem-ai-gw"
GLOBAL_POLICIES_JSON='[{"name":"granite-guardian-prompt-injection","version":"v0","params":{"jsonPath":"$.messages[-1].content","threshold":0.5,"blockStatusCode":400,"passthroughOnError":false,"showAssessment":true}},{"name":"azure-content-safety-content-moderation","version":"v1","params":{"request":{"jsonPath":"$.messages[-1].content","passthroughOnError":false,"showAssessment":true,"hateSeverityThreshold":2,"sexualSeverityThreshold":2,"selfHarmSeverityThreshold":2,"violenceSeverityThreshold":2}}},{"name":"llm-cost","version":"v1","params":null}]'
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
echo "  Insurance use case — Dummy guardrail proxy + GuardrailApp (AI Workspace)"
echo "================================================"

log "Phase 1: Requesting a Platform API access token (client_credentials)"
AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage ap:application:manage ap:application:api_key:manage"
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

save_dummy_proxy() {
  local result http_code desired_body
  desired_body="$(python3 -c "
import json, sys
print(json.dumps(dict(
    id='$LLM_PROXY_ID', displayName='InsuranceDUMMYGuardrailProxy',
    description='Guardrail UI display-only proxy: granite-guardian-prompt-injection + azure-content-safety-content-moderation + llm-cost with dummy values. Never deployed.',
    version='v1.0', projectId='$PROJECT_ID', context='$LLM_PROXY_CONTEXT',
    provider=dict(id='$PROVIDER_ID', auth=dict(type='api-key', header='Authorization', value='$FULLFLOW_OPENAI_PROVIDER_KEY')),
    security=dict(enabled=True, apiKey=dict(enabled=True, **{'in': 'header'}, key='Authorization', valuePrefix='Bearer')),
    globalPolicies=json.loads(sys.argv[1])
)))
" "$GLOBAL_POLICIES_JSON")"
  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  if [[ "$http_code" == "200" ]]; then
    result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
    [[ "$(cut -d'|' -f1 <<< "$result")" == "200" ]] || fail "Failed to update '${LLM_PROXY_ID}': $(cut -d'|' -f2- <<< "$result")"
    ok "Dummy proxy '${LLM_PROXY_ID}' converged (not deployed)"
  elif [[ "$http_code" == "404" ]]; then
    result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies" "$PA_TOKEN" "$desired_body")
    [[ "$(cut -d'|' -f1 <<< "$result")" == "201" ]] || fail "Failed to create '${LLM_PROXY_ID}': $(cut -d'|' -f2- <<< "$result")"
    ok "Dummy proxy '${LLM_PROXY_ID}' created (not deployed)"
  else
    fail "Unexpected response checking '${LLM_PROXY_ID}': HTTP ${http_code}"
  fi
}

ensure_app() {
  local result http_code
  result=$(api_get "${PLATFORM_API_URL}/applications/${APP_ID}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  if [[ "$http_code" == "200" ]]; then ok "Application '${APP_NAME}' already exists"; return; fi
  result=$(api_send "POST" "${PLATFORM_API_URL}/applications" "$PA_TOKEN" \
    "{\"id\":\"${APP_ID}\",\"displayName\":\"${APP_NAME}\",\"projectId\":\"${PROJECT_ID}\",\"type\":\"genai\",\"description\":\"Guardrail UI: client keys of InsuranceGuardrailProxy 1-4\"}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to create application '${APP_NAME}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "Application '${APP_NAME}' created"
}

attach_proxy_keys() {
  local result http_code mapped proxy key_name
  result=$(api_get "${PLATFORM_API_URL}/applications/${APP_ID}/api-keys?projectId=${PROJECT_ID}&limit=100" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to list '${APP_NAME}' key mappings: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  mapped=$(cut -d'|' -f2- <<< "$result" | python3 -c "import sys,json; print(' '.join(m.get('associatedEntity',{}).get('id','') for m in json.load(sys.stdin).get('list',[])))")
  for proxy in $APP_PROXIES; do
    if [[ " $mapped " == *" $proxy "* ]]; then ok "'${proxy}' key already attached to ${APP_NAME}"; continue; fi
    result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy}/api-keys?projectId=${PROJECT_ID}" "$PA_TOKEN")
    [[ "$(cut -d'|' -f1 <<< "$result")" == "200" ]] || { warn "'${proxy}' not found — run its script first; skipping"; continue; }
    key_name=$(cut -d'|' -f2- <<< "$result" | python3 -c "import sys,json; l=json.load(sys.stdin).get('list',[]); print((l[0].get('id') or l[0].get('name','')) if l else '')")
    [[ -n "$key_name" ]] || { warn "'${proxy}' has no API key yet; skipping"; continue; }
    result=$(api_send "POST" "${PLATFORM_API_URL}/applications/${APP_ID}/api-keys?projectId=${PROJECT_ID}" "$PA_TOKEN" \
      "{\"apiKeys\":[{\"keyId\":\"${key_name}\",\"associatedEntity\":{\"id\":\"${proxy}\",\"kind\":\"LlmProxy\"}}]}")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" =~ ^20[01]$ ]] || fail "Failed to attach '${key_name}' (${proxy}) to ${APP_NAME}: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
    ok "Attached '${key_name}' (${proxy}) to ${APP_NAME}"
  done
}

log "Phase 5: InsuranceDUMMYGuardrailProxy (save only, never deploy)"
save_dummy_proxy
log "Phase 6: GenAI application ${APP_NAME} + proxy keys"
ensure_app
attach_proxy_keys

echo ""
echo "================================================"
echo "  Done. ${LLM_PROXY_ID} saved (not deployed); ${APP_NAME} holds the keys of: ${APP_PROXIES}"
echo "================================================"

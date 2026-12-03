#!/bin/bash
set -e

# ========================================
# 29-attach-llm-cost-and-guardrail-throttling.sh
#
# 1) Attaches the `llm-cost` policy (no params) to the four OpenAI-backed
#    LLM proxies so every call is priced. llm-cost is what writes the
#    per-call cost (SharedContext metadata "x-llm-cost") that the Moesif
#    analytics publisher sends; without it Moesif's cost for these proxies is
#    always 0 (confirmed 2026-10-11 — nothing on these proxies or on the
#    fullflow-ai-api-openai provider priced calls). Cost lands per GenAI
#    application through each proxy's API key:
#      - insurance-llmproxy-openai-internal -> InternalInsuranceApp
#      - insurance-llmproxy-openai          -> CustomerInsuranceApp
#      - insurance-semantic-guard-proxy     -> CustomerInsuranceApp
#      - insurance-guardrail-proxy          -> CustomerInsuranceApp
#    Attached per proxy, not on the provider, so a later per-proxy
#    llm-cost-based-ratelimit (script 25) sits next to the llm-cost it reads.
#
# 2) Makes the guardrail proxy's token-based-ratelimit actually enforce:
#    puts it FIRST in globalPolicies. It was originally added (via the AI
#    Workspace console) AFTER semantic-cache, and request-phase policies run
#    in array order — a semantic-cache HIT short-circuits before the rate
#    limit ever runs, so repeating a prompt (what the guardrail UI's
#    "AI Rate Limiting" page does) never got a 429.
#    Limits: 100 prompt tokens + 1000 total tokens per minute, one shared
#    counter (consumerBased=false). prompt-decorator's system prompt makes
#    every call ~65 prompt tokens, so the 3rd call within a minute is 429'd.
#
#    MOVED 2026-10-21 (user, AI Workspace console): token-based-ratelimit now
#    lives FIRST on insurance-semantic-guard-proxy (display name renamed to
#    InsuranceGuardrailProxy2), same limits, and is REMOVED from
#    insurance-guardrail-proxy — there it let one PII-masking demo prompt
#    (~100 prompt tokens with the decorator persona) lock the whole proxy for a
#    minute. This script converges to that: first on RATELIMIT_PROXY_ID,
#    stripped from GUARDRAIL_PROXY_ID. ~16 prompt tokens per call there (no
#    decorator), so roughly the 6th-7th call within a minute is 429'd.
#
# Converges, never replaces: every other existing globalPolicy is kept as
# is; an existing llm-cost stays where it is (script 25 places it relative
# to llm-cost-based-ratelimit). Always redeploys each proxy.
#
# WHY THIS EXISTS AS ITS OWN SCRIPT: 02.4 / 16 / 23 converge their proxies
# with a PUT body that has no globalPolicies, and 18 / 24 replace
# globalPolicies wholesale — any of those re-runs wipes what this script
# (and 19 / 22 / 25) added. Re-run this after them.
#
# Prerequisites: 02.4 (customer/employee proxies). 16/23 proxies are optional
# (skipped with a warning if absent); 18 + 22 for the guardrail
# proxy's other policies.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="insurance"
GATEWAY_ID="onprem-ai-gw"
PF_LOCAL_PORT="9243"
PLATFORM_API_NAMESPACE="ai-workspace"
PLATFORM_API_SVC="ai-workspace-platform-api"
PLATFORM_API_URL="https://localhost:${PF_LOCAL_PORT}/api/v0.9"

COST_PROXIES="insurance-llmproxy-openai-internal insurance-llmproxy-openai insurance-semantic-guard-proxy insurance-guardrail-proxy"
GUARDRAIL_PROXY_ID="insurance-guardrail-proxy"
RATELIMIT_PROXY_ID="insurance-semantic-guard-proxy"
GUARDRAIL_TOKEN_RATELIMIT_PARAMS_JSON='{"consumerBased": false, "promptTokenLimits": [{"count": 100, "duration": "1m"}], "totalTokenLimits": [{"count": 1000, "duration": "1m"}]}'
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
echo "  Attach llm-cost to OpenAI LLM proxies + fix guardrail throttling order"
echo "================================================"

log "Phase 1: Requesting a Platform API access token (client_credentials)"
AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:gateway:manage"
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

# Ensures llm-cost on a proxy (and, for the guardrail proxy, token-based-
# ratelimit at index 0), PUTs the full fetched body back, then redeploys.
converge_proxy() {
  local proxy_id=$1 ratelimit_params_json=$2
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  if [[ "$http_code" == "404" ]]; then
    # Guardrail / semantic-guard proxies only exist if the optional Phases
    # J / K ran — skip them rather than fail, so the customer/employee
    # proxies still get llm-cost on a deployment without those phases.
    warn "LLM proxy '${proxy_id}' does not exist — skipped"
    return 0
  fi
  [[ "$http_code" == "200" ]] || fail "Unexpected response fetching LLM proxy '${proxy_id}': HTTP ${http_code} — ${body_out}"

  local desired_body
  desired_body="$(python3 -c "
import json, sys
proxy = json.loads(sys.argv[1])
# '' = leave token-based-ratelimit as is, 'remove' = strip it, else = JSON params to put it FIRST
ratelimit_arg = sys.argv[2]

for k in ('createdAt', 'createdBy', 'updatedAt', 'updatedBy', 'readOnly'):
    proxy.pop(k, None)

policies = proxy.get('globalPolicies') or []
if not any(p.get('name') == 'llm-cost' for p in policies):
    policies.append(dict(name='llm-cost', version='v1', params=dict()))
if ratelimit_arg:
    policies = [p for p in policies if p.get('name') != 'token-based-ratelimit']
if ratelimit_arg and ratelimit_arg != 'remove':
    policies.insert(0, dict(name='token-based-ratelimit', version='v1', params=json.loads(ratelimit_arg)))
proxy['globalPolicies'] = policies
print(json.dumps(proxy))
" "$body_out" "$ratelimit_params_json")"

  log "Converging '${proxy_id}' -> globalPolicies: $(python3 -c "import json,sys; print(', '.join(p['name'] for p in json.loads(sys.argv[1])['globalPolicies']))" "$desired_body")"
  result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"

  log "Deploying '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "'${proxy_id}' converged and deployed"
}

log "Phase 3: llm-cost on ${COST_PROXIES}; token-based-ratelimit first on ${RATELIMIT_PROXY_ID}, removed from ${GUARDRAIL_PROXY_ID}"
for proxy_id in $COST_PROXIES; do
  if [[ "$proxy_id" == "$RATELIMIT_PROXY_ID" ]]; then
    converge_proxy "$proxy_id" "$GUARDRAIL_TOKEN_RATELIMIT_PARAMS_JSON"
  elif [[ "$proxy_id" == "$GUARDRAIL_PROXY_ID" ]]; then
    converge_proxy "$proxy_id" "remove"
  else
    converge_proxy "$proxy_id" ""
  fi
done

echo ""
echo "================================================"
echo "  Done."
echo "    - llm-cost on: ${COST_PROXIES}"
echo "      (Moesif cost per GenAI app: InternalInsuranceApp / CustomerInsuranceApp;"
echo "       semantic-cache hits and guardrail-blocked calls stay \$0 — no upstream call)"
echo "    - ${RATELIMIT_PROXY_ID} (InsuranceGuardrailProxy2): token-based-ratelimit first;"
echo "      removed from ${GUARDRAIL_PROXY_ID}"
echo "      (100 prompt / 1000 total tokens per minute, shared)"
echo "================================================"

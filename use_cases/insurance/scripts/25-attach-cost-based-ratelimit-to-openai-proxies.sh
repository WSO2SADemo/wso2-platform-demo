#!/bin/bash
set -e

# ========================================
# 25-attach-cost-based-ratelimit-to-openai-proxies.sh
#
# Attaches the `llm-cost` + `llm-cost-based-ratelimit` policy pair to the
# two customer/employee OpenAI-backed LLM proxies, enforcing a real USD
# spend cap. (Correction 2026-10-11: Moesif's per-call cost is NOT
# independent of this — it comes from the x-llm-cost value llm-cost writes;
# with no llm-cost on a proxy, Moesif shows cost 0. Cost visibility alone,
# without a cap, is script 29's job.)
#   - insurance-llmproxy-openai          (customeropenaillmproxy)
#   - insurance-llmproxy-openai-internal (insuranceinternalopenaillmproxy)
#
# Budget, PER PROXY (not shared across the two — each proxy gets its own
# independent counter, since the policy is attached at the LlmProxy level,
# not the shared fullflow-ai-api-openai LlmProvider level):
#   - insurance-llmproxy-openai (customer):           $10/hour + $100/day
#   - insurance-llmproxy-openai-internal (employee):  $15/hour + $50/day
#     (raised from an original $10/hour + $100/day on 2026-09-11 at the
#     user's request — no stated reason for the specific numbers, just a
#     deliberately different cap from the customer proxy for demo
#     purposes)
# consumerBased left at its default (false) on both: one shared counter
# per proxy across all callers of that proxy, not per-GenAI-application.
#
# Policy order in globalPolicies matters and is counterintuitive: per
# WSO2's llm-cost-based-rate-limit.md ("Add this policy first, then add
# the LLM Cost policy after it in the policy list") and llm-cost.md ("must
# be added ... after this policy [rate-limit] in the policy list"), the
# ARRAY order is [llm-cost-based-ratelimit, llm-cost] even though llm-cost
# must *run* first — both are response-phase-only policies, and the
# gateway evaluates response-phase policies in REVERSE array order, so
# putting llm-cost-based-ratelimit first in the array makes llm-cost (last
# in the array) execute first at runtime, calculating x-llm-cost before
# the rate-limit policy reads it.
#
# PARAM SCHEMA SOURCE: fetched live from the Policy Hub public API (same
# endpoint 18-attach-guardrail-policies-to-guardrail-proxy.sh's header
# documents reverse-engineering from the AI Workspace console's JS
# bundle) — GET {policyHubApi}/policies/{name}/versions/1.0/definition,
# Accept: text/yaml. Confirmed 2026-09-11:
#   - llm-cost: parameters.properties is `{}` — no user-configurable
#     params at all, matches its docs page ("no user-configurable
#     parameters"). params: {} below is correct, not a placeholder.
#   - llm-cost-based-ratelimit: required `budgetLimits` (array of
#     {amount, duration}, Go-duration string for duration), optional
#     `consumerBased` (bool, default false). No other top-level params
#     (additionalProperties: false).
#
# Idempotent: GETs each proxy's current globalPolicies, drops any existing
# `llm-cost` / `llm-cost-based-ratelimit` entries and re-adds the current
# desired pair (converge, not append-forever) — every other existing
# policy (e.g. 19-add-cors-to-openai-llm-proxies-in-ai-gw.sh's `cors`) is
# preserved untouched, and the proxy is always redeployed. Unlike script
# 19 (which reconstructs the proxy body from a handful of hardcoded
# fields), this script preserves the FULL fetched body verbatim and only
# strips server-set audit/readonly fields before splicing globalPolicies —
# same approach as 18-attach-guardrail-policies-to-guardrail-proxy.sh — so
# it can't accidentally drop fields like accessControl or resilience that
# might get added to these proxies later.
#
# Prerequisites: 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh
# already run (both proxies exist). 19-add-cors-to-openai-llm-proxies-in-
# ai-gw.sh does NOT need to have run first, but is harmless either way
# since this script preserves whatever globalPolicies already exist.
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

# Per-proxy budgets. Edit here to change either cap.
CUSTOMER_BUDGET_LIMITS_JSON='[{"amount": 10, "duration": "1h"}, {"amount": 100, "duration": "24h"}]'
EMPLOYEE_BUDGET_LIMITS_JSON='[{"amount": 15, "duration": "1h"}, {"amount": 50, "duration": "24h"}]'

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
echo "  Attach llm-cost + llm-cost-based-ratelimit to OpenAI LLM proxies"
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

# Merges llm-cost-based-ratelimit + llm-cost into a proxy's existing
# globalPolicies (dropping any earlier copies of either first) and PUTs
# the full desired config back, then redeploys. $1=proxy_id
attach_cost_cap_to_proxy() {
  local proxy_id=$1 budget_limits_json=$2
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" ]] || fail "LLM proxy '${proxy_id}' not found (HTTP ${http_code}) — ${body_out}"

  local desired_body
  desired_body="$(python3 -c "
import json, sys
proxy = json.loads(sys.argv[1])
budget_limits = json.loads(sys.argv[2])

for k in ('createdAt', 'createdBy', 'updatedAt', 'updatedBy', 'readOnly'):
    proxy.pop(k, None)

existing = [
    p for p in proxy.get('globalPolicies', [])
    if p.get('name') not in ('llm-cost', 'llm-cost-based-ratelimit')
]

proxy['globalPolicies'] = existing + [
    {
        'name': 'llm-cost-based-ratelimit',
        'version': 'v1',
        'params': {
            'budgetLimits': budget_limits,
        },
    },
    {
        'name': 'llm-cost',
        'version': 'v1',
        'params': {},
    },
]

print(json.dumps(proxy))
" "$body_out" "$budget_limits_json")"

  log "Converging '${proxy_id}' (preserving its other existing globalPolicies)"
  result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "'${proxy_id}' converged with llm-cost-based-ratelimit + llm-cost"

  log "Deploying '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "'${proxy_id}' deployed"
}

log "Phase 3: insurance-llmproxy-openai (customer) — \$10/hour + \$100/day"
attach_cost_cap_to_proxy "insurance-llmproxy-openai" "$CUSTOMER_BUDGET_LIMITS_JSON"

log "Phase 4: insurance-llmproxy-openai-internal (employee) — \$15/hour + \$50/day"
attach_cost_cap_to_proxy "insurance-llmproxy-openai-internal" "$EMPLOYEE_BUDGET_LIMITS_JSON"

echo ""
echo "================================================"
echo "  Done. Spend caps attached:"
echo "    - insurance-llmproxy-openai (customer):          \$10/hour + \$100/day"
echo "    - insurance-llmproxy-openai-internal (employee):  \$15/hour + \$50/day"
echo ""
echo "  Once either budget is exceeded within its window, further requests"
echo "  on that proxy get HTTP 429 with x-ratelimit-cost-remaining-dollars"
echo "  in the response headers until the window resets."
echo "================================================"

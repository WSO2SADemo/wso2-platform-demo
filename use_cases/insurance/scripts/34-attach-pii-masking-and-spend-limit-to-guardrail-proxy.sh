#!/bin/bash
set -e
# ========================================
# Adds the two guardrail-lab policies the deploy steps don't create to insurance-guardrail-proxy
# (InsuranceGuardrailProxy) — originally added by hand in the AI Workspace console (README Step 38); ported back
# from the energy pack 2026-12-01 so a fresh insurance deploy gets them too:
#   - pii-masking-regex v1        (Guardrail lab "PII Masking": email, phone, SSN + custom entity POLICY_NUMBER
#                                  HG-[0-9]{6}, matching features/PiiMasking.jsx)
#   - llm-cost-based-ratelimit v1 (Guardrail lab "LLM Spend Limit": 0.001 USD per 5 min, shared by all callers)
# Chain order (same as insurance): prompt-template, pii-masking-regex, semantic-cache, prompt-decorator,
# content-length-guardrail, url-guardrail, llm-cost-based-ratelimit, llm-cost.
# Idempotent: each policy is replaced if present, else inserted at its position; others are left untouched.
# Run after 18/22/29 (they rewrite the chain). Deploy step: guardrail-lab-policies.
# ========================================


SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="insurance"
LLM_PROXY_ID="insurance-guardrail-proxy"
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

echo "================================================"
echo "  Insurance use case — Attach PII masking + spend limit to"
echo "  InsuranceGuardrailProxy"
echo "================================================"

log "Phase 1: Requesting a Platform API access token (client_credentials)"
AP_SCOPES="ap:project:manage ap:llm_provider:manage ap:llm_proxy:manage ap:gateway:manage"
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

log "Phase 3: Confirming LLM proxy '${LLM_PROXY_ID}' exists"
result=$(curl -sk -H "Authorization: Bearer ${PA_TOKEN}" "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
current_body=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "200" ]] || fail "LLM proxy '${LLM_PROXY_ID}' not found (HTTP ${http_code}) — run 16-create-guardrail-llm-proxy-in-ai-gw.sh first."
ok "Proxy '${LLM_PROXY_ID}' confirmed"
echo "$current_body" > /tmp/insurance-guardrail-proxy-current.json

log "Phase 4: Inserting pii-masking-regex and llm-cost-based-ratelimit"
DESIRED_BODY=$(python3 - <<'PYEOF'
import json
with open('/tmp/insurance-guardrail-proxy-current.json') as f:
    proxy = json.load(f)
for k in ('createdAt', 'createdBy', 'updatedAt', 'updatedBy', 'readOnly'):
    proxy.pop(k, None)
pii = {"name": "pii-masking-regex", "version": "v1", "params": {
    "customPIIEntities": [{"piiEntity": "POLICY_NUMBER", "piiRegex": "HG-[0-9]{6}"}],
    "email": True, "phone": True, "ssn": True, "redactPII": False, "jsonPath": "$.messages[-1].content"}}
spend = {"name": "llm-cost-based-ratelimit", "version": "v1", "params": {
    "budgetLimits": [{"amount": 0.001, "duration": "5m"}], "consumerBased": False}}
chain = [p for p in (proxy.get('globalPolicies') or []) if p.get('name') not in (pii['name'], spend['name'])]
names = [p.get('name') for p in chain]
# pii right after prompt-template (masking must see the expanded prompt; before semantic-cache so cached keys hold placeholders)
i = names.index('prompt-template') + 1 if 'prompt-template' in names else 0
chain.insert(i, pii)
names = [p.get('name') for p in chain]
# spend limit just before llm-cost (response phase runs in reverse: llm-cost prices the call first)
j = names.index('llm-cost') if 'llm-cost' in names else len(chain)
chain.insert(j, spend)
proxy['globalPolicies'] = chain
print(json.dumps(proxy))
PYEOF
)
echo "$DESIRED_BODY" | python3 -c "import json,sys; print('[INFO]  chain: ' + ', '.join(p['name'] for p in json.load(sys.stdin)['globalPolicies']))" >&2

result=$(curl -sk -X PUT "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" \
  -H "Authorization: Bearer ${PA_TOKEN}" -H "Content-Type: application/json" \
  -d "$DESIRED_BODY" -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
ok "Proxy '${LLM_PROXY_ID}' updated"

log "Phase 5: Deploying '${LLM_PROXY_ID}' to ${GATEWAY_ID}"
result=$(curl -sk -X POST "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/deployments?projectId=${PROJECT_ID}" \
  -H "Authorization: Bearer ${PA_TOKEN}" -H "Content-Type: application/json" \
  -d "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}" \
  -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "201" ]] || fail "Failed to deploy '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
sleep 5
ok "Deployed '${LLM_PROXY_ID}' to ${GATEWAY_ID} (PII masking + spend limit)"

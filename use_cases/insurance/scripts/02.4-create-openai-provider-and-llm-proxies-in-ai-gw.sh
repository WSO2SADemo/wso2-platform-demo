#!/bin/bash
set -e

# ========================================
# STEP 14c: Create an OpenAI-backed LLM provider (root org) + its own
# customer/employee LLM proxies (insurance project) on the AI Gateway
#
# Sibling of scripts/02-create-and-deploy-ai-api.sh (which creates the
# Mistral-backed `fullflow-ai-api` root-org LLM provider) and
# scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh (which layers the
# Mistral proxies `insurance-llmproxy` / `insurance-llmproxy-internal` on
# top of that provider, in the "insurance" Platform API project). This
# script does the same two-layer thing again, but for a SEPARATE OpenAI
# connection (credentials.json's wso2openAIKey) instead of Mistral — a
# distinct provider + distinct proxies, nothing here touches or replaces
# the existing fullflow-ai-api/insurance-llmproxy* Mistral setup.
#
# LLM *providers* are root-org resources (no projectId on any
# /llm-providers call — see 02-create-and-deploy-ai-api.sh, confirmed
# against the Platform API there), which is what "in the root org" in this
# script's task description means. LLM *proxies* are project-scoped
# (?projectId=insurance on every call) — same as 02.2.
#
# credentials.json groups every OpenAI-related secret this use case owns
# under a single "openAI" object — same shape as the "mistral" object 02/
# 02.2 populate (wso2openAIKey, fullflow_ai_api_llm_provider_key,
# insurnce_app_customer_llm_proxy(_url), insurnce_app_employee_llm_proxy(_url))
# — see use_cases/insurance/README.md's "credentials.json layout".
#
# Creates:
#   - LLM provider "fullflow-ai-api-openai" (root org, template "openai",
#     context /openaiapi), upstream https://api.openai.com, auth
#     Authorization: Bearer <openAI.wso2openAIKey>. Deployed to onprem-ai-gw.
#     Generates a provider API key -> credentials.json's
#     openAI.fullflow_ai_api_llm_provider_key (freshly minted every run,
#     same as mistral.fullflow_ai_api_llm_provider_key in 02 — the Platform
#     API never returns a key's plain value again after creation).
#   - LLM proxy "insurance-llmproxy-openai" (insurance project, context
#     /insurance/customeropenaillmproxy), provider fullflow-ai-api-openai.
#     Key -> credentials.json's openAI.insurnce_app_customer_llm_proxy
#     (+ its full URL, openAI.insurnce_app_customer_llm_proxy_url).
#   - LLM proxy "insurance-llmproxy-openai-internal" (insurance project,
#     context /insurance/insuranceinternalopenaillmproxy), same provider.
#     Key -> credentials.json's openAI.insurnce_app_employee_llm_proxy
#     (+ its full URL, openAI.insurnce_app_employee_llm_proxy_url).
#
# Both proxies always carry the freshly-generated provider key directly on
# provider.auth.value (not just a reference to the provider by id) and
# security.apiKey.valuePrefix=Bearer — see 02.2's ensure_llm_proxy() header
# comment for the full root-cause story of why both of those are required
# (an LLM proxy that only references the provider by id has no working
# outbound auth to the upstream, and a proxy without valuePrefix rejects
# every real Ballerina caller, which always sends "Authorization: Bearer
# <token>", not the raw key).
#
# Nothing here wires these new proxies into insurance_customer_agent /
# insurance_internal_agent's connections.bal — this script only creates
# and deploys the AI Gateway resources and records their keys in
# credentials.json, same scope as 02.2. Wiring an agent to actually call
# through insurance-llmproxy-openai* instead of (or alongside) the Mistral
# proxies is a separate, not-yet-done step.
#
# Prerequisites:
#   - scripts/deployment/13-deploy-ai-gateway.sh already run (onprem-ai-gw
#     Active)
#   - credentials.json has IdentityServer740.applications.AIWorkspace and
#     openAI.wso2openAIKey populated
#
# Idempotent: re-running converges the provider + both proxies to the
# desired config and always redeploys (control-plane push, not a pod
# restart — see 02.2's header), but never re-mints an existing key — if a
# provider/proxy already has a key, credentials.json's existing value is
# left as-is with a warning (same policy as 02 / 02.2).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api-openai"
PROVIDER_CONTEXT="/openaiapi"
PROVIDER_VERSION="v1.0"
PROVIDER_TEMPLATE="openai"
PROVIDER_UPSTREAM_URL="https://api.openai.com"
CRED_PROVIDER_KEY_NAME="openAI.fullflow_ai_api_llm_provider_key"

PROJECT_ID="insurance"
LLM_PROXY_ID="insurance-llmproxy-openai"
LLM_PROXY_CONTEXT="/insurance/customeropenaillmproxy"
CRED_CUSTOMER_PROXY_KEY_NAME="openAI.insurnce_app_customer_llm_proxy"
LLM_PROXY_ID_INTERNAL="insurance-llmproxy-openai-internal"
LLM_PROXY_CONTEXT_INTERNAL="/insurance/insuranceinternalopenaillmproxy"
CRED_EMPLOYEE_PROXY_KEY_NAME="openAI.insurnce_app_employee_llm_proxy"

GATEWAY_ID="onprem-ai-gw"
# Same physical gateway/host:port as 02.2's Mistral proxies — used only to
# build the full proxy URLs recorded in credentials.json below.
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

# Platform API (AI Workspace) tokens come from IS 7.4.0's AIWorkspace app (scripts/lib/idp.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"
AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
OPENAI_KEY=$(read_cred openAI.wso2openAIKey)
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret" "OPENAI_KEY:openAI.wso2openAIKey"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE"
done

BASE_URL="$(idp_base_url)"
TOKEN_URL="${BASE_URL}/oauth2/token"

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

# Dot-path-aware write, mirroring read_cred's dot-path read — a key like
# "openAI.insurnce_app_customer_llm_proxy" auto-vivifies the intermediate
# "openAI" object rather than being written as one literal flat key with a
# dot in its name.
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
echo "  Insurance use case — Step 14c: OpenAI LLM provider + proxies on AI Gateway"
echo "================================================"

# ─── Phase 0: ensure client_credentials grant is enabled on the app ─────────
# Phase 0 (enable client_credentials on the AI-Workspace app) is done by setup-is-identity-resources.sh.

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

# ─── Phase 3: create/update the OpenAI LLM provider (root org) ──────────────
log "Phase 3: Creating/updating LLM provider '${PROVIDER_ID}' (root org, template ${PROVIDER_TEMPLATE})"

# security.apiKey uses Authorization/Bearer — matches how OpenAI's own API
# expects auth, and how ballerinax/ai.openai's ModelProvider sends it
# (same convention as fullflow-ai-api's Mistral provider in
# 02-create-and-deploy-ai-api.sh).
PROVIDER_BODY=$(python3 -c "
import json
print(json.dumps({
    'id': '$PROVIDER_ID',
    'displayName': 'Fullflow AI API (OpenAI)',
    'description': 'OpenAI provider for the insurance use case',
    'context': '$PROVIDER_CONTEXT',
    'version': '$PROVIDER_VERSION',
    'template': '$PROVIDER_TEMPLATE',
    'upstream': {
        'main': {
            'url': '$PROVIDER_UPSTREAM_URL',
            'auth': {'type': 'api-key', 'header': 'Authorization', 'value': 'Bearer $OPENAI_KEY'}
        }
    },
    'accessControl': {'mode': 'allow_all', 'exceptions': []},
    'security': {
        'enabled': True,
        'apiKey': {'enabled': True, 'in': 'header', 'key': 'Authorization', 'valuePrefix': 'Bearer'}
    }
}))
")

result=$(api_get "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
if [[ "$http_code" == "200" ]]; then
  warn "LLM provider '${PROVIDER_ID}' already exists — updating in place"
  result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}" "$PA_TOKEN" "$PROVIDER_BODY")
  http_code=$(cut -d'|' -f1 <<< "$result")
  body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to update LLM provider: HTTP ${http_code} — ${body_out}"
  ok "Updated LLM provider '${PROVIDER_ID}'"
elif [[ "$http_code" == "404" ]]; then
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-providers" "$PA_TOKEN" "$PROVIDER_BODY")
  http_code=$(cut -d'|' -f1 <<< "$result")
  body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to create LLM provider: HTTP ${http_code} — ${body_out}"
  ok "Created LLM provider '${PROVIDER_ID}'"
else
  fail "Unexpected response checking LLM provider '${PROVIDER_ID}': HTTP ${http_code}"
fi

# ─── Phase 4: deploy the provider to the self-hosted AI Gateway ─────────────
log "Phase 4: Deploying '${PROVIDER_ID}' to gateway '${GATEWAY_ID}'"

result=$(api_get "${PLATFORM_API_URL}/gateways" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
body_out=$(cut -d'|' -f2- <<< "$result")
[[ "$http_code" == "200" ]] || fail "Failed to list gateways: HTTP ${http_code} — ${body_out}"
GATEWAY_ACTIVE=$(python3 -c "
import sys, json
d = json.loads(sys.argv[1])
gw = next((g for g in d.get('list', []) if g['id'] == '$GATEWAY_ID'), None)
print(gw['isActive'] if gw else '')
" "$body_out")
[[ "$GATEWAY_ACTIVE" == "True" ]] || fail "Gateway '${GATEWAY_ID}' not found or not Active. Run scripts/deployment/13-deploy-ai-gateway.sh first. Response: ${body_out}"

DEPLOY_NAME="v1-$(date +%s)"
result=$(api_send "POST" "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}/deployments" "$PA_TOKEN" \
  "{\"name\":\"${DEPLOY_NAME}\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
http_code=$(cut -d'|' -f1 <<< "$result")
body_out=$(cut -d'|' -f2- <<< "$result")
[[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to start deployment: HTTP ${http_code} — ${body_out}"
DEPLOYMENT_ID=$(json_field "deploymentId" <<< "$body_out")
[[ -n "$DEPLOYMENT_ID" ]] || fail "Deployment started but no deploymentId returned. Response: ${body_out}"

log "Deployment ${DEPLOYMENT_ID} started, polling for DEPLOYED..."
STATUS="DEPLOYING"
for i in $(seq 1 20); do
  result=$(api_get "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}/deployments/${DEPLOYMENT_ID}" "$PA_TOKEN")
  body_out=$(cut -d'|' -f2- <<< "$result")
  STATUS=$(json_field "status" <<< "$body_out")
  [[ "$STATUS" == "DEPLOYED" || "$STATUS" == "FAILED" ]] && break
  sleep 3
done
[[ "$STATUS" == "DEPLOYED" ]] || fail "Deployment ended in status '${STATUS}'. Response: ${body_out}"
ok "Deployment ${DEPLOYMENT_ID} is DEPLOYED"

# ─── Phase 5: generate the provider's own API key ────────────────────────────
# Only mints if the provider doesn't already have a key — the Platform API
# never returns a key's plain value again after creation, so a re-run that
# finds an existing key leaves credentials.json's existing value alone
# rather than minting an orphaned second key (same policy as 02.2's
# ensure_llm_proxy_api_key(), unlike 02-create-and-deploy-ai-api.sh which
# always mints a fresh one for fullflow-ai-api — that script's own header
# explains why: LLM provider keys have no GET-existing-secret endpoint
# either way, so a first run here is exactly as safe either policy;
# checking first avoids leaving a stale second key active on OpenAI's side
# on repeated re-runs of this specific script).
log "Phase 5: Ensuring LLM provider '${PROVIDER_ID}' has an API key"

result=$(api_get "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}/api-keys" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
[[ "$http_code" == "200" ]] || fail "Failed to list API keys for '${PROVIDER_ID}': HTTP ${http_code} — ${body_out}"
PROVIDER_HAS_KEY=$(python3 -c "
import sys, json
d = json.loads(sys.argv[1])
print('yes' if d.get('count', len(d.get('list', []))) > 0 else 'no')
" "$body_out")

if [[ "$PROVIDER_HAS_KEY" == "yes" ]]; then
  warn "LLM provider '${PROVIDER_ID}' already has an API key — Platform API never returns a key's plain value again, so credentials.json's ${CRED_PROVIDER_KEY_NAME} is left as-is (delete the key via the Platform API first to force a fresh one)"
  FULLFLOW_OPENAI_PROVIDER_KEY=$(read_cred "$CRED_PROVIDER_KEY_NAME")
  [[ -n "$FULLFLOW_OPENAI_PROVIDER_KEY" ]] || fail "'${PROVIDER_ID}' already has a key but credentials.json's ${CRED_PROVIDER_KEY_NAME} is empty — delete the orphaned key via the Platform API and re-run to mint a fresh one recorded here."
else
  KEY_ID="${PROVIDER_ID}-key-$(date +%s)"
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}/api-keys" "$PA_TOKEN" \
    "{\"id\":\"${KEY_ID}\",\"displayName\":\"${PROVIDER_ID} Key\"}")
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to generate API key: HTTP ${http_code} — ${body_out}"
  FULLFLOW_OPENAI_PROVIDER_KEY=$(json_field "apiKey" <<< "$body_out")
  [[ -z "$FULLFLOW_OPENAI_PROVIDER_KEY" ]] && FULLFLOW_OPENAI_PROVIDER_KEY=$(json_field "key" <<< "$body_out")
  [[ -n "$FULLFLOW_OPENAI_PROVIDER_KEY" ]] || fail "API key created but no key value found in response: ${body_out}"
  save_cred "$CRED_PROVIDER_KEY_NAME" "$FULLFLOW_OPENAI_PROVIDER_KEY"
  ok "Generated a new LLM provider API key and saved into credentials.json (${CRED_PROVIDER_KEY_NAME})"
  # A freshly-generated key needs a few seconds to broadcast from Platform
  # API to the gateway before the proxies below (which carry this key
  # directly on provider.auth.value) can authenticate against it — see
  # 02-create-and-deploy-ai-api.sh's Phase 6 for the same finding.
  sleep 8
fi

# ─── Phase 6: "insurance" project — create if missing ────────────────────────
log "Phase 6: Ensuring project '${PROJECT_ID}' exists"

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

# Mints a proxy-scoped API key for an LLM proxy if it doesn't already have
# ANY key — see 02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh's
# ensure_llm_proxy_api_key() for the full rationale (identical logic,
# reused here verbatim).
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

# Creates (or converges, if it already exists) one LLM proxy against the
# OpenAI provider, then always pushes a fresh deployment — same logic as
# 02.2's ensure_llm_proxy(), with FULLFLOW_OPENAI_PROVIDER_KEY /
# PROVIDER_ID in place of that script's Mistral provider/key. $1=id,
# $2=context, $3=displayName, $4=description.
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
    log "LLM proxy '${proxy_id}' already exists — re-applying provider.auth + security (converge, not skip — see 02.2's header)"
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

  # Always push a fresh deployment — a PUT/POST above only updates the
  # declared config, never the running gateway; see 02.2's "DEPLOYING HERE
  # IS A CONTROL-PLANE PUSH" header comment.
  log "Deploying LLM proxy '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "LLM proxy '${proxy_id}' deployed"
}

# ─── Phase 7: customer + employee OpenAI LLM proxies — create/converge + deploy
log "Phase 7: Ensuring LLM proxy '${LLM_PROXY_ID}' exists, is correctly configured, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID" "$LLM_PROXY_CONTEXT" "Insurance Customer OpenAI LLM Proxy" \
  "OpenAI LLM proxy for insurance_customer_agent, in the insurance project"
ensure_llm_proxy_api_key "$LLM_PROXY_ID" "customer-openai-llm-proxy-key" "Insurance Customer OpenAI LLM Proxy Key" "$CRED_CUSTOMER_PROXY_KEY_NAME"
# The URL itself isn't a secret and is fully deterministic from
# host/port/context — always re-saved (unlike the key above, which is
# never re-minted once present).
save_cred "openAI.insurnce_app_customer_llm_proxy_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}/v1"

log "Phase 7b: Ensuring LLM proxy '${LLM_PROXY_ID_INTERNAL}' exists, is correctly configured, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID_INTERNAL" "$LLM_PROXY_CONTEXT_INTERNAL" "Insurance Employee OpenAI LLM Proxy" \
  "OpenAI LLM proxy for the internal, employee/manager insurance_agent flow, in the insurance project"
ensure_llm_proxy_api_key "$LLM_PROXY_ID_INTERNAL" "employee-openai-llm-proxy-key" "Insurance Employee OpenAI LLM Proxy Key" "$CRED_EMPLOYEE_PROXY_KEY_NAME"
save_cred "openAI.insurnce_app_employee_llm_proxy_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT_INTERNAL}/v1"

echo ""
echo "================================================"
echo "  Done."
echo "  LLM provider     : ${PROVIDER_ID} (root org, context ${PROVIDER_CONTEXT})"
echo "  Customer proxy    : ${LLM_PROXY_ID} (insurance project, context ${LLM_PROXY_CONTEXT})"
echo "  Employee proxy    : ${LLM_PROXY_ID_INTERNAL} (insurance project, context ${LLM_PROXY_CONTEXT_INTERNAL})"
echo "  Gateway            : ${GATEWAY_ID}"
echo "  Keys saved to credentials.json:"
echo "    ${CRED_PROVIDER_KEY_NAME}"
echo "    ${CRED_CUSTOMER_PROXY_KEY_NAME} (+ ${CRED_CUSTOMER_PROXY_KEY_NAME}_url)"
echo "    ${CRED_EMPLOYEE_PROXY_KEY_NAME} (+ ${CRED_EMPLOYEE_PROXY_KEY_NAME}_url)"
echo ""
echo "  NOTE: these are new, separate resources from the existing Mistral"
echo "  fullflow-ai-api provider / insurance-llmproxy* proxies — nothing"
echo "  in insurance_customer_agent or insurance_internal_agent has been"
echo "  wired to call through these OpenAI proxies yet."
echo "================================================"

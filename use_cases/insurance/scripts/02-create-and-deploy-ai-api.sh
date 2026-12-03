#!/usr/bin/env bash
# 02-create-and-deploy-ai-api.sh
#
# STEP 2: Create the insurance use case's "AI API" — a Mistral-backed LLM
# provider ("fullflow-ai-api") in the AI Workspace — deploy it to the
# self-hosted AI Gateway (onprem-ai-gw), generate an LLM provider API key,
# and save that key into credentials.json's mistral.fullflow_ai_api_llm_provider_key.
#
# credentials.json groups every Mistral-related secret this use case owns
# under a single "mistral" object (mistral_key,
# fullflow_ai_api_llm_provider_key, insurnce_app_customer_llm_proxy(_url),
# insurnce_app_employee_llm_proxy(_url) — the last four populated by
# scripts/02.2-...sh, not this script) — see
# use_cases/insurance/README.md's "credentials.json layout" for the full
# rationale, and the sibling "openAI" object populated by
# scripts/02.4-...sh.
#
# Auth: the AI Workspace control plane (Platform API) validates Bearer JWTs
# issued by Asgardeo (idp mode) — see
# docs-api-platform/.../platform-api/authentication.md. Rather than a user
# password grant (ROPC silently strips RBAC-authorized custom scopes —
# confirmed live: a password-grant token for admin@demo.choreolabs.com came back with
# only "openid profile email", no ap:* scopes), this script requests a
# client_credentials token directly against the IS AIWorkspace app
# (credentials.json). That app is itself RBAC-authorized for the ap:* scopes
# (see scripts/wso2_component_configurations/setup-is-identity-resources.sh,
# Phase 4/5) — client_credentials issues its own authorized scopes correctly,
# no user-assignment quirks involved. This requires the "client_credentials"
# grant type to be enabled on that app, which this script ensures itself
# (idempotently) rather than assuming it's already on.
#
# Platform API has NO external Ingress (only the AI Workspace UI does — see
# scripts/deployment/12-deploy-ai-workspace.sh) — it's reached purely
# in-cluster. This script opens its own `kubectl port-forward` to reach it
# from the local machine, and tears it down on exit.
#
# Idempotent — safe to re-run: the LLM provider is created if missing or
# updated in place if it already exists (matching the exact accessControl +
# security config this was verified against live), then redeployed and a
# fresh API key is generated every run (LLM provider API keys have no GET-
# existing-secret endpoint, same as OAuth app client secrets — see
# llm-providers.md — so each run mints a new one and overwrites
# mistral.fullflow_ai_api_llm_provider_key in credentials.json).
#
# Guards against silently duplicating a Mistral connection: if
# 'fullflow-ai-api' doesn't exist yet but some OTHER LLM provider already
# uses the mistralai template (e.g. another use case set one up first —
# AI Workspace has no single shared "the Mistral connection", nothing else
# prevents this), Phase 3 warns and interactively asks whether to still
# create a separate, distinctly-named one. Answering yes prompts for a use
# case name + its own Mistral API key, then creates that provider under
# <slug>-ai-api (context /<slug>aiapi) and saves <slug>_mistral_key /
# <slug>_ai_api_llm_provider_key into credentials.json instead of the
# fullflow_ai_api_* keys — keeping each use case's Mistral setup distinct
# rather than overwriting or reusing another one's.
#
# Prerequisites:
#   - scripts/deployment/12-deploy-ai-workspace.sh and
#     scripts/deployment/13-deploy-ai-gateway.sh already run, gateway Active
#   - credentials.json has IdentityServer740.applications.AIWorkspace and
#     mistral.mistral_key
#   - kubectl configured against the cluster running ai-workspace/ai-gw
#
# See use_cases/insurance/README.md for the original step-by-step log this
# was distilled from, including:
#   - the ai-gw-min.yaml router.listener_port/https_port port-binding bug
#     (fixed there, not something this script needs to touch)
#   - why the LLM provider's security scheme is Authorization:Bearer, not
#     X-API-Key (matches how ballerinax/ai.mistral's ModelProvider actually
#     sends its configured token — see insurance_agent/connections.bal)
#   - why routes on this gateway have NO version segment in the URL path
#     (context-only route matching, confirmed against Envoy's live route
#     config)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROVIDER_ID="fullflow-ai-api"
PROVIDER_CONTEXT="/mistralaiapi"
PROVIDER_VERSION="v0.0.2"
PROVIDER_TEMPLATE="mistralai"
# Overridden below if a duplicate Mistral provider is created for a
# different use case (see Phase 3) — otherwise this is where the generated
# LLM provider API key is saved in credentials.json.
CRED_PROVIDER_KEY_NAME="mistral.fullflow_ai_api_llm_provider_key"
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

# Dot-path-aware write, mirroring read_cred's dot-path read — a key like
# "mistral.fullflow_ai_api_llm_provider_key" auto-vivifies the intermediate
# "mistral" object rather than being written as one literal flat key with a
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

# Platform API (AI Workspace) tokens come from IS 7.4.0's AIWorkspace app (scripts/lib/idp.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"
AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
MISTRAL_KEY=$(read_cred mistral.mistral_key)
if [[ -z "$MISTRAL_KEY" || "$MISTRAL_KEY" == your-* ]]; then
  # Mistral is optional (the demo runs on OpenAI, script 02.4); 02.2 skips the Mistral proxies too.
  warn "credentials.json mistral.mistral_key not set: skipping the Mistral provider"
  exit 0
fi

for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret" "MISTRAL_KEY:mistral.mistral_key"; do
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
echo "  Insurance use case — Step 2: create + deploy the AI API"
echo "================================================"

# ─── Phase 0: ensure client_credentials grant is enabled on the app ─────────
# Phase 0 (enable client_credentials on the AI-Workspace app) is done by setup-is-identity-resources.sh.

# ─── Phase 1: Platform API access token ──────────────────────────────────────
log "Phase 1: Requesting a Platform API access token (client_credentials)"

AP_SCOPES="ap:llm_provider:manage ap:llm_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage"
TOKEN_RESP=$(curl -sk -X POST "${TOKEN_URL}" \
  -u "${AIW_CLIENT_ID}:${AIW_CLIENT_SECRET}" \
  -d "grant_type=client_credentials" \
  --data-urlencode "scope=${AP_SCOPES}")
PA_TOKEN=$(json_field "access_token" <<< "$TOKEN_RESP")
[[ -n "$PA_TOKEN" && "$PA_TOKEN" != "None" ]] || fail "Could not obtain a Platform API token. Response: ${TOKEN_RESP}"
GRANTED_SCOPE=$(json_field "scope" <<< "$TOKEN_RESP")
[[ "$GRANTED_SCOPE" == *"ap:llm_provider:manage"* ]] || fail "Token issued but missing ap:llm_provider:manage — is IS's AIWorkspace app authorized/role-assigned for it? (setup-is-identity-resources.sh). Granted scope: '${GRANTED_SCOPE}'"
ok "Obtained Platform API token (scope: ${GRANTED_SCOPE})"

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

# ─── Phase 3: create/update the LLM provider ─────────────────────────────────
log "Phase 3: Creating/updating LLM provider '${PROVIDER_ID}'"

# security.apiKey uses Authorization/Bearer (NOT X-API-Key) because
# ballerinax/ai.mistral's ModelProvider always sends
# "Authorization: Bearer <token>" (auth: {token: apiKey} -> http BearerTokenConfig,
# see model-provider.bal init()) — confirmed live, this is what
# insurance_agent/connections.bal's mistralModelprovider actually emits.
PROVIDER_BODY=$(python3 -c "
import json
print(json.dumps({
    'id': '$PROVIDER_ID',
    'displayName': 'Fullflow AI API',
    'description': 'Mistral AI provider for the insurance agent',
    'context': '$PROVIDER_CONTEXT',
    'version': '$PROVIDER_VERSION',
    'template': '$PROVIDER_TEMPLATE',
    'upstream': {
        'main': {
            'url': 'https://api.mistral.ai',
            'auth': {'type': 'api-key', 'header': 'Authorization', 'value': 'Bearer $MISTRAL_KEY'}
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
else
  # '${PROVIDER_ID}' itself doesn't exist yet — but before creating a brand
  # new Mistral provider, check whether some OTHER use case has already
  # registered one (same template, different id). AI Workspace has no
  # concept of "the" Mistral connection — every use case that runs a script
  # like this one creates its own named LLM provider entry, even though
  # they'd all hit the exact same upstream (api.mistral.ai) — so nothing
  # stops two use cases from ending up with two redundant provider entries
  # for the same underlying account. Hit this for real in this environment:
  # a provider named "mistralprovider" already existed, created by a
  # different Asgardeo application than this script's AIWorkspace one.
  result=$(api_get "${PLATFORM_API_URL}/llm-providers" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to list existing LLM providers: HTTP ${http_code} — ${body_out}"
  OTHER_MISTRAL=$(python3 -c "
import sys, json
d = json.loads(sys.argv[1])
matches = [p for p in d.get('list', []) if p.get('template') == '$PROVIDER_TEMPLATE' and p.get('id') != '$PROVIDER_ID']
print(json.dumps(matches))
" "$body_out")

  if [[ "$OTHER_MISTRAL" != "[]" ]]; then
    warn "A Mistral-backed LLM provider already exists, created outside this script:"
    python3 -c "
import json
for p in json.loads('''$OTHER_MISTRAL'''):
    print(f\"           id={p['id']}  displayName={p.get('displayName','')}\")
" >&2
    echo "" >&2
    read -r -p "Create a SEPARATE Mistral provider for a specific use case anyway? [y/N]: " CREATE_DUP
    if [[ ! "$CREATE_DUP" =~ ^[Yy] ]]; then
      warn "Not creating '${PROVIDER_ID}' as a second, redundant Mistral provider."
      warn "Point insurance_agent's wso2gwURL at the existing provider's own"
      warn "deployed context instead, or re-run and answer yes if this use"
      warn "case genuinely needs its own isolated instance."
      exit 0
    fi

    read -r -p "Use case name (used to name this provider and its credentials.json keys, e.g. 'insurance'): " USECASE_NAME
    [[ -n "$USECASE_NAME" ]] || fail "Use case name is required to create a distinctly-named provider."
    USECASE_SLUG=$(echo "$USECASE_NAME" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')
    [[ -n "$USECASE_SLUG" ]] || fail "Use case name must contain at least one letter or digit."

    read -r -s -p "Mistral API key for '${USECASE_NAME}': " USECASE_MISTRAL_KEY
    echo ""
    [[ -n "$USECASE_MISTRAL_KEY" ]] || fail "A Mistral API key is required."

    PROVIDER_ID="${USECASE_SLUG}-ai-api"
    PROVIDER_CONTEXT="/${USECASE_SLUG}aiapi"
    MISTRAL_KEY="$USECASE_MISTRAL_KEY"
    CRED_MISTRAL_KEY_NAME="${USECASE_SLUG}_mistral_key"
    CRED_PROVIDER_KEY_NAME="${USECASE_SLUG}_ai_api_llm_provider_key"

    save_cred "$CRED_MISTRAL_KEY_NAME" "$USECASE_MISTRAL_KEY"
    ok "Saved ${CRED_MISTRAL_KEY_NAME} into ${CREDENTIALS_FILE}"

    # Rebuild against the new id/context/key — the earlier PROVIDER_BODY was
    # built with the original (already-in-use) PROVIDER_ID/PROVIDER_CONTEXT.
    PROVIDER_BODY=$(python3 -c "
import json
print(json.dumps({
    'id': '$PROVIDER_ID',
    'displayName': '${USECASE_NAME} AI API',
    'description': 'Mistral AI provider for the ${USECASE_NAME} use case',
    'context': '$PROVIDER_CONTEXT',
    'version': '$PROVIDER_VERSION',
    'template': '$PROVIDER_TEMPLATE',
    'upstream': {
        'main': {
            'url': 'https://api.mistral.ai',
            'auth': {'type': 'api-key', 'header': 'Authorization', 'value': 'Bearer $MISTRAL_KEY'}
        }
    },
    'accessControl': {'mode': 'allow_all', 'exceptions': []},
    'security': {
        'enabled': True,
        'apiKey': {'enabled': True, 'in': 'header', 'key': 'Authorization', 'valuePrefix': 'Bearer'}
    }
}))
")
    ok "Will create '${PROVIDER_ID}' (context ${PROVIDER_CONTEXT}) as a separate provider for '${USECASE_NAME}'"
  fi

  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-providers" "$PA_TOKEN" "$PROVIDER_BODY")
  http_code=$(cut -d'|' -f1 <<< "$result")
  body_out=$(cut -d'|' -f2- <<< "$result")
  [[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to create LLM provider: HTTP ${http_code} — ${body_out}"
  ok "Created LLM provider '${PROVIDER_ID}'"
fi

# ─── Phase 4: deploy to the self-hosted AI Gateway ───────────────────────────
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

# ─── Phase 5: generate an LLM provider API key ───────────────────────────────
log "Phase 5: Generating an LLM provider API key"

KEY_ID="${PROVIDER_ID}-key-$(date +%s)"
result=$(api_send "POST" "${PLATFORM_API_URL}/llm-providers/${PROVIDER_ID}/api-keys" "$PA_TOKEN" \
  "{\"id\":\"${KEY_ID}\",\"displayName\":\"${PROVIDER_ID} Key\"}")
http_code=$(cut -d'|' -f1 <<< "$result")
body_out=$(cut -d'|' -f2- <<< "$result")
[[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to generate API key: HTTP ${http_code} — ${body_out}"
API_KEY=$(json_field "apiKey" <<< "$body_out")
[[ -z "$API_KEY" ]] && API_KEY=$(json_field "key" <<< "$body_out")
[[ -n "$API_KEY" ]] || fail "API key created but no key value found in response: ${body_out}"
ok "Generated a new LLM provider API key"

save_cred "$CRED_PROVIDER_KEY_NAME" "$API_KEY"
ok "Saved key into ${CREDENTIALS_FILE} (${CRED_PROVIDER_KEY_NAME})"

# ─── Phase 6: smoke test through the gateway Service ─────────────────────────
log "Phase 6: Smoke-testing the deployed provider"

# A freshly-generated key needs a few seconds to broadcast from Platform API
# to the gateway (see the 201 response's own wording: "API key created and
# broadcasted to gateways") — hit this for real: an immediate smoke test call
# 401s even though the exact same call succeeds moments later.
sleep 8

# NOTE: no version segment in the path — routes on this gateway are
# registered by context only (regex ^${PROVIDER_CONTEXT}(?:/.*)?$, confirmed
# against Envoy's live route config), the version field is metadata only.
#
# model must match whatever's actually included in this Mistral account's
# plan, not just any valid model id — confirmed live 2026-09-06 that model
# access is a hard per-model gate on the Free plan (mistral-small-latest
# 429s with x-ratelimit-limit-req-minute: 0, i.e. "not in this plan", not
# an actual rate limit), same finding connections.bal's own comment
# documents. ministral-8b-latest is what's confirmed working — keep this
# in sync with connections.bal's model argument (mistral:MINISTRAL_8B_LATEST).
TEST_URL="https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443${PROVIDER_CONTEXT}/v1/chat/completions"
if kubectl get ns ai-gw &>/dev/null; then
  TEST_STATUS=$(kubectl run "ai-api-smoketest-$(date +%s)" --rm -i --restart=Never --image=curlimages/curl:8.10.1 -n ai-gw --quiet -- \
    curl -sk -o /dev/null -w "%{http_code}" -X POST "$TEST_URL" \
    -H "Authorization: Bearer ${API_KEY}" \
    -H "Content-Type: application/json" \
    -d '{"model":"ministral-8b-latest","messages":[{"role":"user","content":"Reply with just the word OK"}]}' 2>/dev/null || true)
  if [[ "$TEST_STATUS" == "200" ]]; then
    ok "Smoke test passed — HTTP 200 from ${TEST_URL}"
  else
    warn "Smoke test returned HTTP ${TEST_STATUS:-<none>} — check gateway logs if this isn't 200"
  fi
else
  warn "Namespace 'ai-gw' not found — skipping smoke test"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  LLM provider : ${PROVIDER_ID} (context ${PROVIDER_CONTEXT})"
echo "  Gateway      : ${GATEWAY_ID}"
echo "  Data-plane URL (in-cluster): https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443${PROVIDER_CONTEXT}/v1/chat/completions"
echo "  Auth header  : Authorization: Bearer <${CRED_PROVIDER_KEY_NAME}>"
echo "  Key saved to : credentials.json (${CRED_PROVIDER_KEY_NAME})"
echo ""
echo "  NOTE: this key is freshly generated every run (Platform API never"
echo "  returns an existing key's plain value on GET — no way to reuse one)."
if [[ "$CRED_PROVIDER_KEY_NAME" == "mistral.fullflow_ai_api_llm_provider_key" ]]; then
echo "  Neither insurance_customer_agent nor insurance_internal_agent read this"
echo "  provider key directly — they call through insurance-llmproxy/"
echo "  insurance-llmproxy-internal instead (scripts/02.2-...sh), using each"
echo "  proxy's own key (credentials.json's mistral.insurnce_app_customer_llm_proxy /"
echo "  mistral.insurnce_app_employee_llm_proxy). This freshly-generated provider"
echo "  key only matters to whatever creates/converges those proxies next."
echo "  (integration/insurance_agent-retired — the original combined package,"
echo "  no longer deployed — is the one exception that ever read this key"
echo "  directly, back when it existed.)"
else
echo "  This was created as a separate, distinctly-named provider — wire"
echo "  ${CRED_PROVIDER_KEY_NAME} into whichever use case's config needs it."
fi
echo "================================================"

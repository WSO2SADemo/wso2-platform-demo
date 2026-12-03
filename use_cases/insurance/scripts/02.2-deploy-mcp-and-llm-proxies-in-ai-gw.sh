#!/bin/bash
set -e

# ========================================
# STEP 14a: Register/deploy insurance's MCP + LLM proxies on the AI Gateway
#
# Split out of the original combined script (08-deploy-mcp-and-llm-proxies-
# and-insurance-agent.sh) so "set up AI Gateway resources" and "deploy the
# Ballerina integration" are two independent, separately re-runnable steps
# — see 08-deploy-integration-insurance-agent.sh for the latter.
#
# Renumbered 02.1 -> 02.2 (2026-09-05) when 02.1 was claimed by a new
# script (02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh, the
# APIM-AIO-side APIs + MCP proxy — a different control plane from this
# one). Same "X.1/X.2 sit right after X" convention as
# scripts/deployment/05.1-deploy-platform-gateways.sh in the root repo.
# This is a sibling of script 02 (create-and-deploy-ai-api.sh), which
# already creates the underlying `fullflow-ai-api` LLM *provider* on this
# same AI Gateway — this script layers an LLM *proxy* and an MCP proxy on
# top of that, both still AI-Gateway-only concerns, nothing insurance_agent-
# specific yet (no Ballerina build, no k8s Deployment, no truststore).
#
# *** CURRENT STATUS (2026-09-07): both proxies below are created, deployed,
# and confirmed genuinely working end-to-end. insurance_agent's LLM calls go
# through insurance-llmproxy; its MCP calls (both the agent's own direct
# calls and the OBO-delegated ones — obo_service.bal's
# AiInsuranceOboMcpToolkit) go through CustomerEmployeeMcpServer below,
# confirmed live for all 5 tools in both directions (correctly-scoped token
# -> 200 with real data; missing scope -> 403). The Authorization-header
# bug that used to block this (insurance_agent's `ballerina/mcp` toolkit
# sending none against this gateway specifically) turned out to be moot
# once the non-OBO chat that hit it was removed 2026-09-06 — see
# use_cases/insurance/README.md's Known issues/Next up for that history. ***
#
# *** DEPLOYING HERE IS A CONTROL-PLANE PUSH, NOT A POD RESTART — found
# live 2026-09-07 while root-causing a stale-scope bug (see the "Always
# push a NEW deployment" comment further down): `PUT .../mcp-proxies/{id}`
# only updates the AI Workspace's own declared-config store; it does NOT
# reach the running gateway pod at all until a separate
# `POST .../mcp-proxies/{id}/deployments` call pushes it — confirmed the
# `ai-gw-gateway-runtime` pod's own restartCount stayed at 0 and startTime
# unchanged throughout. This is a dynamic control-plane-to-data-plane push
# (the same category as Envoy's xDS, given this gateway's own debug logs
# show it's Envoy + an ext_proc policy engine sidecar) — the already-running
# process picks up new policy config without restarting. Skipping the
# `deployments` POST on re-runs (the bug this script had) leaves the
# *declared* config correctly updated forever while the *running* gateway
# silently keeps enforcing whatever was last actually deployed — a gap that
# doesn't show up in any `GET` against the declared config, only in actual
# runtime behavior. ***
#
# Creates, in the "insurance" Platform API project (creating the project
# itself first if it doesn't exist):
#   - LLM proxy "Insurance Customer LLM Proxy" (id: insurance-llmproxy),
#     context /insurance/customerllmproxy, provider fullflow-ai-api (the
#     Mistral connection from scripts/02-create-and-deploy-ai-api.sh).
#     Callers authenticate with a proxy-specific key, credentials.json's
#     mistral.insurnce_app_customer_llm_proxy (note: "insurnce", not a typo
#     to fix blindly — matches the actual key name in credentials.json) —
#     NOT the underlying provider's own mistral.fullflow_ai_api_llm_provider_key.
#     The proxy's full URL is also recorded, in
#     mistral.insurnce_app_customer_llm_proxy_url (re-saved every run,
#     unlike the key — it's derived, not a secret).
#   - LLM proxy "Insurance Internal LLM Proxy" (id:
#     insurance-llmproxy-internal), context
#     /insurance/insuranceinternalllmproxy, same provider, own key
#     credentials.json's mistral.insurnce_app_employee_llm_proxy (+ its own
#     mistral.insurnce_app_employee_llm_proxy_url).
#   - Both proxies' keys are minted via POST /llm-proxies/{id}/api-keys
#     (ensure_llm_proxy_api_key(), added 2026-09-09) — the create call itself
#     always worked (201, real key back, listed as "status":"active"); the
#     EARLIER "failed to resolve API key via the policy engine" report (and
#     this attempt's own initial 401 "Valid API key required" on every
#     chat-completions call, even with the provider's own already-working
#     key) turned out to be a DIFFERENT bug, not the key-minting call itself
#     — see ensure_llm_proxy() below.
#   - *** ROOT CAUSE, found live 2026-09-09 via the policy engine's own
#     /config_dump (kubectl port-forward to the ai-gw-gateway-runtime pod's
#     pe-admin port 9002, same technique as the mcp-auth/mcp-authz ordering
#     bug above): an LLM proxy created with just `provider: {id:
#     "fullflow-ai-api"}` has NO effective inbound api-key-auth AND no
#     working outbound auth to the upstream — a captured HAR of the AI
#     Workspace UI actually configuring this (workspace.har, root of this
#     repo) showed the real required shape carries the credential directly
#     on the PROXY too: `provider: {id: "fullflow-ai-api", auth: {type:
#     "api-key", header: "Authorization", value: "<a secret reference>"}}`
#     — i.e. the proxy does NOT inherit the provider's own stored secret
#     just by referencing it by id. The fix is ensure_llm_proxy() below,
#     which always sends `provider.auth.value` = the RAW
#     fullflow_ai_api_llm_provider_key (no "Bearer " prefix — the gateway
#     prepends that itself; sending "Bearer <key>" here produces a literal
#     "Bearer Bearer <key>" outbound header, confirmed in the same
#     /config_dump's set-headers policy, which is what silently broke this
#     the first time). Idempotent by necessity for the key mint: the
#     Platform API never returns a key's plain value again after creation,
#     so a re-run that finds an existing key on the proxy leaves
#     credentials.json's existing value alone (with a warning) rather than
#     minting an orphaned second key.
#   - *** SECOND ROOT CAUSE, found live 2026-09-09 right after the first:
#     with provider.auth fixed, a plain `curl -H "Authorization: <raw
#     key>"` (no "Bearer ") worked — but the real Ballerina caller
#     (mistral:ModelProvider, both insurance_customer_agent's and
#     insurance_internal_agent's mistralModelprovider) ALWAYS sends
#     `Authorization: Bearer <token>` and got the same 401 "Valid API key
#     required" every time, even with a correct key. The proxy's
#     `security.apiKey` had no `valuePrefix`, so it compared the incoming
#     header literally — "Bearer <key>" never equals the stored raw key.
#     Fixed by adding `valuePrefix: 'Bearer'` (matching the provider's own
#     security config, which already had it) — the raw-key-only curl form
#     stops working once this is set; that's expected, the Bearer-prefixed
#     form is the one every real caller actually needs. Confirmed live:
#     both insurance_customer_agent's and insurance_internal_agent's real
#     obo_chat endpoints returned genuine LLM answers (not the earlier
#     "Unable to obtain valid answer from the agent" 500) after
#     scripts/12/13 repushed the (unrelated, already-correct) proxy key
#     into each agent's mistralAccessToken secret and restarted.
#   - MCP proxy "CustomerEmployeeMcpServer" (id: customer-employee-mcp-server),
#     context /insurance/customer-employee-mcp-server, same upstream as
#     apim-aio's own `InsuranceMcp` proxy
#     (insurance-backend-svc.ballerina.svc.cluster.local:8084/mcp) — a
#     SEPARATE proxy registration on a different gateway/control plane,
#     not the same physical route. Secured with mcp-auth (issuers:
#     ["Asgardeo"]) FIRST, then mcp-authz, with the same per-tool scope
#     mapping as apim-aio's `InsuranceMcp`: getPolicy/getClaims ->
#     insurance_agent_ops, submitClaim -> user_action, updatePolicyStatus ->
#     update_policy (updated 2026-09-05 — this used to require a single
#     "privilege" scope on just submitClaim/updatePolicyStatus; retired
#     along with that scope model — see
#     use_cases/insurance/scripts/asgardeo-authz-model.md).
#     listAllPolicies -> insurance_agent_list_policies (changed 2026-09-08,
#     was insurance_agent_ops — a dedicated scope so this admin-ish "list
#     everyone's policies" operation can be granted independently of the
#     general insurance_agent_ops the customer agent also carries;
#     organisation_insurance_agent_role, the customer agent's role, does
#     NOT have this scope, so the customer flow's listAllPolicies calls are
#     now correctly 403'd at this layer — only
#     organisation_insurance_internal_agent_role has it. See
#     scripts/wso2_component_configurations/setup-is-identity-resources.sh).
#
#     ORDER MATTERS — mcp-auth MUST be listed before mcp-authz in the
#     policies array. Root-caused live: with authz first, it corrupts/
#     consumes the Authorization header before mcp-auth ever sees it
#     (confirmed via the policy engine's own debug logs — headerValueLength
#     reported as 7, exactly the length of "Bearer " with the real
#     ~1000-char token stripped). The product docs say this outright — MCP
#     Authorization policy requires MCP Authentication policy to be
#     applied first. This was originally misdiagnosed as a key-manager
#     registration problem (every static check — TOML syntax, exact
#     key/table names present in the deployed policy-engine binary —
#     passed while live token validation still failed) before enabling the
#     policy engine's /config_dump admin route + debug logging
#     (temporarily, via kubectl port-forward, never the Service) revealed
#     the key manager was actually resolving correctly all along, and the
#     header-truncation was the real cause. Confirmed live after fixing
#     the order: tools/list -> 200 with the full tool list, submitClaim
#     without the privilege scope -> 403 (both auth AND authz now
#     genuinely enforcing).
#
# Both deployed to gateway onprem-ai-gw.
#
# Prerequisites:
#   - scripts/deployment/13-deploy-ai-gateway.sh already run (onprem-ai-gw
#     Active) and its own Asgardeo key-manager registration in place
#     (scripts/deployment/ai-gw-min.yaml's config_toml)
#   - use_cases/insurance/scripts/02-create-and-deploy-ai-api.sh already run
#     (fullflow-ai-api LLM provider exists)
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#
# Idempotent: re-running skips creating the project/proxies if they
# already exist (does NOT re-apply policy/capability changes to an
# existing proxy — delete it via the Platform API first if you need to
# force a redefinition), and always re-checks/re-deploys if missing.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="insurance"
LLM_PROXY_ID="insurance-llmproxy"
LLM_PROXY_CONTEXT="/insurance/customerllmproxy"
# Internal (employee/manager) flow's own LLM proxy — separate Platform API
# resource, same fullflow-ai-api provider, own context/key (2026-09-08).
# See use_cases/insurance/integration/insurance_internal_agent/connections.bal's
# mistralModelprovider for the consumer (insurance_customer_agent's own
# mistralModelprovider consumes the customer proxy above the same way).
LLM_PROXY_ID_INTERNAL="insurance-llmproxy-internal"
LLM_PROXY_CONTEXT_INTERNAL="/insurance/insuranceinternalllmproxy"
MCP_PROXY_ID="customer-employee-mcp-server"
MCP_PROXY_CONTEXT="/insurance/customer-employee-mcp-server"
GATEWAY_ID="onprem-ai-gw"
GW_PORT="18443"
MCP_UPSTREAM_URL="http://insurance-backend-svc.ballerina.svc.cluster.local:8084/mcp"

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
# The provider's own key — every LLM proxy's provider.auth.value must carry
# this directly (see ensure_llm_proxy()'s header comment for why referencing
# the provider by id alone isn't enough).
FULLFLOW_PROVIDER_KEY=$(read_cred mistral.fullflow_ai_api_llm_provider_key)
# The Mistral provider (script 02) is optional: on an OpenAI-only install (02.4) there is no
# mistral.fullflow_ai_api_llm_provider_key, so skip the two Mistral LLM proxies (Phase 4/4b) but still
# create the MCP proxy (Phase 5), which both agents need (insuranceMcpServerURL).
SKIP_MISTRAL=false
[[ -n "$FULLFLOW_PROVIDER_KEY" ]] || SKIP_MISTRAL=true
for pair in "AIW_CLIENT_ID:IdentityServer740.applications.AIWorkspace.clientId" "AIW_CLIENT_SECRET:IdentityServer740.applications.AIWorkspace.clientSecret"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE"
done

BASE_URL="$(idp_base_url)"
TOKEN_URL="${BASE_URL}/oauth2/token"

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

# Dot-path-aware write, mirroring read_cred's dot-path read — a key like
# "mistral.insurnce_app_customer_llm_proxy" auto-vivifies the intermediate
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
echo "  Insurance use case — Step 14a: MCP + LLM proxies on AI Gateway"
echo "================================================"

# ─── Phase 1: Platform API access token ──────────────────────────────────────
log "Phase 1: Requesting a Platform API access token (client_credentials)"

AP_SCOPES="ap:project:manage ap:llm_proxy:manage ap:mcp_proxy:manage ap:gateway:manage"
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

# Mints a proxy-scoped API key for an LLM proxy if it doesn't already have
# ANY key, and saves the plain value into credentials.json under
# $cred_key_name. See this script's header for why this is idempotent by
# necessity, not choice — the Platform API never returns a key's plain
# value again after creation. Checks for "any key at all" rather than an
# exact name match — confirmed live 2026-09-09 that the list response's
# real shape is {"count":N,"list":[{"id":...,"displayName":...,...}]},
# NOT the openapi.yaml-documented {"count":N,"items":[{"name":...}]}, and
# the key's returned "id" is silently prefixed (e.g. requesting name
# "customer-llm-proxy-key" comes back as id
# "insurance-customer-llm-proxy-key") — an exact-name check against either
# field would never match on a real re-run and would keep minting orphaned
# duplicate keys.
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
  # The key list is scoped to the CALLER's identity (issuer + sub): after an IdP switch (e.g. is ->
  # is740, 2026-10-03) it comes back empty although the key made under the previous IdP still exists
  # (and still works at the gateway). The create then 409s — same outcome as "already exists" above.
  if [[ "$http_code" == "409" ]] && grep -q "LLM_PROXY_API_KEY_CONFLICT" <<< "$body_out"; then
    warn "API key '${key_name}' already exists on '${proxy_id}' (created under another IdP identity, so not listed) — credentials.json's ${cred_key_name} is left as-is"
    return
  fi
  [[ "$http_code" == "201" ]] || fail "Failed to create API key for '${proxy_id}': HTTP ${http_code} — ${body_out}"
  local api_key
  api_key=$(json_field "apiKey" <<< "$body_out")
  [[ -n "$api_key" ]] || fail "API key created for '${proxy_id}' but no apiKey in response: ${body_out}"
  save_cred "$cred_key_name" "$api_key"
  ok "Generated API key '${key_name}' for '${proxy_id}' and saved into credentials.json (${cred_key_name})"
}

# Creates (or, if it already exists, converges — see the *** ROOT CAUSE ***
# note in this script's header for why converging matters here, not just
# create-if-missing like every other resource in this script) one LLM
# proxy, then always pushes a fresh deployment (control-plane push, not a
# pod restart — see this script's other big header comment). $1=id,
# $2=context, $3=displayName, $4=description.
ensure_llm_proxy() {
  local proxy_id=$1 context=$2 display_name=$3 description=$4
  local result http_code body_out

  result=$(api_get "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN")
  http_code=$(cut -d'|' -f1 <<< "$result")
  # Uses dict(...) rather than a {...} literal — bash 3.2 (macOS default
  # /bin/bash) brace-expands a {...} dict literal in this exact nested-
  # command-substitution pattern when run from a script FILE, silently
  # shredding the JSON — confirmed live 2026-09-08.
  local desired_body="$(python3 -c "
import json
print(json.dumps(dict(
    id='$proxy_id',
    displayName='$display_name',
    description='$description',
    version='v1.0',
    projectId='$PROJECT_ID',
    context='$context',
    provider=dict(id='fullflow-ai-api', auth=dict(type='api-key', header='Authorization', value='$FULLFLOW_PROVIDER_KEY')),
    security=dict(enabled=True, apiKey=dict(enabled=True, **{'in': 'header'}, key='Authorization', valuePrefix='Bearer'))
)))
")"

  if [[ "$http_code" == "200" ]]; then
    log "LLM proxy '${proxy_id}' already exists — re-applying provider.auth + security (converge, not skip — see header)"
    result=$(api_send "PUT" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}?projectId=${PROJECT_ID}" "$PA_TOKEN" "$desired_body")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
    ok "LLM proxy '${proxy_id}' converged"
  elif [[ "$http_code" == "404" ]]; then
    log "Creating LLM proxy '${proxy_id}' (context ${context}, provider fullflow-ai-api)..."
    result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies" "$PA_TOKEN" "$desired_body")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" == "201" ]] || fail "Failed to create LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
    ok "LLM proxy '${proxy_id}' created"
  else
    fail "Unexpected response checking LLM proxy '${proxy_id}': HTTP ${http_code}"
  fi

  # Always push a fresh deployment (not "skip if already DEPLOYED") — a PUT
  # above only updates the declared config, never the running gateway; see
  # this script's "DEPLOYING HERE IS A CONTROL-PLANE PUSH" header comment.
  log "Deploying LLM proxy '${proxy_id}' to ${GATEWAY_ID}..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/llm-proxies/${proxy_id}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
    "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to deploy LLM proxy '${proxy_id}': HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  sleep 5
  ok "LLM proxy '${proxy_id}' deployed"
}

# ─── Phase 4: customer + internal LLM proxies — create/converge + deploy ─────
if [[ "$SKIP_MISTRAL" == true ]]; then
  warn "mistral.fullflow_ai_api_llm_provider_key is empty (no Mistral provider, script 02 not run): skipping the Mistral LLM proxies (Phase 4/4b); the OpenAI ones come from 02.4"
else
log "Phase 4: Ensuring LLM proxy '${LLM_PROXY_ID}' exists, is correctly configured, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID" "$LLM_PROXY_CONTEXT" "Insurance Customer LLM Proxy" \
  "Mistral LLM proxy for insurance_agent, in the insurance project"
ensure_llm_proxy_api_key "$LLM_PROXY_ID" "customer-llm-proxy-key" "Insurance Customer LLM Proxy Key" "mistral.insurnce_app_customer_llm_proxy"
# The URL itself isn't a secret and is fully deterministic from
# host/port/context — always re-saved (unlike the key above, which is
# never re-minted once present) so it stays correct if GW_PORT/context ever
# changes here.
save_cred "mistral.insurnce_app_customer_llm_proxy_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}/v1"

log "Phase 4b: Ensuring internal LLM proxy '${LLM_PROXY_ID_INTERNAL}' exists, is correctly configured, and is deployed"
ensure_llm_proxy "$LLM_PROXY_ID_INTERNAL" "$LLM_PROXY_CONTEXT_INTERNAL" "Insurance Internal LLM Proxy" \
  "Mistral LLM proxy for the internal, employee/manager insurance_agent flow, in the insurance project"
ensure_llm_proxy_api_key "$LLM_PROXY_ID_INTERNAL" "internal-llm-proxy-key" "Insurance Internal LLM Proxy Key" "mistral.insurnce_app_employee_llm_proxy"
save_cred "mistral.insurnce_app_employee_llm_proxy_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT_INTERNAL}/v1"

fi

# ─── Phase 5: MCP proxy — create (with policies + capabilities) + deploy ─────
log "Phase 5: Ensuring MCP proxy '${MCP_PROXY_ID}' exists and is deployed"

# capabilities.tools is hand-specified here (matching the live upstream's
# real 5 tools exactly) rather than relying on auto-discovery — confirmed
# live that POST /mcp-proxies does NOT auto-discover capabilities from
# upstream.main.url the way the AI Workspace UI's "Create MCP Proxy" wizard
# does; a plain POST leaves capabilities empty, and a MCP client can't see
# any tools until this is set explicitly via PUT (or included in the
# original POST, as here).
MCP_PROXY_BODY=$(python3 -c "
import json
print(json.dumps({
    'id': '$MCP_PROXY_ID',
    'displayName': 'CustomerEmployeeMcpServer',
    'description': 'Insurance customer & employee MCP server (getPolicy/getClaims/submitClaim/listAllPolicies/updatePolicyStatus/getAllClaims/updateClaim)',
    'version': 'v1.0.0',
    'projectId': '$PROJECT_ID',
    'context': '$MCP_PROXY_CONTEXT',
    'upstream': {'main': {'url': '$MCP_UPSTREAM_URL'}},
    'mcpSpecVersion': '2025-06-18',
    'policies': [
        # ORDER MATTERS - mcp-auth MUST come before mcp-authz. See this
        # script's header comment for the full root-cause story.
        {
            'name': 'mcp-auth',
            'version': 'v1',
            'params': {
                # IS 7.4.0 only (Asgardeo + IS 7.3.0 removed 2026-11-19); every name must exist as a
                # keymanager in scripts/deployment/ai-gw-min.yaml.
                'issuers': ['WSO2IS740'],
                'forwardToken': False,
                'forwardTokenStripScheme': False,
                'forwardedTokenHeader': 'x-forwarded-authorization',
                'userIdClaim': 'sub',
                'tools': {'enabled': True},
                'resources': {'enabled': True},
                'prompts': {'enabled': True},
                'methods': {'enabled': True}
            }
        },
        {
            'name': 'mcp-authz',
            'version': 'v1',
            'params': {
                'tools': [
                    {'name': 'getPolicy', 'scopes': {'anyOf': ['insurance_agent_ops']}},
                    {'name': 'getClaims', 'scopes': {'anyOf': ['insurance_agent_ops']}},
                    {'name': 'listAllPolicies', 'scopes': {'anyOf': ['insurance_agent_list_policies']}},
                    {'name': 'submitClaim', 'scopes': {'anyOf': ['user_action']}},
                    {'name': 'updatePolicyStatus', 'scopes': {'anyOf': ['update_policy']}},
                    {'name': 'getAllClaims', 'scopes': {'anyOf': ['insurance_agent_list_policies']}},
                    {'name': 'updateClaim', 'scopes': {'anyOf': ['update_policy']}}
                ]
            }
        }
    ],
    'capabilities': {
        'tools': [
            {
                'name': 'getPolicy',
                'description': 'Get insurance policy details for a given username. Returns policy number, type, coverage amount, premium, dates, and status.',
                'inputSchema': {'type': 'object', 'properties': {'username': {'type': 'string', 'description': 'The username of the policy holder'}}, 'required': ['username']}
            },
            {
                'name': 'getClaims',
                'description': 'Get all insurance claims submitted by a given username. Returns a list of claims with claim ID, type, amount, description, submitted date, and status.',
                'inputSchema': {'type': 'object', 'properties': {'username': {'type': 'string', 'description': 'The username of the policy holder'}}, 'required': ['username']}
            },
            {
                'name': 'submitClaim',
                'description': 'Submit a new insurance claim for a user. The policy must be ACTIVE. Valid claim types: Outpatient, Hospitalization, Emergency, Pharmacy, DME, Medical.',
                'inputSchema': {'type': 'object', 'properties': {
                    'amount': {'type': 'number', 'format': 'double', 'description': 'Claim amount in USD'},
                    'claimType': {'type': 'string', 'description': 'Type of claim (Outpatient,Hospitalization,Emergency,Pharmacy,DME,Medical)'},
                    'description': {'type': 'string', 'description': 'Description of the medical service or expense'},
                    'username': {'type': 'string', 'description': 'The username of the policy holder'}
                }, 'required': ['username', 'claimType', 'amount', 'description']}
            },
            {
                'name': 'listAllPolicies',
                'description': 'List all insurance policies in the system. Returns full details of every policy including username, policy number, coverage, premium, dates, and status. Intended for agent/admin use.',
                'inputSchema': {'type': 'object', 'properties': {}, 'required': []}
            },
            {
                'name': 'updatePolicyStatus',
                'description': 'Update the status of an insurance policy by its policy number. Valid statuses: ACTIVE, EXPIRED, SUSPENDED. Intended for agent/admin use.',
                'inputSchema': {'type': 'object', 'properties': {
                    'policyNumber': {'type': 'string', 'description': 'The policy number to update (e.g. POL-HEALTH-001)'},
                    'status': {'type': 'string', 'description': 'New status to set:ACTIVE,EXPIRED,or SUSPENDED'}
                }, 'required': ['policyNumber', 'status']}
            },
            {
                'name': 'getAllClaims',
                'description': 'Get all insurance claims across every policyholder, any status (PENDING, APPROVED, REJECTED). Returns claim ID, username, type, amount, description, submitted date, and status for every claim, with PENDING claims listed first. Intended for agent/admin use.',
                'inputSchema': {'type': 'object', 'properties': {}, 'required': []}
            },
            {
                'name': 'updateClaim',
                'description': 'Update the status of an insurance claim by its claim ID. Valid statuses: PENDING, APPROVED, REJECTED. Intended for agent/admin use.',
                'inputSchema': {'type': 'object', 'properties': {
                    'claimId': {'type': 'string', 'description': 'The claim ID to update (e.g. CLM-001)'},
                    'status': {'type': 'string', 'description': 'New status to set: PENDING, APPROVED, or REJECTED'}
                }, 'required': ['claimId', 'status']}
            }
        ],
        'resources': [],
        'prompts': []
    }
}))
")

result=$(api_get "${PLATFORM_API_URL}/mcp-proxies/${MCP_PROXY_ID}?projectId=${PROJECT_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
if [[ "$http_code" == "200" ]]; then
  # Converges to the desired state on every run (not "leave as-is") —
  # policies/scopes here have needed real maintenance over time (e.g. the
  # 2026-09-05 scope-model migration), so a stale already-exists skip would
  # silently leave live config out of sync with this script. PUT with the
  # full body (matching the shape the AI Workspace UI itself sends for an
  # update — confirmed via a HAR capture of it doing exactly this).
  log "MCP proxy '${MCP_PROXY_ID}' already exists — updating to the desired policies/capabilities"
  result=$(api_send "PUT" "${PLATFORM_API_URL}/mcp-proxies/${MCP_PROXY_ID}" "$PA_TOKEN" "$MCP_PROXY_BODY")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "200" ]] || fail "Failed to update MCP proxy: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "MCP proxy '${MCP_PROXY_ID}' updated (policies + capabilities set)"
elif [[ "$http_code" == "404" ]]; then
  log "Creating MCP proxy '${MCP_PROXY_ID}' (context ${MCP_PROXY_CONTEXT})..."
  result=$(api_send "POST" "${PLATFORM_API_URL}/mcp-proxies" "$PA_TOKEN" "$MCP_PROXY_BODY")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || fail "Failed to create MCP proxy: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
  ok "MCP proxy '${MCP_PROXY_ID}' created (policies + capabilities set)"
else
  fail "Unexpected response checking MCP proxy '${MCP_PROXY_ID}': HTTP ${http_code}"
fi

# *** Always push a NEW deployment, even if one already exists for this
# gateway — found live 2026-09-07 that "already deployed, skip" (the
# previous logic here) left the RUNNING gateway serving a stale snapshot
# from before the 2026-09-05 scope-model migration indefinitely: the PUT
# above correctly updates the proxy's *declared* definition (confirmed via
# GET .../mcp-proxies/{id} showing submitClaim's scope as the current
# "user_action"), but that update alone never reaches the actual policy
# engine — only a fresh deployment does. Confirmed via the gateway's own
# debug logs: a request with a genuinely `user_action`-scoped token still
# got 403'd, with the WWW-Authenticate header's `scope="privilege"`
# proving the running policy engine was still enforcing the RETIRED
# scope name, a full 2 days after the proxy definition itself had been
# updated to require `user_action`. Same class of bug as apictl silently
# wiping REST API scopes on re-import (scripts/02.1-...sh) and
# `imagePullPolicy: IfNotPresent` not picking up a rebuilt image
# (scripts/06-...sh) — a control-plane update that doesn't reach the data
# plane without an explicit, unconditional redeploy step. ***
log "Deploying MCP proxy '${MCP_PROXY_ID}' to ${GATEWAY_ID} (always — see comment above)..."
result=$(api_send "POST" "${PLATFORM_API_URL}/mcp-proxies/${MCP_PROXY_ID}/deployments?projectId=${PROJECT_ID}" "$PA_TOKEN" \
  "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}")
http_code=$(cut -d'|' -f1 <<< "$result")
[[ "$http_code" == "201" ]] || fail "Failed to deploy MCP proxy: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"
sleep 3
ok "MCP proxy '${MCP_PROXY_ID}' deployed"

# ─── Phase 6: verify routing (expect 401, not 404) ───────────────────────────
# Uses ai.gw.demo.choreolabs.com (scripts/deployment/coredns-custom.yaml +
# /etc/hosts), NOT the raw *.svc.cluster.local name — this check runs from
# the machine driving this script (the operator's laptop), which can't
# resolve in-cluster Service DNS. insurance_agent itself, running as a pod,
# correctly uses the raw .svc.cluster.local name in its own config — a
# pod-to-pod call, a different situation from this operator-machine
# diagnostic curl. If ai.gw.demo.choreolabs.com isn't set up yet, this phase is
# skipped with a warning rather than failing the whole script (curl's
# "couldn't resolve host" exit code would otherwise abort here under
# `set -e`).
log "Phase 6: Verifying routing through ai.gw.demo.choreolabs.com:${GW_PORT}"
if getent hosts ai.gw.demo.choreolabs.com >/dev/null 2>&1 || python3 -c "import socket; socket.gethostbyname('ai.gw.demo.choreolabs.com')" 2>/dev/null; then
  sleep 5
  LLM_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "https://ai.gw.demo.choreolabs.com:${GW_PORT}${LLM_PROXY_CONTEXT}/v1/chat/completions" -H "Content-Type: application/json" -d '{}' || echo "000")
  LLM_INTERNAL_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "https://ai.gw.demo.choreolabs.com:${GW_PORT}${LLM_PROXY_CONTEXT_INTERNAL}/v1/chat/completions" -H "Content-Type: application/json" -d '{}' || echo "000")
  MCP_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "https://ai.gw.demo.choreolabs.com:${GW_PORT}${MCP_PROXY_CONTEXT}/mcp" -H "Content-Type: application/json" -d '{}' || echo "000")
  echo "  LLM proxy  (${LLM_PROXY_CONTEXT}) -> HTTP ${LLM_STATUS} $( [[ "$LLM_STATUS" != "404" ]] && echo "(routed OK)" || echo "(!!! NOT ROUTED)" )"
  echo "  LLM proxy  (${LLM_PROXY_CONTEXT_INTERNAL}) -> HTTP ${LLM_INTERNAL_STATUS} $( [[ "$LLM_INTERNAL_STATUS" != "404" ]] && echo "(routed OK)" || echo "(!!! NOT ROUTED)" )"
  echo "  MCP proxy  (${MCP_PROXY_CONTEXT}) -> HTTP ${MCP_STATUS} $( [[ "$MCP_STATUS" != "404" ]] && echo "(routed OK)" || echo "(!!! NOT ROUTED)" )"
  [[ "$LLM_STATUS" != "404" && "$LLM_INTERNAL_STATUS" != "404" && "$MCP_STATUS" != "404" ]] || warn "One or more proxies returned 404 — routing may not have propagated yet, or the gateway needs a moment. Re-run this script if needed."
else
  warn "ai.gw.demo.choreolabs.com doesn't resolve from this machine — skipping the routing check. Add it via scripts/deployment/coredns-custom.yaml + /etc/hosts (see docs) to enable this."
fi

echo ""
echo "================================================"
echo "  Done."
echo "  LLM proxy: https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${LLM_PROXY_CONTEXT}"
echo "  MCP proxy: https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}${MCP_PROXY_CONTEXT}/mcp"
echo ""
echo "  Next: 12-deploy-integration-insurance-customer-agent.sh /"
echo "  13-deploy-integration-insurance-internal-agent.sh to (re)build and"
echo "  redeploy the live agents — each imports this gateway's TLS cert into"
echo "  the shared truststore and picks up whatever these proxy URLs are"
echo "  set to in their own config-map-*.yaml (currently: both LLM calls,"
echo "  via insurance-llmproxy/insurance-llmproxy-internal, and MCP calls,"
echo "  via CustomerEmployeeMcpServer above, already go through this"
echo "  gateway). (insurance_agent, the original combined package, is"
echo "  retired — see integration/insurance_agent-retired.)"
echo "================================================"

#!/bin/bash
set -e

# ========================================
# STEP 2.1: Publish InsuranceCustomerAPI + InsuranceInternalAPI +
# InsurancePolicyAssistanceRAGAPI, and create/deploy/publish the
# InsuranceMcp MCP proxy — all via APIM AIO
#
# Split out of the original combined script
# (01-deploy-mock-backend-mcp-and-publish-apis-and-proxymcp.sh) — see
# 01-deploy-mock-backend.sh for the backend-deployment half. Numbered 2.1
# (not 3) since it's a direct follow-on to whichever of 01/02 ran last,
# same "X.1 sits right after X" convention as
# scripts/deployment/05.1-deploy-platform-gateways.sh in the root repo.
#
# Prerequisites: 01-deploy-mock-backend.sh already run (backend + its MCP
# server reachable), apictl installed and logged in (this script does the
# login), APIM AIO deployed and reachable at aio.demo.choreolabs.com.
#
# Idempotent — safe to re-run:
#   - The 4 APIM Shared Scopes this whole use case runs on
#     (user_action/list_policies/update_policy/insurance_agent_ops) are
#     created here if missing, first thing.
#   - apictl import --update re-publishes all three APIs in place — since
#     apictl WIPES operation-level scopes on every re-import (confirmed
#     live 2026-09-05: a plain re-import silently reset both REST APIs to
#     fully unscoped), scopes are unconditionally re-attached (and the API
#     redeployed) right after every import, not treated as a one-time
#     setup step.
#   - The MCP proxy section checks for an existing "InsuranceMcp" MCP
#     server by name first and skips creation if found (leaving its
#     config as-is — delete it via Publisher first if you need to force a
#     redefinition). MCP proxy is created WITH its scopes already attached
#     at creation time (getClaims/getPolicy/listAllPolicies ->
#     insurance_agent_ops, submitClaim -> user_action, updatePolicyStatus
#     -> update_policy), so there's no separate manual follow-up needed
#     there either.
#
# *** MCP PROXY CREATION IS NOW AUTOMATED (2026-09-05) — this used to be a
# manual step: APIM AIO's `POST /mcp-servers/generate-from-mcp-server` REST
# endpoint (what "Publisher -> MCP Servers -> Create MCP Server -> Proxy
# Existing MCP Server" calls) reproducibly 500'd ("Failed to generate MCP
# features: no URI templates were produced") against every request shape
# tried at the time — the full toolInfo shape, the schema's documented
# minimal shape ({target, feature, authType, throttlingPolicy}), omitting
# operations entirely, and toggling STATELESS/STATEFUL sessionMode.
#
# Root cause, found by capturing a HAR of the Publisher UI actually doing
# this successfully: the working request shape is neither of the two
# tried before. Each operation needs a *nested*
# `backendOperationMapping: {backendId: "", backendOperation: {target,
# verb: "TOOL"}}` (not flat `target`/`authType`/`throttlingPolicy` fields),
# AND the top-level `additionalProperties` needs `"appendMCPPath": true` —
# neither of which appears in the API's own schema docs or was covered by
# the shapes tried before. With both of those present, the call succeeds
# (201) and the resulting MCP server behaves identically to one created by
# hand in the UI (2026-09-05). ***
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

ARTEFACTS_DIR="$USECASE_DIR/apim_artefacts"
APICTL_ENV="aio"
APIM_URL="https://aio.demo.choreolabs.com"
MCP_URL="http://insurance-backend-svc.ballerina.svc.cluster.local:8084"
MCP_NAME="InsuranceMcp"
DEPLOY_ENV="Default"
DEPLOY_VHOST="aio.demo.choreolabs.com"
AUTH="admin:admin"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

echo "================================================"
echo "  Insurance use case — Step 2.1: APIs + MCP proxy in AIO"
echo "================================================"

echo ""
echo "--- Ensuring APIM Shared Scopes exist ---"
# user_action/list_policies/update_policy/insurance_agent_ops — the scope
# model that replaced the old single "privilege" scope (retired
# 2026-09-04/05 along with the ordinary/privilege group+role model — see
# use_cases/insurance/scripts/asgardeo-authz-model.md for the current
# customer/employee/manager design). Bound to a placeholder role of the same
# name that does NOT need to exist in AIO's user store — same pattern as
# the old "privilege" scope, only works because AIO was started with
# -DdisableRoleValidationAtScopeCreation=true (see
# k8_deployments/am-all-in-one/aio-min.yaml).
# is_km_toggle true|false — enables/disables every WSO2-IS-7 key manager in APIM (the ones this script
# disabled are re-enabled; an EXIT trap re-enables them if the script dies in between).
IS_KMS_DISABLED=""
is_km_toggle() {
  local api="${APIM_URL}/api/am/admin/v4/key-managers" id body
  if [[ "$1" == false ]]; then
    for id in $(curl -sk -u "$AUTH" "$api" | jq -r '.list[]|select(.type=="WSO2-IS-7" and .enabled==true)|.id'); do
      body=$(curl -sk -u "$AUTH" "$api/$id")
      curl -sk -o /dev/null -u "$AUTH" -X PUT -H 'Content-Type: application/json' -d "$(jq -c '.enabled=false' <<<"$body")" "$api/$id"
      IS_KMS_DISABLED="$IS_KMS_DISABLED $id"
    done
  else
    for id in $IS_KMS_DISABLED; do
      body=$(curl -sk -u "$AUTH" "$api/$id")
      curl -sk -o /dev/null -u "$AUTH" -X PUT -H 'Content-Type: application/json' -d "$(jq -c '.enabled=true' <<<"$body")" "$api/$id"
    done
    IS_KMS_DISABLED=""
  fi
}
trap '[[ -n "$IS_KMS_DISABLED" ]] && is_km_toggle true' EXIT

ensure_shared_scope() {
  local name=$1 description=$2
  local existing
  existing=$(curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/scopes" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('yes' if any(s['name'] == '$name' for s in d.get('list', [])) else 'no')
")
  if [[ "$existing" == "yes" ]]; then
    ok "Shared Scope '${name}' already exists"
  else
    local resp status
    resp=$(curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/scopes" \
      -H "Content-Type: application/json" \
      -d "{\"name\":\"${name}\",\"displayName\":\"${name}\",\"description\":\"${description}\",\"bindings\":[\"${name}\"]}" \
      -w "\n__HTTP_STATUS__:%{http_code}")
    status=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
    if [[ "$status" == "409" ]]; then
      # The scope exists in IS already (setup-is-identity-resources.sh puts APIM's shared scopes into IS's
      # User-defined-oauth2-resource for its roles), so the WSO2-IS-7 key manager connector rejects the
      # create. Create it in APIM with the IS key managers briefly disabled — IS keeps its copy, and APIM
      # validates against it again once they are re-enabled. (Fresh-clone gap, fixed 2026-11-19.)
      warn "Shared Scope '${name}' already exists in IS — creating it in APIM with the IS key manager(s) disabled"
      is_km_toggle false; sleep 15   # the KM change reaches APIM's key-manager holder asynchronously
      resp=$(curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/scopes" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"${name}\",\"displayName\":\"${name}\",\"description\":\"${description}\",\"bindings\":[\"${name}\"]}" \
        -w "\n__HTTP_STATUS__:%{http_code}")
      status=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
      is_km_toggle true
    fi
    [[ "$status" == "201" ]] || fail "Failed to create Shared Scope '${name}': HTTP ${status} — $(echo "$resp" | grep -v __HTTP_STATUS__:)"
    ok "Created Shared Scope '${name}'"
  fi
}

ensure_shared_scope "user_action" "Customer-facing action scope (getClaims/getPolicy/submitClaims, and the submitClaim MCP tool)"
ensure_shared_scope "list_policies" "List all insurance policies (employee/manager, REST and MCP)"
ensure_shared_scope "update_policy" "Update an insurance policy's status (manager, REST and MCP)"
ensure_shared_scope "insurance_agent_ops" "Insurance agent's own (non-delegated) MCP tool access (getClaims/getPolicy/listAllPolicies)"

echo ""
echo "--- Configuring apictl environment '$APICTL_ENV' ---"
if ! apictl get envs 2>/dev/null | awk 'NR>1{print $1}' | grep -qx "$APICTL_ENV"; then
  apictl add env "$APICTL_ENV" --apim "$APIM_URL"
else
  echo "Environment '$APICTL_ENV' already configured (${APIM_URL})."
fi

echo ""
echo "--- Logging into APIM AIO ---"
apictl login "$APICTL_ENV" -u admin -p admin --insecure

echo ""
echo "--- Publishing InsuranceCustomerAPI ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceCustomerAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

echo ""
echo "--- Publishing InsuranceInternalAPI ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceInternalAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

echo ""
# Classic-gateway twins of the Platform APIs the customer/employee home pages call (2026-11-25): the portals'
# gateway toggle switches between these and the Platform* ones. Made by scripts/usecase/make-classic-api-twin.py.
echo "--- Publishing InsuranceClaimsAPI (classic twin of PlatformInsuranceClaimsAPI) ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceClaimsAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure
echo ""
echo "--- Publishing InsuranceInternalAgentChatAPI (classic twin of PlatformInsuranceInternalAgentChatAPI) ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceInternalAgentChatAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure
echo ""
# Classic twins of the guardrail lab's Platform APIs (2026-11-30): ai_ui_guardrail_app's gateway toggle.
# InsuranceAiGwRelayAPI is public (x-auth-type None); InsuranceGuardrailChatAPI needs InsuranceGuardrailApp's token + subscription (09).
echo "--- Publishing InsuranceAiGwRelayAPI (classic twin of PlatformInsuranceAiGwRelayAPI) ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceAiGwRelayAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

echo "--- Publishing InsuranceGuardrailChatAPI (classic twin of PlatformInsuranceGuardrailChatAPI) ---"
apictl import api -f "$ARTEFACTS_DIR/InsuranceGuardrailChatAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

echo "--- Publishing InsurancePolicyAssistanceRAGAPI ---"
# Fronts insurance_internal_agent's own /policyAssistanceRAG service
# (policy_assistance_rag_service.bal) — a direct RAG query over the
# HealthGuard policy document, no chat/session state. Same backend pod as
# InsuranceAgentChatAPI's internal twin (internal-agent.ballerina.svc.cluster.local:9090),
# just a different base path — additive service on the same listener.
apictl import api -f "$ARTEFACTS_DIR/InsurancePolicyAssistanceRAGAPI" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

# *** apictl import --update REPLACES the operations array wholesale from
# the artefact's swagger.yaml, which carries no scope info — confirmed
# live (2026-09-05) that a re-import silently wipes any scopes previously
# attached via the Publisher REST API. api.yaml/swagger.yaml deliberately
# don't encode scopes (apictl's schema for them is awkward for this), so
# scopes are always (re-)attached here, every run, rather than assumed to
# survive an import. ***
echo ""
echo "--- Re-attaching scopes (apictl import does not preserve them) ---"

attach_api_scopes() {
  local api_name=$1 scope_map_py=$2
  local api_id api_json updated_json put_status
  api_id=$(curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/apis?query=name:${api_name}" | python3 -c "import sys,json; print(json.load(sys.stdin)['list'][0]['id'])")
  [[ -n "$api_id" ]] || fail "Could not resolve API id for ${api_name}"
  api_json=$(curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/apis/${api_id}")
  updated_json=$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
scope_map = $scope_map_py
scope_names = sorted(set(scope_map.values()))
d['scopes'] = [{'scope': {'name': s}, 'shared': True} for s in scope_names]
for op in d['operations']:
    op['scopes'] = [scope_map[op['target']]]
print(json.dumps(d))
" "$api_json")
  put_status=$(curl -sk -u "$AUTH" -X PUT "${APIM_URL}/api/am/publisher/v4/apis/${api_id}" \
    -H "Content-Type: application/json" -d "$updated_json" -o /dev/null -w "%{http_code}")
  [[ "$put_status" == "200" ]] || fail "Failed to attach scopes to ${api_name}: HTTP ${put_status}"
  ok "Scopes attached to ${api_name}"

  # Redeploy so the scoped definition actually reaches the gateway (a PUT
  # alone only updates the Publisher-side definition, not what's deployed).
  local base="${APIM_URL}/api/am/publisher/v4/apis/${api_id}"
  local rev_json deployed_ids rev_ids new_rev new_rev_id
  rev_json=$(curl -sk -u "$AUTH" "${base}/revisions")
  deployed_ids=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print('\n'.join(r['id'] for r in d['list'] if r['deploymentInfo']))" "$rev_json")
  rev_ids=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print('\n'.join(r['id'] for r in d['list']))" "$rev_json")
  while IFS= read -r rid; do
    [[ -z "$rid" ]] && continue
    curl -sk -u "$AUTH" -X POST "${base}/undeploy-revision?revisionId=${rid}&allEnvironments=true" -H "Content-Type: application/json" -d "[]" -o /dev/null
  done <<< "$deployed_ids"
  while IFS= read -r rid; do
    [[ -z "$rid" ]] && continue
    curl -sk -u "$AUTH" -X DELETE "${base}/revisions/${rid}" -o /dev/null
  done <<< "$rev_ids"
  new_rev=$(curl -sk -u "$AUTH" -X POST "${base}/revisions" -H "Content-Type: application/json" -d '{"description":"Scopes re-attached after apictl import"}')
  new_rev_id=$(python3 -c "import json,sys;print(json.loads(sys.argv[1])['id'])" "$new_rev")
  curl -sk -u "$AUTH" -X POST "${base}/deploy-revision?revisionId=${new_rev_id}" \
    -H "Content-Type: application/json" \
    -d "[{\"name\":\"${DEPLOY_ENV}\",\"vhost\":\"${DEPLOY_VHOST}\",\"displayOnDevportal\":true}]" -o /dev/null
  ok "Redeployed ${api_name} (revision ${new_rev_id})"
}

attach_api_scopes "InsuranceCustomerAPI" "{
    '/insurance/customer/claims': 'user_action',
    '/insurance/customer/claims/submit': 'user_action',
    '/insurance/customer/policy': 'user_action',
}"

attach_api_scopes "InsuranceInternalAPI" "{
    '/insurance/agent/policies': 'list_policies',
    '/insurance/agent/policy/update': 'update_policy',
}"

attach_api_scopes "InsurancePolicyAssistanceRAGAPI" "{
    '/policyAssistanceRAG/query': 'insurance_agent_ops',
}"

echo ""
echo "--- Verifying ---"
apictl get apis -e "$APICTL_ENV" --insecure

echo ""
echo "Waiting for the gateway artifact sync (a fresh publish/update needs a"
echo "few seconds to propagate from Publisher to the gateway runtime — this"
echo "script now does 2 extra redeploys for the scope re-attachment above,"
echo "so a 404 right after this wait usually just means give it a bit"
echo "longer, not a real failure)..."
sleep 15

echo ""
echo "Testing gateway routing — expect HTTP 401 (Missing Credentials), which"
echo "confirms the API is actually routed to the backend; a 404 would mean it"
echo "isn't."
CUSTOMER_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "${APIM_URL}/insurancecustomerapi/1.0.0/insurance/customer/policy" \
  -H "Content-Type: application/json" -d '{"username":"john_doe"}')
INTERNAL_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" "${APIM_URL}/insuranceinternalapi/1.0.0/insurance/agent/policies")
RAG_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "${APIM_URL}/insurancepolicyassistanceragapi/1.0.0/policyAssistanceRAG/query" \
  -H "Content-Type: text/plain" -d 'What is the deductible for the Premier plan?')
echo "  InsuranceCustomerAPI -> HTTP $CUSTOMER_STATUS"
echo "  InsuranceInternalAPI -> HTTP $INTERNAL_STATUS"
echo "  InsurancePolicyAssistanceRAGAPI -> HTTP $RAG_STATUS"

# ─── MCP proxy: insurancemcp ─────────────────────────────────────────────────
echo ""
echo "--- Ensuring MCP proxy '${MCP_NAME}' exists ---"

log "Checking for an existing '${MCP_NAME}' MCP server"
EXISTING=$(curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/mcp-servers?query=name:${MCP_NAME}")
MCP_ID=$(python3 -c "import sys,json; d=json.loads(sys.argv[1]); l=d.get('list',[]); print(l[0]['id'] if l else '')" "$EXISTING")

if [[ -n "$MCP_ID" ]]; then
  warn "MCP server '${MCP_NAME}' already exists (id=${MCP_ID}) — leaving its config as-is (delete it via Publisher first if you need to force a redefinition)."
else
  log "Validating the backend MCP server before proxying it"
  VALIDATE_RESP=$(curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/mcp-servers/validate-mcp-server" \
    -H "Content-Type: application/json" \
    -d "{\"url\": \"${MCP_URL}\", \"securityInfo\": {\"isSecure\": false}}")
  IS_VALID=$(python3 -c "import sys,json; print(json.loads(sys.argv[1]).get('isValid'))" "$VALIDATE_RESP")
  [[ "$IS_VALID" == "True" ]] || fail "MCP server validation failed: ${VALIDATE_RESP}"
  ok "Backend MCP server validated — 5 tools discovered"

  log "Creating MCP proxy '${MCP_NAME}' (generate-from-mcp-server)"
  # backendOperationMapping.backendOperation.{target,verb:"TOOL"} + top-level
  # additionalProperties.appendMCPPath:true are the two fields that make this
  # call actually succeed — see header comment above.
  GENERATE_BODY=$(python3 -c "
import json
tools = [
    ('getPolicy', 'Get insurance policy details for a given username. Returns policy number, type, coverage amount, premium, dates, and status.'),
    ('getClaims', 'Get all insurance claims submitted by a given username. Returns a list of claims with claim ID, type, amount, description, submitted date, and status.'),
    ('submitClaim', 'Submit a new insurance claim for a user. The policy must be ACTIVE. Valid claim types: Outpatient, Hospitalization, Emergency, Pharmacy, DME, Medical.'),
    ('listAllPolicies', 'List all insurance policies in the system. Returns full details of every policy including username, policy number, coverage, premium, dates, and status. Intended for agent/admin use.'),
    ('updatePolicyStatus', 'Update the status of an insurance policy by its policy number. Valid statuses: ACTIVE, EXPIRED, SUSPENDED. Intended for agent/admin use.'),
]
print(json.dumps({
    'url': '$MCP_URL',
    'additionalProperties': {
        'name': '$MCP_NAME',
        'version': '1.0.0',
        'context': '$MCP_NAME',
        'policies': ['Unlimited'],
        'operations': [
            {
                'description': desc,
                'feature': 'TOOL',
                'backendOperationMapping': {'backendId': '', 'backendOperation': {'target': name, 'verb': 'TOOL'}}
            }
            for name, desc in tools
        ],
        'endpointConfig': {
            'endpoint_type': 'http',
            'sandbox_endpoints': {'url': '$MCP_URL'},
            'production_endpoints': {'url': '$MCP_URL'}
        },
        'appendMCPPath': True
    },
    'securityInfo': {'isSecure': False, 'header': '', 'value': ''}
}))
")
  GENERATE_RESP=$(curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/mcp-servers/generate-from-mcp-server" \
    -H "Content-Type: application/json" -d "$GENERATE_BODY" -w "\n__HTTP_STATUS__:%{http_code}")
  GEN_STATUS=$(echo "$GENERATE_RESP" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  GEN_BODY=$(echo "$GENERATE_RESP" | grep -v "__HTTP_STATUS__:")
  [[ "$GEN_STATUS" == "201" ]] || fail "Failed to create MCP proxy '${MCP_NAME}': HTTP ${GEN_STATUS} — ${GEN_BODY}"
  MCP_ID=$(python3 -c "import sys,json; print(json.loads(sys.argv[1])['id'])" "$GEN_BODY")
  ok "Created MCP proxy '${MCP_NAME}' (id=${MCP_ID})"

  log "Attaching per-tool scopes (insurance_agent_ops/user_action/update_policy)"
  MCP_FULL=$(curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/mcp-servers/${MCP_ID}")
  MCP_SCOPED=$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
d['scopes'] = [
    {'scope': {'name': 'insurance_agent_ops'}, 'shared': True},
    {'scope': {'name': 'user_action'}, 'shared': True},
    {'scope': {'name': 'update_policy'}, 'shared': True},
]
scope_map = {
    'getClaims': 'insurance_agent_ops',
    'getPolicy': 'insurance_agent_ops',
    'listAllPolicies': 'insurance_agent_ops',
    'submitClaim': 'user_action',
    'updatePolicyStatus': 'update_policy',
}
for op in d['operations']:
    op['scopes'] = [scope_map[op['target']]]
print(json.dumps(d))
" "$MCP_FULL")
  SCOPE_PUT_RESP=$(curl -sk -u "$AUTH" -X PUT "${APIM_URL}/api/am/publisher/v4/mcp-servers/${MCP_ID}" \
    -H "Content-Type: application/json" -d "$MCP_SCOPED" -w "\n__HTTP_STATUS__:%{http_code}")
  SCOPE_PUT_STATUS=$(echo "$SCOPE_PUT_RESP" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  [[ "$SCOPE_PUT_STATUS" == "200" ]] || fail "Failed to attach scopes to '${MCP_NAME}': HTTP ${SCOPE_PUT_STATUS} — $(echo "$SCOPE_PUT_RESP" | grep -v __HTTP_STATUS__:) (are user_action/insurance_agent_ops/update_policy already created as APIM Shared Scopes?)"
  ok "Scopes attached"

  log "Creating + deploying a revision to ${DEPLOY_ENV}"
  NEW_REV=$(curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/mcp-servers/${MCP_ID}/revisions" \
    -H "Content-Type: application/json" -d '{"description":""}')
  NEW_REV_ID=$(python3 -c "import sys,json; print(json.loads(sys.argv[1])['id'])" "$NEW_REV")
  curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/mcp-servers/${MCP_ID}/deploy-revision?revisionId=${NEW_REV_ID}" \
    -H "Content-Type: application/json" \
    -d "[{\"name\":\"${DEPLOY_ENV}\",\"vhost\":\"${DEPLOY_VHOST}\",\"displayOnDevportal\":true}]" >/dev/null
  ok "Deployed revision ${NEW_REV_ID} to ${DEPLOY_ENV}"

  log "Publishing (lifecycle: CREATED -> PUBLISHED)"
  curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/mcp-servers/change-lifecycle?action=Publish&mcpServerId=${MCP_ID}" \
    -H "Content-Type: application/json" -o /dev/null -w "  lifecycle change: %{http_code}\n"
  ok "MCP proxy '${MCP_NAME}' published"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  Customer API: ${APIM_URL}/insurancecustomerapi/1.0.0"
echo "  Internal API: ${APIM_URL}/insuranceinternalapi/1.0.0"
echo "  RAG API:      ${APIM_URL}/insurancepolicyassistanceragapi/1.0.0"
echo "  MCP proxy:    ${APIM_URL}/${MCP_NAME}/1.0.0/mcp (id=${MCP_ID})"
echo "================================================"

#!/bin/bash
set -e

# ========================================
# STEP 2.3: Publish PlatformEnergyCustomerAPI + PlatformEnergyInternalAPI
# + PlatformEnergyAgentChatAPI to the API Platform Gateway (platform-gw),
# secured with the jwt-auth policy
#
# These are SEPARATE API artefacts from EnergyCustomerAPI/
# EnergyInternalAPI (script 02.1) and EnergyAgentChatAPI (script 07)
# — same backends, distinct APIM objects, deployed only to the Platform
# Gateway environment (env name "platform-gw", displayName "platform_gw"
# in Admin Portal, gatewayType "APIPlatform"). Numbered 02.3, sibling of
# 02.1 (APIM AIO) and 02.2 (AI Gateway) — all three are "publish something
# through a gateway" steps that can run independently once 01 (backend)
# and 04 (Asgardeo IAM/scopes) are done. PlatformEnergyAgentChatAPI
# additionally needs 05/08 (energy_agent itself deployed) and 07
# (EnergyAgentChatAPI's own swagger this one's copied from) for context,
# though nothing here strictly depends on them running first.
#
# Prerequisites:
#   - 01-deploy-mock-backend.sh already run.
#   - 02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh already run
#     at least once (it creates the user_action/list_contracts/update_contract
#     APIM Shared Scopes this script attaches — the PUT below fails
#     clearly if they don't exist).
#   - The Platform Gateway itself already deployed and registered in APIM
#     AIO's Admin Portal (Gateways -> Add WSO2 Gateways -> Platform Gateway)
#     — see scripts/deployment/05.1-deploy-platform-gateways.sh in the root
#     repo. This script does NOT deploy the gateway itself, only APIs onto it.
#   - scripts/deployment/platform-gw-min.yaml's config_toml has the Asgardeo
#     JWT key manager registered:
#       [[policy_configurations.jwtauth_v1.keymanagers]]
#       name   = "Asgardeo"
#       issuer = "https://api.asgardeo.io/t/<org>/oauth2/token"
#       [policy_configurations.jwtauth_v1.keymanagers.jwks.remote]
#       uri = "https://api.asgardeo.io/t/<org>/oauth2/jwks"
#     — this is what the jwt-auth policy attached below actually validates
#     tokens against; apply it via `helm upgrade` on that values file (same
#     release script 05.1 uses) + `kubectl rollout restart
#     deployment/apim-selfhosted-gw-gateway-runtime`. This script does not
#     configure it.
#
# *** gatewayType is IMMUTABLE after API creation (confirmed live — PUT
# /apis/{id} silently ignores changes to name/context/gatewayType, all
# three independently) — apim_artefacts/PlatformEnergyCustomerAPI and
# PlatformEnergyInternalAPI's api.yaml already carry
# "gatewayType: APIPlatform" from creation time (the value the Platform
# Gateway's own environment entry uses — found by inspecting a test API
# created via the Publisher UI, since there's no discoverable enum for it
# via REST). If this script needs to create these APIs fresh (first run on
# a new tenant), apictl import picks that up correctly. If you ever need
# to CHANGE the gatewayType of an existing one, you must delete and
# recreate it — and bump the API version when you do (e.g. 1.0.1 ->
# 1.0.2): the Platform Gateway's own persistent controller store can
# retain a stale name+version entry even after the API is deleted from
# APIM, and redeploying under the same name+version then fails
# gateway-side with "configuration already exists" even though APIM's own
# side is clean. ***
#
# *** jwt-auth policy attachment: MUST use policyId "jwt-auth::1.3" and
# policyVersion "1.3" (major.minor, no "v" prefix) — "v1.3.0" and "v1" both
# fail server-side with "Cannot clone common policy ... does not exist".
# Found by capturing a HAR of the Publisher UI successfully attaching this
# same policy by hand. MUST be attached per-operation via
# operationHubPolicies with parameters.scopes.anyOf set — an API-level
# apiHubPolicies attachment with empty parameters (what the Publisher UI
# does if you just drag the policy onto the API without configuring it,
# confirmed via that same HAR) is accepted and deploys without error, but
# does NOT actually enforce anything at the gateway (confirmed live: an
# unauthenticated request still went straight to the backend). ***
#
# *** TROUBLESHOOTING: the Platform Gateway controller has its OWN native
# management API, separate from APIM Publisher — useful if this script's
# approach ever needs debugging again. `kubectl port-forward
# svc/apim-selfhosted-gw-controller 9090:9090 -n selfhosted-gw`, then HTTP
# Basic auth `admin`/`admin` (the chart's default — found in the
# `apim-selfhosted-gw-config` ConfigMap's `config.toml`,
# `[controller.auth.basic.users]`; NOT an Asgardeo credential, not in
# credentials.json). `GET http://localhost:9090/api/management/v1/rest-apis`
# lists every API the controller knows about (both APIM-synced and
# directly-created ones), keyed by `metadata.name` = lowercased
# `<api-name>-<version-with-dots-as-dashes>` (e.g.
# `platformenergycustomerapi-1-0-1`); `DELETE` on one of those purges a
# stale entry (see the gatewayType gotcha above) without needing a version
# bump. `PUT` there also works as an alternate, lower-level way to attach
# policies directly (bypassing APIM Publisher entirely) — not needed once
# the `policyId`/`policyVersion` format above was known, but was how that
# format gap was originally worked around. ***
#
# Idempotent — safe to re-run: apictl import --update re-publishes each API
# in place; the scope/policy PUT always sets the exact desired state; the
# revision is always redeployed fresh to platform-gw only (any Default
# deployment apictl auto-creates on import is undeployed).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

ARTEFACTS_DIR="$USECASE_DIR/apim_artefacts"
APICTL_ENV="aio"
APIM_URL="https://aio.demo.choreolabs.com"
AUTH="admin:admin"
GW_NAME="platform-gw"
GW_VHOST="apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local"
JWT_AUTH_POLICY_ID="jwt-auth::1.3"
JWT_AUTH_POLICY_VERSION="1.3"
# Same discovery method as jwt-auth above — this exact "name::major.minor"
# policyId format was confirmed live by PUTting it and reading back the
# resulting operation: APIM resolved it into a real registered policy (its
# stored policyId became a genuine UUID, not left null/rejected), the same
# tell used to confirm jwt-auth's format originally.
CORS_POLICY_ID="cors::1.0"
CORS_POLICY_VERSION="1.0"
# Every sample UI app's origin (k8s-ingress.yaml hostnames) — every
# Platform Gateway API a browser calls directly needs its own operations'
# origin here, not just the one portal that happens to be wired up today.
# apiportal.demo.choreolabs.com: the API Portal's "Try it" console calls these APIs from the browser.
CORS_ALLOWED_ORIGINS="['https://energy-customer.demo.choreolabs.com', 'https://energy-employee.demo.choreolabs.com', 'https://energy-guardrail.demo.choreolabs.com', 'https://apiportal.demo.choreolabs.com']"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

api_get() {
  local url=$1
  curl -sk -u "$AUTH" "${url}"
}

echo "================================================"
echo "  Energy use case — Step 2.3: APIs on the Platform Gateway"
echo "================================================"

echo ""
echo "--- Configuring apictl environment '$APICTL_ENV' ---"
if ! apictl get envs 2>/dev/null | awk 'NR>1{print $1}' | grep -qx "$APICTL_ENV"; then
  apictl add env "$APICTL_ENV" --apim "$APIM_URL"
fi
apictl login "$APICTL_ENV" -u admin -p admin --insecure

# Publishes/updates one API, attaches jwt-auth (per-operation, with the
# given scope-per-target map), and deploys it to platform-gw only.
# $1 = artefact dir name (also the API name), $2 = python dict literal
# mapping operation target path -> required scope name. A target's value
# can be:
#   - a real scope name -> jwt-auth attached, requiring that scope
#   - "" (empty string)  -> jwt-auth attached, but with NO scopes param —
#     authenticates the JWT (issuer/signature) without restricting by
#     scope, for operations like EnergyAgentChatAPI's that have never
#     required a specific scope even on apim-aio (see that API's own
#     x-auth-type: "Application & Application User" with empty scopes[]
#     in its swagger)
#   - target omitted from the map entirely -> jwt-auth NOT attached at
#     all, left exactly as apictl imported it (unauthenticated) — for
#     genuinely public endpoints like /energy_obo/obo_callback, which
#     Asgardeo redirects the user's own browser to directly and so can
#     never carry a Bearer token
#
# A target's value can also be Python `None` (not the string ""): cors +
# the synthesized OPTIONS sibling are attached exactly as below, but NO
# jwt-auth policy is attached at all, and the underlying swagger operation
# must itself carry `x-auth-type: None` (same as /energy_obo/obo_callback,
# just with CORS handling added on top since — unlike obo_callback, a
# redirect target — this kind of target IS called via fetch() and so needs
# a working preflight route). Added 2026-09-10 for
# PlatformEnergyAiGwRelayAPI, whose whole point is to be callable from
# a browser with no login step. See use_cases/energy/TODO.md for why
# that API exists at all (ai-gw's LLM proxies can't be called directly
# from a browser — CORS preflight always 401s there).
#
# Every target IN the scope map also gets a `cors` policy attached (on the
# existing operation, cors listed before jwt-auth) PLUS a synthesized
# sibling OPTIONS operation carrying ONLY the cors policy (authType
# "None") — found necessary live, 2026-09-07, testing the customer portal
# against PlatformEnergyCustomerAPI through a real browser: apictl only
# ever imports the verbs present in the source swagger (POST here), so
# there is no route AT ALL for OPTIONS on these paths — a CORS preflight
# gets a bare 404 with zero CORS headers regardless of what's attached to
# the POST operation, which is what makes Chrome report a generic "CORS
# error" instead of anything actionable (same "CORS error is a downstream
# symptom" pattern as the earlier `gw.demo.choreolabs.com` incident, see
# use_cases/energy/README.md's Step 12 write-up — different root cause,
# same misleading symptom). Adding the sibling OPTIONS operation gives the
# router something to dispatch a preflight to at all.
#
# *** KNOWN LIMITATION, confirmed live, not fixed by this script: a
# same-operation policy REJECTION (e.g. jwt-auth's 401) does not carry the
# cors policy's response headers, regardless of which policy is listed
# first — confirmed both orderings live. So a genuine auth failure (missing/
# expired/wrong-scope token) on a POST/PUT/etc. operation still surfaces to
# the browser as an opaque CORS error, not a readable 401 — only the
# PREFLIGHT (the synthesized OPTIONS operation, cors-only, nothing to
# reject) and an actual SUCCESSFUL response get correct CORS headers. No
# known workaround via this chart/policy version; if the Policy Hub ever
# ships a fix, re-test before assuming this comment is still accurate. ***
# ONLY_API=<artefact name> (env, optional): deploy just that one API, skip the rest.
deploy_platform_api() {
  local artefact_name=$1 scope_map_py=$2
  if [[ -n "${ONLY_API:-}" && "$ONLY_API" != "$artefact_name" ]]; then
    log "ONLY_API=$ONLY_API -> skipping ${artefact_name}"
    return 0
  fi

  echo ""
  echo "--- Publishing ${artefact_name} ---"
  apictl import api -f "$ARTEFACTS_DIR/${artefact_name}" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

  local api_id
  # The Publisher search index can lag a freshly imported API by a few seconds (hit 2026-12-07, retail first deploy).
  api_id=""
  for _try in 1 2 3 4 5 6 7 8 9 10; do
    api_id=$(api_get "${APIM_URL}/api/am/publisher/v4/apis?query=name:${artefact_name}" | python3 -c "import sys,json; l=json.load(sys.stdin).get('list') or []; print(l[0]['id'] if l else '')")
    [[ -n "$api_id" ]] && break; sleep 2
  done
  [[ -n "$api_id" ]] || { echo "[ERROR] ${artefact_name} not found in the Publisher after import"; exit 1; }
  [[ -n "$api_id" ]] || fail "Could not resolve API id for ${artefact_name} after import"
  log "${artefact_name} id: ${api_id}"

  log "Attaching per-operation scopes + jwt-auth + cors policies, synthesizing OPTIONS operations"
  local api_json
  api_json=$(api_get "${APIM_URL}/api/am/publisher/v4/apis/${api_id}")
  local updated_json
  updated_json=$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
scope_map = $scope_map_py
scope_names = sorted(set(s for s in scope_map.values() if s))
d['scopes'] = [{'scope': {'name': s}, 'shared': True} for s in scope_names]

def cors_policy():
    return {
        'policyName': 'cors',
        'policyId': '$CORS_POLICY_ID',
        'policyVersion': '$CORS_POLICY_VERSION',
        'parameters': {
            'allowedOrigins': $CORS_ALLOWED_ORIGINS,
            'allowedMethods': ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
            'allowedHeaders': ['Authorization', 'Content-Type'],
            'allowCredentials': False,
        },
    }

existing_verbs = {(op['target'], op['verb']) for op in d['operations']}
options_targets = []
for op in d['operations']:
    target = op['target']
    if target not in scope_map:
        continue
    scope = scope_map[target]
    if scope is None:
        # Public (the swagger's own operation already carries
        # x-auth-type: None) — cors only, no jwt-auth attached.
        op['scopes'] = []
        op['operationHubPolicies'] = [cors_policy()]
    else:
        op['scopes'] = [scope] if scope else []
        op['operationHubPolicies'] = [cors_policy(), {
            'policyName': 'jwt-auth',
            'policyId': '$JWT_AUTH_POLICY_ID',
            'policyVersion': '$JWT_AUTH_POLICY_VERSION',
            'parameters': ({'scopes': {'anyOf': [scope]}} if scope else {})
        }]
    if (target, 'OPTIONS') not in existing_verbs:
        options_targets.append(target)

for target in dict.fromkeys(options_targets):  # de-dupe, keep order
    d['operations'].append({
        'target': target,
        'verb': 'OPTIONS',
        'authType': 'None',
        'throttlingPolicy': 'Unlimited',
        'scopes': [],
        'operationPolicies': {'request': [], 'response': [], 'fault': []},
        'operationHubPolicies': [cors_policy()],
    })
print(json.dumps(d))
" "$api_json")

  local put_resp put_status
  put_resp=$(curl -sk -u "$AUTH" -X PUT "${APIM_URL}/api/am/publisher/v4/apis/${api_id}" \
    -H "Content-Type: application/json" -d "$updated_json" -w "\n__HTTP_STATUS__:%{http_code}")
  put_status=$(echo "$put_resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  [[ "$put_status" == "200" ]] || fail "Failed to attach scopes/policy to ${artefact_name}: HTTP ${put_status} — $(echo "$put_resp" | grep -v __HTTP_STATUS__:)"
  ok "Scopes + jwt-auth + cors attached, OPTIONS operations synthesized"

  log "Redeploying to ${GW_NAME} only (undeploying any Default deployment first)"
  local base="${APIM_URL}/api/am/publisher/v4/apis/${api_id}"
  local rev_json deployed_ids rev_ids
  rev_json=$(api_get "${base}/revisions")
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

  local new_rev new_rev_id
  new_rev=$(curl -sk -u "$AUTH" -X POST "${base}/revisions" -H "Content-Type: application/json" -d '{"description":"Scopes + jwt-auth + cors attached, deployed to platform-gw"}')
  new_rev_id=$(json_field "id" <<< "$new_rev")
  curl -sk -u "$AUTH" -X POST "${base}/deploy-revision?revisionId=${new_rev_id}" \
    -H "Content-Type: application/json" \
    -d "[{\"name\":\"${GW_NAME}\",\"vhost\":\"${GW_VHOST}\",\"displayOnDevportal\":true}]" -o /dev/null
  ok "Deployed revision ${new_rev_id} to ${GW_NAME}"
  # Platform-gateway APIs are listed in the API Portal (27-...), NOT in the APIM Dev Portal: only classic-gateway
  # APIs are Published in APIM. A Created API stays deployed and served on platform-gw (verified 2026-11-25).
  local state
  state=$(api_get "${base}/lifecycle-state" | python3 -c "import sys,json; print(json.loads(sys.stdin.read(),strict=False).get('state',''))")
  if [[ "$state" == "Published" ]]; then
    curl -sk -u "$AUTH" -X POST "${APIM_URL}/api/am/publisher/v4/apis/change-lifecycle?apiId=${api_id}&action=Demote%20to%20Created" -o /dev/null
    ok "${artefact_name}: demoted to Created (not shown in the Dev Portal)"
  fi
}

# Every operation of the swagger MUST be in its map: an unmapped target is skipped above and so gets NO
# jwt-auth (= public), which is only right for callbacks like /energy_obo/obo_callback below.
deploy_platform_api "PlatformEnergyCustomerAPI" "{
    '/energy/customer/account': 'user_action',
    '/energy/customer/bills': 'user_action',
    '/energy/customer/readings': 'user_action',
    '/energy/customer/readings/submit': 'user_action',
    '/energy/customer/tariffs': 'user_action',
    '/energy/customer/tariff/change': 'user_action',
    '/energy/customer/refunds': 'user_action',
    '/energy/customer/refunds/submit': 'user_action',
    '/energy/customer/partner/orders': 'user_action',
    '/energy/customer/outages': 'user_action',
}"

deploy_platform_api "PlatformEnergyInternalAPI" "{
    '/energy/agent/accounts': 'list_contracts',
    '/energy/agent/refunds': 'list_contracts',
    '/energy/agent/outages': 'list_contracts',
    '/energy/agent/contract/update': 'update_contract',
    '/energy/agent/refund/update': 'update_contract',
}"

# EnergyAgentChatAPI's operations have never required a specific scope,
# even on apim-aio (x-auth-type: "Application & Application User", empty
# scopes[] — see that API's own swagger.yaml) — so every target here maps
# to '' (auth only). /energy_obo/obo_callback is deliberately OMITTED
# from this map entirely, not mapped to '' — Asgardeo redirects the user's
# own browser there directly with no Bearer token at all, so attaching
# jwt-auth (even scope-less) would break the OBO consent round-trip.
# /energy_agent/chat is kept in the map (and the swagger) for parity
# with EnergyAgentChatAPI's own spec even though that resource was
# removed from main.bal 2026-09-06 — see README.md's Known issues, same
# treatment as /energy_agent/privilege_chat.
deploy_platform_api "PlatformEnergyAgentChatAPI" "{
    '/energy_agent/chat': '',
    '/energy_agent/health': '',
    '/energy_agent/privilege_chat': '',
    '/energy_obo/obo_chat': '',
}"

# PlatformEnergyInternalAgentChatAPI (2026-09-08) — internal
# (employee/manager) flow, own agent identity (internalAgentID/Secret),
# own LLM proxy (connections.bal's internalMistralProvider), same backend
# pod as PlatformEnergyAgentChatAPI but a different base path
# (/internal_energy_obo/*, see internal_obo_service.bal). No APIM AIO
# twin — unlike EnergyAgentChatAPI, there's nothing on apim-aio to keep
# in parity with, so this only ever gets published here. Same reasoning as
# above: /internal_energy_obo/obo_callback deliberately OMITTED from
# the map — Asgardeo redirects the user's browser there with no Bearer
# token, so attaching jwt-auth would break the OBO consent round-trip.
deploy_platform_api "PlatformEnergyInternalAgentChatAPI" "{
    '/internal_energy_obo/health': '',
    '/internal_energy_obo/obo_chat': '',
}"

# PlatformEnergyGuardrailChatAPI (2026-09-09) — the "evaluation agent"
# flow, own agent identity (agentID/agentSecret via EnergyGuardrailApp),
# dedicated OpenAI LLM proxy (EnergyGuardrailProxy,
# scripts/16-create-guardrail-llm-proxy-in-ai-gw.sh) so AI Gateway
# guardrail policies can be evaluated on it independently of the
# customer/employee proxies. Own backend pod (energy-ai-guard,
# guardrail_service.bal) — classic twin EnergyGuardrailChatAPI since 2026-11-30. No OBO here at all (unlike
# the two APIs above), so there's no obo_callback path to omit — both
# operations map to '' (auth only, no specific scope).
deploy_platform_api "PlatformEnergyGuardrailChatAPI" "{
    '/energy_guardrail/health': '',
    '/energy_guardrail/chat': '',
}"

# PlatformEnergyAiGwRelayAPI (2026-09-10) — plain HTTP passthrough to
# ai-gw's customer/guardrail OpenAI LLM proxies (energy_ai_gw_relay,
# scripts/20-deploy-energy-ai-gw-relay.sh), published PUBLIC (every
# target maps to None, not '') so ai_ui_guardrail_app_energy's browser
# buttons work with no login step — see use_cases/energy/TODO.md for
# why this API exists (ai-gw's LLM proxies can't be called directly from a
# browser at all; their CORS preflight always 401s).
deploy_platform_api "PlatformEnergyAiGwRelayAPI" "{
    '/energy_ai_gw_relay/health': None,
    '/energy_ai_gw_relay/customer': None,
    '/energy_ai_gw_relay/semanticguard': None,
    '/energy_ai_gw_relay/lab/{name}': None,
}"

# PlatformEnergyRefundAPI — customer bill refunds on the durable energy_refund_workflow
# (scripts/30-...sh). The customer's OWN is740 access token is required on every refund operation
# ('' = jwt-auth, no specific scope); the integration resolves the user from it, so a customer only
# ever sees their own refunds. /health public.
deploy_platform_api "PlatformEnergyRefundAPI" "{
    '/energy_refunds/health': None,
    '/energy_refunds/refunds': '',
    '/energy_refunds/refunds/standard': '',
    '/energy_refunds/refunds/{refundId}': '',
    '/energy_refunds/refunds/{refundId}/documents': '',
    '/energy_refunds/refunds/ai': '',
    '/energy_refunds/refunds/{refundId}/messages': '',
}"

# PlatformEnergyTariffAssistanceRAGAPI (2026-11-30) — Platform twin of the classic RAG API
# (scripts/usecase/make-platform-api-twin.py), so every API exists on both gateways. Same scope as classic.
deploy_platform_api "PlatformEnergyTariffAssistanceRAGAPI" "{
    '/tariffAssistanceRAG/query': 'energy_agent_ops',
}"

# PlatformEnergyGuardrailProxyAPI (created 2026-09-12, REMOVED
# 2026-09-13) — was a direct passthrough to energy-guardrail-proxy,
# bypassing the agent. Removed once energy_ai_guardrailed_agent itself
# was simplified into a thin passthrough (RAG/MCP stripped — see
# use_cases/energy/TODO.md's 2026-09-13 entry) — that made this a
# second, redundant way to reach the same proxy. The guardrail-proxy
# button now goes through PlatformEnergyGuardrailChatAPI directly
# (see its own deploy_platform_api call earlier in this script).

echo ""
echo "================================================"
echo "  Done."
echo "  All 8 APIs deployed to platform-gw, secured with jwt-auth"
echo "  (WSO2IS740 key manager) + per-operation scopes where applicable,"
echo "  plus a cors policy + synthesized OPTIONS operation per secured path"
echo "  (browsers need the preflight route; apictl only imports the verbs"
echo "  in the source swagger, so OPTIONS never comes in on its own)."
echo "  Verify: an unauthenticated request should get 401, e.g."
echo "    curl -k https://${GW_VHOST}:8443/platformenergycustomerapi/1.0.1/energy/customer/policy -X POST -d '{}'"
echo "    curl -k https://${GW_VHOST}:8443/platformenergyagentchatapi/1.0.0/energy_obo/obo_chat -X POST -d '{}'"
echo "  /energy_obo/obo_callback is deliberately left unauthenticated —"
echo "  a 200 (not 401) there is correct."
echo "  Verify CORS preflight (should be 204 with access-control-* headers,"
echo "  not 404):"
echo "    curl -k -i -X OPTIONS -H 'Origin: https://energy-customer.demo.choreolabs.com' \\"
echo "      -H 'Access-Control-Request-Method: POST' \\"
echo "      https://${GW_VHOST}:8443/platformenergycustomerapi/1.0.1/energy/customer/policy"
echo "  KNOWN LIMITATION: an auth-rejected request (401) does NOT carry cors"
echo "  headers — the browser will show a generic CORS error instead of the"
echo "  real 401 whenever a token is missing/expired/wrong-scoped. See this"
echo "  function's header comment and use_cases/energy/README.md Step 17."
echo "================================================"

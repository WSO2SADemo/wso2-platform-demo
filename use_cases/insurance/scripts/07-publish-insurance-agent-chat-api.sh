#!/bin/bash
set -e

# ========================================
# STEP 13: Publish insurance_agent's own REST API (chat + OBO) into APIM AIO
#
# insurance_agent (scripts/05-deploy-insurance-agent.sh-retired) is deployed and
# healthy, but nothing routes to it through the gateway yet — this is the
# gap flagged in use_cases/insurance/README.md's "Current status"/"Next up".
# Both UI portals' VITE_CHAT_API_BASE/VITE_OBO_CHAT_API_BASE expect it at
# https://aio.demo.choreolabs.com/insuranceagentchatapi/1.0.0, so until this is
# published, portal chat/OBO can't work even though the portals themselves
# are reachable and can log in.
#
# Scaffolds use_cases/insurance/apim_artefacts/InsuranceAgentChatAPI/ from
# integration/insurance_customer_agent/insurance-agent-api-spec.yaml (2026-09-09:
# repointed here after integration/insurance_agent-retired, the original
# combined package this spec used to live in, was deleted — the spec file
# itself is unchanged, just relocated alongside the live package) via
# `apictl init --oas`, same apictl-scaffolded-project pattern as
# InsuranceCustomerAPI/InsuranceAgentAPI (see README.md's "apim_artefacts/ —
# apictl project layout"), then imports it into APIM AIO. UNLIKE those two,
# NO hand-editing of api.yaml's context/endpointConfig is needed here:
# insurance-agent-api-spec.yaml already carries x-wso2-basePath
# (/insuranceagentchatapi/1.0.0) and x-wso2-production-endpoints/
# x-wso2-sandbox-endpoints (http://insurance-agent.ballerina.svc.cluster.local:9090/,
# confirmed live against the actual Service script 05 creates) — apictl init
# reads both straight from the OAS and scaffolds api.yaml already correct.
# Confirmed by a real dry-run scaffold in a scratch dir before writing this
# script. If insurance_agent's Service is ever renamed/repointed, update
# those two x-wso2-*-endpoints entries in insurance-agent-api-spec.yaml
# itself (the single source of truth this script scaffolds from), not this
# script.
#
# --initial-state=PUBLISHED matches how the other two projects were
# scaffolded (api.yaml's lifeCycleStatus: PUBLISHED) — confirmed necessary
# for apictl import to actually deploy a revision to the gateway, not just
# create the API in CREATED state (deployment_environments.yaml alone
# controls WHICH environment a deploy targets, not whether one happens at
# all under lifeCycleStatus: CREATED).
#
# Idempotent: re-scaffolding is skipped if
# apim_artefacts/InsuranceAgentChatAPI already exists (delete that folder
# first if insurance-agent-api-spec.yaml changed and you want a fresh
# scaffold); apictl import itself is always safe to re-run (--update).
#
# NOT done here, by design (see README.md "Known issues"/"Next up"):
#   - No "privilege" scope attached to /insurance_agent/privilege_chat.
#     insurance-agent-api-spec.yaml documents that path, but main.bal never
#     implements it (only chat/health exist) — publishing it is a
#     conscious, already-recorded decision (don't silently delete an
#     intentionally-kept spec path), but wiring a scope onto a path that
#     404s at the backend would be securing nothing real. Revisit once
#     README's "Next up" item on privilege_chat is decided either way.
#   - Portal .env scope expansion (openid profile email ->
#     + privilege_insurance_scope/privilege_insurance_agent_scope)
#     is a separate, already-tracked "Next up" item — this script only
#     makes the API reachable through the gateway, it doesn't change what
#     scopes a logged-in user's token carries.
#
# Prerequisites: scripts/05-deploy-insurance-agent.sh-retired already run
# successfully (insurance-agent-deployment Running in the ballerina
# namespace); apictl installed; APIM AIO reachable at aio.demo.choreolabs.com.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

AGENT_DIR="$USECASE_DIR/integration/insurance_customer_agent"
ARTEFACTS_DIR="$USECASE_DIR/apim_artefacts"
API_PROJECT_NAME="InsuranceAgentChatAPI"
API_PROJECT_DIR="$ARTEFACTS_DIR/$API_PROJECT_NAME"
SPEC_FILE="$AGENT_DIR/insurance-agent-api-spec.yaml"
APICTL_ENV="aio"
APIM_URL="https://aio.demo.choreolabs.com"
NAMESPACE="ballerina"

echo "================================================"
echo "  Insurance use case — Step 13: publish insurance_agent's chat API"
echo "================================================"

echo ""
echo "--- Checking customer-agent-deployment / internal-agent-deployment are Running (namespace $NAMESPACE) ---"
# insurance-agent-deployment (the original combined package) is retired —
# split into customer-agent-deployment + internal-agent-deployment, deployed
# by 12-deploy-integration-insurance-customer-agent.sh /
# 13-deploy-integration-insurance-internal-agent.sh. Check those instead.
for DEP in customer-agent-deployment internal-agent-deployment; do
  if ! kubectl get deployment "$DEP" -n "$NAMESPACE" >/dev/null 2>&1; then
    echo "ERROR: deployment '$DEP' not found in namespace '$NAMESPACE'."
    echo "Run 12-deploy-integration-insurance-customer-agent.sh / 13-deploy-integration-insurance-internal-agent.sh first."
    exit 1
  fi
  kubectl rollout status deployment/"$DEP" -n "$NAMESPACE" --timeout=30s
done

[ -f "$SPEC_FILE" ] || { echo "ERROR: spec not found: $SPEC_FILE"; exit 1; }

echo ""
echo "--- Scaffolding $API_PROJECT_NAME from insurance-agent-api-spec.yaml ---"
if [ -d "$API_PROJECT_DIR" ]; then
  echo "Already scaffolded at $API_PROJECT_DIR — reusing as-is."
  echo "(Delete this folder and re-run if insurance-agent-api-spec.yaml changed"
  echo " and you want a fresh scaffold from it.)"
else
  ( cd "$ARTEFACTS_DIR" && apictl init "$API_PROJECT_NAME" --oas "$SPEC_FILE" --initial-state=PUBLISHED )
  echo "Scaffolded $API_PROJECT_DIR"
fi

echo ""
echo "--- Confirming api.yaml's context/endpoint came from the spec, not apictl's localhost:8080 default ---"
grep -A1 "^  context:" "$API_PROJECT_DIR/api.yaml" || true
grep -A1 "production_endpoints:" "$API_PROJECT_DIR/api.yaml" || true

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
echo "--- Publishing $API_PROJECT_NAME ---"
apictl import api -f "$API_PROJECT_DIR" -e "$APICTL_ENV" --update --preserve-provider=false --insecure

echo ""
echo "--- Verifying ---"
apictl get apis -e "$APICTL_ENV" --insecure | grep -i insuranceagentchatapi || apictl get apis -e "$APICTL_ENV" --insecure

echo ""
echo "Waiting for gateway artifact sync..."
sleep 8

echo ""
echo "Testing gateway routing — expect HTTP 401 (Missing Credentials), which"
echo "confirms the API is actually routed to insurance_agent; a 404 would mean"
echo "it isn't. A full request needs a real IS-issued Bearer token (see"
echo "README.md's demo user table), out of scope of \"is it deployed\"."
CHAT_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "${APIM_URL}/insuranceagentchatapi/1.0.0/insurance_agent/chat" \
  -H "Content-Type: application/json" -d '{"message":"hello"}')
OBO_STATUS=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "${APIM_URL}/insuranceagentchatapi/1.0.0/insurance_obo/obo_chat" \
  -H "Content-Type: application/json" -d '{"message":"hello"}')
echo "  POST /insurance_agent/chat -> HTTP $CHAT_STATUS"
echo "  POST /insurance_obo/obo_chat -> HTTP $OBO_STATUS"

echo ""
echo "================================================"
echo "  Done."
echo "  Insurance Agent Chat API: ${APIM_URL}/insuranceagentchatapi/1.0.0"
echo "    POST /insurance_agent/chat   (ordinary or privilege scope)"
echo "    GET  /insurance_agent/health"
echo "    POST /insurance_obo/obo_chat"
echo "    GET  /insurance_obo/obo_callback  (no auth)"
echo ""
echo "  NOT published/secured here (see this script's header comment and"
echo "  README.md's \"Next up\"):"
echo "    - /insurance_agent/privilege_chat is documented in the spec but not"
echo "      implemented in main.bal — calling it through the gateway will"
echo "      reach insurance_agent and 404 there, not 401/403 at the gateway."
echo "    - No scope attached to any operation here (unlike"
echo "      InsuranceInternalAPI/InsuranceCustomerAPI/InsuranceMcp — see"
echo "      02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh)."
echo "    - Portal .env files still request only 'openid profile email' —"
echo "      expand to include privilege_insurance_scope/"
echo "      privilege_insurance_agent_scope for a logged-in user's token"
echo "      to actually authorize these calls."
echo "================================================"

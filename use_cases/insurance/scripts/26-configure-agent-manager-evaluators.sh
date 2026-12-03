#!/usr/bin/env bash
# 26-configure-agent-manager-evaluators.sh
#
# Registers an org-level OpenAI LLM provider and one evaluation Monitor per
# insurance agent (customer/internal/guardrail) on a SELF-HOSTED WSO2 Agent
# Manager (AMP) instance, via its REST API (agent-manager-service /api/v1),
# driven through `amctl api` (a gh-cli-style authenticated passthrough).
#
# THIS IS A DIFFERENT AMP INSTANCE from the one Step 18/19 in README.md
# registers the three agents' AMP TRACING against
# (console.agent-manager.cloud.wso2.com, the WSO2 Cloud SaaS tier). This
# script targets a separate, self-hosted AMP deployed on Azure
# (*.amp.<IP>.sslip.io, admin/admin default credentials, "on-a-vm" installer
# — see /Users/ramindu/wso2/libs/rfp-tool/docs/agent-manager/documentation/
# docs/guides/on-a-vm.mdx) where the three agents were ALSO separately
# registered (by the user, manually, matching names:
# insurancecustomeragent / insuranceinternalagent / insuranceguardrailagent
# under org "default", project "insurance"). Evaluation (Monitors/
# Evaluators) is a feature of this self-hosted AMP; whether/how it exists on
# the Cloud SaaS tier is out of scope here — see
# [[project_amctl_waf_blocker]] in memory for why Cloud SaaS's `amctl` login
# doesn't work (WAF blocks non-browser clients) and why this script instead
# targets the self-hosted instance, where `amctl login` works fine via the
# normal browser OAuth flow.
#
# Prerequisites:
#   - amctl installed and logged in to this instance already:
#       scripts/wso2_component_configurations/install-and-login-amctl.sh \
#         https://api.amp.<IP>.sslip.io
#     (interactive browser login, admin/admin on a fresh install — this
#     script does NOT do that itself, since login needs a human in the
#     loop; it fails loudly if amctl has no valid session)
#   - credentials.json has openAI.wso2openAIKey populated (same key already
#     used for the AI Gateway/Platform API OpenAI provider elsewhere in
#     this use case — see 02.4-create-openai-provider-and-llm-proxies-in-
#     ai-gw.sh — reused here for a SEPARATE provider registration, since
#     this is a completely different product/API surface)
#   - The three agents already registered in this AMP instance's "insurance"
#     project (externally-hosted, done manually by the user in the
#     console — this script does not create agents, only the LLM provider
#     + monitors)
#
# What this creates/converges (idempotent — safe to re-run):
#   - LLM provider "insurance-eval-openai" (org-level, template "openai",
#     upstream https://api.openai.com, auth via openAI.wso2openAIKey),
#     deployed to whatever gateway is ACTIVE in the "default" environment.
#   - Monitor "customer-quality-monitor"  on insurancecustomeragent
#   - Monitor "internal-quality-monitor"  on insuranceinternalagent
#   - Monitor "guardrail-quality-monitor" on insuranceguardrailagent
#   Each monitor is `future` (continuous, 15-min interval), mixing
#   rule-based evaluators (no LLM needed) with a handful of LLM-as-Judge
#   evaluators (accuracy/groundedness/etc, routed through the OpenAI
#   provider above). See the EVALUATORS_* arrays below to add/remove checks
#   per agent — evaluator identifiers/config keys must match the live
#   catalog (`amctl api /orgs/{org}/evaluators`), which does NOT accept a
#   "level" key inside `config` despite the OpenAPI spec's own example
#   showing one (confirmed live 2026-09-12: the API 400s on
#   `config key "level" is not defined in evaluator schema`) — evaluators
#   run at their own fixed catalog level, not an overridable one.
#
# Org/project/environment/gateway are resolved by name via the API itself
# (not hardcoded IDs) except ORG_HANDLE, which amctl's own {org} placeholder
# already resolves from the current logged-in context.
#
# NOTE on PATCH semantics: `amctl api -X PATCH .../monitors/{name}` replaces
# the ENTIRE `evaluators` array, not just the ones you pass — confirmed live
# 2026-09-12 (no partial-merge). This script always sends the FULL desired
# evaluator list (rule-based + LLM-judge together) on every update, never a
# diff, to avoid silently dropping previously-configured evaluators.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT="insurance"
ENVIRONMENT_NAME="default"
PROVIDER_ID="insurance-eval-openai"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
command -v amctl >/dev/null 2>&1 || fail "amctl not found. Run scripts/wso2_component_configurations/install-and-login-amctl.sh <amp-api-url> first."
amctl api /orgs/{org}/projects >/dev/null 2>&1 || fail "amctl has no valid session for this instance. Run scripts/wso2_component_configurations/install-and-login-amctl.sh <amp-api-url> first."

[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"

echo "================================================"
echo "  Agent Manager (self-hosted): evaluators + monitors"
echo "  Project: $PROJECT   Environment: $ENVIRONMENT_NAME"
echo "================================================"

# ─── Phase 1: org-level OpenAI LLM provider ──────────────────────────────────
log "Phase 1: Ensuring LLM provider '${PROVIDER_ID}' exists and is deployed"

if amctl api "/orgs/{org}/llm-providers/${PROVIDER_ID}" >/dev/null 2>&1; then
  ok "LLM provider '${PROVIDER_ID}' already exists — leaving its config as-is (delete + re-run to rotate the key)"
else
  OPENAI_KEY=$(python3 -c "
import json
d = json.load(open('$CREDENTIALS_FILE'))
print(d.get('openAI', {}).get('wso2openAIKey', ''))
")
  [[ -n "$OPENAI_KEY" ]] || fail "credentials.json has no openAI.wso2openAIKey"

  PROVIDER_BODY_FILE="$(mktemp)"
  trap 'rm -f "$PROVIDER_BODY_FILE"' EXIT
  OPENAI_KEY="$OPENAI_KEY" PROVIDER_ID="$PROVIDER_ID" PROVIDER_BODY_FILE="$PROVIDER_BODY_FILE" python3 -c "
import json, os
key = os.environ['OPENAI_KEY']
provider = {
    'id': os.environ['PROVIDER_ID'],
    'name': 'Insurance Evaluation OpenAI Provider',
    'description': 'OpenAI provider used by Agent Manager evaluation monitors (LLM-as-Judge) for the insurance use case',
    'version': 'v1.0',
    'context': '/insuranceevaloai',
    'template': 'openai',
    'upstream': {'main': {'url': 'https://api.openai.com', 'auth': {'type': 'api-key', 'header': 'Authorization', 'value': f'Bearer {key}'}}},
    'accessControl': {'mode': 'allow_all', 'exceptions': []}
}
with open(os.environ['PROVIDER_BODY_FILE'], 'w') as f:
    json.dump(provider, f)
"

  RESP=$(amctl api -X POST /orgs/{org}/llm-providers --input "$PROVIDER_BODY_FILE") || fail "Failed to create LLM provider '${PROVIDER_ID}': $RESP"
  ok "Created LLM provider '${PROVIDER_ID}'"

  PROVIDER_UUID=$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['uuid'])" "$RESP")
  GATEWAYS=$(amctl api /orgs/{org}/gateways)
  GATEWAY_UUID=$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
gw = next((g for g in d['gateways'] if g['status'] == 'ACTIVE'), None)
print(gw['uuid'] if gw else '')
" "$GATEWAYS")
  [[ -n "$GATEWAY_UUID" ]] || fail "No ACTIVE gateway found in this org to deploy the LLM provider to"

  DEPLOY_BODY_FILE="$(mktemp)"
  python3 -c "
import json, sys, time
print(json.dumps({'name': f'v1-{int(time.time())}', 'base': 'current', 'gatewayId': sys.argv[1], 'metadata': {}}))
" "$GATEWAY_UUID" > "$DEPLOY_BODY_FILE"
  amctl api -X POST "/orgs/{org}/llm-providers/${PROVIDER_UUID}/deployments" --input "$DEPLOY_BODY_FILE" >/dev/null \
    || fail "Failed to deploy LLM provider '${PROVIDER_ID}'"
  rm -f "$DEPLOY_BODY_FILE"
  ok "Deployed LLM provider '${PROVIDER_ID}' to gateway"
fi

# ─── Phase 2: per-agent monitors ─────────────────────────────────────────────
# $1=agentName $2=monitorName $3=displayName $4=rule-evaluators-json $5=llm-judge-evaluators-json
ensure_monitor() {
  local agent=$1 monitor=$2 display=$3 rule_json=$4 judge_json=$5
  local body_file
  body_file="$(mktemp)"

  python3 -c "
import json, sys
rule = json.loads(sys.argv[1])
judge = json.loads(sys.argv[2])
print(json.dumps({
    'evaluators': rule + judge,
    'llmProvider': {'providerName': '$PROVIDER_ID'},
}))
" "$rule_json" "$judge_json" > "$body_file"

  if amctl api "/orgs/{org}/projects/${PROJECT}/agents/${agent}/monitors/${monitor}" >/dev/null 2>&1; then
    amctl api -X PATCH "/orgs/{org}/projects/${PROJECT}/agents/${agent}/monitors/${monitor}" --input "$body_file" >/dev/null \
      || fail "Failed to update monitor '${monitor}' on '${agent}'"
    ok "Monitor '${monitor}' on '${agent}' converged (full evaluator list re-applied)"
  else
    python3 -c "
import json
d = json.load(open('$body_file'))
d['name'] = '$monitor'
d['displayName'] = '$display'
d['environmentName'] = '$ENVIRONMENT_NAME'
d['type'] = 'future'
d['intervalMinutes'] = 15
json.dump(d, open('$body_file', 'w'))
"
    amctl api -X POST "/orgs/{org}/projects/${PROJECT}/agents/${agent}/monitors" --input "$body_file" >/dev/null \
      || fail "Failed to create monitor '${monitor}' on '${agent}'"
    ok "Monitor '${monitor}' created on '${agent}'"
  fi
  rm -f "$body_file"
}

log "Phase 2: Ensuring per-agent monitors"

ensure_monitor "insurancecustomeragent" "customer-quality-monitor" "Customer Quality Monitor" \
  '[{"identifier":"latency_performance","displayName":"Latency Check","config":{"max_latency_ms":15000}},
    {"identifier":"token_efficiency","displayName":"Token Efficiency","config":{"max_tokens":10000}},
    {"identifier":"length_compliance","displayName":"Length Compliance","config":{}}]' \
  '[{"identifier":"helpfulness","displayName":"Helpfulness","config":{"model":"gpt-4o-mini"}},
    {"identifier":"groundedness","displayName":"Groundedness","config":{"model":"gpt-4o-mini"}},
    {"identifier":"clarity","displayName":"Clarity","config":{"model":"gpt-4o-mini"}},
    {"identifier":"accuracy","displayName":"Accuracy","config":{"model":"gpt-4o-mini"}}]'

ensure_monitor "insuranceinternalagent" "internal-quality-monitor" "Internal Quality Monitor" \
  '[{"identifier":"latency_performance","displayName":"Latency Check","config":{"max_latency_ms":20000}},
    {"identifier":"token_efficiency","displayName":"Token Efficiency","config":{"max_tokens":10000}},
    {"identifier":"length_compliance","displayName":"Length Compliance","config":{}},
    {"identifier":"iteration_efficiency","displayName":"Iteration Efficiency","config":{"max_iterations":10}},
    {"identifier":"step_success_rate","displayName":"Step Success Rate","config":{"min_success_rate":0.8}}]' \
  '[{"identifier":"accuracy","displayName":"Accuracy","config":{"model":"gpt-4o-mini"}},
    {"identifier":"groundedness","displayName":"Groundedness","config":{"model":"gpt-4o-mini"}},
    {"identifier":"completeness","displayName":"Completeness","config":{"model":"gpt-4o-mini"}},
    {"identifier":"instruction_following","displayName":"Instruction Following","config":{"model":"gpt-4o-mini"}}]'

ensure_monitor "insuranceguardrailagent" "guardrail-quality-monitor" "Guardrail Quality Monitor" \
  '[{"identifier":"latency_performance","displayName":"Latency Check","config":{"max_latency_ms":20000}},
    {"identifier":"token_efficiency","displayName":"Token Efficiency","config":{"max_tokens":10000}},
    {"identifier":"length_compliance","displayName":"Length Compliance","config":{}},
    {"identifier":"step_success_rate","displayName":"Step Success Rate","config":{"min_success_rate":0.8}}]' \
  '[{"identifier":"groundedness","displayName":"Groundedness","config":{"model":"gpt-4o-mini"}},
    {"identifier":"accuracy","displayName":"Accuracy","config":{"model":"gpt-4o-mini"}},
    {"identifier":"context_relevance","displayName":"Context Relevance","config":{"model":"gpt-4o-mini"}}]'

echo ""
echo "================================================"
echo "  Done. Monitors are Active (continuous, 15-min interval)."
echo "  View results: AMP console -> insurance project -> <agent> -> Evaluation tab."
echo "================================================"

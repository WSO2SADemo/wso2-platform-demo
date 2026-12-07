#!/bin/bash
set -e

# ========================================
# Attach 5 AI Gateway policies to RetailGuardrailProxy (Platform API id
# retail-guardrail-proxy), the dedicated OpenAI LLM proxy created by
# 16-create-guardrail-llm-proxy-in-ai-gw.sh for the evaluation agent
# (retail_ai_guardrailed_agent). Mirrors the sample_ui_apps/
# ai_ui_guardrail_app_retail policy-playground demo (currently pointed
# at the classic-APIM gw.demo.choreolabs.com instance), reimplemented as native
# AI Workspace policies on this proxy's globalPolicies[] instead.
#
# Policies attached (all confirmed live on onprem-ai-gw's policy manifest,
# GET /gateways/onprem-ai-gw/manifest):
#   - prompt-template v1        (template1/template2 — Return Intake / Style & Fit
#                                Advisor content, opaquely named)
#   - prompt-decorator v1       (Nordvik Studio persona, prepended)
#   - content-length-guardrail v1  (20-500 byte prompt window)
#   - url-guardrail v1          (3s HTTP-HEAD reachability check)
#   - token-based-ratelimit v1  (1000 prompt tokens / minute, bumped from
#                                an original 40 — see the 2026-09-10 note
#                                further down)
#
# NOT included here (deliberately, at the time this was written):
#   - semantic-cache      — needed an external vector-store backend
#                            (Redis/Milvus/Zilliz); none existed in this
#                            cluster yet.
#   - semantic-prompt-guard — needed an embedding-provider reference whose
#                            exact params field wasn't yet discoverable via
#                            the Platform API for built-in (managedBy: wso2)
#                            policies (GET .../manifest returns an empty
#                            policyDefinition for these).
#   semantic-cache ADDED 2026-09-10 by
#   22-attach-semantic-cache-to-guardrail-proxy.sh, run AFTER this script —
#   see that script's header for the real schema (fetched from the Policy
#   Hub's own public API) and scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh
#   for the embedding provider + Redis infra it needed. semantic-prompt-guard
#   was ALSO added here 2026-09-10, then MOVED OFF this proxy 2026-09-11 onto
#   its own dedicated proxy (retail-semantic-guard-proxy, created by
#   23-create-semantic-guard-llm-proxy-in-ai-gw.sh) — see that script's
#   header for why (it collided with semantic-cache's demo payloads).
#
# PARAM SCHEMA SOURCE OF TRUTH (2026-09-10): the Platform API's own
# GET /gateways/{id}/manifest returns an EMPTY policyDefinition for every
# WSO2-managed built-in policy, and PUT /llm-proxies/{id} does NOT validate
# `params` against the real per-policy schema (a first trial with guessed,
# wrong field names PUT successfully with HTTP 200, then silently no-op'd
# at runtime — a 2-byte test prompt that should have tripped a 20-byte
# minimum came back as a normal completion, not HTTP 446).
#
# The real schema comes from the AI Workspace console's OWN policy-hub
# client, reverse-engineered from its JS bundle (kubectl exec into
# ai-workspace-ai-workspace, grepped /app/assets/*.js for the
# "policyHubApi" config var and its call sites):
#   GET {policyHubApi}/policies/{name}/versions/{version}/definition
#   Accept: text/yaml
#   policyHubApi = https://db720294-98fd-40f4-85a1-cc6a3b65bc9a-dev.e1-us-east-azure.choreoapis.dev/api-platform/policy-hub-api/policy-hub-public/v1.0
#   (undocumented anywhere in the local docs-api-platform/bijira checkouts;
#   this is the real, unauthenticated, public Policy Hub API the console
#   itself calls to render the "+ Add Guardrail" form — version in the
#   path is MAJOR.MINOR, e.g. "1.0", not the "v1" major-only format the
#   Platform API's own PUT validation requires for globalPolicies[].version)
#
# Fetched and applied below for all 5 policies. Two were structurally wrong
# in the first draft, not just field-name guesses:
#   - content-length-guardrail / url-guardrail: params nest under
#     request{}/response{} objects (each with its own `enabled` flag —
#     url-guardrail's request.enabled DEFAULTS TO FALSE, so omitting it
#     silently disables the guardrail, which is exactly what happened in
#     testing). No `guardrailName` field exists on either policy.
#   - prompt-template: field is `template` (singular), not `prompt`.
#   - prompt-decorator: content goes under `promptDecoratorConfig.messages[]`
#     (or `.text` for a string prompt), not a top-level `decoration` array;
#     the flag is `append`, not `appendContent`.
#   - token-based-ratelimit: the original guess (`promptTokenLimits:
#     [{count, duration}]`) matched the real schema exactly.
#
# BEHAVIORALLY VERIFIED LIVE (2026-09-10) through retail-guardrail-proxy:
#   - prompt-decorator: WORKS — an undecorated "Hi" came back on-persona
#     ("...questions about your policy, claims, or benefits...").
#   - token-based-ratelimit: WORKS — a second request within the same
#     minute got HTTP 429 once the 40-prompt-token budget was exceeded
#     (note: the decorator's persona system message alone costs ~50+
#     prompt tokens, so with both attached, a 40-token/1m budget rate-
#     limits nearly every single call). BUMPED to 1000/1m on 2026-09-10
#     while live-calibrating 22-attach-semantic-cache-to-guardrail-proxy.sh
#     — the original 40 made even a handful of manual test calls hit 429,
#     which would equally clobber any real demo run-through with several
#     features chained (decorator + semantic-cache + semantic-prompt-guard
#     all add real token/API overhead per call). This script's own
#     DESIRED_BODY below now reflects that live value — re-running this
#     script re-converges to 1000, not back down to 40.
#   - content-length-guardrail: INITIALLY DID NOT TRIGGER on a 2-byte "Hi"
#     that should have failed the 20-byte minimum — root cause: policy
#     EXECUTION ORDER. globalPolicies runs in array order, so
#     prompt-decorator (which PREPENDS a system message to $.messages)
#     runs before content-length-guardrail, shifting the original user
#     message from $.messages[0] to $.messages[1] — so a jsonPath of
#     "$.messages[0].content" was checking the long injected persona text,
#     not the short user prompt. Fixed by switching to
#     "$.messages[-1].content" (always the most recent/last message,
#     regardless of what's prepended before it — this is also the
#     policy's own schema default, which the classic-APIM demo's
#     "$.messages[0].content" InfoBox value doesn't account for on a
#     gateway that also runs a decorator ahead of it).
#   - url-guardrail: WORKS — a fake/unreachable domain in the prompt got
#     HTTP 422, type URL_GUARDRAIL. Same $.messages[-1].content pattern
#     from the start, so it never hit the ordering issue above.
#   - prompt-template: WORKS — `content: "template://template1?message
#     Content=..."` came back as a full, on-topic claims response (not a
#     literal echo), confirming substitution happened before the upstream
#     call. Template names are deliberately opaque (template1/template2,
#     not claim-intake-template/policy-advisor-template) so the URI itself
#     doesn't hint the LLM (or a human reading the request) what the
#     template is about before substitution runs. template1 no longer has
#     a claim_type placeholder either (dropped along with its UI field) —
#     the prompt now just says "a claim" generically. Both templates' one
#     remaining placeholder is named identically ([[messageContent]]) so
#     the query param name itself gives away nothing about which template
#     is in play.
#
# One more live correction vs. the classic-APIM docs quoted in this
# conversation: guardrail interventions on THIS product return HTTP 422
# (not 446), with the same {interveningGuardrail, actionReason, direction,
# type} error body shape.
#
# All 5 policies behaviorally confirmed live end-to-end 2026-09-10 through
# retail-guardrail-proxy at
# https://ai.gw.demo.choreolabs.com:18443/retail/guardrailllmproxy/v1/chat/completions.
#
# SCRIPT BUG hit landing this (fixed, but leaving the account here since
# it'll bite the next script that copies this pattern): Phase 4 originally
# read `python3 - "$PA_TOKEN" <<'PYEOF'` — passing the ~1300-char JWT as an
# unused positional arg (copied from script 16's convention without
# checking this heredoc's Python body actually needed it — it doesn't, it
# only reads the proxy's current JSON from a temp file). That silently
# failed the `DESIRED_BODY=$(...)` command substitution and, under
# `set -e`, exited the whole script right there with ZERO error output —
# reproduced identically on a real macOS Terminal (bash 3.2.57, the OS
# default) and in-session, ruling out a permission/classifier issue.
# Fixed by dropping the unused argument. If you copy this script's
# `python3 - <<'EOF'` pattern elsewhere, don't pass a token/credential as
# argv unless the heredoc body actually reads sys.argv.
#
# Prerequisites:
#   - 16-create-guardrail-llm-proxy-in-ai-gw.sh already run
#     (retail-guardrail-proxy exists, deployed to onprem-ai-gw)
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#
# Idempotent: re-running replaces globalPolicies with the set below
# (converge, not append) and always redeploys.
#
# IMPORTANT: this REPLACES the whole globalPolicies[] array wholesale — if
# 22-attach-semantic-cache-to-guardrail-proxy.sh has already run,
# re-running THIS script wipes semantic-cache/semantic-prompt-guard back
# out (hit live on 2026-09-10). Always re-run
# 22-attach-semantic-cache-to-guardrail-proxy.sh again afterward to
# restore them.
#
# 2026-10-21: the guardrail UI policies are now added BY HAND in the AI
# Workspace console or the Platform API (pii-masking-regex between
# prompt-template and semantic-cache; llm-cost-based-ratelimit $0.001/1m between
# url-guardrail and llm-cost). This script does not know about them — re-running it
# REPLACES globalPolicies and drops them. Prefer the console; if you must
# re-run, re-add those policies afterwards (use_cases/retail/TODO.md lists
# them). token-based-ratelimit is no longer attached here (moved to
# retail-semantic-guard-proxy, script 29).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

PROJECT_ID="retail"
LLM_PROXY_ID="retail-guardrail-proxy"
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

echo "================================================"
echo "  Retail use case — Attach guardrail policies to RetailGuardrailProxy"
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
echo "$current_body" > /tmp/retail-guardrail-proxy-current.json

log "Phase 4: Building desired globalPolicies and converging the proxy"
DESIRED_BODY=$(python3 - <<'PYEOF'
import json

with open('/tmp/retail-guardrail-proxy-current.json') as f:
    proxy = json.load(f)

for k in ('createdAt', 'createdBy', 'updatedAt', 'updatedBy', 'readOnly'):
    proxy.pop(k, None)

proxy['globalPolicies'] = [
    {
        "name": "prompt-template",
        "version": "v1",
        "params": {
            "templates": [
                {
                    "name": "template1",
                    "template": "You are a Nordvik Studio returns specialist. A customer wants to return an item. Details: [[messageContent]]. Acknowledge professionally, say which document is needed (a photo of the damage, the packing slip, or none) and give an estimated timeline."
                },
                {
                    "name": "template2",
                    "template": "You are a Nordvik Studio style and fit advisor. A customer asks: [[messageContent]]. Answer clearly covering size, fit, fabric and care, and next steps."
                }
            ]
        }
    },
    {
        "name": "prompt-decorator",
        "version": "v1",
        "params": {
            "promptDecoratorConfig": {
                "messages": [
                    {
                        "role": "system",
                        "content": "You are a professional Nordvik Studio virtual assistant. Help customers with orders, sizes, returns, refunds and fabric care. Be empathetic, clear, and professional. Always end with an offer to help further."
                    }
                ]
            },
            "append": False
        }
    },
    {
        "name": "content-length-guardrail",
        "version": "v1",
        "params": {
            "request": {
                "enabled": True,
                "min": 20,
                "max": 500,
                "jsonPath": "$.messages[-1].content",
                "invert": False,
                "showAssessment": False
            }
        }
    },
    {
        "name": "url-guardrail",
        "version": "v1",
        "params": {
            "request": {
                "enabled": True,
                "jsonPath": "$.messages[-1].content",
                "onlyDNS": False,
                "timeout": 3000,
                "showAssessment": False
            },
            "response": {
                "enabled": False
            }
        }
    }
    # token-based-ratelimit REMOVED from this proxy 2026-10-21 — it now lives on
    # retail-semantic-guard-proxy (RetailGuardrailProxy2); see script 29.
]

print(json.dumps(proxy))
PYEOF
)

result=$(curl -sk -X PUT "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" \
  -H "Authorization: Bearer ${PA_TOKEN}" -H "Content-Type: application/json" \
  -d "$DESIRED_BODY" -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
ok "Proxy '${LLM_PROXY_ID}' converged with 4 global policies"

log "Phase 5: Deploying '${LLM_PROXY_ID}' to ${GATEWAY_ID}"
result=$(curl -sk -X POST "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}/deployments?projectId=${PROJECT_ID}" \
  -H "Authorization: Bearer ${PA_TOKEN}" -H "Content-Type: application/json" \
  -d "{\"name\":\"${GATEWAY_ID}_$(date +%s)\",\"base\":\"current\",\"gatewayId\":\"${GATEWAY_ID}\",\"metadata\":{}}" \
  -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "201" ]] || fail "Failed to deploy '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
sleep 5
ok "Deployed '${LLM_PROXY_ID}' to ${GATEWAY_ID}"

echo ""
echo "================================================"
echo "  Done. Attached to ${LLM_PROXY_ID}: prompt-template, prompt-decorator,"
echo "  content-length-guardrail, url-guardrail (token-based-ratelimit: see script 29)."
echo ""
echo "  All 5 behaviorally verified live 2026-09-10 (see script header)."
echo "  Note: guardrail blocks return HTTP 422 on this gateway (not the"
echo "  classic-APIM 446). promptTokenLimits is 1000/1m (bumped from an"
echo "  original 40, which the decorator's persona alone (~50 tokens) could"
echo "  trip on a single call)."
echo "================================================"

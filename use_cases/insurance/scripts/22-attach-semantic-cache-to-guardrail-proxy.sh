#!/bin/bash
set -e

# ========================================
# Adds semantic-cache (v1.1) to InsuranceGuardrailProxy's
# (insurance-guardrail-proxy) globalPolicies[], on top of the 5 already
# attached by 18-attach-guardrail-policies-to-guardrail-proxy.sh. Requires
# scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh to have already run
# (embedding_provider + vector_db_provider configured on the ai-gw gateway,
# Redis deployed) — semantic-cache reads both as systemParameters resolved
# from the gateway's config.toml.
#
# RENAMED 2026-09-11 (was 22-attach-semantic-policies-to-guardrail-proxy.sh,
# and used to also attach semantic-prompt-guard here). SPLIT OUT: that
# policy now lives on its own dedicated proxy — see
# 23-create-semantic-guard-llm-proxy-in-ai-gw.sh's header for the full
# collision story (short version: SemanticCaching.jsx's demo payloads go
# through prompt-template first, which expands them into long
# claims-specialist-style instructions that scored only ~0.55-0.61 against
# semantic-prompt-guard's 5 short customer-question allowedPhrases here,
# so every cache-panel call got blocked with 422 before cache lookup ever
# mattered — attach-guard-and-cache-to-the-same-proxy just doesn't work
# for these two specific demo payloads).
#
# PARAM SCHEMA SOURCE (2026-09-10): the Platform API's /gateways/{id}/manifest
# returns an empty policyDefinition for semantic-cache (like every other
# WSO2-managed built-in policy), so the real schema came from the Policy
# Hub's own public API (unauthenticated, same endpoint the AI Workspace
# console's "+ Add Guardrail" form itself calls):
#   GET {policyHubApi}/policies/semantic-cache/versions/1.1/definition
#   Accept: text/yaml
# Confirmed real field names (differs from the doc-page UI labels, which
# use Title Case display names, not the JSON param names): similarityThreshold,
# jsonPath, streamingJsonPath, cacheUnauthenticated (bool).
# version: "v1", matching the major-only/v-prefixed convention script 18
# already validated live for the other 5 policies (Policy Hub reports "1.1"
# as the hub version, but the Platform API's own globalPolicies[].version
# field takes "v1" — hub minor version is not part of that string).
#
# SIMILARITYTHRESHOLD CALIBRATION (2026-09-10, behaviorally verified live):
# semantic-cache's similarityThreshold does NOT compare 1:1 against the
# real cosine similarity the way semantic-prompt-guard's
# allow/denySimilarityThreshold do (confirmed on THAT policy: a guard
# block's own `assessments` field prints e.g.
# "similarity=0.4177 < threshold=0.6500" — an exact, unscaled match to the
# configured value). semantic-cache's internal Redis KNN comparison instead
# applies some additional scaling before comparing — empirically
# reverse-engineered from the gateway-runtime pod's own log line
# (`Distance Score: X | Similarity Score: Y | Similarity Threshold: Z`)
# across several live trials:
#   configured 0.85 -> logged effective threshold 0.940000
#   configured 0.75 -> logged effective threshold 0.900000
#   (both fit effective = 1 - (1-configured)/2.5)
# Net effect: a real same-topic paraphrase pair that measured 0.886 actual
# cosine similarity MISSED at configured 0.75 and 0.85 (both docs-
# "recommended" values), only HIT once configured dropped to ~0.65
# (effective ≈0.86) or lower. 0.65 was chosen after live A/B verification
# on this exact gateway build: a same-topic reworded paraphrase (real
# similarity ~0.886) reliably HITs, while a structurally/topically
# distinct insurance question reliably MISSes. Re-verify if this policy's
# engine version changes — this is empirical calibration for this specific
# build, not a documented constant.
#
# cacheUnauthenticated=true: this proxy's inbound auth is api-key-auth
# against a single static pre-shared key (security.apiKey) — there is no
# per-application/subscriber identity for the cache to bind entries to, so
# with the default (false) NOTHING would ever be cached ("requests with no
# resolvable caller identity are not cached unless cacheUnauthenticated is
# explicitly enabled" — confirmed in the policy's own description). The
# schema's cache-poisoning warning for this setting assumes multiple
# DISTINCT identity-less callers sharing a bucket; this proxy already has
# exactly that shared-secret trust model regardless of this flag, so
# enabling it adds no new exposure here. Do not carry this default into a
# proxy with real per-caller subscriptions without re-reading that warning.
#
# GLOBALPOLICIES ORDER: inserted right after prompt-template, before
# prompt-decorator/content-length-guardrail/url-guardrail/token-based-
# ratelimit — NOT at the very front. prompt-template must run first (it
# substitutes template://... URIs into full prompt text; putting
# semantic-cache ahead of it would have it cache the raw un-expanded URI
# string for the PromptTemplate.jsx demo instead of the real prompt text).
#
# Prerequisites:
#   - 18-attach-guardrail-policies-to-guardrail-proxy.sh already run
#     (the 5 existing policies are there to append after) — MUST run
#     immediately before this script if 18 is ever re-run later: 18
#     replaces globalPolicies[] wholesale and will wipe this back out
#     (hit live on 2026-09-10).
#   - scripts/deployment/13.1-configure-ai-gw-semantic-cache.sh already run
#   - credentials.json has IdentityServer740.applications.AIWorkspace (setup-is-identity-resources.sh)
#
# Idempotent: re-running removes any previous semantic-cache entry (by
# name, and also drops a legacy semantic-prompt-guard entry if this proxy
# still has one from before the split) before re-inserting, so repeated
# runs converge rather than duplicate.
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
echo "  Insurance use case — Attach semantic-cache to InsuranceGuardrailProxy"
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

EXISTING_POLICY_COUNT=$(python3 -c "import json; print(len(json.load(open('/tmp/insurance-guardrail-proxy-current.json')).get('globalPolicies', [])))")
log "Current globalPolicies count: ${EXISTING_POLICY_COUNT}"

log "Phase 4: Inserting semantic-cache and converging the proxy"
DESIRED_BODY=$(python3 - <<'PYEOF'
import json

with open('/tmp/insurance-guardrail-proxy-current.json') as f:
    proxy = json.load(f)

for k in ('createdAt', 'createdBy', 'updatedAt', 'updatedBy', 'readOnly'):
    proxy.pop(k, None)

existing = proxy.get('globalPolicies', [])
# Drop any previous run's semantic-cache entry (and a legacy
# semantic-prompt-guard entry, if this proxy still has one from before the
# 2026-09-11 split onto its own proxy) so re-running converges instead of
# duplicating/leaving stale state.
existing = [p for p in existing if p.get('name') not in ('semantic-cache', 'semantic-prompt-guard')]

new_policies = [
    {
        "name": "semantic-cache",
        "version": "v1",
        "params": {
            "similarityThreshold": 0.65,
            "jsonPath": "$.messages[-1].content",
            "cacheUnauthenticated": True
        }
    }
]

# Insert right after prompt-template (see script header for why: it must
# run first so its substitution happens before anything else evaluates
# message content; falls back to appending at the end if prompt-template
# isn't found, so this script doesn't hard-fail on an unexpected policy set).
insert_at = len(existing)
for i, p in enumerate(existing):
    if p.get('name') == 'prompt-template':
        insert_at = i + 1
        break

proxy['globalPolicies'] = existing[:insert_at] + new_policies + existing[insert_at:]

print(json.dumps(proxy))
PYEOF
)

result=$(curl -sk -X PUT "${PLATFORM_API_URL}/llm-proxies/${LLM_PROXY_ID}?projectId=${PROJECT_ID}" \
  -H "Authorization: Bearer ${PA_TOKEN}" -H "Content-Type: application/json" \
  -d "$DESIRED_BODY" -w "\n__HTTP_STATUS__:%{http_code}")
http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
[[ "$http_code" == "200" ]] || fail "Failed to update LLM proxy '${LLM_PROXY_ID}': HTTP ${http_code} — ${body_out}"
NEW_POLICY_COUNT=$(python3 -c "import sys,json; print(len(json.loads(sys.argv[1]).get('globalPolicies', [])))" "$body_out")
ok "Proxy '${LLM_PROXY_ID}' converged with ${NEW_POLICY_COUNT} global policies"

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
echo "  Done. insurance-guardrail-proxy now has ${NEW_POLICY_COUNT} global"
echo "  policies, including semantic-cache."
echo "================================================"

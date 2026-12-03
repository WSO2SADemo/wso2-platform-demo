#!/usr/bin/env bash
# 27-publish-gateway-apis-to-api-portal.sh
# Publishes to the API Portal (https://apiportal.demo.choreolabs.com, org fullfloworg) what is live on:
#   - selfhosted-gw : the 7 PlatformInsurance* REST APIs  (definitions from apim_artefacts/;
#                     each swagger declares BearerAuth so the portal's try-it shows a token field)
#   - ai-gw         : the OpenAI-compatible LLM proxies that are actually deployed (as REST APIs,
#                     chat-completions contract; up to 9, see llm() below) + the
#                     customer-employee-mcp-server MCP proxy (tools from api_portal/)
# Deliberately NOT published: test-proxy (throwaway), claudecodeproxy (Anthropic Messages API, not
# chat-completions; for Claude Code, not portal users), the never-deployed dummy guardrail proxy (36),
# and the non-Platform Insurance* APIs (they run on APIM AIO's own gateway, not selfhosted-gw / ai-gw).
#
# Auth: the portal runs authorization.mode=role, so it needs a USER token whose access token carries
# the "roles" claim (ap_admin). Without TOKEN_FILE set, this script gets a fresh one itself through
# get_api_portal_token.sh (password grant as the IS admin on the API-Portal app — no browser).
# The use-case teardown (scripts/usecase/teardown-usecase.sh) deletes what this publishes; keep the
# manifest's apiPortal list in sync when adding entries here.
#
# Idempotent: an already-existing handle (HTTP 409) is updated in place (PUT /apis/{id}).
# Usage: ./27-publish-gateway-apis-to-api-portal.sh   (or TOKEN_FILE=<path> to reuse a token)
# Requires: curl, jq

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$SCRIPT_DIR/.."
if [[ -z "${TOKEN_FILE:-}" ]]; then
  TOKEN_FILE="${TMPDIR:-/tmp}/api-portal-token"
  TOKEN_FILE="$TOKEN_FILE" "$SCRIPT_DIR/../../../scripts/wso2_component_configurations/get_api_portal_token.sh" || exit 1
fi
PORTAL="https://apiportal.demo.choreolabs.com/api-portal/api/v0.9"
SELFHOSTED_GW="https://selfhosted-gw.demo.choreolabs.com:8443"
# ai-gw items are called from the browser (MCP Playground "Connect", LLM proxies' "Try it"): publish the
# nginx ingress on 443 (trusted cert after Phase O + CORS preflight answered by nginx;
# scripts/deployment/13.2-expose-ai-gw-browser-ingress.sh), NOT :18443 — that listener has the agents'
# pinned self-signed cert and no OPTIONS routes -> ERR_CERT_AUTHORITY_INVALID, then CORS failures.
AI_GW="https://ai.gw.demo.choreolabs.com"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ -s "$TOKEN_FILE" ]] || fail "No token at $TOKEN_FILE — run get_api_portal_token.sh first"
TOKEN=$(cat "$TOKEN_FILE")
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# publish <kind: apis|mcp-servers> <metadata-json> <definition-file>
publish() {
  local kind=$1 meta=$2 def=$3 id code
  id=$(jq -r .id <<< "$meta")
  code=$(curl -sk -o "$WORK/resp" -w "%{http_code}" -X POST "$PORTAL/$kind" \
    -H "Authorization: Bearer $TOKEN" -H "Accept: application/json" \
    -F "metadata=$meta" -F "definition=@$def")
  case "$code" in
    201|200) ok "$kind/$id created" ;;
    409)     # Already published: PUT the same metadata + definition so spec changes
             # (e.g. a new securitySchemes block for the try-it console) reach the portal.
             code=$(curl -sk -o "$WORK/resp" -w "%{http_code}" -X PUT "$PORTAL/$kind/$id" \
               -H "Authorization: Bearer $TOKEN" -H "Accept: application/json" \
               -F "metadata=$meta" -F "definition=@$def")
             case "$code" in
               200|201|204) ok "$kind/$id updated" ;;
               *) warn "$kind/$id exists, update FAILED (HTTP $code): $(head -c 300 "$WORK/resp")"; FAILED=1 ;;
             esac ;;
    *)       warn "$kind/$id FAILED (HTTP $code): $(head -c 300 "$WORK/resp")"; FAILED=1 ;;
  esac
}
FAILED=0

meta_json() { # id name version description type url tags-json
  jq -nc --arg id "$1" --arg name "$2" --arg v "$3" --arg d "$4" --arg t "$5" --arg u "$6" --argjson tags "$7" \
    '{id:$id,name:$name,version:$v,description:$d,type:$t,agentVisibility:"VISIBLE",status:"PUBLISHED",tags:$tags,endPoints:{productionURL:$u,sandboxURL:$u}}'
}

# ─── selfhosted-gw: PlatformInsurance* REST APIs ─────────────────────────────
log "Publishing selfhosted-gw REST APIs"
for dir in "$USECASE_DIR"/apim_artefacts/Platform*/; do
  name=$(basename "$dir")
  ctx=$(awk '/^ *context:/{print $2; exit}' "$dir/api.yaml")
  ver=$(awk '/^ *version:/ && $2 !~ /^v4/{print $2; exit}' "$dir/api.yaml")
  # First description line under info: (no PyYAML dependency); falls back to the API name
  desc=$(awk '/^info:/{i=1;next} i&&/^[^ ]/{exit} i&&/^ +description:/{sub(/^ +description: *[|>]?-? */,""); if($0=="")getline; sub(/^ +/,""); print; exit}' "$dir/Definitions/swagger.yaml")
  desc=$(sed -E 's/[ ,—-]+$//' <<< "${desc:-$name}")
  publish apis "$(meta_json "$(tr 'A-Z' 'a-z' <<< "$name")-${ver//./-}" "$name" "$ver" "$desc" REST \
    "${SELFHOSTED_GW}${ctx}/${ver}" '["insurance","selfhosted-gw"]')" "$dir/Definitions/swagger.yaml"
done

# ─── ai-gw: LLM proxies as REST APIs ─────────────────────────────────────────
log "Publishing ai-gw LLM proxies"
cat > "$WORK/llm-openapi.yaml" <<'EOF'
openapi: 3.0.3
info: {title: LLM proxy (OpenAI-compatible), version: v1.0}
# The portal's "Try it" shows a token field only when a security scheme is declared. LLM proxies take
# the proxy's API key as "Authorization: Bearer <key>" (02.2/02.4 security.apiKey, valuePrefix Bearer).
components:
  securitySchemes:
    BearerAuth: {type: http, scheme: bearer, description: "LLM proxy API key (credentials.json openAI.insurnce_app_*_llm_proxy)"}
security:
  - BearerAuth: []
paths:
  /v1/chat/completions:
    post:
      summary: Create a chat completion
      requestBody:
        required: true
        content:
          application/json:
            schema:
              type: object
              required: [messages]
              properties:
                model: {type: string}
                messages:
                  type: array
                  items:
                    type: object
                    properties: {role: {type: string}, content: {type: string}}
      responses:
        '200': {description: Chat completion}
EOF
# Portal id = the AI Workspace proxy id. Only proxies actually routed on ai-gw are published: an
# unauthenticated POST answers 401 when the route exists and 404 when it doesn't (OpenAI-only install
# without the Mistral pair, optional phases not run). A 404'd entry is also removed from the portal so
# it doesn't advertise a dead endpoint (e.g. the old /insurance/semanticguardllmproxy context).
llm() { # id name description context
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "${AI_GW}$4/v1/chat/completions" -H 'Content-Type: application/json' -d '{}' || echo 000)
  if [[ "$code" == 404 ]]; then
    code=$(curl -sk -o /dev/null -w '%{http_code}' -X DELETE "$PORTAL/apis/$1" -H "Authorization: Bearer $TOKEN")
    case "$code" in
      20*) warn "apis/$1: $4 not deployed on ai-gw — removed from the portal" ;;
      *)   log  "apis/$1: $4 not deployed on ai-gw — skipped" ;;
    esac
    return
  fi
  publish apis "$(meta_json "$1" "$2" "v1.0" "$3" REST "${AI_GW}$4" '["insurance","ai-gw","llm"]')" "$WORK/llm-openapi.yaml"
}
llm insurance-llmproxy-openai          "Insurance Customer OpenAI LLM Proxy"  "OpenAI LLM proxy for the customer insurance agent (02.4)"          /insurance/customeropenaillmproxy
llm insurance-llmproxy-openai-internal "Insurance Employee OpenAI LLM Proxy"  "OpenAI LLM proxy for the employee/manager insurance agent (02.4)"  /insurance/insuranceinternalopenaillmproxy
llm insurance-llmproxy                 "Insurance Customer LLM Proxy"         "Mistral LLM proxy for the customer insurance agent (02.2, only with a Mistral provider)" /insurance/customerllmproxy
llm insurance-llmproxy-internal        "Insurance Internal LLM Proxy"         "Mistral LLM proxy for the employee/manager insurance agent (02.2, only with a Mistral provider)" /insurance/insuranceinternalllmproxy
llm insurance-guardrail-proxy          "InsuranceGuardrailProxy"              "Guardrail UI / evaluation agent: guardrails, semantic cache, PII masking, spend limit (16, 18, 22, 34)" /insurance/guardrailllmproxy
llm insurance-semantic-guard-proxy     "InsuranceGuardrailProxy2"             "Guardrail UI: semantic prompt guard + token-based rate limit (23, 29)" /insurance/guardrailllmproxy2
llm insurance-guardrail-proxy-3        "InsuranceGuardrailProxy3"             "Guardrail UI Prompt Compression page: prompt-compressor + llm-cost (32)" /insurance/guardrailllmproxy3
llm insurance-guardrail-proxy-4        "InsuranceGuardrailProxy4"             "Guardrail UI Model Weighted Round Robin page: model-weighted-round-robin + llm-cost (35)" /insurance/guardrailllmproxy4
llm insurance-claims-agent-llmproxy    "InsuranceClaimsAgentProxy"            "OpenAI LLM proxy for the durable claims agent (31, Phase Q)" /insurance/claimsagentllmproxy

# ─── ai-gw: MCP proxy ────────────────────────────────────────────────────────
log "Publishing ai-gw MCP proxy"
publish mcp-servers "$(meta_json customer-employee-mcp-server "CustomerEmployeeMcpServer" "v1.0.0" \
  "Insurance customer & employee MCP server (policies, claims)" MCP \
  "${AI_GW}/insurance/customer-employee-mcp-server/mcp" '["insurance","ai-gw","mcp"]')" \
  "$USECASE_DIR/api_portal/customer-employee-mcp-tools.json"

[[ "$FAILED" == 0 ]] || fail "Some items failed — see warnings above"
ok "Done. APIs: $PORTAL/apis   MCP servers: $PORTAL/mcp-servers"

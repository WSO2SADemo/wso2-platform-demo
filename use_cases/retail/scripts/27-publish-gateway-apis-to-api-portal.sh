#!/usr/bin/env bash
# 27-publish-gateway-apis-to-api-portal.sh
# Publishes to the API Portal (https://apiportal.demo.choreolabs.com, org fullfloworg) what is live on:
#   - selfhosted-gw : the 7 PlatformRetail* REST APIs  (definitions from apim_artefacts/;
#                     each swagger declares BearerAuth so the portal's try-it shows a token field)
#   - ai-gw         : 6 LLM proxies (as REST APIs, chat-completions contract) + the
#                     customer-employee-mcp-server MCP proxy (tools from api_portal/)
# Deliberately NOT published: test-proxy (throwaway), and the non-Platform Retail*
# APIs (they run on APIM AIO's own gateway, not selfhosted-gw / ai-gw).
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
# The AI Gateway's browser ingress (443, trusted mkcert cert, CORS for the API Portal incl. MCP session headers):
# :18443 serves a self-signed cert that only names the in-cluster service (pinned by the agents), so browsers
# (the MCP playground, try-it) fail there with ERR_CERT_AUTHORITY_INVALID.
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

# ─── selfhosted-gw: PlatformRetail* REST APIs ─────────────────────────────
log "Publishing selfhosted-gw REST APIs"
for dir in "$USECASE_DIR"/apim_artefacts/Platform*/; do
  name=$(basename "$dir")
  ctx=$(awk '/^ *context:/{print $2; exit}' "$dir/api.yaml")
  ver=$(awk '/^ *version:/ && $2 !~ /^v4/{print $2; exit}' "$dir/api.yaml")
  # First description line under info: (no PyYAML dependency); falls back to the API name
  desc=$(awk '/^info:/{i=1;next} i&&/^[^ ]/{exit} i&&/^ +description:/{sub(/^ +description: *[|>]?-? */,""); if($0=="")getline; sub(/^ +/,""); print; exit}' "$dir/Definitions/swagger.yaml")
  desc=$(sed -E 's/[ ,—-]+$//' <<< "${desc:-$name}")
  publish apis "$(meta_json "$(tr 'A-Z' 'a-z' <<< "$name")-${ver//./-}" "$name" "$ver" "$desc" REST \
    "${SELFHOSTED_GW}${ctx}/${ver}" '["retail","selfhosted-gw"]')" "$dir/Definitions/swagger.yaml"
done

# ─── ai-gw: LLM proxies as REST APIs ─────────────────────────────────────────
log "Publishing ai-gw LLM proxies"
cat > "$WORK/llm-openapi.yaml" <<'EOF'
openapi: 3.0.3
info: {title: LLM proxy (OpenAI-compatible), version: v1.0}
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
llm() { # id name context description
  publish apis "$(meta_json "$1" "$2" "v1.0" "$3" REST "${AI_GW}$4" '["retail","ai-gw","llm"]')" "$WORK/llm-openapi.yaml"
}
llm retail-llmproxy-openai          "Retail Customer OpenAI LLM Proxy"  "OpenAI LLM proxy for the customer retail agent"          /retail/customeropenaillmproxy
llm retail-llmproxy-openai-internal "Retail Employee OpenAI LLM Proxy"  "OpenAI LLM proxy for the employee/manager retail agent"  /retail/retailinternalopenaillmproxy
llm retail-llmproxy                 "Retail Customer LLM Proxy"         "Mistral LLM proxy for the customer retail agent"          /retail/customerllmproxy
llm retail-llmproxy-internal        "Retail Internal LLM Proxy"         "Mistral LLM proxy for the employee/manager retail agent"  /retail/retailinternalllmproxy
llm retail-guardrail-proxy          "Retail Guardrail LLM Proxy"        "OpenAI LLM proxy with guardrails and semantic caching, for the evaluation agent" /retail/guardrailllmproxy
llm retail-semantic-guard-proxy     "Retail Semantic Guard LLM Proxy"   "OpenAI LLM proxy carrying only the semantic prompt guard" /retail/semanticguardllmproxy

# Claude Code LLM proxy (generic, scripts/usecase/claude-code-proxy.sh): Anthropic Messages API, not OpenAI-compatible.
cat > "$WORK/anthropic-openapi.yaml" <<'YAML'
openapi: 3.0.3
info: {title: Claude Code LLM proxy (Anthropic Messages API), version: v1.0}
paths:
  /v1/messages:
    post:
      summary: Create a message (Claude); header X-API-Key = the proxy key, anthropic-version = 2023-06-01
      requestBody:
        required: true
        content:
          application/json:
            schema:
              type: object
              required: [model, max_tokens, messages]
              properties:
                model: {type: string, example: claude-haiku-4-5}
                max_tokens: {type: integer}
                system: {type: string}
                messages:
                  type: array
                  items:
                    type: object
                    properties: {role: {type: string}, content: {}}
      responses:
        '200': {description: Message}
YAML
publish apis "$(meta_json claudecodeproxy "Claude Code LLM Proxy" "v1.0" \
  "Generic Claude Code proxy (Anthropic): web development only (prompt decorator), demo-folder regex guardrail, token rate limit, cost" \
  REST "${AI_GW}/retail/claudecodeproxy" '["retail","ai-gw","llm","anthropic"]')" "$WORK/anthropic-openapi.yaml"

# ─── ai-gw: MCP proxy ────────────────────────────────────────────────────────
log "Publishing ai-gw MCP proxy"
publish mcp-servers "$(meta_json customer-employee-mcp-server "CustomerEmployeeMcpServer" "v1.0.0" \
  "Nordvik Studio customer & employee MCP server (members, orders, returns, catalogue search, purchases)" MCP \
  "${AI_GW}/retail/customer-employee-mcp-server/mcp" '["retail","ai-gw","mcp"]')" \
  "$USECASE_DIR/api_portal/customer-employee-mcp-tools.json"

# GitHub MCP proxy (githubmcp, scripts/usecase/github-mcp-proxy.sh): only the tools the gateway's mcp-acl-list approves.
# api_portal/githubmcp-tools.json = the gateway's tools/list for an is740 client (regenerate after changing allowedTools).
publish mcp-servers "$(meta_json githubmcp "GitHubMcp" "v1.0.0" \
  "GitHub MCP server through the AI Gateway: approved read-only tools only (GitHub token held by the gateway, is740 token to call)" MCP \
  "${AI_GW}/githubmcp/mcp" '["retail","ai-gw","mcp","github"]')" \
  "$USECASE_DIR/api_portal/githubmcp-tools.json"

[[ "$FAILED" == 0 ]] || fail "Some items failed — see warnings above"
ok "Done. APIs: $PORTAL/apis   MCP servers: $PORTAL/mcp-servers"

#!/usr/bin/env bash
# github-mcp-proxy.sh <usecase-id>
#
# Deploy step: a GitHub MCP proxy on the AI Gateway for the Claude Code demo, next to the use case's
# claudecodeproxy (LLM proxy). Defined in version control at manifest githubMcp.definition.
#   1. is740 M2M app (definition isApp, client_credentials, JWT tokens) — the client identity. The
#      Platform API has no API keys for MCP proxies (no /mcp-proxies/{id}/api-keys), so clients present
#      an is740 JWT checked by mcp-auth (issuer WSO2IS740). Its id/secret → credentials.json github.mcpClient.
#   2. discover GitHub's tools/resources/prompts (POST /mcp-proxies/fetch-server-info with the PAT) —
#      POST /mcp-proxies does not discover capabilities itself (see retail 02.2 Phase 5)
#   3. create/update the MCP proxy: upstream = GitHub remote MCP server with credentials.json
#      github.mcpPat as "Authorization: Bearer"; policies mcp-auth, then mcp-acl-list (tools deny +
#      allowedTools as exceptions, resources/prompts deny + allowedResources/allowedPrompts)
#   4. always push a NEW deployment to onprem-ai-gw (a PUT alone never reaches the data plane)
#   5. Claude Code demo client (the folder holding claude.codeDemoSettingsFile's .claude/): .mcp.json gets
#      server "github-via-wso2-gateway" (definition clientServerName) with headersHelper .claude/github-mcp-token.sh
#      (a generated copy of scripts/usecase/github-mcp-token.sh); settings.local.json enables it
#      (enabledMcpjsonServers) and hides the claude.ai connectors (deniedMcpServers https://*)
#   6. verify: no token → 401; with token → tools/list returns exactly the allowed tools
# Idempotent. Re-run after editing allowedTools.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id>}
M=$(uc_manifest "$UC")
trap 'papi_close; rm -f "$RESP"' EXIT
jq -e '.githubMcp' "$M" >/dev/null || { log "no githubMcp section in $UC — nothing to do"; exit 0; }
PROJECT=$(jq -r '.aiWorkspace.project' "$M")
DEF="$ROOT_DIR/$(jq -r '.githubMcp.definition' "$M")"
PUBLIC=$(jq -r '.githubMcp.publicBaseUrl // "http://ai.gw.demo.choreolabs.com:18080"' "$M")
GATEWAY_ID=onprem-ai-gw
[[ -f "$DEF" ]] || fail "definition $DEF not found"
ID=$(jq -r .id "$DEF"); CONTEXT=$(jq -r .context "$DEF"); UPSTREAM=$(jq -r .upstreamUrl "$DEF"); APP=$(jq -r .isApp "$DEF")
PAT=$(cred .github.mcpPat)
[[ -n "$PAT" && "$PAT" != your-* ]] || fail "credentials.json github.mcpPat not set (GitHub fine-grained PAT)"
save_cred() { local t; t=$(mktemp); jq --arg p "$1" --arg v "$2" 'setpath($p|split("."); $v)' "$CREDENTIALS_FILE" > "$t" && mv "$t" "$CREDENTIALS_FILE" && chmod 600 "$CREDENTIALS_FILE"; }

# ── 1. is740 M2M app (super admin Basic auth, like setup-is-identity-resources.sh Phase 0) ──
app_lookup() { CODE=$(is_http GET "/api/server/v1/applications?filter=$(enc "name eq $APP")"); [[ $CODE == 200 ]] || fail "IS app lookup: HTTP $CODE $(head -c 200 "$RESP")"; jq -r '.applications[0].id // empty' "$RESP"; }
APP_ID=$(app_lookup)
if [[ -z "$APP_ID" ]]; then
  CODE=$(is_http POST /api/server/v1/applications "$(jq -nc --arg n "$APP" '{name:$n, templateId:"m2m-application",
    description:"Claude Code demo client of the GitHub MCP proxy on the AI Gateway (github-mcp-proxy.sh)",
    inboundProtocolConfiguration:{oidc:{grantTypes:["client_credentials"], publicClient:false}}}')")
  [[ $CODE =~ ^20 ]] || fail "create IS app $APP: HTTP $CODE $(head -c 300 "$RESP")"
  APP_ID=$(app_lookup); [[ -n "$APP_ID" ]] || fail "created $APP but cannot find it"; ok "created is740 app $APP"
else ok "is740 app $APP exists"; fi
CODE=$(is_http GET "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc"); [[ $CODE == 200 ]] || fail "get oidc of $APP: HTTP $CODE"
if [[ "$(jq -r '.accessToken.type' "$RESP")" != JWT || "$(jq -r '.accessToken.applicationAccessTokenExpiryInSeconds' "$RESP")" != 28800 ]]; then
  # mcp-auth validates a signed JWT against is740's JWKS; 8h so a Claude Code session outlives the token less often
  CODE=$(is_http PUT "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc" \
    "$(jq -c '.accessToken.type="JWT" | .accessToken.applicationAccessTokenExpiryInSeconds=28800' "$RESP")")
  [[ $CODE == 200 ]] || fail "update oidc of $APP: HTTP $CODE $(head -c 300 "$RESP")"; ok "$APP: JWT access tokens, 8h expiry"
  CODE=$(is_http GET "/api/server/v1/applications/$APP_ID/inbound-protocols/oidc")
fi
save_cred github.mcpClient.appName "$APP"
save_cred github.mcpClient.clientId "$(jq -r .clientId "$RESP")"
save_cred github.mcpClient.clientSecret "$(jq -r .clientSecret "$RESP")"
ok "client id/secret saved to credentials.json github.mcpClient"

# ── 2. GitHub capabilities (Platform API fetches them with the PAT) ──
CODE=$(papi_http POST "/mcp-proxies/fetch-server-info" "$(jq -nc --arg u "$UPSTREAM" --arg v "Bearer $PAT" '{url:$u, auth:{type:"bearer", header:"Authorization", value:$v}}')")
[[ $CODE == 200 ]] || fail "fetch-server-info $UPSTREAM: HTTP $CODE $(head -c 300 "$RESP") (PAT expired or lacking access?)"
CAPS=$(jq -c '{tools:(.tools//[]), resources:(.resources//[]), prompts:(.prompts//[])}' "$RESP")
ok "GitHub MCP: $(jq '.tools|length' <<<"$CAPS") tools, $(jq '.resources|length' <<<"$CAPS") resources, $(jq '.prompts|length' <<<"$CAPS") prompts"
UNKNOWN=$(jq -r --argjson c "$CAPS" '.allowedTools - [$c.tools[].name] | join(", ")' "$DEF")
[[ -z "$UNKNOWN" ]] || warn "allowedTools not offered by GitHub with this PAT (left in the ACL, harmless): $UNKNOWN"

# ── 3. MCP proxy ──
BODY=$(jq -c --arg p "$PROJECT" --arg v "Bearer $PAT" --argjson c "$CAPS" '{
  id, displayName, description, version, context, mcpSpecVersion, projectId:$p,
  upstream:{main:{url:.upstreamUrl, auth:{type:"bearer", header:"Authorization", value:$v}}},
  policies:[
    {name:"mcp-auth", version:"v1", params:{issuers:["WSO2IS740"], forwardToken:false, forwardTokenStripScheme:false,
      forwardedTokenHeader:"x-forwarded-authorization", userIdClaim:"sub",
      tools:{enabled:true}, resources:{enabled:true}, prompts:{enabled:true}, methods:{enabled:true}}},
    {name:"mcp-acl-list", version:"v1", params:{
      tools:{mode:"deny", exceptions:.allowedTools},
      resources:{mode:"deny", exceptions:(.allowedResources // [])},
      prompts:{mode:"deny", exceptions:(.allowedPrompts // [])}}}],
  capabilities:$c}' "$DEF")
CODE=$(papi_http GET "/mcp-proxies/$ID?projectId=$PROJECT")
if [[ $CODE == 200 ]]; then
  CODE=$(papi_http PUT "/mcp-proxies/$ID?projectId=$PROJECT" "$BODY"); [[ $CODE == 200 ]] || fail "update $ID: HTTP $CODE $(head -c 300 "$RESP")"
  ok "$ID updated (upstream PAT, mcp-auth, mcp-acl-list, capabilities)"
elif [[ $CODE == 404 ]]; then
  CODE=$(papi_http POST "/mcp-proxies?projectId=$PROJECT" "$BODY"); [[ $CODE =~ ^20 ]] || fail "create $ID: HTTP $CODE $(head -c 300 "$RESP")"
  ok "$ID created in project $PROJECT"
else fail "get $ID: HTTP $CODE $(head -c 300 "$RESP")"; fi

# ── 4. deploy (always a new deployment) ──
CODE=$(papi_http POST "/mcp-proxies/$ID/deployments?projectId=$PROJECT" "$(jq -nc --arg n "${GATEWAY_ID}_$(date +%s)" --arg g "$GATEWAY_ID" '{name:$n,base:"current",gatewayId:$g,metadata:{}}')")
[[ $CODE =~ ^20 ]] || fail "deploy $ID: HTTP $CODE $(head -c 300 "$RESP")"; ok "$ID deployed to $GATEWAY_ID"

# ── 5. Claude Code demo client ──
# The demo project gets its OWN copy of the helper (.claude/github-mcp-token.sh, credentials.json path baked in)
# so the .mcp.json shown to clients reads short: server name + gateway URL + relative helper path.
URL="$PUBLIC$CONTEXT/mcp"; HELPER="$ROOT_DIR/scripts/usecase/github-mcp-token.sh"; chmod +x "$HELPER"
SERVER=$(jq -r '.clientServerName // "github-via-wso2-gateway"' "$DEF")
SETTINGS=$(cred .claude.codeDemoSettingsFile)
if [[ -z "$SETTINGS" || ! -f "$SETTINGS" ]]; then warn "credentials.json claude.codeDemoSettingsFile not set/found — Claude Code client not updated"
else
  DEMO_DIR="$(dirname "$(dirname "$SETTINGS")")"; MCPJSON="$DEMO_DIR/.mcp.json"; DEMO_HELPER="$DEMO_DIR/.claude/github-mcp-token.sh"; t=$(mktemp)
  sed "s|^CRED=.*|CRED=\"$CREDENTIALS_FILE\"   # generated by github-mcp-proxy.sh|" "$HELPER" > "$DEMO_HELPER" && chmod 700 "$DEMO_HELPER"
  { [[ -f "$MCPJSON" ]] && cat "$MCPJSON" || echo '{}'; } | jq --arg n "$SERVER" --arg u "$URL" \
    '.mcpServers |= ((. // {}) | del(.github)) | .mcpServers[$n] = {type:"http", url:$u, headersHelper:".claude/github-mcp-token.sh"}' > "$t" && cat "$t" > "$MCPJSON"
  jq --arg n "$SERVER" '.enabledMcpjsonServers = ((.enabledMcpjsonServers // []) - ["github"] + [$n] | unique)' "$SETTINGS" > "$t" && cat "$t" > "$SETTINGS"
  # Hide the presenter's claude.ai connectors in this project only: they are all https://, the gateway is http://.
  # (env ENABLE_CLAUDEAI_MCP_SERVERS=false in settings.local.json does NOT work — applied too late, tested 2026-12-11.)
  if [[ "$URL" == http://* ]]; then
    jq '.deniedMcpServers = ((.deniedMcpServers // []) + [{serverUrl:"https://*"}] | unique)' "$SETTINGS" > "$t" && cat "$t" > "$SETTINGS"
  else warn "gateway URL is https — not adding deniedMcpServers https://* (it would block $SERVER too)"; fi
  rm -f "$t"
  ok "Claude Code client: $MCPJSON server '$SERVER' → $URL (token via .claude/github-mcp-token.sh); claude.ai connectors hidden"
fi

# ── 6. verify through the gateway ──
MCP_HDRS=(-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream')
INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"github-mcp-proxy.sh","version":"1"}}}'
# right after a deployment the route answers 404/500 for a few seconds (seen 2026-12-11) — wait for mcp-auth's 401
for _ in $(seq 1 15); do
  NOAUTH=$(curl -s -o /dev/null -w '%{http_code}' -X POST "${MCP_HDRS[@]}" -d "$INIT" "$URL"); [[ $NOAUTH == 401 ]] && break; sleep 2
done
[[ $NOAUTH == 401 ]] && ok "no token → 401" || warn "no token → HTTP $NOAUTH (expected 401)"
AUTHZ=$(bash "$HELPER" | jq -r .Authorization) || fail "github-mcp-token.sh failed"
HDRF=$(mktemp)
CODE=$(curl -s -D "$HDRF" -o "$RESP" -w '%{http_code}' -X POST "${MCP_HDRS[@]}" -H "Authorization: $AUTHZ" -d "$INIT" "$URL")
SID=$(awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}' "$HDRF" | tr -d '\r'); rm -f "$HDRF"
[[ $CODE == 200 ]] || fail "initialize via gateway: HTTP $CODE $(head -c 300 "$RESP")"
SESS=(); [[ -n "$SID" ]] && SESS=(-H "Mcp-Session-Id: $SID")
curl -s -o /dev/null -X POST "${MCP_HDRS[@]}" -H "Authorization: $AUTHZ" "${SESS[@]}" -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$URL"
CODE=$(curl -s -o "$RESP" -w '%{http_code}' -X POST "${MCP_HDRS[@]}" -H "Authorization: $AUTHZ" "${SESS[@]}" -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' "$URL")
[[ $CODE == 200 ]] || fail "tools/list via gateway: HTTP $CODE $(head -c 300 "$RESP")"
# streamable HTTP may answer as SSE: take the JSON of the data: line
LISTED=$(sed -n 's/^data: //p' "$RESP" | tail -1); [[ -n "$LISTED" ]] || LISTED=$(cat "$RESP")
NAMES=$(jq -r '[.result.tools[]?.name] | sort | join(" ")' <<<"$LISTED")
EXTRA=$(jq -r --argjson a "$(jq -c .allowedTools "$DEF")" '[.result.tools[]?.name] - $a | join(", ")' <<<"$LISTED")
ok "tools/list via gateway ($(wc -w <<<"$NAMES" | tr -d ' ')): $NAMES"
[[ -z "$EXTRA" ]] || fail "ACL leak — tools listed that are not in allowedTools: $EXTRA"
# call a DENIED tool — a read-only one (get_*/list_*), so even an ACL leak changes nothing on GitHub
DENIED=$(jq -r --argjson c "$CAPS" '[$c.tools[].name | select(test("^(get|list)_"))] - .allowedTools | first // empty' "$DEF")
if [[ -z "$DENIED" ]]; then warn "no read-only denied tool to test the ACL with"
else
  CODE=$(curl -s -o "$RESP" -w '%{http_code}' -X POST "${MCP_HDRS[@]}" -H "Authorization: $AUTHZ" "${SESS[@]}" \
    -d "$(jq -nc --arg n "$DENIED" '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:$n,arguments:{}}}')" "$URL")
  if [[ $CODE =~ ^4 ]] || grep -q '"error"' "$RESP"; then ok "denied tool $DENIED blocked (HTTP $CODE)"
  else fail "denied tool $DENIED was NOT blocked: HTTP $CODE $(head -c 300 "$RESP")"; fi
fi
echo
echo "GitHub MCP proxy: $URL  (AI Workspace project $PROJECT, proxy $ID)"

#!/usr/bin/env bash
# claude-code-proxy.sh <usecase-id>
#
# Deploy step: the Claude Code proxy on the AI Gateway. It is GENERIC, the same for every use case: a web
# developer's coding assistant (prompt decorator: web development only; regex guardrail: claude-code-demo
# folder only; token rate limit; llm-cost). One definition, scripts/lib/claude-code/claudecodeproxy.json
# (manifest claudeCode.definition); only its context differs per use case: /<usecase>/claudecodeproxy.
#   1. create the proxy in the use case's AI Workspace project if it is missing; if it exists (for
#      example restore-ai-workspace.sh recreated it from an older export), re-apply the definition's
#      policies and redeploy when they differ
#   2. deploy it to onprem-ai-gw if it has no DEPLOYED deployment
#   3. mint an API key when the proxy was created here or credentials.json has none
#      (claudeCode.keyPath) — the Platform API always generates key values
#   4. point the Claude Code demo client at it: credentials.json claude.codeDemoSettingsFile
#      (a .claude/settings.local.json) gets ANTHROPIC_BASE_URL and the X-API-Key header
# Teardown deletes the proxy like every other proxy of the project. Idempotent.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id>}
M=$(uc_manifest "$UC")
trap 'papi_close; rm -f "$RESP"' EXIT
jq -e '.claudeCode' "$M" >/dev/null || { log "no claudeCode section in $UC — nothing to do"; exit 0; }
PROJECT=$(jq -r '.aiWorkspace.project' "$M")
DEF="$ROOT_DIR/$(jq -r '.claudeCode.definition' "$M")"
KEYPATH=$(jq -r '.claudeCode.keyPath' "$M")
PUBLIC=$(jq -r '.claudeCode.publicBaseUrl // "http://ai.gw.demo.choreolabs.com:18080"' "$M")
[[ -f "$DEF" ]] || fail "definition $DEF not found"
ID=$(jq -r .id "$DEF")
DEFJSON=$(jq -c --arg c "/$UC/claudecodeproxy" '.context = $c' "$DEF")   # shared definition, per-use-case context
save_cred() { local t; t=$(mktemp); jq --arg p "$1" --arg v "$2" 'setpath($p|split("."); $v)' "$CREDENTIALS_FILE" > "$t" && mv "$t" "$CREDENTIALS_FILE" && chmod 600 "$CREDENTIALS_FILE"; }

# ── The Anthropic LLM provider the proxy sits on (shared by every pack, root org). Used to be made by hand once
# and "retained"; created here on a fresh AI Workspace (2026-12-01) from credentials.json claude.wso2ClaudeKey.
PROV=$(jq -r '.provider.id' "$DEF")
PROV_KEYPATH="claude.anthropicProviderKey"   # the provider's own gateway key, carried by the proxy (provider.auth.value)
CODE=$(papi_http GET "/llm-providers/$PROV")
if [[ $CODE != 200 ]]; then
  ANTHROPIC_KEY=$(cred .claude.wso2ClaudeKey)
  [[ -n "$ANTHROPIC_KEY" && "$ANTHROPIC_KEY" != your-* ]] || fail "LLM provider $PROV missing and credentials.json claude.wso2ClaudeKey not set"
  BODY=$(jq -nc --arg id "$PROV" --arg k "$ANTHROPIC_KEY" '{id:$id, displayName:"Full Flow AI API (Anthropic)",
    description:"Anthropic provider for the Claude Code proxies (all use cases)", context:"/anthropicapi", version:"v1.0",
    template:"anthropic", upstream:{main:{url:"https://api.anthropic.com", auth:{type:"api-key", header:"x-api-key", value:$k}}},
    accessControl:{mode:"allow_all", exceptions:[]},
    security:{enabled:true, apiKey:{enabled:true, in:"header", key:"X-API-Key"}}}')
  CODE=$(papi_http POST "/llm-providers" "$BODY"); [[ $CODE =~ ^20 ]] || fail "create provider $PROV: HTTP $CODE $(head -c 300 "$RESP")"
  ok "created LLM provider $PROV"
  CODE=$(papi_http POST "/llm-providers/$PROV/deployments" "$(jq -nc --arg n "v1-$(date +%s)" '{name:$n,base:"current",gatewayId:"onprem-ai-gw",metadata:{}}')")
  [[ $CODE =~ ^20 ]] || fail "deploy provider $PROV: HTTP $CODE $(head -c 300 "$RESP")"; ok "deployed $PROV"
elif [[ "${ANTHROPIC_KEY_RESYNC:-0}" == 1 ]]; then
  # Rotate the upstream Anthropic key only (ANTHROPIC_KEY_RESYNC=1 after changing claude.wso2ClaudeKey);
  # every other field of an existing (possibly hand-made) provider is kept as-is.
  ANTHROPIC_KEY=$(cred .claude.wso2ClaudeKey); [[ -n "$ANTHROPIC_KEY" ]] || fail "claude.wso2ClaudeKey not set"
  BODY=$(jq -c --arg k "$ANTHROPIC_KEY" 'del(.createdAt,.updatedAt,.createdBy,.updatedBy,.readOnly) | .upstream.main.auth.value = $k' "$RESP")
  CODE=$(papi_http PUT "/llm-providers/$PROV" "$BODY"); [[ $CODE == 200 ]] || fail "update provider $PROV: HTTP $CODE $(head -c 300 "$RESP")"
  CODE=$(papi_http POST "/llm-providers/$PROV/deployments" "$(jq -nc --arg n "v1-$(date +%s)" '{name:$n,base:"current",gatewayId:"onprem-ai-gw",metadata:{}}')")
  [[ $CODE =~ ^20 ]] || fail "redeploy provider $PROV: HTTP $CODE $(head -c 300 "$RESP")"; ok "$PROV: upstream Anthropic key updated and redeployed"
fi
PROV_KEY=$(cred ".$PROV_KEYPATH")
if [[ -z "$PROV_KEY" ]]; then
  CODE=$(papi_http GET "/llm-providers/$PROV/api-keys")
  [[ "$(jq '(.count // (.list|length)) // 0' "$RESP" 2>/dev/null)" == 0 ]] || \
    fail "$PROV already has an API key but credentials.json $PROV_KEYPATH is empty — delete that key in AI Workspace and re-run"
  CODE=$(papi_http POST "/llm-providers/$PROV/api-keys" "$(jq -nc --arg i "anthropic-key-$(date +%s)" '{id:$i,displayName:"Anthropic provider key"}')")
  PROV_KEY=$(jq -r '.apiKey // .key // empty' "$RESP"); [[ -n "$PROV_KEY" ]] || fail "provider key for $PROV: HTTP $CODE $(head -c 300 "$RESP")"
  save_cred "$PROV_KEYPATH" "$PROV_KEY"; ok "provider key saved to credentials.json $PROV_KEYPATH"; sleep 8
fi

created=0; redeployed=0
CODE=$(papi_http GET "/llm-proxies/$ID?projectId=$PROJECT")
if [[ $CODE != 200 ]]; then
  # Platform API wants projectId in the body too (400 'Project ID is required' without it); the exported
  # definition carries no provider key, so put the provider key in (as 02.4 does for the OpenAI proxies).
  CODE=$(papi_http POST "/llm-proxies?projectId=$PROJECT" "$(jq -c --arg p "$PROJECT" --arg k "$PROV_KEY" '. + {projectId: $p} | .provider.auth.value = $k' <<<"$DEFJSON")")
  [[ $CODE =~ ^20 ]] || fail "create $ID: HTTP $CODE $(head -c 300 "$RESP")"
  ok "created $ID in project $PROJECT"; created=1
else
  pol() { jq -cS '{globalPolicies:(.globalPolicies // []),operationPolicies:(.operationPolicies // [])}'; }
  if [[ "$(pol < "$RESP")" == "$(pol <<<"$DEFJSON")" ]]; then ok "$ID exists, policies match the definition"
  else
    BODY=$(jq -c --argjson d "$DEFJSON" --arg p "$PROJECT" --arg k "$PROV_KEY" \
      'del(.createdAt,.createdBy,.updatedAt,.updatedBy,.readOnly,.associatedGateways,.deployments)
       | .globalPolicies = $d.globalPolicies | .operationPolicies = ($d.operationPolicies // [])
       | .projectId = $p | .provider.auth.value = $k' "$RESP")
    CODE=$(papi_http PUT "/llm-proxies/$ID?projectId=$PROJECT" "$BODY")
    [[ $CODE =~ ^20 ]] || fail "update $ID policies: HTTP $CODE $(head -c 300 "$RESP")"
    ok "$ID: policies re-applied from the definition"
    CODE=$(papi_http POST "/llm-proxies/$ID/deployments?projectId=$PROJECT" "$(jq -nc --arg n "onprem-ai-gw_$(date +%s)" '{name:$n,base:"current",gatewayId:"onprem-ai-gw",metadata:{}}')")
    [[ $CODE =~ ^20 ]] || fail "redeploy $ID: HTTP $CODE $(head -c 300 "$RESP")"; ok "redeployed $ID"; redeployed=1
    CODE=$(papi_http GET "/llm-proxies/$ID?projectId=$PROJECT")
  fi
fi
CONTEXT=$(jq -r .context "$RESP"); HDR=$(jq -r '.security.apiKey.key // "X-API-Key"' "$RESP")

CODE=$(papi_http GET "/llm-proxies/$ID/deployments?projectId=$PROJECT")
if [[ $redeployed == 1 || "$(jq '[(.list // .)[]?|select(.status=="DEPLOYED")]|length' "$RESP" 2>/dev/null)" -gt 0 ]]; then ok "$ID is deployed"
else
  CODE=$(papi_http POST "/llm-proxies/$ID/deployments?projectId=$PROJECT" "$(jq -nc --arg n "onprem-ai-gw_$(date +%s)" '{name:$n,base:"current",gatewayId:"onprem-ai-gw",metadata:{}}')")
  [[ $CODE =~ ^20 ]] || fail "deploy $ID: HTTP $CODE $(head -c 300 "$RESP")"; ok "deployed $ID"
fi

KEY=$(cred ".$KEYPATH")
if [[ $created == 1 || -z "$KEY" ]]; then
  CODE=$(papi_http POST "/llm-proxies/$ID/api-keys?projectId=$PROJECT" "$(jq -nc --arg n "$ID-$UC-$(date +%s)" '{name:$n,displayName:$n}')")
  KEY=$(jq -r '.apiKey // empty' "$RESP"); [[ -n "$KEY" ]] || fail "API key for $ID: HTTP $CODE $(head -c 300 "$RESP")"
  save_cred "$KEYPATH" "$KEY"; ok "new API key saved to credentials.json $KEYPATH"
fi

SETTINGS=$(cred .claude.codeDemoSettingsFile)
if [[ -z "$SETTINGS" ]]; then warn "credentials.json claude.codeDemoSettingsFile not set — Claude Code client not updated"
elif [[ ! -f "$SETTINGS" ]]; then warn "$SETTINGS not found — Claude Code client not updated"
else
  t=$(mktemp); jq --arg u "$PUBLIC$CONTEXT" --arg h "$HDR: $KEY" '.env.ANTHROPIC_BASE_URL=$u | .env.ANTHROPIC_CUSTOM_HEADERS=$h' "$SETTINGS" > "$t" && cat "$t" > "$SETTINGS" && rm -f "$t"
  ok "Claude Code client $SETTINGS → $PUBLIC$CONTEXT"
fi

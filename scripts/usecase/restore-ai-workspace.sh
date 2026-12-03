#!/usr/bin/env bash
# restore-ai-workspace.sh <usecase-id> [snapshot-dir]
#
# Puts the AI Workspace project back to the state exported by snapshot-ai-workspace.sh (by default the
# newest use_cases/<id>/.state/ai-workspace/<ts>/). Runs as a deploy step AFTER the use case's proxy
# scripts, so it only fills the gaps those scripts don't cover: proxies and policies made by hand in
# the AI Workspace UI.
#   - proxy exists (a script recreated it): PUT the exported definition when its policies/security
#     differ, then redeploy if it was deployed. The script-minted API key stays.
#   - proxy missing (only ever made by hand): POST the exported definition, deploy it if it was deployed,
#     and mint a new client API key into credentials.json at aiWorkspace.proxyKeys[<id>] (+ "_url").
#     The Platform API always generates key values, so consumers must be (re)deployed after this step.
# Retained proxies (aiWorkspace.retain) are never touched. Idempotent.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id> [snapshot-dir]}
M=$(uc_manifest "$UC")
SNAP=${2:-$(ls -td "$(uc_dir "$UC")"/.state/ai-workspace/*/ 2>/dev/null | head -1)}
[[ -d "$SNAP" ]] || { warn "no AI Workspace snapshot for $UC — nothing to restore"; exit 0; }
PROJECT=$(jq -r '.aiWorkspace.project' "$M")
GW_PORT=18443
ERR=0
trap 'papi_close; rm -f "$RESP"' EXIT
log "Restoring AI Workspace project '$PROJECT' from $SNAP"

save_cred() {  # path value
  local t; t=$(mktemp)
  jq --arg p "$1" --arg v "$2" 'setpath($p|split("."); $v)' "$CREDENTIALS_FILE" > "$t" && mv "$t" "$CREDENTIALS_FILE" && chmod 600 "$CREDENTIALS_FILE"
}
body_of() {  # strip read-only / server-managed fields
  jq -c '.definition | del(.createdAt,.createdBy,.updatedAt,.updatedBy,.readOnly,.associatedGateways)' "$1"
}
cmp_of() { jq -cS '{globalPolicies:(.globalPolicies // []),operationPolicies:(.operationPolicies // []),security:(.security // {}),provider:(.provider // null)}'; }
deploy() {  # kind id
  CODE=$(papi_http POST "/$1/$2/deployments?projectId=$PROJECT" "$(jq -nc --arg g onprem-ai-gw --arg n "onprem-ai-gw_$(date +%s)" '{name:$n,base:"current",gatewayId:$g,metadata:{}}')")
  [[ $CODE =~ ^20 ]] && ok "  deployed $1/$2" || { echo "[ERROR]   deploy $1/$2: HTTP $CODE $(head -c 200 "$RESP")" >&2; ERR=$((ERR+1)); }
}

# applications made by hand in the UI (snapshot applications/*.json): recreate the missing ones
for f in "$SNAP"/applications/*.json; do
  [[ -f "$f" ]] || continue; id=$(jq -r .id "$f")
  CODE=$(papi_http GET "/applications/$id?projectId=$PROJECT"); [[ $CODE == 200 ]] && continue
  CODE=$(papi_http POST "/applications?projectId=$PROJECT" "$(jq -c --arg p "$PROJECT" '. + {projectId:$p} | with_entries(select(.value != null))' "$f")")
  [[ $CODE =~ ^20 ]] && ok "application $id recreated" || { echo "[ERROR] application $id: HTTP $CODE $(head -c 200 "$RESP")" >&2; ERR=$((ERR+1)); }
done
for kind in llm-proxies mcp-proxies; do
  rk=$([[ $kind == llm-proxies ]] && echo llmProxies || echo mcpProxies)
  for f in "$SNAP/$kind"/*.json; do
    [[ -f "$f" ]] || continue
    id=$(basename "$f" .json)
    jq -e --arg i "$id" --arg k "$rk" '.aiWorkspace.retain[$k] // [] | index($i)' "$M" >/dev/null && continue
    was_deployed=$(jq -r '[.deployments[]?|select(.status=="DEPLOYED")]|length' "$f")
    want=$(body_of "$f")
    CODE=$(papi_http GET "/$kind/$id?projectId=$PROJECT")
    if [[ $CODE == 200 ]]; then
      if [[ "$(cmp_of < "$RESP")" == "$(cmp_of <<<"$want")" ]]; then ok "$kind/$id matches the export"; continue; fi
      CODE=$(papi_http PUT "/$kind/$id?projectId=$PROJECT" "$want")
      [[ $CODE =~ ^20 ]] || { echo "[ERROR] PUT $kind/$id: HTTP $CODE $(head -c 300 "$RESP")" >&2; ERR=$((ERR+1)); continue; }
      ok "$kind/$id: exported policies/security re-applied"
      [[ $was_deployed -gt 0 ]] && deploy "$kind" "$id"
    else
      CODE=$(papi_http POST "/$kind?projectId=$PROJECT" "$want")
      [[ $CODE =~ ^20 ]] || { echo "[ERROR] POST $kind/$id: HTTP $CODE $(head -c 300 "$RESP")" >&2; ERR=$((ERR+1)); continue; }
      ok "$kind/$id recreated from the export"
      [[ $was_deployed -gt 0 ]] && deploy "$kind" "$id"
      cpath=$(jq -r --arg i "$id" '.aiWorkspace.proxyKeys[$i] // empty' "$M")
      if [[ -n "$cpath" && $kind == llm-proxies ]]; then
        CODE=$(papi_http POST "/$kind/$id/api-keys?projectId=$PROJECT" "$(jq -nc --arg n "${id:0:50}-key" '{name:$n,displayName:$n}')")
        key=$(jq -r '.apiKey // empty' "$RESP")
        if [[ -n "$key" ]]; then
          save_cred "$cpath" "$key"
          save_cred "${cpath}_url" "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:${GW_PORT}$(jq -r '.definition.context' "$f")/v1"
          ok "  new API key for $id saved to credentials.json $cpath"
        else echo "[ERROR]   API key for $id: HTTP $CODE $(head -c 200 "$RESP")" >&2; ERR=$((ERR+1)); fi
      fi
    fi
  done
done
[[ $ERR == 0 ]] && ok "AI Workspace restore done" || { echo "[ERROR] AI Workspace restore: $ERR error(s)" >&2; exit 1; }

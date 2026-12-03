#!/usr/bin/env bash
# snapshot-ai-workspace.sh <usecase-id> [out-dir]
# Exports every LLM / MCP proxy of the use case's AI Workspace project (definition, policies and the
# gateways it is deployed to) to <out-dir> (default use_cases/<id>/.state/ai-workspace/<timestamp>/),
# so proxies and policies that were configured by hand in the AI Workspace UI survive a teardown.
# restore-ai-workspace.sh puts them back. Read-only.
# An empty or missing project (already torn down) is NOT exported: an empty export would become the
# newest one and restore would put back nothing. The previous export is printed instead.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id> [out-dir]}
PROJECT=$(mf "$UC" '.aiWorkspace.project')
OUT=${2:-"$(uc_dir "$UC")/.state/ai-workspace/$(date +%Y%m%d-%H%M%S)"}
PREV=$(ls -td "$(uc_dir "$UC")"/.state/ai-workspace/*/ 2>/dev/null | head -1 || true); PREV=${PREV%/}   # none on a pack's first snapshot
mkdir -p "$OUT/llm-proxies" "$OUT/mcp-proxies"; chmod 700 "$OUT"
papi_open; trap 'papi_close; rm -f "$RESP"' EXIT
N=0
for kind in llm-proxies mcp-proxies; do
  CODE=$(papi_http GET "/$kind?projectId=$PROJECT")
  [[ $CODE == 200 ]] && N=$((N + $(jq '(.list // .) | length' "$RESP" 2>/dev/null || echo 0)))
done
if [[ $N == 0 ]]; then
  rmdir "$OUT/llm-proxies" "$OUT/mcp-proxies" "$OUT" 2>/dev/null || true
  warn "AI Workspace project '$PROJECT' is empty or gone — not exported; keeping the previous export ${PREV:-<none>}"
  echo "${PREV:-<none>}"; exit 0
fi
for kind in llm-proxies mcp-proxies; do
  CODE=$(papi_http GET "/$kind?projectId=$PROJECT"); [[ $CODE == 200 ]] || fail "list $kind: $CODE"
  for id in $(jq -r '(.list // .)[]?.id' "$RESP"); do
    CODE=$(papi_http GET "/$kind/$id?projectId=$PROJECT"); [[ $CODE == 200 ]] || { warn "get $kind/$id: $CODE"; continue; }
    def=$(cat "$RESP")
    CODE=$(papi_http GET "/$kind/$id/deployments?projectId=$PROJECT"); deps='[]'
    [[ $CODE == 200 ]] && deps=$(jq -c '(.list // .) // []' "$RESP")
    jq -n --argjson d "$def" --argjson x "$deps" '{definition:$d, deployments:$x}' > "$OUT/$kind/$id.json"
    chmod 600 "$OUT/$kind/$id.json"
  done
done
# applications (made by hand in the UI; no script creates them) — definition only
mkdir -p "$OUT/applications"
CODE=$(papi_http GET "/applications?projectId=$PROJECT")
if [[ $CODE == 200 ]]; then
  for id in $(jq -r '(.list // .)[]?.id' "$RESP"); do
    CODE=$(papi_http GET "/applications/$id?projectId=$PROJECT")
    [[ $CODE == 200 ]] && jq '{id, displayName, type, description}' "$RESP" > "$OUT/applications/$id.json"
  done
else warn "list applications: HTTP $CODE (token needs ap:application:manage)"; fi
ok "AI Workspace project '$PROJECT' exported to $OUT ($(ls "$OUT"/llm-proxies | wc -l | tr -d ' ') LLM, $(ls "$OUT"/mcp-proxies | wc -l | tr -d ' ') MCP proxies, $(ls "$OUT"/applications | wc -l | tr -d ' ') applications)"
echo "$OUT"

#!/usr/bin/env bash
# 33-load-rag-documents-into-pinecone.sh
#
# Loads the retail RAG document (Nordvik Studio Customer Care Guide) into Pinecone, in the namespace
# `retail` of the shared index (credentials.json pinecone.url). Every pack uses the same index with its
# own namespace (insurance = the default namespace ""), so the agents' getRetailInfoFromVectorDB never
# retrieves another industry's text. The namespace must match `pineconeNamespace` in
# integration/{retail_customer_agent,retail_internal_agent,vectordbingectionintegration}/config.bal.
#
# Runs integration/vectordbingectionintegration locally (bal run, no cluster needed) with the
# credentials passed as environment variables — no Config.toml is written.
#
#   1. describe_index_stats → vectors already in the namespace? skip (unless --force)
#   2. --force: delete all vectors in the namespace first (other namespaces are untouched)
#   3. bal run with enableIngestion=true → embeds resources/NordvikStudio-Customer-Care-Guide.md
#      (OpenAI text-embedding-3-small, 1536 dims — the index must be 1536/cosine)
#   4. waits until the namespace shows vectors
#
# Needs: credentials.json pinecone.url, pinecone.APIKey, openAI.wso2openAIKey; bal, jq, curl.
# Usage:   ./33-load-rag-documents-into-pinecone.sh [--force]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
APP_DIR="$ROOT_DIR/use_cases/retail/integration/vectordbingectionintegration"
PINECONE_NS=retail
FORCE=false
[[ "${1:-}" == "--force" ]] && FORCE=true

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

for c in bal jq curl; do command -v "$c" >/dev/null || fail "$c not found"; done
[[ -f "$CREDENTIALS_FILE" ]] || fail "credentials.json not found at $CREDENTIALS_FILE"
read_cred() { jq -r ".$1 // empty" "$CREDENTIALS_FILE"; }
PC_URL=$(read_cred pinecone.url); PC_KEY=$(read_cred pinecone.APIKey); OPENAI_KEY=$(read_cred openAI.wso2openAIKey)
[[ -n "$PC_URL" && -n "$PC_KEY" ]] || fail "pinecone.url / pinecone.APIKey missing in credentials.json"
[[ -n "$OPENAI_KEY" ]] || fail "openAI.wso2openAIKey missing in credentials.json"
grep -q "pineconeNamespace = \"$PINECONE_NS\"" "$APP_DIR/config.bal" \
  || fail "pineconeNamespace in $APP_DIR/config.bal is not \"$PINECONE_NS\""

ns_count() {
  curl -sf -X POST "$PC_URL/describe_index_stats" -H "Api-Key: $PC_KEY" -H "Content-Type: application/json" -d '{}' \
    | jq -r --arg ns "$PINECONE_NS" '.namespaces[$ns].vectorCount // 0'
}

log "Step 1: index stats"
STATS=$(curl -sf -X POST "$PC_URL/describe_index_stats" -H "Api-Key: $PC_KEY" -H "Content-Type: application/json" -d '{}') \
  || fail "describe_index_stats failed (wrong pinecone.url / APIKey?)"
DIM=$(jq -r '.dimension' <<<"$STATS")
[[ "$DIM" == "1536" ]] || fail "index dimension is $DIM, expected 1536 (text-embedding-3-small)"
COUNT=$(jq -r --arg ns "$PINECONE_NS" '.namespaces[$ns].vectorCount // 0' <<<"$STATS")
log "namespaces: $(jq -c '.namespaces | map_values(.vectorCount)' <<<"$STATS")"

if [[ "$COUNT" -gt 0 && "$FORCE" != true ]]; then
  ok "namespace '$PINECONE_NS' already has $COUNT vectors — nothing to do (use --force to reload)"
  exit 0
fi

if [[ "$COUNT" -gt 0 ]]; then
  log "Step 2: --force: deleting the $COUNT vectors in namespace '$PINECONE_NS'"
  curl -sf -X POST "$PC_URL/vectors/delete" -H "Api-Key: $PC_KEY" -H "Content-Type: application/json" \
    -d "{\"deleteAll\": true, \"namespace\": \"$PINECONE_NS\"}" >/dev/null || fail "delete failed"
  for _ in $(seq 1 30); do [[ "$(ns_count)" == 0 ]] && break; sleep 2; done
  ok "namespace emptied"
fi

log "Step 3: embedding resources/NordvikStudio-Customer-Care-Guide.md (bal run)"
# The package also starts its /retailGuidanceRAG HTTP service, so after a SUCCESSFUL upload the program
# keeps running (on an error main() fails and it exits). Run it in the background and stop it once the log
# says done.
RUN_LOG=$(mktemp)
(cd "$APP_DIR" && pineconeKey="$PC_KEY" pineconeURL="$PC_URL" pineconeOpenAiProviderURL="$PC_URL" \
  pineconeWso2ProviderURL="$PC_URL" openAIKey="$OPENAI_KEY" enableIngestion=true exec bal run >"$RUN_LOG" 2>&1) &
BAL_PID=$!
RESULT=""
for _ in $(seq 1 180); do
  if grep -q "All data uploaded to the vector DB" "$RUN_LOG"; then RESULT=ok; break; fi
  if grep -q "Error occurred\|^error:" "$RUN_LOG" || ! kill -0 "$BAL_PID" 2>/dev/null; then RESULT=failed; break; fi
  sleep 2
done
kill "$BAL_PID" 2>/dev/null || true
pkill -f "vectordbingectionintegration" 2>/dev/null || true   # the java child of `bal run`
wait "$BAL_PID" 2>/dev/null || true
if [[ "$RESULT" != ok ]]; then
  tail -20 "$RUN_LOG" | cut -c1-400 >&2; rm -f "$RUN_LOG"
  fail "ingestion ${RESULT:-timed out after 6 minutes}"
fi
rm -f "$RUN_LOG"
ok "upload confirmed by the integration"

log "Step 4: waiting for the vectors to become visible"
for _ in $(seq 1 30); do COUNT=$(ns_count); [[ "$COUNT" -gt 0 ]] && break; sleep 2; done
[[ "$COUNT" -gt 0 ]] || fail "namespace '$PINECONE_NS' still empty after upload"
ok "namespace '$PINECONE_NS' now has $COUNT vectors"

#!/usr/bin/env bash
# ========================================
# Pre-flight: create the shared Pinecone index the agents' RAG uses, and save its URL in credentials.json.
#
# One index for every use-case pack; each pack keeps its documents in its own namespace (insurance = default "",
# energy = "energy", tax = "tax"). Vectors are OpenAI text-embedding-3-small, computed by the integrations
# themselves, so the index is a plain vector index: dimension 1536, metric cosine, dense, serverless — no
# Pinecone-hosted embedding model, no schema / full-text fields.
#
# Needs: credentials.json pinecone.APIKey (app.pinecone.io -> API keys -> Create API key); curl, jq.
# Writes: credentials.json pinecone.url = https://<index host>.
# Idempotent: an existing index with the right dimension/metric is reused; a wrong one is an error (never deleted).
#
# Usage: ./00-create-pinecone-index.sh [index-name]      (default openaiproviderusecasepolicy)
# Env:   PINECONE_CLOUD (default aws), PINECONE_REGION (default us-east-1 — the free Starter plan's region)
# ========================================
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CRED="$ROOT_DIR/credentials.json"
NAME="${1:-openaiproviderusecasepolicy}"
CLOUD="${PINECONE_CLOUD:-aws}"
REGION="${PINECONE_REGION:-us-east-1}"
DIM=1536
METRIC=cosine
API=https://api.pinecone.io
VER="X-Pinecone-API-Version: 2025-04"

fail() { echo "[ERROR] $*" >&2; exit 1; }
[[ -f "$CRED" ]] || fail "no $CRED — cp credentials.json_example credentials.json first"
KEY=$(jq -r '.pinecone.APIKey // empty' "$CRED")
[[ -n "$KEY" && "$KEY" != your-* ]] || fail "put your Pinecone API key in credentials.json pinecone.APIKey first (app.pinecone.io -> API keys)"

call() {  # call <method> <url> [json]  -> prints "<http code>|<body>"
  local out code
  out=$(curl -s -w '\n%{http_code}' -X "$1" -H "Api-Key: $KEY" -H "$VER" -H "Content-Type: application/json" \
        ${3:+-d "$3"} "$2")
  code=$(tail -n1 <<<"$out"); echo "${code}|$(sed '$d' <<<"$out")"
}

echo "Pinecone index '$NAME' (dimension $DIM, $METRIC, serverless $CLOUD/$REGION)"
R=$(call GET "$API/indexes/$NAME"); CODE=${R%%|*}; BODY=${R#*|}
case "$CODE" in
  200) echo "  exists — checking its configuration" ;;
  404)
    R=$(call POST "$API/indexes" "{\"name\":\"$NAME\",\"dimension\":$DIM,\"metric\":\"$METRIC\",\"vector_type\":\"dense\",\"spec\":{\"serverless\":{\"cloud\":\"$CLOUD\",\"region\":\"$REGION\"}}}")
    CODE=${R%%|*}; BODY=${R#*|}
    [[ "$CODE" == 201 || "$CODE" == 200 ]] || fail "create failed: HTTP $CODE $(jq -c . <<<"$BODY" 2>/dev/null || echo "$BODY")"
    echo "  created" ;;
  401|403) fail "Pinecone rejected the API key (HTTP $CODE) — check credentials.json pinecone.APIKey" ;;
  *) fail "describe failed: HTTP $CODE $BODY" ;;
esac

D=$(jq -r '.dimension // empty' <<<"$BODY"); M=$(jq -r '.metric // empty' <<<"$BODY")
[[ "$D" == "$DIM" && "$M" == "$METRIC" ]] \
  || fail "index '$NAME' has dimension=$D metric=$M, needs $DIM/$METRIC — pick another name or delete it in the Pinecone console"
[[ "$(jq -r '.embed // empty' <<<"$BODY")" == "" ]] \
  || fail "index '$NAME' uses Pinecone-hosted embedding (integrated model); the integrations send their own vectors — use another name"

for _ in $(seq 1 60); do
  [[ "$(jq -r '.status.ready // false' <<<"$BODY")" == true ]] && break
  sleep 2; R=$(call GET "$API/indexes/$NAME"); BODY=${R#*|}
done
[[ "$(jq -r '.status.ready // false' <<<"$BODY")" == true ]] || fail "index '$NAME' not ready after 2 min (state $(jq -r '.status.state' <<<"$BODY"))"

URL="https://$(jq -r '.host' <<<"$BODY")"
T=$(mktemp); jq --arg u "$URL" '.pinecone.url = $u' "$CRED" > "$T" && cat "$T" > "$CRED" && rm -f "$T"
echo "  ready — credentials.json pinecone.url = $URL"

S=$(call POST "$URL/describe_index_stats" '{}'); SB=${S#*|}
echo "  vectors: $(jq -r '.totalVectorCount // 0' <<<"$SB") (namespaces: $(jq -r '.namespaces // {} | keys | map(if .=="" then "(default)" else . end) | join(", ")' <<<"$SB"))"
echo "Next: load the insurance policy document (pre-flight step 3); energy/tax load theirs at deploy (script 33)."

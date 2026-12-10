#!/usr/bin/env bash
# github-mcp-token.sh — Claude Code `headersHelper` for the GitHub MCP proxy (github-mcp-proxy.sh).
# Prints {"Authorization":"Bearer <is740 JWT>"} minted with client_credentials from the M2M app whose
# id/secret github-mcp-proxy.sh saved to credentials.json github.mcpClient. Nothing secret lives here.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CRED="${CREDENTIALS_FILE:-$ROOT_DIR/credentials.json}"
ID=$(jq -r '.github.mcpClient.clientId // empty' "$CRED")
SECRET=$(jq -r '.github.mcpClient.clientSecret // empty' "$CRED")
BASE=$(jq -r '.IdentityServer740.baseUrl // (if .ngrok.domain then "https://" + .ngrok.domain else empty end)' "$CRED")
[[ -n "$ID" && -n "$SECRET" && -n "$BASE" ]] || { echo "github.mcpClient / IdentityServer740.baseUrl missing in $CRED — run github-mcp-proxy.sh" >&2; exit 1; }
TOKEN=$(curl -s -u "$ID:$SECRET" "$BASE/oauth2/token" -d grant_type=client_credentials | jq -r '.access_token // empty')
[[ -n "$TOKEN" ]] || { echo "no token from $BASE/oauth2/token" >&2; exit 1; }
jq -nc --arg t "Bearer $TOKEN" '{Authorization: $t}'

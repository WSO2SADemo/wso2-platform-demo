#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/devportal-roles/revert.sh — every published API / MCP server back to PUBLIC in the Dev Portal.
# Users dev_int / dev_ext and roles internal / external are kept.
set -euo pipefail
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; P="$APIM/api/am/publisher/v4"
for kind in apis mcp-servers; do
  curl -sk -u "$A" "$P/$kind?limit=200" | jq -r '.list[]?|select(.lifeCycleStatus=="PUBLISHED")|"\(.id) \(.name)"' \
  | while read -r id name; do
      body=$(curl -sk -u "$A" "$P/$kind/$id" | jq '.visibility="PUBLIC" | .visibleRoles=[]')
      echo "  $name -> PUBLIC ($(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X PUT "$P/$kind/$id" -H 'Content-Type: application/json' -d "$body"))"
    done
done

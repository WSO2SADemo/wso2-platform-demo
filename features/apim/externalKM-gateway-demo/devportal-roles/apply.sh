#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/devportal-roles/apply.sh <ExternalAPI>[,<ExternalAPI>...] — Dev Portal views by role.
#
#   external APIs (named here)            -> visible to role external (+ admin): customers only
#   every other published API / MCP server -> visible to roles internal, admin
# admin stays in every list so setup scripts that subscribe as admin keep working. Gateway calls are not affected
# (visibility is a Dev Portal setting). Roles and users: created by this script if missing:
#   dev_int (internal) / dev_ext (external), password credentials.json -> devPortalUsers.password
# Revert: revert.sh (everything PUBLIC again; users and roles are kept).
#   e.g.  features/apim/externalKM-gateway-demo/devportal-roles/apply.sh EnergyCustomerAPI
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; CREDS="$HERE/../../../../credentials.json"
EXT="${1:?Usage: apply.sh <ExternalAPI>[,<ExternalAPI>...]}"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; P="$APIM/api/am/publisher/v4"
PW=$(jq -r '.devPortalUsers.password // "Test@123"' "$CREDS")

echo "== 1. Roles internal / external and users dev_int / dev_ext"
POD=$(kubectl -n apim-aio get pod -o name | grep am-deployment | head -1)
kubectl -n apim-aio exec -i "$POD" -- env PW="$PW" bash -s < "$HERE/users.sh"

echo "== 2. Visibility"
is_ext() { [[ ",$EXT," == *",$1,"* ]]; }
set_vis() { # kind(apis|mcp-servers) id name
  local roles; is_ext "$3" && roles='["external","admin"]' || roles='["internal","admin"]'
  local body; body=$(curl -sk -u "$A" "$P/$1/$2" | jq --argjson r "$roles" '.visibility="RESTRICTED" | .visibleRoles=$r')
  local code; code=$(curl -sk -u "$A" -o /tmp/.vis.$$ -w '%{http_code}' -X PUT "$P/$1/$2" -H 'Content-Type: application/json' -d "$body")
  [[ "$code" == 200 ]] && echo "  $3 -> $(jq -c . <<<"$roles")" || echo "  $3 -> HTTP $code $(head -c 200 /tmp/.vis.$$)"
  rm -f /tmp/.vis.$$
}
curl -sk -u "$A" "$P/apis?limit=200" | jq -r '.list[]|select(.lifeCycleStatus=="PUBLISHED")|"\(.id) \(.name)"' \
  | while read -r id name; do set_vis apis "$id" "$name"; done
curl -sk -u "$A" "$P/mcp-servers?limit=200" | jq -r '.list[]?|select(.lifeCycleStatus=="PUBLISHED")|"\(.id) \(.name)"' \
  | while read -r id name; do set_vis mcp-servers "$id" "$name"; done
echo "Dev Portal: sign in as dev_ext (external) or dev_int (internal), password in credentials.json devPortalUsers"

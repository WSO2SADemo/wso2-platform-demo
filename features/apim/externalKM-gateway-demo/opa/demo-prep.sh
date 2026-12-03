#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/opa/demo-prep.sh scopes-off|scopes-on|attach|detach|status [API]
#
# OPA demo on the CLASSIC gateway, API default EnergyInternalAPI, write routes POST /energy/agent/contract/update and
# /energy/agent/refund/update:
#   scopes-off  the write routes no longer require update_contract, so OPA is the only gate (as in the 12 Nov flow:
#               "the update only needs a valid token so far", then OPA blocks the employee)
#   scopes-on   back to the pack's normal state (update_contract required again)
#   attach      attaches "Validate Request with OPA" to the write routes (rehearsal; live you drag it in yourself)
#   detach      removes it again
# Each change creates a revision and deploys it to Default (oldest undeployed revision deleted when 5 exist).
set -euo pipefail
CMD="${1:?Usage: demo-prep.sh scopes-off|scopes-on|attach|detach|status [API]}"; API="${2:-EnergyInternalAPI}"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; P="$APIM/api/am/publisher/v4"
WRITE='["/energy/agent/contract/update","/energy/agent/refund/update"]'; SCOPE=update_contract
OPA_URL="${OPA_URL:-http://192.168.5.1:8181/v1/data}"
ID=$(curl -sk -u "$A" "$P/apis?query=name:$API" | jq -r --arg n "$API" '.list[]|select(.name==$n)|.id' | head -1)
[[ -n "$ID" ]] || { echo "$API not found"; exit 1; }
OPA_ID=$(curl -sk -u "$A" "$P/operation-policies?limit=200" | jq -r '.list[]|select(.name=="opaPolicy" and (.supportedGateways|index("Synapse")))|.id' | head -1)

status() {
  curl -sk -u "$A" "$P/apis/$ID" | jq -r --argjson w "$WRITE" '.operations[]|select(.target as $t|$w|index($t))
    |"  \(.verb) \(.target)  scopes=\(.scopes)  request-policies=\([.operationPolicies.request[]?.policyName])"'
}
redeploy() {
  local rev code
  rev=$(curl -sk -u "$A" -X POST "$P/apis/$ID/revisions" -H 'Content-Type: application/json' -d "{\"description\":\"opa demo: $CMD\"}" | jq -r '.id // empty')
  if [[ -z "$rev" ]]; then  # revision limit: delete the oldest undeployed one
    local old; old=$(curl -sk -u "$A" "$P/apis/$ID/revisions?query=deployed:false" | jq -r '.list|sort_by(.createdTime)|.[0].id // empty')
    [[ -n "$old" ]] && curl -sk -u "$A" -o /dev/null -X DELETE "$P/apis/$ID/revisions/$old"
    rev=$(curl -sk -u "$A" -X POST "$P/apis/$ID/revisions" -H 'Content-Type: application/json' -d "{\"description\":\"opa demo: $CMD\"}" | jq -r '.id // empty')
  fi
  [[ -n "$rev" ]] || { echo "Could not create a revision"; exit 1; }
  code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X POST "$P/apis/$ID/deploy-revision?revisionId=$rev" \
    -H 'Content-Type: application/json' -d '[{"name":"Default","vhost":"aio.demo.choreolabs.com","displayOnDevportal":true}]')
  echo "  new revision deployed (HTTP $code)"
}
update() { # jq filter on the API
  local body; body=$(curl -sk -u "$A" "$P/apis/$ID" | jq --argjson w "$WRITE" --arg s "$SCOPE" --arg pid "$OPA_ID" --arg url "$OPA_URL" "$1")
  local code; code=$(curl -sk -u "$A" -o /tmp/.opa.$$ -w '%{http_code}' -X PUT "$P/apis/$ID" -H 'Content-Type: application/json' -d "$body")
  [[ "$code" == 200 ]] || { echo "PUT $API -> HTTP $code $(head -c 300 /tmp/.opa.$$)"; rm -f /tmp/.opa.$$; exit 1; }
  rm -f /tmp/.opa.$$; redeploy
}
case "$CMD" in
  status) ;;
  scopes-off) update '.operations |= map(if (.target as $t|$w|index($t)) then .scopes=[] else . end)' ;;
  scopes-on)  update '.operations |= map(if (.target as $t|$w|index($t)) then .scopes=[$s] else . end)' ;;
  attach) update '.operations |= map(if (.target as $t|$w|index($t)) then .operationPolicies.request =
            ([.operationPolicies.request[]? | select(.policyName != "opaPolicy")] + [{policyName:"opaPolicy",policyVersion:"v1",policyId:$pid,
             parameters:{serverUrl:$url,policy:"energy",rule:"allow",sendAccessToken:true}}]) else . end)' ;;
  detach) update '.operations |= map(.operationPolicies.request = [.operationPolicies.request[]? | select(.policyName != "opaPolicy")])' ;;
  *) echo "Unknown command $CMD"; exit 2 ;;
esac
echo "$API write routes:"; status

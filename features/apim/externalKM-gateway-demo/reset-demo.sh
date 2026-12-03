#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/reset-demo.sh — undo everything a run of the demo adds, so it can run again.
#
#   1. EnergyOutageStatusAPI (apictl part) offboarded
#   2. PartnerTariffAPI: revisions undeployed and deleted, then the API deleted
#   3. Applications: PartnerApp (any owner) and every app owned by a self-signed-up user deleted
#   4. Self-signed-up users (role external, other than dev_ext) deleted
#   5. Custom rate-limit policy PerAppPerMinute and deny policies on the demo API deleted
#   6. EnergyCustomerAPI: operation policies removed, schema validation off
#   7. EnergyInternalAPI: OPA policy detached, write routes scope-free (the OPA part's start state)
#   8. Revisions: EnergyCustomerAPI and EnergyInternalAPI get ONE clean revision deployed to Default, every other
#      revision deleted (APIM keeps at most 5 per API; a full set makes "Deploy New Revision" fail live)
#   9. Curity claim partner_tier back to silver; Desktop invoke script keys emptied
# Idempotent. Needs the repo's credentials.json only through the scripts it calls.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../../.." && pwd)"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"
P="$APIM/api/am/publisher/v4"; AD="$APIM/api/am/admin/v4"
KEEP_USERS="admin dev_int dev_ext"
DESKTOP_INVOKE="/Users/ramindu/Desktop/DemoResources/invoke-partner-api.sh"
ok()  { echo "[OK]    $*"; }
log() { echo "[INFO]  $*"; }
api_id() { curl -sk -u "$A" "$P/apis?query=name:$1" | jq -r --arg n "$1" '.list[]?|select(.name==$n)|.id' | head -1; }
POD=$(kubectl -n apim-aio get pods -o name | grep -m1 all-in-one | cut -d/ -f2)
soap() { # action body -> response on stdout (runs inside the APIM pod: the admin services listen on 9443)
  kubectl -n apim-aio exec -i "$POD" -- sh -c "curl -sk -u $A -H 'Content-Type: text/xml' -H 'SOAPAction: urn:$1' --data-binary @- https://localhost:9443/services/RemoteUserStoreManagerService" <<EOF
<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:ser="http://service.ws.um.carbon.wso2.org"><soapenv:Body>$2</soapenv:Body></soapenv:Envelope>
EOF
}

# Deletes every revision except the one deployed; with "fresh", first deploys a new revision of the current API state.
clean_revisions() { # api-name [fresh]
  local id rev keep code; id=$(api_id "$1"); [[ -n "$id" ]] || { log "$1 not found"; return; }
  if [[ "${2:-}" == fresh ]]; then
    for rev in $(curl -sk -u "$A" "$P/apis/$id/revisions?query=deployed:false" | jq -r '.list[]?.id'); do
      curl -sk -u "$A" -o /dev/null -X DELETE "$P/apis/$id/revisions/$rev"; done
    rev=$(curl -sk -u "$A" -X POST "$P/apis/$id/revisions" -H 'Content-Type: application/json' -d '{"description":"demo reset"}' | jq -r '.id // empty')
    [[ -n "$rev" ]] || { echo "[ERROR] $1: could not create a revision"; return; }
    code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X POST "$P/apis/$id/deploy-revision?revisionId=$rev" -H 'Content-Type: application/json' \
      -d "[{\"name\":\"Default\",\"vhost\":\"${APIM#https://}\",\"displayOnDevportal\":true}]")
    log "$1: clean revision deployed to Default (HTTP $code)"; sleep 3
  fi
  for rev in $(curl -sk -u "$A" "$P/apis/$id/revisions?query=deployed:false" | jq -r '.list[]?.id'); do
    curl -sk -u "$A" -o /dev/null -X DELETE "$P/apis/$id/revisions/$rev"; done
  keep=$(curl -sk -u "$A" "$P/apis/$id/revisions" | jq -r '[.list[]?|"\(.displayName) (\([.deploymentInfo[]?.name]|join(",")))"]|join(", ")')
  ok "$1 revisions now: $keep"
}

echo "== 1. apictl API"
if [[ -n "$(api_id EnergyOutageStatusAPI)" ]]; then "$HERE/apictl/offboard-api.sh" "$HERE/apictl/EnergyOutageStatusAPI" >/dev/null 2>&1; fi
[[ -z "$(api_id EnergyOutageStatusAPI)" ]] && ok "EnergyOutageStatusAPI not present" || echo "[ERROR] EnergyOutageStatusAPI still there"

echo "== 3. Applications (before the API, so no subscription blocks the delete)"
SIGNUPS=$(soap getUserListOfRole "<ser:getUserListOfRole><ser:roleName>external</ser:roleName></ser:getUserListOfRole>" | grep -o '<ns:return>[^<]*' | sed 's/<ns:return>//' | grep -vxF -f <(tr ' ' '\n' <<<"$KEEP_USERS") || true)
curl -sk -u "$A" "$AD/applications?limit=200" | jq -r '.list[]|"\(.applicationId) \(.name) \(.owner)"' | while read -r aid name owner; do
  if [[ "$name" == PartnerApp ]] || grep -qxF "$owner" <<<"$SIGNUPS"; then
    code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X DELETE "$AD/applications/$aid"); ok "Deleted app $name of $owner (HTTP $code)"; fi
done

echo "== 2. PartnerTariffAPI"
ID=$(api_id PartnerTariffAPI)
if [[ -n "$ID" ]]; then
  for rev in $(curl -sk -u "$A" "$P/apis/$ID/revisions?query=deployed:true" | jq -r '.list[]?.id'); do
    DEP=$(curl -sk -u "$A" "$P/apis/$ID/revisions/$rev" | jq -c '[.deploymentInfo[]?|{name,vhost,displayOnDevportal}]')
    curl -sk -u "$A" -o /dev/null -X POST "$P/apis/$ID/undeploy-revision?revisionId=$rev" -H 'Content-Type: application/json' -d "$DEP"; done
  sleep 2
  for rev in $(curl -sk -u "$A" "$P/apis/$ID/revisions" | jq -r '.list[]?.id'); do curl -sk -u "$A" -o /dev/null -X DELETE "$P/apis/$ID/revisions/$rev"; done
  code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X DELETE "$P/apis/$ID"); ok "PartnerTariffAPI undeployed, revisions and API deleted (HTTP $code)"
else ok "PartnerTariffAPI not present"; fi

echo "== 4. Self-signed-up users"
if [[ -z "$SIGNUPS" ]]; then ok "none"; else
  for u in $SIGNUPS; do soap deleteUser "<ser:deleteUser><ser:userName>$u</ser:userName></ser:deleteUser>" >/dev/null; ok "Deleted user $u"; done; fi

echo "== 5. Rate-limit and deny policies"
"$HERE/custom-ratelimit.sh" delete >/dev/null 2>&1; ok "PerAppPerMinute not present"
curl -sk -u "$A" "$AD/throttling/deny-policies" | jq -r '.list[]?|select((.conditionValue|tostring)|test("energycustomerapi|partnertariff"))|.conditionId' | while read -r cid; do
  curl -sk -u "$A" -o /dev/null -X DELETE "$AD/throttling/deny-policy/$cid"; ok "Deleted deny policy $cid"; done

echo "== 6. EnergyCustomerAPI request checks"
ID=$(api_id EnergyCustomerAPI)
BODY=$(curl -sk -u "$A" "$P/apis/$ID" | jq '.enableSchemaValidation=false | .operations |= map(.operationPolicies={request:[],response:[],fault:[]})')
code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X PUT "$P/apis/$ID" -H 'Content-Type: application/json' -d "$BODY"); ok "Policies removed, schema validation off (HTTP $code)"
clean_revisions EnergyCustomerAPI fresh

echo "== 7. EnergyInternalAPI OPA start state"
ID=$(api_id EnergyInternalAPI)
BODY=$(curl -sk -u "$A" "$P/apis/$ID" | jq '.operations |= map(if (.target|test("^/energy/agent/(contract|refund)/update$")) then .scopes=[] | .operationPolicies.request=[.operationPolicies.request[]?|select(.policyName!="opaPolicy")] else . end)')
code=$(curl -sk -u "$A" -o /dev/null -w '%{http_code}' -X PUT "$P/apis/$ID" -H 'Content-Type: application/json' -d "$BODY"); ok "OPA detached, write routes scope-free (HTTP $code)"
clean_revisions EnergyInternalAPI fresh

echo "== 9. Curity claim and Desktop keys"
"$ROOT/features/curity/apim-km/set-claim.sh" silver >/dev/null 2>&1 && ok "partner_tier = silver"
if [[ -f "$DESKTOP_INVOKE" ]]; then
  sed -i '' -e 's/^CLIENT_KEY=".*"$/CLIENT_KEY=""/' -e 's/^CLIENT_SECRET=".*"$/CLIENT_SECRET=""/' "$DESKTOP_INVOKE"; ok "Desktop invoke-partner-api.sh keys emptied"; fi

echo "== Check"
"$HERE/opa/demo-prep.sh" status | sed 's/^/        /'
echo "Pending approvals left in Admin portal > Tasks: $(curl -sk -u "$A" "$AD/workflows" | jq '.count // 0')"

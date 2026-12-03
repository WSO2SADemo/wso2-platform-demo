#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/apictl/offboard-api.sh <api-project-dir> [apictl-env] — reverts onboard-api.sh: removes the API's
# subscriptions, undeploys it from every gateway and deletes it from API Manager (Publisher + Dev Portal).
#   e.g.  features/apim/externalKM-gateway-demo/apictl/offboard-api.sh features/apim/externalKM-gateway-demo/apictl/EnergyOutageStatusAPI
set -euo pipefail
DIR="${1:?Usage: offboard-api.sh <api-project-dir> [apictl-env]}"; ENV="${2:-aio}"
NAME=$(awk '/^  name:/{print $2; exit}' "$DIR/api.yaml"); VER=$(awk '/^  version:/{print $2; exit}' "$DIR/api.yaml")
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"
P="$APIM/api/am/publisher/v4"; D="$APIM/api/am/devportal/v3"
ID=$(curl -sk -u "$A" "$P/apis?query=name:$NAME%20version:$VER" | jq -r --arg n "$NAME" --arg v "$VER" '.list[]?|select(.name==$n and .version==$v)|.id' | head -1)
[[ -n "$ID" ]] || { echo "$NAME $VER is not in API Manager: nothing to revert"; exit 0; }

echo "== 1. Remove subscriptions"
for s in $(curl -sk -u "$A" "$P/subscriptions?apiId=$ID&limit=200" | jq -r '.list[]?.subscriptionId'); do
  curl -sk -u "$A" -o /dev/null -X DELETE "$D/subscriptions/$s" && echo "  subscription $s removed"
done
echo "== 2. Undeploy from all gateways"
for r in $(curl -sk -u "$A" "$P/apis/$ID/revisions?query=deployed:true" | jq -r '.list[]?.id'); do
  curl -sk -u "$A" -o /dev/null -X POST "$P/apis/$ID/undeploy-revision?revisionId=$r&allEnvironments=true" \
    -H 'Content-Type: application/json' -d '[]' && echo "  revision $r undeployed"
done
echo "== 3. Delete the API"
echo "admin" | apictl login "$ENV" -u admin --password-stdin -k >/dev/null
apictl delete api -n "$NAME" -v "$VER" -e "$ENV" -k
echo "Done: $NAME $VER removed."

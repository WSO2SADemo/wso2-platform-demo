#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/custom-ratelimit.sh create|delete|show [context] [limit]
# Siddhi custom rate-limit policy (Admin portal > Rate Limiting Policies > Custom Policies): every APPLICATION may
# call the API at most <limit> times per minute (default /energycustomerapi/1.0.0, 10). Applies globally once
# created; no API change or redeploy. The gateway answers 429 when it trips.
set -euo pipefail
CMD="${1:?Usage: custom-ratelimit.sh create|delete|show [context] [limit]}"; CTX="${2:-/energycustomerapi/1.0.0}"; LIMIT="${3:-10}"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; AD="$APIM/api/am/admin/v4/throttling/policies/custom"
NAME=PerAppPerMinute; VER="${CTX##*/}"
ID=$(curl -sk -u "$A" "$AD" | jq -r --arg n "$NAME" '.list[]?|select(.policyName==$n)|.policyId' | head -1)
QUERY="FROM RequestStream
SELECT appId, (apiContext == '$CTX' and apiVersion == '$VER') AS isEligible,
str:concat(appId, ':', apiContext, ':', apiVersion) as throttleKey
INSERT INTO EligibilityStream;
FROM EligibilityStream [isEligible==true] #throttler:timeBatch(1 min)
SELECT throttleKey, (count(throttleKey) >= $LIMIT) as isThrottled, expiryTimeStamp group by throttleKey
INSERT ALL EVENTS into ResultStream;"
case "$CMD" in
  create)
    BODY=$(jq -n --arg n "$NAME" --arg q "$QUERY" --arg d "Each application: max $LIMIT requests per minute to $CTX (Siddhi)" \
      '{policyName:$n, description:$d, isDeployed:true, siddhiQuery:$q, keyTemplate:"$appId:$apiContext:$apiVersion"}')
    if [[ -n "$ID" ]]; then curl -sk -u "$A" -o /dev/null -w "update %{http_code}\n" -X PUT "$AD/$ID" -H 'Content-Type: application/json' -d "$BODY"
    else curl -sk -u "$A" -o /dev/null -w "create %{http_code}\n" -X POST "$AD" -H 'Content-Type: application/json' -d "$BODY"; fi ;;
  delete) [[ -n "$ID" ]] && curl -sk -u "$A" -o /dev/null -w "delete %{http_code}\n" -X DELETE "$AD/$ID" || echo "not present" ;;
  show) [[ -n "$ID" ]] && curl -sk -u "$A" "$AD/$ID" | jq -r '"\(.policyName): \(.description)\nkey template: \(.keyTemplate)\n\(.siddhiQuery)"' || echo "not present" ;;
esac

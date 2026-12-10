#!/usr/bin/env bash
# End-to-end check of the chat -> A2A hand-off. Prints PASS/FAIL per check.
#
#   ./test.sh <scenario>                                   against ./run-local.sh (localhost:8000 / :9099)
#   CHAT_URL=<invoke url> CHAT_KEY=<key> ./test.sh <scenario>   against the concierge deployed in Agent Manager
#   (A2A_URL=<specialist invoke url> A2A_KEY=<key> adds the direct A2A card check through the gateway)
#
# The hand-off check sends the scenario's demo prompts (scenarios/<id>.json -> demo.prompts) in one session and
# expects the reply to the hand-off prompt to carry an id the specialist created (RET-, CLM, REF-, ...).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCENARIO="${1:?usage: $0 <scenario>}"
CHAT_URL="${CHAT_URL:-http://localhost:8000}"
A2A_URL="${A2A_URL:-http://localhost:9099}"
fail=0
pass() { echo "PASS  $1"; }
bad() { echo "FAIL  $1"; fail=1; }
hdr=(-H 'content-type: application/json'); [[ -n "${CHAT_KEY:-}" ]] && hdr+=(-H "X-API-Key: $CHAT_KEY")
ahdr=(-H 'A2A-Version: 1.0'); [[ -n "${A2A_KEY:-}" ]] && ahdr+=(-H "X-API-Key: $A2A_KEY")

card=$(curl -s -m 20 "${ahdr[@]}" "$A2A_URL/.well-known/agent-card.json")
name=$(echo "$card" | python3 -c "import sys,json;print(json.load(sys.stdin).get('name',''))" 2>/dev/null)
want=$(python3 -c "import json;print(json.load(open('$HERE/scenarios/$SCENARIO.json'))['specialist']['name'])")
[[ "$name" == "$want" ]] && pass "A2A agent card: $name" || bad "A2A agent card (got '$name', want '$want')"

if [[ "$CHAT_URL" == http://localhost:8000 ]]; then
  h=$(curl -s -m 10 "$CHAT_URL/health")
  echo "$h" | grep -q "\"scenario\":\"$SCENARIO\"" && pass "concierge scenario=$SCENARIO" || bad "concierge scenario ($h)"
fi

sid="test-$$"
python3 -c "import json;[print(p) for p in json.load(open('$HERE/scenarios/$SCENARIO.json'))['demo']['prompts']]" | head -3 > /tmp/a2a-prompts-$$
last=""
while IFS= read -r p; do
  body=$(python3 -c "import json,sys;print(json.dumps({'session_id':sys.argv[1],'message':sys.argv[2]}))" "$sid" "$p")
  last=$(curl -s -m 240 "${hdr[@]}" "$CHAT_URL/chat" -d "$body" | python3 -c "import sys,json;print(json.load(sys.stdin).get('response',''))" 2>/dev/null)
  echo "  > $p"; echo "    ${last:0:300}" | tr '\n' ' '; echo
done < /tmp/a2a-prompts-$$
rm -f /tmp/a2a-prompts-$$
echo "$last" | grep -Eq '(RET|CLM|CLAIM|REF|RFD)[-_ ]?[0-9A-Z]{3,}' && pass "hand-off produced a specialist id" || bad "no specialist id in the hand-off reply"

[[ $fail == 0 ]] && echo "ALL PASS" || echo "SOME CHECKS FAILED"
exit $fail

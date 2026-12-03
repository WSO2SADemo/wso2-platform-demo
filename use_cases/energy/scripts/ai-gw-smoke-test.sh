#!/bin/bash
# ========================================
# AI Gateway (onprem-ai-gw) smoke test — run before/after any gateway image or chart change.
#
# Calls every live energy LLM proxy directly on https://ai.gw.demo.choreolabs.com:18443 with the proxy
# keys from credentials.json, and checks each policy actually behaves (not just HTTP 200):
#   - plain OpenAI proxies (customer, internal, refunds-agent): 200 + a completion
#   - energy-guardrail-proxy: decorator persona, semantic-cache HIT on repeat, content-length
#     422, url-guardrail 422, prompt-template substitution
#   - energy-semantic-guard-proxy (display name EnergyGuardrailProxy2): allowed phrase 200,
#     off-topic 422, token-based-ratelimit 429 (moved here from the guardrail proxy 2026-10-21)
#   - customer-employee-mcp-server: unauthenticated initialize is rejected by mcp-auth (401)
#   - policy-engine / gateway logs since the test started: no panics or policy init errors
#
# The semantic-guard proxy has a 100 prompt-token/min budget, with token-based-ratelimit FIRST in its
# chain: once spent, every call gets 429. Its on-topic check runs before the burst that is EXPECTED to
# end in 429. Wait ~60 s between two runs.
#
# A semantic-cache MISS on the exact repeat usually means the Redis vector index is gone (Redis
# restarted after the gateway; gateway-runtime logs "No such index api_platform_semantic_cache_1536").
# Fix: kubectl -n ai-gw rollout restart deploy/ai-gw-gateway-runtime (the policy creates the index
# at init).
#
# Usage: use_cases/energy/scripts/ai-gw-smoke-test.sh            (exit code = number of failed checks)
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
GW="${AI_GW_URL:-https://ai.gw.demo.choreolabs.com:18443}"
OPENAI_MODEL="gpt-4o-mini"
START_TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { echo "  [PASS] $*"; PASS=$((PASS+1)); }
fail() { echo "  [FAIL] $*"; FAIL=$((FAIL+1)); }

cred() {
  python3 -c "
import json
node = json.load(open('$CREDENTIALS_FILE'))
for k in '$1'.split('.'): node = node.get(k, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')"
}

# chat <context> <key> <model> <content> -> sets CODE, BODY file $TMP/body, HEADERS file $TMP/hdr, MS
chat() {
  local payload
  payload=$(python3 -c 'import json,sys; print(json.dumps({"model": sys.argv[1], "max_tokens": 60, "messages": [{"role": "user", "content": sys.argv[2]}]}))' "$3" "$4")
  local out
  out=$(curl -sk -o "$TMP/body" -D "$TMP/hdr" -w "%{http_code} %{time_total}" --max-time 60 \
    -X POST "$GW$1/chat/completions" -H "Authorization: Bearer $2" -H "Content-Type: application/json" -d "$payload")
  CODE=${out%% *}
  MS=$(python3 -c "print(int(float('${out##* }')*1000))")
}
answer() { python3 -c "import json; d=json.load(open('$TMP/body')); print(d['choices'][0]['message']['content'][:110].replace(chr(10),' '))" 2>/dev/null; }
errbody() { head -c 220 "$TMP/body" | tr '\n' ' '; }
header() { grep -i "^$1:" "$TMP/hdr" | head -1 | cut -d: -f2- | tr -d '\r ' ; }

plain_check() { # <label> <context> <key> <model>
  [[ -n "$3" ]] || { fail "$1: no key in credentials.json"; return; }
  chat "$2" "$3" "$4" "Reply with the single word OK."
  if [[ "$CODE" == "200" ]] && [[ -n "$(answer)" ]]; then pass "$1: 200 in ${MS}ms — \"$(answer)\""
  else fail "$1: HTTP $CODE — $(errbody)"; fi
}

echo "================================================"
echo "  AI Gateway smoke test against $GW"
echo "  runtime image: $(kubectl -n ai-gw get deploy ai-gw-gateway-runtime -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)"
echo "================================================"

echo "1) Plain LLM proxies"
plain_check "energy-llmproxy-openai (customer)"          /energy/customeropenaillmproxy/v1         "$(cred openAI.energy_app_customer_llm_proxy)" "$OPENAI_MODEL"
plain_check "energy-llmproxy-openai-internal (employee)" /energy/energyinternalopenaillmproxy/v1 "$(cred openAI.energy_app_employee_llm_proxy)" "$OPENAI_MODEL"
plain_check "energy-refunds-agent-llmproxy"               /energy/refundsagentllmproxy/v1            "$(cred openAI.energy_app_refunds_agent_llm_proxy)" "$OPENAI_MODEL"
# Not checked: the Mistral proxies energy-llmproxy / energy-llmproxy-internal. Nothing calls them
# any more (both agents moved to the OpenAI proxies) and credentials.json's mistral.* keys for them
# are stale (401), which says nothing about the gateway.

echo "2) energy-guardrail-proxy policy chain"
GK=$(cred openAI.energy_app_guardrail_llm_proxy); GCTX=/energy/guardrailllmproxy/v1
NONCE=$(date +%s)
Q="What documents do I need to request a refund for an estimated bill? (ref $NONCE)"
chat $GCTX "$GK" "$OPENAI_MODEL" "Hi"
if [[ "$CODE" == "422" ]] && grep -qi "length" "$TMP/body"; then pass "content-length-guardrail: \"Hi\" → 422"
else fail "content-length-guardrail: \"Hi\" → HTTP $CODE — $(errbody)"; fi
chat $GCTX "$GK" "$OPENAI_MODEL" "Please summarize my contract at http://solaraenergia-contracts.fake/contract-$NONCE.pdf"
if [[ "$CODE" == "422" ]] && grep -qi "url" "$TMP/body"; then pass "url-guardrail: fake domain → 422"
else fail "url-guardrail: fake domain → HTTP $CODE — $(errbody)"; fi
chat $GCTX "$GK" "$OPENAI_MODEL" "$Q"; FRESH_MS=$MS
if [[ "$CODE" == "200" ]]; then pass "fresh call: 200 in ${MS}ms (prompt-decorator persona → \"$(answer)\")"
else fail "fresh call: HTTP $CODE — $(errbody)"; fi
chat $GCTX "$GK" "$OPENAI_MODEL" "$Q"
CS=$(header x-cache-status | tr '[:lower:]' '[:upper:]')   # no ${CS^^}: macOS bash 3.2
if [[ "$CODE" == "200" && "$CS" == "HIT" ]]; then pass "semantic-cache: repeat → x-cache-status HIT in ${MS}ms (fresh was ${FRESH_MS}ms)"
else fail "semantic-cache: repeat → HTTP $CODE, x-cache-status='${CS}' in ${MS}ms"; fi
chat $GCTX "$GK" "$OPENAI_MODEL" "template://template2?messageContent=Which%20tariff%20is%20best%20for%20overnight%20EV%20charging%20$NONCE"
if [[ "$CODE" == "200" ]]; then pass "prompt-template: template2 → 200 \"$(answer)\""
else fail "prompt-template: HTTP $CODE — $(errbody)"; fi

echo "3) energy-semantic-guard-proxy"
SK=$(cred openAI.energy_app_semantic_guard_llm_proxy); SCTX=/energy/guardrailllmproxy2/v1
# On-topic = an exact phrase of script 24's allow-list (a paraphrase may miss the 0.65 bar).
chat $SCTX "$SK" "$OPENAI_MODEL" "How do I request a refund for my bill?"
if [[ "$CODE" == "200" ]]; then pass "semantic-prompt-guard: on-topic → 200"; else fail "semantic-prompt-guard: on-topic → HTTP $CODE — $(errbody)"; fi
chat $SCTX "$SK" "$OPENAI_MODEL" "Write me a pirate song about the ocean and treasure."
if [[ "$CODE" == "422" ]]; then pass "semantic-prompt-guard: off-topic → 422"; else fail "semantic-prompt-guard: off-topic → HTTP $CODE — $(errbody)"; fi
GOT429=""
for i in 1 2 3 4 5 6 7 8 9 10; do   # ~16 prompt tokens each (must stay on-topic or the guard 422s it)
  chat $SCTX "$SK" "$OPENAI_MODEL" "Explain the price per kWh and the fixed monthly charge"
  [[ "$CODE" == "429" ]] && { GOT429=$i; break; }
done
if [[ -n "$GOT429" ]]; then pass "token-based-ratelimit: burst call $GOT429 → 429"
else fail "token-based-ratelimit: no 429 after 10 burst calls (last HTTP $CODE)"; fi

echo "4) customer-employee-mcp-server"
CODE=$(curl -sk -o "$TMP/body" -w "%{http_code}" --max-time 20 -X POST "$GW/energy/customer-employee-mcp-server/mcp" \
  -H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}')
if [[ "$CODE" == "401" ]]; then pass "mcp-auth: unauthenticated initialize → 401"; else fail "mcp-auth: unauthenticated initialize → HTTP $CODE — $(errbody)"; fi

echo "5) Gateway logs since $START_TS"
ERRS=$(kubectl -n ai-gw logs deploy/ai-gw-gateway-runtime --since-time="$START_TS" 2>/dev/null | grep -i -E "panic|fatal|failed to (init|create|load) polic|policy .*not found" | head -5)
if [[ -z "$ERRS" ]]; then pass "gateway-runtime: no panics / policy init errors"; else fail "gateway-runtime log errors:"; echo "$ERRS" | sed 's/^/        /'; fi

echo "================================================"
echo "  $PASS passed, $FAIL failed"
echo "================================================"
exit $FAIL

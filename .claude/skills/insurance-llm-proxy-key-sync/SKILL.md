---
name: insurance-llm-proxy-key-sync
description: Ask before propagating — whenever credentials.json's mistral.insurnce_app_customer_llm_proxy or mistral.insurnce_app_employee_llm_proxy changes (regenerating an LLM proxy key, recreating/reconfiguring insurance-llmproxy or insurance-llmproxy-internal via scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh, or editing credentials.json directly), these values do NOT auto-sync to the live cluster. Use this before touching either field, and before assuming insurance_customer_agent/insurance_internal_agent are working after such a change.
---

# Insurance LLM proxy key sync

`credentials.json`'s `mistral.insurnce_app_customer_llm_proxy` and
`mistral.insurnce_app_employee_llm_proxy` hold the proxy-scoped API keys for the AI
Gateway's `insurance-llmproxy` / `insurance-llmproxy-internal` LLM proxies
(see `use_cases/insurance/scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`).
They are consumed by `use_cases/insurance/integration/insurance_customer_agent`
and `insurance_internal_agent`'s `mistralAccessToken` — but only at the
point `scripts/12-deploy-integration-insurance-customer-agent.sh` /
`scripts/13-deploy-integration-insurance-internal-agent.sh` last ran. There
is no live sync: editing `credentials.json` alone does nothing to the
running pods.

## The rule

**Whenever either field is about to change** — regenerating a proxy key,
recreating/reconfiguring either LLM proxy, or a direct edit to
`credentials.json` — **ask the user first** whether to propagate it, before
doing so. Don't silently redeploy, and don't silently leave it stale either
— surface the choice.

If they say yes: run **both**
`scripts/12-deploy-integration-insurance-customer-agent.sh` and
`scripts/13-deploy-integration-insurance-internal-agent.sh` (they rebuild,
repush the image, patch `mistralAccessToken` in each agent's k8s Secret
from the current `credentials.json` value, and restart). Run both even if
only one field changed — cheap, idempotent, and avoids leaving the other
agent's Secret pointed at a value that's about to be treated as "the
current one" by convention.

## Why this bites silently

Found live 2026-09-09: after regenerating both keys mid-session (root-
causing an LLM-proxy auth bug), `credentials.json` was correct but neither
live Secret was — `insurance_customer_agent`/`insurance_internal_agent`
kept running fine (0 restarts, clean startup logs) while every real chat
call 500'd (`"Unable to obtain valid answer from the agent"`, root cause
`LlmConnectionError` → 401 from the LLM proxy) until `scripts/12`/`13`
were re-run. Nothing about the pods' own health/readiness signals this —
only an actual chat call does, which is easy to skip after a change that
"looks like" it was just about credentials.json.

## How to verify after propagating

A positive-path check, not just "no restarts" — see
`.claude/skills/project-status/SKILL.md`'s "Reusable gotcha" note, the
same class of gap applies here:

```bash
kubectl run chat-verify-$$ --rm -i --restart=Never --image=curlimages/curl:8.10.1 -n ballerina --quiet -- sh -c '
curl -sk -X POST http://customer-agent.ballerina.svc.cluster.local:9090/insurance_obo/obo_chat -H "Content-Type: application/json" -d "{\"message\":\"say hi\",\"sessionId\":\"verify\"}"
curl -sk -X POST http://internal-agent.ballerina.svc.cluster.local:9090/internal_insurance_obo/obo_chat -H "Content-Type: application/json" -d "{\"message\":\"say hi\",\"sessionId\":\"verify\"}"
'
```

A real LLM-generated `message` back (not a `500`/`"Unable to obtain valid
answer from the agent"`) confirms the propagation actually worked end to
end, not just that the Secret was patched.

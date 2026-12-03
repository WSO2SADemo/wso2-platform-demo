import ballerina/http;
// Agent Manager tracing via ballerina/otel (ballerinax/amp has no Ballerina 2201.14 release; see
// configure-agent-manager-integration.sh). Config: [ballerina.otel] in Config.toml/config-map.
import ballerina/otel as _;

// Plain HTTP passthrough client to the AI Gateway's dedicated guardrail
// LLM proxy (insurance-guardrail-proxy, displayName "InsuranceGuardrailProxy",
// scripts/16-create-guardrail-llm-proxy-in-ai-gw.sh) — no ai:Agent/
// ModelProvider abstraction. This service forwards requests as-is and
// mirrors the real upstream response back verbatim (status + body), same
// reasoning insurance_ai_gw_relay's relayToProxy() uses: the UI's
// guardrail-policy demo panels need to see the REAL guardrail
// intervention responses (422/446/429, actionReason, similarity scores),
// not a summarized chat reply.
final http:Client guardrailProxyClient = check new (wso2aigw_llmGuardrailProxyURL,
    auth = {token: guardrailLlmProxyAccessToken},
    secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
);

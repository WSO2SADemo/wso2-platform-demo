// retail_ai_guardrailed_agent — Guardrail Evaluation Chat Service
//
// Plain HTTP passthrough to the AI Gateway's dedicated guardrail LLM
// proxy (retail-guardrail-proxy / "RetailGuardrailProxy") — no
// agent, no MCP tool-calling, no RAG. Simplified 2026-09-13 (RAG/MCP
// removed — see use_cases/retail/TODO.md's 2026-09-13 entry) so this
// package is a generic guardrail-policy-testing chat service, not an
// retail-specific one. Forwards the request body as-is and mirrors
// the real upstream response (status + body) back verbatim — the UI's
// guardrail-policy demo panels depend on seeing real guardrail
// intervention responses (422/446/429, actionReason, similarity scores),
// not a summarized reply.
//
// Endpoints:
//   POST /retail_guardrail/chat   — chat completion passthrough
//   GET  /retail_guardrail/health — health check

import ballerina/http;
import ballerina/log;

@http:ServiceConfig {
    cors: {
        allowOrigins: ["*"],
        allowMethods: ["GET", "POST", "OPTIONS"],
        allowHeaders: ["Content-Type", "Authorization"],
        exposeHeaders: ["Content-Type"],
        maxAge: 84900
    }
}
service /retail_guardrail on retail_agentListener {

    function init() returns error? {
        log:printInfo("Retail Guardrail Service: initialized successfully");
    }

    resource function post chat(@http:Payload json payload) returns http:Response {
        http:Response|error upstream = guardrailProxyClient->post("/chat/completions", payload);
        http:Response outResp = new;
        if upstream is error {
            outResp.statusCode = 502;
            outResp.setJsonPayload({"error": "Upstream request to AI Gateway failed", "message": upstream.message()});
            return outResp;
        }
        outResp.statusCode = upstream.statusCode;
        json|error body = upstream.getJsonPayload();
        if body is json {
            outResp.setJsonPayload(body);
        } else {
            string|error textBody = upstream.getTextPayload();
            outResp.setTextPayload(textBody is string ? textBody : "");
        }
        return outResp;
    }

    resource function get health() returns json {
        return {status: "UP", 'service: "retail_guardrail"};
    }
}

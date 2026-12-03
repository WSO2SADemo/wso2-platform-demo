// insurance_ai_gw_relay — plain HTTP passthrough to the AI Gateway's
// customer/guardrail OpenAI LLM proxies, run server-side so
// ai_ui_guardrail_app_insurance's browser-side "Send AI Gw Request"/
// "Send Guardrailed AI Gw Request" buttons don't need to call ai-gw
// directly (which is blocked by CORS — see use_cases/insurance/TODO.md's
// "ai_ui_guardrail_app_insurance's direct-to-ai-gw buttons" entry for the
// full story). Deliberately NOT the ai:Agent/ModelProvider abstraction —
// the UI needs the raw upstream HTTP status/JSON body preserved exactly
// (e.g. 422 CONTENT_LENGTH_GUARDRAIL), not a summarized chat response.
//
// Both proxy keys are held here, server-side, never shipped to the
// browser — unlike the earlier direct-call approach. This service itself
// is published unauthenticated (x-auth-type: None, same treatment as
// /insurance_obo/obo_callback — see
// apim_artefacts/PlatformInsuranceAiGwRelayAPI and
// scripts/02.3-deploy-apis-to-platform-gw.sh) since this UI app has no
// login flow on the tabs these buttons live on and carries no real
// security boundary elsewhere either (BAKED_API_KEY in its own
// src/config.js).
//
// Endpoints:
//   POST /insurance_ai_gw_relay/customer      — relays to customeropenaillmproxy
//   POST /insurance_ai_gw_relay/semanticguard — relays to semanticguardllmproxy
//                                                (insurance-semantic-guard-proxy,
//                                                added 2026-09-11 — see
//                                                use_cases/insurance/scripts/
//                                                23-create-semantic-guard-llm-proxy-in-ai-gw.sh
//                                                for why semantic-prompt-guard
//                                                lives on its own proxy instead
//                                                of sharing guardrailllmproxy)
//   POST /insurance_ai_gw_relay/lab/{name}    — relays to the policy-lab proxy registered under
//                                                {name} (one dedicated proxy per demo policy, e.g.
//                                                piimasking -> insurance-pii-masking-proxy; added
//                                                2026-10-21). Unknown name -> 404.
//   GET  /insurance_ai_gw_relay/health        — health check
//
// POST /insurance_ai_gw_relay/guardrail was REMOVED 2026-09-12 — replaced
// by PlatformInsuranceGuardrailProxyAPI, a dedicated Platform Gateway API
// pointed directly at insurance-guardrail-proxy (jwt-auth via
// InsuranceGuardrailApp client_credentials instead of this relay's
// fully-public passthrough). See
// use_cases/insurance/scripts/27-configure-guardrail-proxy-platform-api.sh.

import ballerina/http;
import ballerina/log;
// HISTORY: wso2/icp.runtime.bridge was DISABLED 2026-09-13 — confirmed live (isolated
// by commenting it out and observing the pod go from CrashLoopBackOff to
// stable 1/1 Running with everything else unchanged) that ITS OWN module
// init crashes with "error: malformed URL: " right after its own "Full
// heartbeat acknowledged by ICP server" log line — this is NOT caused by
// anything in this file (customerClient/semanticGuardClient construction,
// the removed guardrail resource, Cloud.toml, or the config-map), all of
// which were individually verified correct first. Same class of ICP
// flakiness already documented in TODO.md ("ICP's live project/component
// state was found completely empty... does not persist across a pod
// restart") — this integration's ICP registration
// (project=insurance, integration=insurance-ai-gw-relay,
// runtime=insurance-ai-gw-relay-1) most likely needs re-registering via
// the icp-integration-registration skill before this can be safely
// re-enabled. Until then, this relay runs with ICP tracing/heartbeat
// off — its actual HTTP passthrough functionality (customer/semanticguard)
// is unaffected either way.
// RE-ENABLED 2026-10-18 on ICP 2.1.0 + bridge 2.0.0 (the crash above was seen with bridge 0.2.0 on ICP 2.0.0).
import wso2/icp.runtime.bridge as _;

listener http:Listener relayListener = new (port = 9090);

@http:ServiceConfig {
    cors: {
        allowOrigins: ["*"],
        allowMethods: ["GET", "POST", "OPTIONS"],
        allowHeaders: ["Content-Type"],
        exposeHeaders: ["Content-Type"],
        maxAge: 84900
    }
}
service /insurance_ai_gw_relay on relayListener {

    private final http:Client customerClient;
    private final http:Client semanticGuardClient;
    private final map<http:Client> labClients = {};

    function init() returns error? {
        map<json> keys = labProxyKeys.trim() == "" ? {} : check (check labProxyKeys.fromJsonString()).ensureType();
        foreach [string, string] [name, baseUrl] in labProxyBaseUrls.entries() {
            json key = keys[name];
            if key !is string {
                log:printWarn("insurance_ai_gw_relay: no key for lab proxy, skipping", name = name);
                continue;
            }
            self.labClients[name] = check new (baseUrl,
                auth = {token: key},
                secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
            );
        }
        log:printInfo("insurance_ai_gw_relay: lab proxies", names = self.labClients.keys().toString());
        self.customerClient = check new (customerProxyBaseUrl,
            auth = {token: customerProxyKey},
            secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
        );
        self.semanticGuardClient = check new (semanticGuardProxyBaseUrl,
            auth = {token: semanticGuardProxyKey},
            secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
        );
        log:printInfo("insurance_ai_gw_relay: initialized successfully");
    }

    resource function post customer(@http:Payload json payload) returns http:Response|error {
        return relayToProxy(self.customerClient, payload);
    }

    resource function post semanticguard(@http:Payload json payload) returns http:Response|error {
        return relayToProxy(self.semanticGuardClient, payload);
    }

    resource function post lab/[string name](@http:Payload json payload) returns http:Response|error {
        http:Client? target = self.labClients[name];
        if target is () {
            http:Response notFound = new;
            notFound.statusCode = 404;
            notFound.setJsonPayload({"error": "Unknown lab proxy", "message": string `No lab proxy named '${name}' is configured on the relay`});
            return notFound;
        }
        return relayToProxy(target, payload);
    }

    resource function get health() returns json {
        return {status: "UP", 'service: "insurance_ai_gw_relay"};
    }
}

// Forwards payload to the given ai-gw LLM proxy client's /chat/completions
// and mirrors its status code + body back exactly — including guardrail
// intervention responses (422) and rate-limit responses (429), which the
// UI depends on seeing verbatim, not just a success/failure boolean.
function relayToProxy(http:Client target, json payload) returns http:Response {
    http:Response|error upstream = target->post("/chat/completions", payload);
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

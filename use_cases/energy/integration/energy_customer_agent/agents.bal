import ballerina/ai;
import ballerina/crypto;
import ballerina/http;
import ballerina/lang.regexp;
import ballerina/uuid;

# Answers questions from Solara Energía's customer documents (Pinecone RAG): tariff conditions (fixed price,
# Night Saver time-of-use, solar self-consumption compensation, EV Drive), the social bonus (bono social) for
# vulnerable consumers, switching and contract rules, and the refund and billing-dispute policy.
# + query - the customer's question in plain language
# + return - the answer, grounded in those documents
@ai:AgentTool
@display {label: "", iconPath: ""}
isolated function getEnergyInfoFromVectorDB(string query) returns string|error {
    string|error result = queryVectorDBInformation(query);
    return result;
}

// ── MCP discovery bootstrap token ───────────────────────────────────────────
// Used by obo_service.bal's AiEnergyOboMcpToolkit.init() to authenticate
// its listTools() discovery call (the non-OBO AiEnergyMcpToolkit this
// was originally shared with was removed 2026-09-06 along with the
// "AI Energy Assistant" chat feature). Same 3-step direct-mode PKCE
// flow as obo_flow.bal's acquireAgentToken(), but deliberately
// self-contained and uncached (no shared mutable state) so it can be
// called from an isolated init() context; it only runs once per toolkit
// construction, so caching wouldn't help anyway. Only requests the
// "openid" scope — enough to pass this gateway's mcp-auth (issuer +
// signature check, no scope requirement on tools/list); per-tool scope
// elevation (e.g. the OBO delegated token for submitMeterReading) happens
// separately, per-call.

isolated function generateMcpDiscoveryCodeVerifier() returns string {
    string id1 = uuid:createType4AsString();
    string id2 = uuid:createType4AsString();
    string raw = regexp:replaceAll(re `-`, id1 + id2, "");
    return raw.substring(0, 43);
}

isolated function generateMcpDiscoveryCodeChallenge(string verifier) returns string {
    byte[] hash = crypto:hashSha256(verifier.toBytes());
    string result = hash.toBase64();
    result = regexp:replaceAll(re `\+`, result, "-");
    result = regexp:replaceAll(re `/`, result, "_");
    result = regexp:replaceAll(re `=`, result, "");
    return result;
}

isolated function acquireMcpDiscoveryToken() returns string|error {
    http:Client isClient = check new (oboIsBaseUrl, secureSocket = idpSecureSocket());

    string codeVerifier = generateMcpDiscoveryCodeVerifier();
    string codeChallenge = generateMcpDiscoveryCodeChallenge(codeVerifier);
    string clientCredentials = (agentAppClientId + ":" + agentAppClientSecret).toBytes().toBase64();

    // Step 1: authorize (response_mode=direct + PKCE)
    string authBody = string `response_type=code&client_id=${agentAppClientId}&scope=openid&redirect_uri=${redirectUri}&response_mode=direct&code_challenge=${codeChallenge}&code_challenge_method=S256`;
    http:Request authReq = new;
    authReq.setTextPayload(authBody, contentType = "application/x-www-form-urlencoded");
    authReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response authResp = check isClient->post("/oauth2/authorize", authReq);
    json authJson = check authResp.getJsonPayload();
    string flowId = (check authJson.flowId).toString();

    // Step 2: authenticate with the agent's own identity
    json authnPayload = {
        "flowId": flowId,
        "selectedAuthenticator": {
            "authenticatorId": "QmFzaWNBdXRoZW50aWNhdG9yOkxPQ0FM",
            "params": {"username": agentID, "password": agentSecret}
        }
    };
    http:Request authnReq = new;
    authnReq.setJsonPayload(authnPayload);
    http:Response authnResp = check isClient->post("/oauth2/authn", authnReq);
    json authnJson = check authnResp.getJsonPayload();
    json authData = check authnJson.authData;
    string authCode = (check authData.code).toString();

    // Step 3: exchange the code for an access token
    string tokenBody = string `grant_type=authorization_code&code=${authCode}&redirect_uri=${redirectUri}&client_id=${agentAppClientId}&code_verifier=${codeVerifier}`;
    http:Request tokenReq = new;
    tokenReq.setTextPayload(tokenBody, contentType = "application/x-www-form-urlencoded");
    tokenReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response tokenResp = check isClient->post("/oauth2/token", tokenReq);
    json tokenJson = check tokenResp.getJsonPayload();
    return (check tokenJson.access_token).toString();
}

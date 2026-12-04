import ballerina/ai;
import ballerina/crypto;
import ballerina/lang.regexp;
import ballerina/uuid;

# Answers questions from Nordvik Studio's Retailpayer Guide (Pinecone RAG): income-retail bands, deductions and
# what counts for each, filing and amendment deadlines, late-filing penalties and interest, payment plans,
# authorised retail agents and payroll withholding, and the refund policy.
# + query - the question in plain language
# + return - the answer, grounded in those documents
@ai:AgentTool
@display {label: "", iconPath: ""}
isolated function getRetailInfoFromVectorDB(string query) returns string|error {
    string|error result = queryVectorDBInformation(query);
    return result;
}

// ── MCP discovery bootstrap token ───────────────────────────────────────────
// Used by obo_service.bal's AiRetailOboMcpToolkit.init() to authenticate
// its listTools() discovery call (the non-OBO AiRetailMcpToolkit this
// was originally shared with was removed 2026-09-06 along with the
// "AI Retail Assistant" chat feature). Same 3-step direct-mode PKCE
// flow as obo_flow.bal's acquireAgentToken(), but deliberately
// self-contained and uncached (no shared mutable state) so it can be
// called from an isolated init() context; it only runs once per toolkit
// construction, so caching wouldn't help anyway. Only requests the
// "openid" scope — enough to pass this gateway's mcp-auth (issuer +
// signature check, no scope requirement on tools/list); per-tool scope
// elevation (e.g. the OBO delegated token for updateRefund) happens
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

// acquireMcpDiscoveryToken() itself lives in obo_service.bal (this
// package's only consumer of it) — kept the two PKCE helpers above here
// since they're pure/stateless, shared naturally.

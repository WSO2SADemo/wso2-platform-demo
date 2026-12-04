// retail_internal_agent — OBO (On-Behalf-Of) Flow
// Implements the WSO2 IS Agentic AI OBO flow per IETF
// draft-oauth-ai-agents-on-behalf-of-user. The agent authenticates itself
// (agentID/agentSecret, via RetailInternalAgentServiceApp —
// agentAppClientId/agentAppClientSecret), then obtains a delegated OBO
// token with user consent. Split out of the combined retail_agent
// package's internal_obo_flow.bal on 2026-09-08 — see
// use_cases/retail/integration/retail_agent for the still-live
// combined original this was forked from.

import ballerina/crypto;
import ballerina/http;
import ballerina/jwt;
import ballerina/log;
import ballerina/regex;
import ballerina/time;
import ballerina/uuid;

// ── OBO Record Types ────────────────────────────────────────────────────────

type OBOPendingAuth record {|
    string codeVerifier;
    string sessionId;
    decimal createdAt;
|};

type CachedOBOToken record {|
    string accessToken;
    decimal expiresAt;
    string? userSub;
|};

// ── Internal OBO State ──────────────────────────────────────────────────────

string? cachedAgentToken = ();
decimal agentTokenExpiry = 0;
map<OBOPendingAuth> pendingOBOAuths = {};
map<CachedOBOToken> sessionOBOTokens = {};
// Sessions that were handed a consent_url and haven't retried since. The failed
// privileged tool call ("User authorization is required...") stays in the agent's
// ShortTermMemory, so on the retry the LLM just repeats that answer without calling
// the tool again — obo_chat uses this to tell it authorization is now granted.
map<boolean> sessionsAwaitingConsent = {};
boolean oboEnabled = false;
// currentOBOToken: set in obo_chat before agent.run(); read by updateAssessmentStatus/updateRefund via lock.
isolated string? currentOBOToken = ();
// oboConsentRequired: set true (via lock) when no OBO token is present.
isolated boolean oboConsentRequired = false;

// ── IdP TLS trust ───────────────────────────────────────────────────────────
// Asgardeo (api.asgardeo.io) has a public CA-signed cert: IdP clients must use the JVM's
// default CAs — forcing our WSO2-only truststore.p12 onto them fails the handshake.
// On-prem WSO2 IS (https://is.demo.choreolabs.com, which resolves in-cluster to the IS Service) serves
// the self-signed wso2carbon cert, which IS in truststore.p12 (alias gw-internal-cert).
// idpUseTruststore (Config.toml, set by the deploy scripts per IDP=asgardeo|is) picks which.
isolated function idpSecureSocket() returns http:ClientSecureSocket? {
    return idpUseTruststore ? {cert: {path: truststorePath, password: truststorePassword}} : ();
}

// ── IS HTTP Client ──────────────────────────────────────────────────────────

function getIsClient() returns http:Client|error {
    // No custom secureSocket here (unlike the in-cluster WSO2 gateway
    // clients elsewhere in this file/obo_service.bal): oboIsBaseUrl is
    // Asgardeo (api.asgardeo.io), a public host with a real CA-signed
    // cert — the custom truststore.p12 only carries this deployment's own
    // self-signed WSO2 certs, so forcing it here makes a properly-signed
    // public host fail SSL handshake instead of just working against the
    // JVM's default trusted CAs. Confirmed live in the combined package
    // this was forked from — acquireAgentToken() failed with
    // SSLHandshakeException until this was removed.
    return new (oboIsBaseUrl, secureSocket = idpSecureSocket());
}

// ── PKCE Helpers ────────────────────────────────────────────────────────────

function generateCodeVerifier() returns string {
    string id1 = uuid:createType4AsString();
    string id2 = uuid:createType4AsString();
    string raw = regex:replaceAll(id1 + id2, "-", "");
    return raw.substring(0, 43);
}

function generateCodeChallenge(string verifier) returns string {
    byte[] hash = crypto:hashSha256(verifier.toBytes());
    string b64Str = hash.toBase64();
    string result = regex:replaceAll(b64Str, "\\+", "-");
    result = regex:replaceAll(result, "/", "_");
    result = regex:replaceAll(result, "=", "");
    return result;
}

// ── Agent Token Acquisition ─────────────────────────────────────────────────
// 3-step PKCE flow: authorize -> authn -> token exchange, against the
// internal agent's own identity/service app.

function acquireAgentToken() returns string|error {
    if cachedAgentToken is string {
        decimal now = <decimal>time:utcNow()[0];
        if now < agentTokenExpiry - 30d {
            return <string>cachedAgentToken;
        }
    }

    http:Client isClient = check getIsClient();

    string agentCodeVerifier = generateCodeVerifier();
    string agentCodeChallenge = generateCodeChallenge(agentCodeVerifier);

    // redirect_uri here must be redirectUri (this flow's own
    // direct-mode self-auth callback, registered on
    // RetailInternalAgentServiceApp) — same reasoning as
    // obo_flow.bal's acquireAgentToken() for why it can't be
    // oboCallbackUrl.
    string clientCredentials = (agentAppClientId + ":" + agentAppClientSecret).toBytes().toBase64();
    // retail_agent_list_assessments (NOT just retail_agent_ops) —
    // organisation_retail_internal_agent_role grants both, but Asgardeo
    // only puts a scope in the issued token if it was actually requested
    // here; omitting it left every listAllRetailpayers/getAllRefunds call
    // failing even though the role binding was correct (found live
    // 2026-09-09, same "role grants it but the token never asked for it"
    // pattern documented repeatedly elsewhere in this use case — see
    // README.md's Step 8/asgardeo-authz-model.md history).
    string authBody = string `response_type=code&client_id=${agentAppClientId}&scope=openid%20retail_agent_ops%20retail_agent_list_assessments&redirect_uri=${redirectUri}&response_mode=direct&code_challenge=${agentCodeChallenge}&code_challenge_method=S256`;
    http:Request authReq = new;
    authReq.setTextPayload(authBody, contentType = "application/x-www-form-urlencoded");
    authReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response authResp = check isClient->post("/oauth2/authorize", authReq);
    json authJson = check authResp.getJsonPayload();

    json|error flowIdField = authJson.flowId;
    if flowIdField is error {
        string respStr = authJson.toJsonString();
        string preview = respStr.length() > 300 ? respStr.substring(0, 300) : respStr;
        return error(string `IS /oauth2/authorize did not return flowId (agentAppClientId=${agentAppClientId}). Response: ${preview}`);
    }
    string flowId = flowIdField.toString();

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

    string tokenBody = string `grant_type=authorization_code&code=${authCode}&redirect_uri=${redirectUri}&client_id=${agentAppClientId}&code_verifier=${agentCodeVerifier}`;
    http:Request tokenReq = new;
    tokenReq.setTextPayload(tokenBody, contentType = "application/x-www-form-urlencoded");
    tokenReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response tokenResp = check isClient->post("/oauth2/token", tokenReq);
    json tokenJson = check tokenResp.getJsonPayload();
    string accessToken = (check tokenJson.access_token).toString();
    int|error expiresIn = (check tokenJson.expires_in).ensureType(int);

    cachedAgentToken = accessToken;
    agentTokenExpiry = <decimal>time:utcNow()[0] + <decimal>(expiresIn is int ? expiresIn : 3600);
    log:printInfo("Retail Internal OBO: agent token acquired successfully");

    return accessToken;
}

// ── Internal OBO Authorization URL ──────────────────────────────────────────
// Only requests update_assessment (+ openid) — the internal flow has no
// retailpayer-scope OBO role (nvk_manager_internal_obo_role grants
// update_assessment only), so the retailpayer actions/user_action are intentionally never
// reachable through this flow.

function generateOBOAuthUrl(string sessionId) returns string|error {
    string codeVerifier = generateCodeVerifier();
    string codeChallenge = generateCodeChallenge(codeVerifier);
    string state = uuid:createType4AsString();

    pendingOBOAuths[state] = {
        codeVerifier: codeVerifier,
        sessionId: sessionId,
        createdAt: <decimal>time:utcNow()[0]
    };

    string authUrl = string `${oboIsBaseUrl}/oauth2/authorize?response_type=code&client_id=${agentAppClientId}&redirect_uri=${oboCallbackUrl}&scope=openid%20update_assessment&state=${state}&code_challenge=${codeChallenge}&code_challenge_method=S256&requested_actor=${agentID}&prompt=login`;
    log:printInfo(string `Retail Internal OBO: consent URL generated for session ${sessionId}`);
    return authUrl;
}

// ── Internal OBO Token Exchange ─────────────────────────────────────────────

function exchangeOBOToken(string code, string state) returns error? {
    OBOPendingAuth? pending = pendingOBOAuths[state];
    if pending is () {
        return error("No pending internal OBO authorization found for state: " + state);
    }

    string agentToken = check acquireAgentToken();
    http:Client isClient = check getIsClient();

    string oboCredentials = (agentAppClientId + ":" + agentAppClientSecret).toBytes().toBase64();
    string tokenBody = string `grant_type=authorization_code&code=${code}&redirect_uri=${oboCallbackUrl}&client_id=${agentAppClientId}&code_verifier=${pending.codeVerifier}&actor_token=${agentToken}&actor_token_type=urn:ietf:params:oauth:token-type:jwt`;
    http:Request tokenReq = new;
    tokenReq.setTextPayload(tokenBody, contentType = "application/x-www-form-urlencoded");
    tokenReq.setHeader("Authorization", string `Basic ${oboCredentials}`);

    http:Response tokenResp = check isClient->post("/oauth2/token", tokenReq);
    json tokenJson = check tokenResp.getJsonPayload();

    map<json> tokenMap = check tokenJson.ensureType();
    if tokenMap.hasKey("error") {
        string errorMsg = tokenMap["error"].toString();
        string desc = tokenMap.hasKey("error_description") ? tokenMap["error_description"].toString() : "unknown error";
        return error(string `Internal OBO token exchange failed: ${errorMsg} - ${desc}`);
    }

    string accessToken = (check tokenJson.access_token).toString();
    int|error expiresIn = (check tokenJson.expires_in).ensureType(int);

    string? userSub = delegatedUserSub(tokenJson);

    // IS silently drops scopes the user has no role for and still issues a token, so a
    // non-privileged user (e.g. whoever the popup's existing IS session belongs to) would
    // otherwise "authorize" successfully and only fail later with 403 on the write tool.
    string grantedScopes = tokenMap.hasKey("scope") ? tokenMap["scope"].toString() : "";
    string[] granted = re ` `.split(grantedScopes);
    boolean hasPrivilegedScope = ["update_assessment"].some(sc => granted.indexOf(sc) !is ());
    if !hasPrivilegedScope {
        _ = pendingOBOAuths.remove(state);
        return error(string `User ${userSub ?: "unknown"} is not permitted to delegate this action to the agent (granted scopes: "${grantedScopes}"). Sign in as a user with the required role.`);
    }

    sessionOBOTokens[pending.sessionId] = {
        accessToken: accessToken,
        expiresAt: <decimal>time:utcNow()[0] + <decimal>(expiresIn is int ? expiresIn : 3600),
        userSub: userSub
    };

    _ = pendingOBOAuths.remove(state);
    log:printInfo(string `Retail Internal OBO: delegated token acquired for session ${pending.sessionId}, user: ${userSub ?: "unknown"}`);
}

// ── Internal OBO Token Retrieval ────────────────────────────────────────────

function getSessionOBOToken(string sessionId) returns string? {
    CachedOBOToken? cached = sessionOBOTokens[sessionId];
    if cached is () {
        return ();
    }
    decimal now = <decimal>time:utcNow()[0];
    if now >= cached.expiresAt - 30d {
        _ = sessionOBOTokens.remove(sessionId);
        return ();
    }
    return cached.accessToken;
}

// The OAuth2 token response never carries `sub` (RFC 6749 §5.1). Per OIDC Core §2 the
// end-user's identifier is the ID token's `sub` (present because the consent URL asks for
// `openid`); a JWT access token carries the same `sub` (+ `act` for the agent), used as a
// fallback. Decoded without re-verifying the signature: the token came straight from the
// IdP's token endpoint over TLS, which OIDC Core §3.1.3.7 accepts in place of it.
function delegatedUserSub(json tokenJson) returns string? {
    if tokenJson !is map<json> {
        return ();
    }
    foreach string tokenKey in ["id_token", "access_token"] {
        json token = tokenJson[tokenKey];
        if token is string {
            [jwt:Header, jwt:Payload]|jwt:Error decoded = jwt:decode(token);
            if decoded is [jwt:Header, jwt:Payload] && decoded[1].sub is string {
                return decoded[1].sub;
            }
        }
    }
    return ();
}

// retail_agent — OBO (On-Behalf-Of) Flow
// Adapted from FlightDelayDemo/Common/NativeCustomerServiceAgent/obo_flow.bal.
// Implements the WSO2 IS Agentic AI OBO flow per IETF draft-oauth-ai-agents-on-behalf-of-user.
// The agent authenticates itself, then obtains a delegated OBO token with user consent.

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

// ── OBO State ───────────────────────────────────────────────────────────────

string? cachedAgentToken = ();
decimal agentTokenExpiry = 0;
map<OBOPendingAuth> pendingOBOAuths = {};
map<CachedOBOToken> sessionOBOTokens = {};
// Sessions that were handed a consent_url and haven't retried since. The failed
// customer-action call ("User authorization is required...") stays in the agent's
// ShortTermMemory, so on the retry the LLM just repeats that answer without calling
// the tool again — obo_chat uses this to tell it authorization is now granted.
map<boolean> sessionsAwaitingConsent = {};
boolean oboEnabled = false;
// currentOBOToken: set in obo_chat before agent.run(); read by the customer-action tools via lock.
isolated string? currentOBOToken = ();
// oboConsentRequired: set true by a customer-action tool (via lock) when no OBO token is present.
// obo_chat checks this after agent.run() and returns a consent URL if true.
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
    // No custom secureSocket here (unlike the in-cluster WSO2 gateway clients
    // elsewhere in this file/obo_service.bal): oboIsBaseUrl is Asgardeo
    // (api.asgardeo.io), a public host with a real CA-signed cert — the
    // custom truststore.p12 only carries this deployment's own self-signed
    // WSO2 certs (gw-internal-cert, gw-ingress-cert), so forcing it here
    // makes a properly-signed public host fail SSL handshake instead of
    // just working against the JVM's default trusted CAs (confirmed live:
    // plain openssl/curl from inside this cluster validates api.asgardeo.io
    // fine with no custom trust store at all). Hit this for real —
    // acquireAgentToken() failed with SSLHandshakeException until this was
    // removed.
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
// 3-step PKCE flow: authorize → authn → token exchange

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

    // Step 1: Authorize with response_mode=direct + PKCE
    // Client auth method is "code and client credentials" — Basic Auth required on all IS endpoints
    // redirect_uri here must be `redirectUri` (the agent's own direct-mode
    // self-auth callback, same as connections.bal's MCP toolkit AgentIdAuth
    // config), NOT `oboCallbackUrl` (the separate user-facing OBO consent
    // callback) — Asgardeo validates redirect_uri against the app's
    // registered callback URLs regardless of response_mode=direct, and only
    // `redirectUri` is actually registered on retailServiceApp. Using
    // oboCallbackUrl here was wrong and reproducibly failed live with
    // ABA-60001 "invalid_callback - callback.not.match".
    // retail_agent_ops (organisation_retail_agent_role, audience
    // RetailAgentServiceApp) — confirmed live 2026-09-06 this is
    // actually granted via this same direct-mode flow now that the role's
    // audience is "application" rather than "organization" (previously
    // came back scopeless regardless of what was requested here — see
    // scripts/asgardeo-authz-model.md's notes). Used as the actor_token in
    // the OBO exchange below, and this is the same acquireAgentToken()
    // obo_service.bal's toolkit init() pre-caches at startup.
    string clientCredentials = (agentAppClientId + ":" + agentAppClientSecret).toBytes().toBase64();
    string authBody = string `response_type=code&client_id=${agentAppClientId}&scope=openid%20retail_agent_ops&redirect_uri=${redirectUri}&response_mode=direct&code_challenge=${agentCodeChallenge}&code_challenge_method=S256`;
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

    // Step 2: Authenticate with agent credentials (BasicAuthenticator)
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

    // Step 3: Exchange code for agent access token
    // redirect_uri MUST match exactly what Step 1 sent (redirectUri, not
    // oboCallbackUrl — see that comment above) — OAuth2 requires the token
    // endpoint's redirect_uri to match the one used at the authorize step;
    // this used oboCallbackUrl and got a token response with no access_token
    // (KeyNotFound) until fixed to match Step 1.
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
    log:printInfo(string `Retail OBO: agent token acquired successfully — token: ${accessToken}`);

    return accessToken;
}

// ── OBO Authorization URL ───────────────────────────────────────────────────
// Generates a consent URL. The IS will redirect to oboCallbackUrl after the user approves.

function generateOBOAuthUrl(string sessionId) returns string|error {
    string codeVerifier = generateCodeVerifier();
    string codeChallenge = generateCodeChallenge(codeVerifier);
    string state = uuid:createType4AsString();

    pendingOBOAuths[state] = {
        codeVerifier: codeVerifier,
        sessionId: sessionId,
        createdAt: <decimal>time:utcNow()[0]
    };

    // Scopes: openid + user_action (fileAmendment/requestPaymentPlan/requestRefund) + update_assessment
    // (nvk_manager_obo_role; kept for parity, this agent has no update tool) — the customer/employee/manager model's
    // scopes (scripts/asgardeo-authz-model.md), requested on the DELEGATING
    // USER's consent, not the agent's own. Previously requested the
    // retired two-tier model's ordinary_customer_agent_scope/privilege —
    // never updated during the 2026-09-04/05 scope-model migration, so the
    // resulting OBO token only ever came back with openid and
    // the write tools 403'd at the gateway regardless of
    // consent. requested_actor tells IS this is an agent-on-behalf-of-user
    // request.
    string authUrl = string `${oboIsBaseUrl}/oauth2/authorize?response_type=code&client_id=${agentAppClientId}&redirect_uri=${oboCallbackUrl}&scope=openid%20user_action%20update_assessment&state=${state}&code_challenge=${codeChallenge}&code_challenge_method=S256&requested_actor=${agentID}&prompt=login`;
    log:printInfo(string `Retail OBO: consent URL generated for session ${sessionId}`);
    return authUrl;
}

// ── OBO Token Exchange ──────────────────────────────────────────────────────
// Exchanges user authorization code + agent token for a delegated OBO JWT.

function exchangeOBOToken(string code, string state) returns error? {
    OBOPendingAuth? pending = pendingOBOAuths[state];
    if pending is () {
        return error("No pending OBO authorization found for state: " + state);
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
        return error(string `OBO token exchange failed: ${errorMsg} - ${desc}`);
    }

    string accessToken = (check tokenJson.access_token).toString();
    int|error expiresIn = (check tokenJson.expires_in).ensureType(int);

    string? userSub = delegatedUserSub(tokenJson);

    // IS silently drops scopes the user has no role for and still issues a token, so a
    // non-privileged user (e.g. whoever the popup's existing IS session belongs to) would
    // otherwise "authorize" successfully and only fail later with 403 on the write tool.
    string grantedScopes = tokenMap.hasKey("scope") ? tokenMap["scope"].toString() : "";
    string[] granted = re ` `.split(grantedScopes);
    boolean hasPrivilegedScope = ["user_action", "update_assessment"].some(sc => granted.indexOf(sc) !is ());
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
    log:printInfo(string `Retail OBO: delegated token acquired for session ${pending.sessionId}, user: ${userSub ?: "unknown"}`);
}

// ── OBO Token Retrieval ─────────────────────────────────────────────────────
// Returns the cached OBO token for the session, or () if missing/expired.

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

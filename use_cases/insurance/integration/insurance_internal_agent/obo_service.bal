// insurance_agent — Internal (employee/manager) OBO Chat Service
// Parallel to obo_service.bal, but with its own agent identity
// (agentID/agentSecret), its own service app
// (agentAppClientId/Secret via obo_flow.bal), and its
// own LLM proxy connection (openaiModelprovider, connections.bal).
// Mounted on the same listener as the customer flow — a new base path,
// not a new port, so main.bal/obo_service.bal are untouched.
//
// Reuses the shared MCP server (insuranceMcpServerURL — already scope-
// mapped for list_policies/update_policy/insurance_agent_ops, see
// scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh) and the shared RAG
// tool (getPolicyInfoFromVectorDB, agents.bal) — those are genuinely
// shared infrastructure, not per-flow.
//
// submitClaim is wired the same as the customer flow's toolkit for
// structural parity, but is intentionally inert here: there is no
// customer-scope ("user_action") OBO role audienced to
// InsuranceInternalAgentServiceApp, so a delegated token for it can never
// be obtained through this flow — only updatePolicyStatus and updateClaim
// (both insu_manager_internal_obo_role, update_policy) are actually
// reachable.
//
// Endpoints:
//   POST /internal_insurance_obo/obo_chat     — OBO-aware chat; returns consent_url on first call
//   GET  /internal_insurance_obo/obo_callback — IS redirects here after user consents
//   GET  /internal_insurance_obo/health       — Health check

import ballerina/ai;
import ballerina/http;
import ballerina/log;
import ballerina/mcp;

// ── Internal MCP discovery bootstrap token ──────────────────────────────────
// Mirrors agents.bal's acquireMcpDiscoveryToken(), parameterized on the
// internal agent's identity/service app. Reuses agents.bal's
// generateMcpDiscoveryCodeVerifier()/generateMcpDiscoveryCodeChallenge()
// as-is (pure PKCE math, no per-flow state).

isolated function acquireMcpDiscoveryToken() returns string|error {
    http:Client isClient = check new (oboIsBaseUrl, secureSocket = idpSecureSocket());

    string codeVerifier = generateMcpDiscoveryCodeVerifier();
    string codeChallenge = generateMcpDiscoveryCodeChallenge(codeVerifier);
    string clientCredentials = (agentAppClientId + ":" + agentAppClientSecret).toBytes().toBase64();

    string authBody = string `response_type=code&client_id=${agentAppClientId}&scope=openid&redirect_uri=${redirectUri}&response_mode=direct&code_challenge=${codeChallenge}&code_challenge_method=S256`;
    http:Request authReq = new;
    authReq.setTextPayload(authBody, contentType = "application/x-www-form-urlencoded");
    authReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response authResp = check isClient->post("/oauth2/authorize", authReq);
    json authJson = check authResp.getJsonPayload();
    string flowId = (check authJson.flowId).toString();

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

    string tokenBody = string `grant_type=authorization_code&code=${authCode}&redirect_uri=${redirectUri}&client_id=${agentAppClientId}&code_verifier=${codeVerifier}`;
    http:Request tokenReq = new;
    tokenReq.setTextPayload(tokenBody, contentType = "application/x-www-form-urlencoded");
    tokenReq.setHeader("Authorization", string `Basic ${clientCredentials}`);
    http:Response tokenResp = check isClient->post("/oauth2/token", tokenReq);
    json tokenJson = check tokenResp.getJsonPayload();
    return (check tokenJson.access_token).toString();
}

// ── Internal OBO-aware MCP Toolkit ──────────────────────────────────────────

isolated class AiInsuranceOboMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcp:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcp:Implementation info = {name: "MCP", version: "1.0.0"},
            *ai:StreamableHttpClientTransportConfig config) returns ai:Error? {
        final map<ai:FunctionTool> permittedTools = {
            "submitClaim": self.submitClaim,
            "updatePolicyStatus": self.updatePolicyStatus,
            "updateClaim": self.updateClaim,
            "getPolicy": self.getPolicy,
            "getClaims": self.getClaims,
            "listAllPolicies": self.listAllPolicies,
            "getAllClaims": self.getAllClaims
        };
        do {
            ai:StreamableHttpClientTransportConfig {auth, ...configs} = config;
            mcp:StreamableHttpClientTransportConfig mcpConfig = {...configs};
            ai:AgentIdAuthConfig? agentIdAuth = ();
            if auth is http:ClientAuthConfig {
                mcpConfig.auth = auth;
                auth = ();
            } else {
                agentIdAuth = auth;
            }
            self.mcpClient = check new mcp:StreamableHttpClient(serverUrl, mcpConfig);

            string discoveryToken = check acquireMcpDiscoveryToken();
            mcp:ListToolsResult listToolsResult = check self.mcpClient->listTools(
                    headers = {"Authorization": string `Bearer ${discoveryToken}`});
            ai:ToolConfig[] toolConfigs = [];
            foreach mcp:ToolDefinition tool in listToolsResult.tools {
                string toolName = tool.name;
                if !permittedTools.hasKey(toolName) {
                    continue;
                }
                // listAllPolicies/getAllClaims need insurance_agent_list_policies,
                // not insurance_agent_ops — a dedicated scope (organisation_
                // insurance_internal_agent_role only, NOT the customer agent's
                // role) so these admin-ish "list everyone's X" operations are
                // independently grantable. Changed 2026-09-08 to match
                // CustomerEmployeeMcpServer's mcp-authz policy
                // (scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh).
                string toolScope = toolName == "listAllPolicies" || toolName == "getAllClaims"
                    ? "insurance_agent_list_policies" : "insurance_agent_ops";
                ai:AgentIdAuthConfig|ai:Scopes toolAuth;
                if agentIdAuth is ai:AgentIdAuthConfig {
                    ai:AgentIdAuthConfig scoped = agentIdAuth.clone();
                    scoped.scopes = toolScope;
                    toolAuth = scoped;
                } else {
                    toolAuth = {scopes: toolScope};
                }
                toolConfigs.push({
                    name: toolName,
                    description: tool.description ?: "",
                    parameters: (<map<json>>tool.inputSchema).cloneReadOnly(),
                    auth: toolAuth,
                    caller: permittedTools.get(toolName)
                });
            }
            self.tools = toolConfigs.cloneReadOnly();
            log:printInfo("AiInsuranceOboMcpToolkit initialized");
        } on fail error e {
            log:printError("Error initializing AiInsuranceOboMcpToolkit", e);
            return error ai:Error("Failed to initialize internal OBO MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function submitClaim(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function updatePolicyStatus(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function updateClaim(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function getPolicy(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getClaims(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function listAllPolicies(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getAllClaims(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    private isolated function callWithOboToken(mcp:CallToolParams params) returns mcp:CallToolResult|error {
        string? oboToken;
        lock {
            oboToken = currentOBOToken;
        }
        if oboToken is () {
            lock {
                oboConsentRequired = true;
            }
            return {
                content: [{'type: "text", text: "User authorization is required. Awaiting user consent."}],
                isError: true
            };
        }
        log:printInfo(string `Insurance Internal OBO: calling ${params.name} with OBO token`);
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${oboToken}`});
    }
}

// ── Response type with optional OBO consent URL ─────────────────────────────

type OBOChatResponse record {|
    string message;
    string? consent_url = ();
    string? session_id = ();
    string? obo_token = ();
    string? agent_token = ();
|};

// ── Internal OBO Chat Service ───────────────────────────────────────────────

@http:ServiceConfig {
    cors: {
        allowOrigins: ["*"],
        allowMethods: ["GET", "POST", "OPTIONS"],
        allowHeaders: ["Content-Type", "Authorization"],
        exposeHeaders: ["Content-Type"],
        maxAge: 84900
    }
}
service /internal_insurance_obo on insurance_agentListener {
    private final ai:Agent obo_insurance_agent;

    function init() returns error? {
        if agentID.length() > 0 && agentSecret.length() > 0 && agentAppClientId.length() > 0 && oboIsBaseUrl.length() > 0 {
            oboEnabled = true;
            log:printInfo(string `Insurance Internal OBO Service: OBO enabled — agentID=${agentID}, IS=${oboIsBaseUrl}, callback=${oboCallbackUrl}`);
            string|error agentTokenResult = acquireAgentToken();
            if agentTokenResult is error {
                log:printError("Insurance Internal OBO Service: failed to pre-acquire agent token", agentTokenResult);
            } else {
                log:printInfo("Insurance Internal OBO Service: agent token pre-acquired successfully");
            }
        } else {
            log:printInfo("Insurance Internal OBO Service: OBO disabled — oboIsBaseUrl or internal agent credentials not configured");
        }

        AiInsuranceOboMcpToolkit oboMcpToolkit = check new (insuranceMcpServerURL,
            auth = {
                baseAuthUrl: mcpServerTokenURL,
                clientId: agentAppClientId,
                clientSecret: agentAppClientSecret,
                redirectUri: redirectUri,
                isPkceEnabled: true,
                // Token calls to baseAuthUrl: truststore only for on-prem IS (idpSecureSocket()).
                secureSocket: idpSecureSocket()
            },
            secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
        );

        self.obo_insurance_agent = check new (
            systemPrompt = {
                role: string `You are an insurance assistant for internal (employee/manager) staff. Always attempt to use the available tools to fulfill user requests — never refuse or explain inability.`,
                instructions: string `When a user asks to update a policy's status, always call the updatePolicyStatus tool immediately. When a user asks to reject a claim, always call the updateClaim tool immediately. Before approving a claim (setting its status to APPROVED), you must first verify it fits within the policy's coverage limit — never approve a claim without doing this check: (1) call getAllClaims or getClaims to find the claim's username and amount (claims do NOT carry a policy number — only a username); (2) call getPolicy with that username — its coverageAmount field IS the policy's coverage limit, use it directly, do NOT call getPolicyInfoFromVectorDB for this (that RAG source only documents the named individual POL-HEALTH-* plans, not B2B group policies like GRP-*, and will incorrectly report "not found" for those); (3) sum the amounts of any other claims already APPROVED for that same username — getClaims(username) returns ALL of that user's claims, so use the list you already have and do NOT call getClaims or getAllClaims again for this; (4) if the claim amount plus that sum would exceed coverageAmount, do NOT call updateClaim at all — do not approve or reject it yourself. Instead, leave the claim as-is and tell the user that the claim exceeds the policy's remaining coverage limit, state the coverage limit and the already-approved total, and that a human decision is needed on whether to reject or handle it manually. Only call updateClaim with status APPROVED once you have confirmed the claim amount fits within coverageAmount. If a tool returns an error or authorization message, do not explain or retry — just return the tool result text exactly as given. The system will handle authorization automatically. getPolicy and getClaims take a username, NOT a policy number or claim ID — when asked about a specific policy by its policy number (e.g. POL-HEALTH-010) or a specific claim by its claim ID (e.g. CLM-001), never pass that number/ID as the username argument; instead call listAllPolicies or getAllClaims and find the matching entry from the results yourself. The "[Logged in user: ...]" prefix only tells you who is asking — do not look up that user's claims or policy unless the request is actually about them. Never call the same tool with the same arguments twice in one request; reuse results you already have from this conversation.`
            },
            credential = {id: agentID, secret: agentSecret},
            model = openaiModelprovider,
            tools = [oboMcpToolkit, getPolicyInfoFromVectorDB],
            // Default is tools.length() + 1 = 3, too low for the claim-approval flow's
            // getAllClaims -> getPolicyInfoFromVectorDB -> getAllClaims -> updateClaim chain,
            // which was hitting "Maximum iteration limit exceeded while processing the query."
            // 7 still ran out when the LLM spent steps on redundant lookups before updateClaim.
            maxIter = 15,
            // Default store size is 10 messages; a tool-heavy turn overflows it and trimming
            // can leave an orphaned "tool" message first -> OpenAI 400 -> HTTP 500.
            memory = check new ai:ShortTermMemory(check new ai:InMemoryShortTermMemoryStore(100))
        );

        log:printInfo("Insurance Internal OBO Service: initialized successfully");
    }

    resource function post obo_chat(@http:Payload ai:ChatReqMessage request) returns OBOChatResponse|error {
        string sessionId = request.sessionId;

        lock {
            currentOBOToken = ();
        }
        lock {
            oboConsentRequired = false;
        }

        string message = request.message;
        if oboEnabled {
            string? oboToken = getSessionOBOToken(sessionId);
            if oboToken is string {
                lock {
                    currentOBOToken = oboToken;
                }
                log:printInfo(string `Insurance Internal OBO Service: OBO token ready for session ${sessionId}`);
                if sessionsAwaitingConsent.hasKey(sessionId) {
                    _ = sessionsAwaitingConsent.remove(sessionId);
                    message = string `[System: the user has now granted authorization. Earlier "User authorization is required" tool results are obsolete — call the required tool again now to complete this request.]
${message}`;
                }
            }
        }

        // Don't surface agent failures (e.g. max-iteration limit) as a bare HTTP 500 — return a
        // readable message instead, and still honour a consent request raised mid-run.
        string result;
        string|error runResult = self.obo_insurance_agent.run(message, sessionId);
        if runResult is error {
            log:printError(string `Insurance Internal OBO Service: agent run failed for session ${sessionId}`, runResult);
            result = friendlyAgentError(runResult);
        } else {
            result = runResult;
        }

        boolean consentNeeded;
        lock {
            consentNeeded = oboConsentRequired;
        }
        // Token shown in the portal's token panel: refresh through acquireAgentToken() (cached until 30 s
        // before expiry) — reading cachedAgentToken directly kept returning the startup token long after it
        // expired. MCP tool calls are unaffected (the toolkit fetches its own token).
        string? currentAgentToken = cachedAgentToken;
        if oboEnabled {
            string|error freshAgentToken = acquireAgentToken();
            if freshAgentToken is string {
                currentAgentToken = freshAgentToken;
            } else {
                log:printError("Insurance Internal OBO Service: agent token refresh failed — returning the cached one", freshAgentToken);
            }
        }

        if consentNeeded {
            string|error consentUrl = generateOBOAuthUrl(sessionId);
            if consentUrl is string {
                sessionsAwaitingConsent[sessionId] = true;
                log:printInfo(string `Insurance Internal OBO Service: consent required for session ${sessionId}`);
                return {
                    message: "I need your authorization to update policies on your behalf. Please click the authorization link, then resend your request.",
                    consent_url: consentUrl,
                    session_id: sessionId,
                    agent_token: currentAgentToken
                };
            }
            log:printError("Insurance Internal OBO Service: failed to generate consent URL", <error>consentUrl);
        }

        string? activeOboToken = ();
        lock {
            activeOboToken = currentOBOToken;
        }
        return {message: result, session_id: sessionId, obo_token: activeOboToken, agent_token: currentAgentToken};
    }

    resource function get obo_callback(string? code = (), string? state = ()) returns http:Response|error {
        log:printInfo(string `Insurance Internal OBO Service: callback received — code=${code ?: "null"}, state=${state ?: "null"}`);

        http:Response resp = new;
        if code is () || state is () {
            resp.statusCode = 400;
            resp.setPayload("<html><body><h2>Authorization Failed</h2><p>Missing code or state parameter.</p></body></html>");
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        error? result = exchangeOBOToken(code, state);
        if result is error {
            log:printError("Insurance Internal OBO Service: OBO token exchange failed", result);
            resp.statusCode = 500;
            resp.setPayload(string `<html><body><h2>Authorization Failed</h2><p>${result.message()}</p></body></html>`);
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        resp.setPayload("<html><body><h2>Authorization Successful</h2><p>You have authorized the Insurance Agent to act on your behalf.</p><p>This window will close automatically...</p><script>if(window.opener){window.opener.postMessage({type:'obo_authorized'},'*');}setTimeout(function(){window.close();},1500);</script></body></html>");
        resp.setHeader("Content-Type", "text/html");
        return resp;
    }

    resource function get health() returns json {
        return {
            status: "UP",
            'service: "internal_insurance_obo",
            obo_enabled: oboEnabled,
            obo_sessions: sessionOBOTokens.length()
        };
    }
}

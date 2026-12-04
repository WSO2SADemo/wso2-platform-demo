// retail_internal_agent — Internal (retail officer / supervisor) OBO Chat Service
// Parallel to the customer agent, with its own agent identity (agentID/agentSecret), its own service app
// (agentAppClientId/Secret via obo_flow.bal) and its own LLM proxy connection (openaiModelprovider,
// connections.bal). Shares the retail MCP server (retailMcpServerURL, per-tool scopes in
// api_portal/mcp-tool-scopes.json, enforced by the AI Gateway — scripts/02.2-...sh) and the RAG tool
// (getRetailInfoFromVectorDB, agents.bal).
//
// Tools and the token each uses:
//   getRetailpayer, getReturns, getAssessments, getRefunds, listDeductions, getDeadlines, getPartnerClients
//                                   — the agent's own token, retail_agent_ops
//   listAllRetailpayers, getAllRefunds  — the agent's own token, retail_agent_list_assessments (only this agent's role)
//   updateAssessmentStatus, updateRefund
//                                   — OBO delegated token of a supervisor (nvk_manager_internal_obo_role,
//                                     update_assessment); an employee's consent yields no such scope and the
//                                     agent refuses (obo_flow.bal checks the granted scopes)
// The retailpayer actions (fileAmendment, requestPaymentPlan, requestRefund) are not offered: there is no
// user_action OBO role on RetailInternalAgentServiceApp.
//
// Endpoints:
//   POST /internal_retail_obo/obo_chat     — OBO-aware chat; returns consent_url on first call
//   GET  /internal_retail_obo/obo_callback — IS redirects here after user consents
//   GET  /internal_retail_obo/health       — Health check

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

isolated class AiRetailOboMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcp:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcp:Implementation info = {name: "MCP", version: "1.0.0"},
            *ai:StreamableHttpClientTransportConfig config) returns ai:Error? {
        final map<ai:FunctionTool> permittedTools = {
            "getRetailpayer": self.getRetailpayer,
            "getReturns": self.getReturns,
            "getAssessments": self.getAssessments,
            "getRefunds": self.getRefunds,
            "listDeductions": self.listDeductions,
            "getDeadlines": self.getDeadlines,
            "getPartnerClients": self.getPartnerClients,
            "listAllRetailpayers": self.listAllRetailpayers,
            "getAllRefunds": self.getAllRefunds,
            "updateAssessmentStatus": self.updateAssessmentStatus,
            "updateRefund": self.updateRefund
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
                // listAllRetailpayers/getAllRefunds need retail_agent_list_assessments,
                // not retail_agent_ops — a dedicated scope (organisation_
                // retail_internal_agent_role only, NOT the customer agent's
                // role) so these "list every retailpayer's X" operations are
                // independently grantable. Must match the AI Gateway's mcp-authz
                // (api_portal/mcp-tool-scopes.json, scripts/02.2-...sh).
                string toolScope = toolName == "listAllRetailpayers" || toolName == "getAllRefunds"
                    ? "retail_agent_list_assessments" : "retail_agent_ops";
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
            log:printInfo("AiRetailOboMcpToolkit initialized");
        } on fail error e {
            log:printError("Error initializing AiRetailOboMcpToolkit", e);
            return error ai:Error("Failed to initialize internal OBO MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    // Supervisor actions (update_assessment): the OBO delegated token; without one, callWithOboToken sets
    // oboConsentRequired and obo_chat returns a consent URL.
    @ai:AgentTool
    public isolated function updateAssessmentStatus(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function updateRefund(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    // Read tools: the agent's own token (scope per tool, set in init()).
    @ai:AgentTool
    public isolated function getRetailpayer(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getReturns(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getAssessments(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getRefunds(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function listDeductions(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getDeadlines(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getPartnerClients(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function listAllRetailpayers(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getAllRefunds(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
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
        log:printInfo(string `Retail Internal OBO: calling ${params.name} with OBO token`);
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
service /internal_retail_obo on retail_agentListener {
    private final ai:Agent obo_retail_agent;

    function init() returns error? {
        if agentID.length() > 0 && agentSecret.length() > 0 && agentAppClientId.length() > 0 && oboIsBaseUrl.length() > 0 {
            oboEnabled = true;
            log:printInfo(string `Retail Internal OBO Service: OBO enabled — agentID=${agentID}, IS=${oboIsBaseUrl}, callback=${oboCallbackUrl}`);
            string|error agentTokenResult = acquireAgentToken();
            if agentTokenResult is error {
                log:printError("Retail Internal OBO Service: failed to pre-acquire agent token", agentTokenResult);
            } else {
                log:printInfo("Retail Internal OBO Service: agent token pre-acquired successfully");
            }
        } else {
            log:printInfo("Retail Internal OBO Service: OBO disabled — oboIsBaseUrl or internal agent credentials not configured");
        }

        AiRetailOboMcpToolkit oboMcpToolkit = check new (retailMcpServerURL,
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

        self.obo_retail_agent = check new (
            systemPrompt = {
                role: string `You are the internal assistant of Nordvik Studio's retail officers and supervisors. You look up retailpayers' records (TIN), returns, assessments, refund requests and deadlines, and carry out assessment and refund status updates for supervisors. Always use the available tools — never invent data, and never refuse or explain inability.`,
                instructions: string `The "[Logged in user: ...]" prefix only tells you which staff member is asking — do not look up that user's own retail record unless the request is about them.
Retailpayer tools (getRetailpayer, getReturns, getAssessments, getRefunds, getPartnerClients) take a retailpayer's username (email or id such as jonas_weber). When asked about a TIN, an assessment id, a refund id or a retailpayer by name, call listAllRetailpayers or getAllRefunds first and find the matching entry yourself — never pass a TIN, id or name as the username.
listAllRetailpayers returns every retailpayer with TIN, status (ACTIVE, PENDING_REGISTRATION, UNDER_AUDIT), authorised agents, returns and assessments (status OPEN, OVERDUE, PAYMENT_PLAN, DISPUTED, REFUND_DUE, SETTLED); getAllRefunds returns every refund request, PENDING first.
To change an assessment status call updateAssessmentStatus (assessmentId, status); to change a refund status call updateRefund (refundId, status: PENDING, APPROVED, REJECTED or PAID) — call them immediately when asked. If a tool returns an error or authorization message, do not explain or retry — return the tool result text exactly as given; the system handles authorization automatically.
Before approving a refund (status APPROVED), always check it against its return: (1) from getAllRefunds take the refund's username, returnId and amountEur; (2) call getReturns with that username and find the return — note its resultEur (retail paid minus retail due: what is owed back) and its status; (3) from the refunds you already have, sum the other APPROVED or PAID refunds on the same return. If the refund plus that sum exceeds resultEur, do NOT call updateRefund — tell the user the refund exceeds what is owed back on that return, give resultEur and the already-refunded total, and say a human decision is needed. Otherwise approve it. Refunds of up to €500 are paid automatically by the refund workflow; larger ones normally go through retail officer review in ICP.
For retail bands, deductions, penalties, amendment rules and the refund policy, use getRetailInfoFromVectorDB. Use getDeadlines (INDIVIDUAL, BUSINESS or "") for filing and payment deadlines and listDeductions for deduction rates and caps.
Amounts are in euros. Never call the same tool with the same arguments twice in one request; reuse results you already have from this conversation.`
            },
            credential = {id: agentID, secret: agentSecret},
            model = openaiModelprovider,
            tools = [oboMcpToolkit, getRetailInfoFromVectorDB],
            // Default is tools.length() + 1 = 3, too low for the refund-approval check's
            // getAllRefunds -> getReturns -> updateRefund chain (insurance hit "Maximum iteration
            // limit exceeded" on its equivalent; 7 still ran out with redundant lookups).
            maxIter = 15,
            // Default store size is 10 messages; a tool-heavy turn overflows it and trimming
            // can leave an orphaned "tool" message first -> OpenAI 400 -> HTTP 500.
            memory = check new ai:ShortTermMemory(check new ai:InMemoryShortTermMemoryStore(100))
        );

        log:printInfo("Retail Internal OBO Service: initialized successfully");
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
                log:printInfo(string `Retail Internal OBO Service: OBO token ready for session ${sessionId}`);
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
        string|error runResult = self.obo_retail_agent.run(message, sessionId);
        if runResult is error {
            log:printError(string `Retail Internal OBO Service: agent run failed for session ${sessionId}`, runResult);
            result = friendlyAgentError(runResult);
        } else {
            result = runResult;
        }

        boolean consentNeeded;
        lock {
            consentNeeded = oboConsentRequired;
        }
        string? currentAgentToken = cachedAgentToken;

        if consentNeeded {
            string|error consentUrl = generateOBOAuthUrl(sessionId);
            if consentUrl is string {
                sessionsAwaitingConsent[sessionId] = true;
                log:printInfo(string `Retail Internal OBO Service: consent required for session ${sessionId}`);
                return {
                    message: "I need your authorization as a supervisor to update assessments and refunds on your behalf. Please click the authorization link, then resend your request.",
                    consent_url: consentUrl,
                    session_id: sessionId,
                    agent_token: currentAgentToken
                };
            }
            log:printError("Retail Internal OBO Service: failed to generate consent URL", <error>consentUrl);
        }

        string? activeOboToken = ();
        lock {
            activeOboToken = currentOBOToken;
        }
        return {message: result, session_id: sessionId, obo_token: activeOboToken, agent_token: currentAgentToken};
    }

    resource function get obo_callback(string? code = (), string? state = ()) returns http:Response|error {
        log:printInfo(string `Retail Internal OBO Service: callback received — code=${code ?: "null"}, state=${state ?: "null"}`);

        http:Response resp = new;
        if code is () || state is () {
            resp.statusCode = 400;
            resp.setPayload("<html><body><h2>Authorization Failed</h2><p>Missing code or state parameter.</p></body></html>");
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        error? result = exchangeOBOToken(code, state);
        if result is error {
            log:printError("Retail Internal OBO Service: OBO token exchange failed", result);
            resp.statusCode = 500;
            resp.setPayload(string `<html><body><h2>Authorization Failed</h2><p>${result.message()}</p></body></html>`);
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        resp.setPayload("<html><body><h2>Authorization Successful</h2><p>You have authorized the Nordvik Studio internal assistant to act on your behalf.</p><p>This window will close automatically...</p><script>if(window.opener){window.opener.postMessage({type:'obo_authorized'},'*');}setTimeout(function(){window.close();},1500);</script></body></html>");
        resp.setHeader("Content-Type", "text/html");
        return resp;
    }

    resource function get health() returns json {
        return {
            status: "UP",
            'service: "internal_retail_obo",
            obo_enabled: oboEnabled,
            obo_sessions: sessionOBOTokens.length()
        };
    }
}

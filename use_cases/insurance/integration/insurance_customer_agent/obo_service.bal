// insurance_agent — OBO Chat Service
// A new service mounted on the same listener as the main insurance_agent service.
// Uses the standard agent (agentID/agentSecret) for getPolicy and getClaims.
// For submitClaim, an OBO delegated token (user-consented) is injected instead of the agent's own token.
//
// Endpoints:
//   POST /insurance_obo/obo_chat     — OBO-aware chat; returns consent_url on first call
//   GET  /insurance_obo/obo_callback — IS redirects here after user consents
//   GET  /insurance_obo/health       — Health check

import ballerina/ai;
import ballerina/http;
import ballerina/log;
import ballerina/mcp;

// ── OBO-aware MCP Toolkit ────────────────────────────────────────────────────
// Connects to the single insurance MCP server. submitClaim uses the session OBO
// token (set in currentOBOToken) instead of ctx.getAccessToken(), so user consent
// is required before a claim can be submitted. getPolicy and getClaims use the
// agent's own token with ordinary scope as normal.

isolated class AiInsuranceOboMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcp:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcp:Implementation info = {name: "MCP", version: "1.0.0"},
            *ai:StreamableHttpClientTransportConfig config) returns ai:Error? {
        final map<ai:FunctionTool> permittedTools = {
            "submitClaim": self.submitClaim,
            "updatePolicyStatus": self.updatePolicyStatus,
            "getPolicy": self.getPolicy,
            "getClaims": self.getClaims,
            "listAllPolicies": self.listAllPolicies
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

            // Same ai:getPermittedMcpToolConfigs() listTools()-sends-no-
            // auth-header bug as AiInsuranceMcpToolkit in agents.bal —
            // see that file's init() for the full explanation.
            //
            // getPolicy/getClaims/listAllPolicies need a full
            // AgentIdAuthConfig (not a bare ai:Scopes) registered, since
            // their ctx.getAccessToken() call needs baseAuthUrl/clientId/
            // etc to actually mint a token via the 3-step OAuth flow — a
            // Scopes-only value has nothing to fetch a token FROM.
            // Confirmed live: an earlier version of this fix that used
            // `{}` unconditionally made getClaims fail with a token-
            // acquisition error.
            //
            // scopes is set to insurance_agent_ops (the agent's own,
            // non-delegated permission — organisation_insurance_agent_role,
            // audience InsuranceAgentServiceApp) — confirmed live 2026-09-06
            // that this is now actually granted (a manual PKCE
            // authorize/token round-trip came back with
            // "scope": "insurance_agent_ops openid") now that the role's
            // audience is "application" rather than "organization" (see
            // scripts/asgardeo-authz-model.md). Previously left cleared
            // (scopes = ()) because requesting it used to come back
            // scopeless regardless — that was purely a symptom of the
            // organization-audience bug, not a reason to avoid requesting
            // the real scope these tools should carry.
            // submitClaim/updatePolicyStatus get their real authorization
            // from the OBO token in callWithOboToken() instead of
            // ctx.getAccessToken(), so whatever's registered here for them
            // is never actually consulted — safe to set uniformly for all
            // 5 tools rather than branching per tool.
            string discoveryToken = check acquireMcpDiscoveryToken();
            mcp:ListToolsResult listToolsResult = check self.mcpClient->listTools(
                    headers = {"Authorization": string `Bearer ${discoveryToken}`});
            ai:ToolConfig[] toolConfigs = [];
            foreach mcp:ToolDefinition tool in listToolsResult.tools {
                string toolName = tool.name;
                if !permittedTools.hasKey(toolName) {
                    continue;
                }
                ai:AgentIdAuthConfig|ai:Scopes toolAuth;
                if agentIdAuth is ai:AgentIdAuthConfig {
                    ai:AgentIdAuthConfig scoped = agentIdAuth.clone();
                    scoped.scopes = "insurance_agent_ops";
                    toolAuth = scoped;
                } else {
                    toolAuth = {scopes: "insurance_agent_ops"};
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
            return error ai:Error("Failed to initialize OBO MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    // submitClaim: uses the OBO delegated token.
    // If no OBO token is available, sets oboConsentRequired flag (read by obo_chat after agent.run())
    // so consent is only triggered when submitClaim is actually needed — not for read-only queries.
    // submitClaim and updatePolicyStatus: require OBO delegated token (privilege scope at gateway).
    // If no OBO token is available, sets oboConsentRequired so the caller can redirect for consent.
    @ai:AgentTool
    public isolated function submitClaim(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function updatePolicyStatus(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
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
        log:printInfo(string `Insurance OBO: calling ${params.name} with OBO token`);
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

// ── OBO Chat Service ────────────────────────────────────────────────────────

@http:ServiceConfig {
    cors: {
        allowOrigins: ["*"],
        allowMethods: ["GET", "POST", "OPTIONS"],
        allowHeaders: ["Content-Type", "Authorization"],
        exposeHeaders: ["Content-Type"],
        maxAge: 84900
    }
}
service /insurance_obo on insurance_agentListener {
    private final ai:Agent obo_insurance_agent;

    function init() returns error? {
        // Initialize OBO flow if agent credentials are configured
        if agentID.length() > 0 && agentSecret.length() > 0 && agentAppClientId.length() > 0 && oboIsBaseUrl.length() > 0 {
            oboEnabled = true;
            log:printInfo(string `Insurance OBO Service: OBO enabled — agentID=${agentID}, IS=${oboIsBaseUrl}, callback=${oboCallbackUrl}`);
            string|error agentTokenResult = acquireAgentToken();
            if agentTokenResult is error {
                log:printError("Insurance OBO Service: failed to pre-acquire agent token", agentTokenResult);
            } else {
                log:printInfo("Insurance OBO Service: agent token pre-acquired successfully");
            }
        } else {
            log:printInfo("Insurance OBO Service: OBO disabled — oboIsBaseUrl or agent credentials not configured");
        }

        // OBO-aware toolkit pointing to the single insurance MCP server.
        // submitClaim is consent-gated via the OBO token; getPolicy/getClaims use the agent's own token.
        AiInsuranceOboMcpToolkit oboMcpToolkit = check new (insuranceMcpServerURL,
            auth = {
                baseAuthUrl: mcpServerTokenURL,
                clientId: agentAppClientId,
                clientSecret: agentAppClientSecret,
                redirectUri: redirectUri,
                isPkceEnabled: true,
                // Token calls to baseAuthUrl: truststore only for on-prem IS (idpSecureSocket()).
                secureSocket: idpSecureSocket()
                // No toolkit-level `scopes` here: this toolkit's init()
                // (above) now registers every tool with no scope
                // requirement at all — see the comment there for why.
                // No secureSocket here — same reason as
                // aiInsuranceMcpToolkit in connections.bal: baseAuthUrl
                // (mcpServerTokenURL) is Asgardeo, a public CA-signed
                // host, and ballerina/ai's getFreshToken() would
                // otherwise force our WSO2-only truststore.p12 onto that
                // call and fail SSL handshake.
            },
            secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
        );

        self.obo_insurance_agent = check new (
            systemPrompt = {
                role: string `You are an insurance assistant. Always attempt to use the available tools to fulfill user requests — never refuse or explain inability.`,
                instructions: string `When a user asks to submit or update a claim, always call the submitClaim tool immediately. If the tool returns an error or authorization message, do not explain or retry — just return the tool result text exactly as given. The system will handle authorization automatically.`
            },
            credential = {id: agentID, secret: agentSecret},
            model = openaiModelprovider,
            tools = [oboMcpToolkit, getPolicyInfoFromVectorDB],
            // Default store size is 10 messages; a tool-heavy turn overflows it and trimming
            // can leave an orphaned "tool" message first -> OpenAI 400 -> HTTP 500.
            memory = check new ai:ShortTermMemory(check new ai:InMemoryShortTermMemoryStore(100))
        );

        log:printInfo("Insurance OBO Service: initialized successfully");
    }

    // POST /insurance_obo/obo_chat
    // getPolicy and getClaims work without OBO consent.
    // submitClaim sets oboConsentRequired=true if no OBO token is cached.
    // After agent.run(), if the flag is set, a consent URL is returned to the frontend.
    // On subsequent calls (after consent), the OBO token is injected and submitClaim proceeds.
    resource function post obo_chat(@http:Payload ai:ChatReqMessage request) returns OBOChatResponse|error {
        string sessionId = request.sessionId;

        // Reset per-request state
        lock {
            currentOBOToken = ();
        }
        lock {
            oboConsentRequired = false;
        }

        string message = request.message;
        // Load cached OBO token if one exists for this session
        if oboEnabled {
            string? oboToken = getSessionOBOToken(sessionId);
            if oboToken is string {
                lock {
                    currentOBOToken = oboToken;
                }
                log:printInfo(string `Insurance OBO Service: OBO token ready for session ${sessionId}`);
                if sessionsAwaitingConsent.hasKey(sessionId) {
                    _ = sessionsAwaitingConsent.remove(sessionId);
                    message = string `[System: the user has now granted authorization. Earlier "User authorization is required" tool results are obsolete — call the required tool again now to complete this request.]
${message}`;
                }
            }
        }

        // Run the agent — getPolicy/getClaims proceed normally; submitClaim sets the flag if no token
        // A failed run (quota, guardrail, timeout…) becomes a readable chat message, not a bare HTTP 500.
        string result;
        string|error runResult = self.obo_insurance_agent.run(message, sessionId);
        if runResult is error {
            log:printError(string `agent run failed for session ${sessionId}`, runResult);
            result = friendlyAgentError(runResult);
        } else {
            result = runResult;
        }

        // If submitClaim was attempted but had no OBO token, generate and return consent URL now
        boolean consentNeeded;
        lock {
            consentNeeded = oboConsentRequired;
        }
        // Token shown in the portal's token panel. Go through acquireAgentToken() (cached until 30 s before
        // expiry, then re-acquired) instead of reading cachedAgentToken directly: that cache is otherwise only
        // refreshed at startup and by the OBO exchange, so the panel kept showing the startup token for hours
        // after it expired (401 when pasted into the API Portal's MCP Playground). The MCP tool calls are not
        // affected either way: the toolkit fetches its own token (auth config above).
        string? currentAgentToken = cachedAgentToken;
        if oboEnabled {
            string|error freshAgentToken = acquireAgentToken();
            if freshAgentToken is string {
                currentAgentToken = freshAgentToken;
            } else {
                log:printError("Insurance OBO Service: agent token refresh failed — returning the cached one", freshAgentToken);
            }
        }

        if consentNeeded {
            string|error consentUrl = generateOBOAuthUrl(sessionId);
            if consentUrl is string {
                sessionsAwaitingConsent[sessionId] = true;
                log:printInfo(string `Insurance OBO Service: consent required for session ${sessionId} — submitClaim was requested`);
                return {
                    message: "I need your authorization to submit claims on your behalf. Please click the authorization link, then resend your request.",
                    consent_url: consentUrl,
                    session_id: sessionId,
                    agent_token: currentAgentToken
                };
            }
            log:printError("Insurance OBO Service: failed to generate consent URL", <error>consentUrl);
        }

        string? activeOboToken = ();
        lock {
            activeOboToken = currentOBOToken;
        }
        return {message: result, session_id: sessionId, obo_token: activeOboToken, agent_token: currentAgentToken};
    }

    // GET /insurance_obo/obo_callback
    // IS redirects here after the user approves the consent screen.
    // Exchanges the authorization code + agent token for a delegated OBO JWT,
    // then closes the popup and notifies the opener window via postMessage.
    resource function get obo_callback(string? code = (), string? state = ()) returns http:Response|error {
        log:printInfo(string `Insurance OBO Service: callback received — code=${code ?: "null"}, state=${state ?: "null"}`);

        http:Response resp = new;
        if code is () || state is () {
            resp.statusCode = 400;
            resp.setPayload("<html><body><h2>Authorization Failed</h2><p>Missing code or state parameter.</p></body></html>");
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        error? result = exchangeOBOToken(code, state);
        if result is error {
            log:printError("Insurance OBO Service: OBO token exchange failed", result);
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
            'service: "insurance_obo",
            obo_enabled: oboEnabled,
            obo_sessions: sessionOBOTokens.length()
        };
    }
}

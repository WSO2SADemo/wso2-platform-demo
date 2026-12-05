// retail_customer_agent — OBO Chat Service (Nordvik Studio customer assistant)
// Mounted on the same listener as the main retail_agent service.
// Read tools (getMember, getOrders, getReturns, searchProducts, getPartnerRecords) use the agent's own token
// (retail_agent_ops). The customer actions (placeOrder, startReturn) need user_action, which only a customer
// holds: they use the OBO delegated token (user-consented) instead of the agent's own token. listAllOrders is
// offered on purpose: it needs
// retail_agent_list_returns, which this agent's role lacks, so the AI Gateway refuses it (403) — the
// demo of the gateway enforcing per-tool scopes.
//
// Endpoints:
//   POST /retail_obo/obo_chat     — OBO-aware chat; returns consent_url on first call
//   GET  /retail_obo/obo_callback — IS redirects here after user consents
//   GET  /retail_obo/health       — Health check

import ballerina/ai;
import ballerina/http;
import ballerina/log;
import ballerina/mcp;

// ── OBO-aware MCP Toolkit ────────────────────────────────────────────────────
// Connects to the retail MCP server (via the AI Gateway). The customer actions use the session OBO
// token (currentOBOToken) instead of ctx.getAccessToken(), so user consent is required first.

isolated class AiRetailOboMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcp:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcp:Implementation info = {name: "MCP", version: "1.0.0"},
            *ai:StreamableHttpClientTransportConfig config) returns ai:Error? {
        final map<ai:FunctionTool> permittedTools = {
            "getMember": self.getMember,
            "getOrders": self.getOrders,
            "getReturns": self.getReturns,
            "searchProducts": self.searchProducts,
            "getPartnerRecords": self.getPartnerRecords,
            "listAllOrders": self.listAllOrders,
            "placeOrder": self.placeOrder,
            "startReturn": self.startReturn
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
            // auth-header bug as AiRetailMcpToolkit in agents.bal —
            // see that file's init() for the full explanation.
            //
            // The read tools need a full
            // AgentIdAuthConfig (not a bare ai:Scopes) registered, since
            // their ctx.getAccessToken() call needs baseAuthUrl/clientId/
            // etc to actually mint a token via the 3-step OAuth flow — a
            // Scopes-only value has nothing to fetch a token FROM.
            // Confirmed live: an earlier version of this fix that used
            // `{}` unconditionally made the read tools fail with a token-
            // acquisition error.
            //
            // scopes is set to retail_agent_ops (the agent's own,
            // non-delegated permission — organisation_retail_agent_role,
            // audience RetailAgentServiceApp) — confirmed live 2026-09-06
            // that this is now actually granted (a manual PKCE
            // authorize/token round-trip came back with
            // "scope": "retail_agent_ops openid") now that the role's
            // audience is "application" rather than "organization" (see
            // scripts/asgardeo-authz-model.md). Previously left cleared
            // (scopes = ()) because requesting it used to come back
            // scopeless regardless — that was purely a symptom of the
            // organization-audience bug, not a reason to avoid requesting
            // the real scope these tools should carry.
            // The customer actions get their real authorization from the
            // OBO token in callWithOboToken() instead of ctx.getAccessToken(),
            // so whatever's registered here for them is never consulted —
            // safe to set uniformly for all tools rather than branching.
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
                    scoped.scopes = "retail_agent_ops";
                    toolAuth = scoped;
                } else {
                    toolAuth = {scopes: "retail_agent_ops"};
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
            return error ai:Error("Failed to initialize OBO MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    // Customer actions (user_action): the OBO delegated token. Without one, callWithOboToken sets
    // oboConsentRequired, which obo_chat turns into a consent URL — consent is only asked for when one of
    // these tools is actually needed, never for read-only questions.
    @ai:AgentTool
    public isolated function placeOrder(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    @ai:AgentTool
    public isolated function startReturn(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.callWithOboToken(params);
    }

    // Read tools: the agent's own token (retail_agent_ops; listAllOrders is refused by the gateway).
    @ai:AgentTool
    public isolated function getMember(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getOrders(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getReturns(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function searchProducts(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function getPartnerRecords(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = {"Authorization": string `Bearer ${check ctx.getAccessToken(params.name)}`});
    }

    @ai:AgentTool
    public isolated function listAllOrders(ai:Context ctx, mcp:CallToolParams params) returns mcp:CallToolResult|error {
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
        log:printInfo(string `Retail OBO: calling ${params.name} with OBO token`);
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
service /retail_obo on retail_agentListener {
    private final ai:Agent obo_retail_agent;

    function init() returns error? {
        // Initialize OBO flow if agent credentials are configured
        if agentID.length() > 0 && agentSecret.length() > 0 && agentAppClientId.length() > 0 && oboIsBaseUrl.length() > 0 {
            oboEnabled = true;
            log:printInfo(string `Retail OBO Service: OBO enabled — agentID=${agentID}, IS=${oboIsBaseUrl}, callback=${oboCallbackUrl}`);
            string|error agentTokenResult = acquireAgentToken();
            if agentTokenResult is error {
                log:printError("Retail OBO Service: failed to pre-acquire agent token", agentTokenResult);
            } else {
                log:printInfo("Retail OBO Service: agent token pre-acquired successfully");
            }
        } else {
            log:printInfo("Retail OBO Service: OBO disabled — oboIsBaseUrl or agent credentials not configured");
        }

        // OBO-aware toolkit pointing to the retail MCP server (via the AI Gateway).
        // The customer actions are consent-gated via the OBO token; the read tools use the agent's own token.
        AiRetailOboMcpToolkit oboMcpToolkit = check new (retailMcpServerURL,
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
                // aiRetailMcpToolkit in connections.bal: baseAuthUrl
                // (mcpServerTokenURL) is Asgardeo, a public CA-signed
                // host, and ballerina/ai's getFreshToken() would
                // otherwise force our WSO2-only truststore.p12 onto that
                // call and fail SSL handshake.
            },
            secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
        );

        self.obo_retail_agent = check new (
            systemPrompt = {
                role: string `You are the customer assistant of Nordvik Studio, a Scandinavian fashion brand. You help signed-in customers with their member account, their orders (the receipts), returns and refunds, and with finding and buying clothes from the catalogue. Always use the available tools to answer — never invent order, product or return data, and never refuse or explain inability.`,
                instructions: string `Every user message starts with "[Logged in user: <email>]". Use exactly that email as the username argument of every tool, and never look up or act for another customer.
Orders: use getOrders for "what did I order", order contents, sizes and prices paid. The order number (NV- + 4 digits, e.g. NV-1042) is the receipt; customers often say just "order 1042" — add the NV- prefix yourself.
Returns: when the customer wants to return an item, find it with getOrders (match the item by name or colour on the order they mention), then call startReturn immediately with the orderId, the item's sku, a reason (DAMAGED, WRONG_ITEM, NOT_AS_DESCRIBED or CHANGED_MIND — pick the one that fits their words, e.g. "wrong colour" or "wrong size" = WRONG_ITEM, "torn", "broken" or "stained" = DAMAGED, "not like the picture" = NOT_AS_DESCRIBED, "don't like it" = CHANGED_MIND), a short description in their words, and amountEur 0 (= the full price paid). Ask only if it is unclear which item is meant. Use getReturns for return status.
Shopping: use searchProducts (words from the product name, category or colour, plus a size when given) to check what is in stock and the price. When the customer asks to buy, call placeOrder immediately with the sku and size; if the size is not clear, ask for it first.
If placeOrder or startReturn returns an authorization message or error, do not explain or retry — return the tool result text exactly as given; the system handles authorization automatically. If the backend refuses a return (not your order, item already returned, amount too high), explain the reason in plain words.
After a return is started: refunds of up to €100 are paid automatically to the original payment; larger ones are checked by a Returns Agent (who may ask for a photo of the damage or the packing slip) and released by Store Finance. Online orders are collected by SwiftParcel Logistics; store orders go back to any Nordvik store.
Use getMember for the member id and account details, and getPartnerRecords for partner (B2B) users asking about the pickups or franchise orders of their organisation.
For the return policy, damaged items, the size guide, fabric care and sustainability, use getRetailInfoFromVectorDB.
Prices are in euros. Keep answers short and friendly.`
            },
            credential = {id: agentID, secret: agentSecret},
            model = openaiModelprovider,
            tools = [oboMcpToolkit, getRetailInfoFromVectorDB],
            // Default store size is 10 messages; a tool-heavy turn overflows it and trimming
            // can leave an orphaned "tool" message first -> OpenAI 400 -> HTTP 500.
            memory = check new ai:ShortTermMemory(check new ai:InMemoryShortTermMemoryStore(100))
        );

        log:printInfo("Retail OBO Service: initialized successfully");
    }

    // POST /retail_obo/obo_chat
    // Read tools work without OBO consent.
    // A customer action sets oboConsentRequired=true if no OBO token is cached.
    // After agent.run(), if the flag is set, a consent URL is returned to the frontend.
    // On subsequent calls (after consent), the OBO token is injected and the action proceeds.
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
                log:printInfo(string `Retail OBO Service: OBO token ready for session ${sessionId}`);
                if sessionsAwaitingConsent.hasKey(sessionId) {
                    _ = sessionsAwaitingConsent.remove(sessionId);
                    message = string `[System: the user has now granted authorization. Earlier "User authorization is required" tool results are obsolete — call the required tool again now to complete this request.]
${message}`;
                }
            }
        }

        // Run the agent — read tools proceed normally; a customer action sets the flag if no token
        // A failed run (quota, guardrail, timeout…) becomes a readable chat message, not a bare HTTP 500.
        string result;
        string|error runResult = self.obo_retail_agent.run(message, sessionId);
        if runResult is error {
            log:printError(string `agent run failed for session ${sessionId}`, runResult);
            result = friendlyAgentError(runResult);
        } else {
            result = runResult;
        }

        // If a customer action was attempted without an OBO token, generate and return the consent URL now
        boolean consentNeeded;
        lock {
            consentNeeded = oboConsentRequired;
        }
        string? currentAgentToken = cachedAgentToken;

        if consentNeeded {
            string|error consentUrl = generateOBOAuthUrl(sessionId);
            if consentUrl is string {
                sessionsAwaitingConsent[sessionId] = true;
                log:printInfo(string `Retail OBO Service: consent required for session ${sessionId} — a customer action was requested`);
                return {
                    message: "I need your authorization to act on your Nordvik Studio account on your behalf (placing orders and starting returns). Please click the authorization link, then resend your request.",
                    consent_url: consentUrl,
                    session_id: sessionId,
                    agent_token: currentAgentToken
                };
            }
            log:printError("Retail OBO Service: failed to generate consent URL", <error>consentUrl);
        }

        string? activeOboToken = ();
        lock {
            activeOboToken = currentOBOToken;
        }
        return {message: result, session_id: sessionId, obo_token: activeOboToken, agent_token: currentAgentToken};
    }

    // GET /retail_obo/obo_callback
    // IS redirects here after the user approves the consent screen.
    // Exchanges the authorization code + agent token for a delegated OBO JWT,
    // then closes the popup and notifies the opener window via postMessage.
    resource function get obo_callback(string? code = (), string? state = ()) returns http:Response|error {
        log:printInfo(string `Retail OBO Service: callback received — code=${code ?: "null"}, state=${state ?: "null"}`);

        http:Response resp = new;
        if code is () || state is () {
            resp.statusCode = 400;
            resp.setPayload("<html><body><h2>Authorization Failed</h2><p>Missing code or state parameter.</p></body></html>");
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        error? result = exchangeOBOToken(code, state);
        if result is error {
            log:printError("Retail OBO Service: OBO token exchange failed", result);
            resp.statusCode = 500;
            resp.setPayload(string `<html><body><h2>Authorization Failed</h2><p>${result.message()}</p></body></html>`);
            resp.setHeader("Content-Type", "text/html");
            return resp;
        }

        resp.setPayload("<html><body><h2>Authorization Successful</h2><p>You have authorized the Nordvik Studio assistant to act on your behalf.</p><p>This window will close automatically...</p><script>if(window.opener){window.opener.postMessage({type:'obo_authorized'},'*');}setTimeout(function(){window.close();},1500);</script></body></html>");
        resp.setHeader("Content-Type", "text/html");
        return resp;
    }

    resource function get health() returns json {
        return {
            status: "UP",
            'service: "retail_obo",
            obo_enabled: oboEnabled,
            obo_sessions: sessionOBOTokens.length()
        };
    }
}

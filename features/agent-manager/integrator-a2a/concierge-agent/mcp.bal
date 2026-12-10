// A generic MCP toolkit: lists the server's tools, keeps only the ones this scenario allows (least
// privilege per agent), and calls them with the header the Agent Manager MCP proxy expects:
//   apikey -> <header>: <key>          (MCP proxy Security = API Key, default header X-API-Key)
//   oauth  -> Authorization: Bearer    (MCP proxy Security = OAuth; token minted with the agent's AgentID)
//   none   -> no header                (local runs straight against the MCP server)
// ai:McpToolKit can't add custom headers, which is why this exists.
import ballerina/ai;
import ballerina/http;
import ballerina/log;
import ballerina/mcp;
import ballerina/time;

isolated class ScenarioMcpToolKit {
    *ai:McpBaseToolKit;
    private final mcp:StreamableHttpClient mcpClient;
    private final McpConfig & readonly cfg;
    private final ai:ToolConfig[] & readonly tools;
    private final string[] & readonly toolNames;

    isolated function init(McpConfig cfg, string[] permitted) returns error? {
        self.cfg = cfg.cloneReadOnly();
        self.mcpClient = check new (cfg.url, {timeout: 60, httpVersion: http:HTTP_1_1});
        check self.mcpClient->initialize({name: "concierge-agent", version: "0.1.0"}, headers = check authHeaders(cfg));
        mcp:ListToolsResult listed = check self.mcpClient->listTools(headers = check authHeaders(cfg));
        isolated function caller = self.callTool;
        ai:ToolConfig[] selected = [];
        string[] names = [];
        foreach mcp:ToolDefinition t in listed.tools {
            if permitted.length() > 0 && permitted.indexOf(t.name) is () {
                continue;
            }
            selected.push({name: t.name, description: t.description ?: "", parameters: check (<map<json>>t.inputSchema).cloneWithType(), caller});
            names.push(t.name);
        }
        self.tools = selected.cloneReadOnly();
        self.toolNames = names.cloneReadOnly();
        log:printInfo("MCP tools ready", url = cfg.url, auth = cfg.auth, tools = names, offered = listed.tools.length());
    }

    public isolated function callTool(mcp:CallToolParams params) returns mcp:CallToolResult|error {
        return self.mcpClient->callTool(params, headers = check authHeaders(self.cfg));
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    isolated function names() returns string[] => self.toolNames;
}

isolated function authHeaders(McpConfig cfg) returns map<string>|error {
    if cfg.auth == "apikey" {
        return {[cfg.apiKeyHeader]: cfg.apiKey};
    }
    if cfg.auth == "oauth" {
        return {"Authorization": "Bearer " + check agentIdToken()};
    }
    return {};
}

// AgentID access token (client_credentials with the agent's own identity), cached until shortly before expiry.
type CachedToken record {|
    string token;
    decimal expiry;
|};

isolated CachedToken tokenCache = {token: "", expiry: 0};

isolated function agentIdToken() returns string|error {
    decimal now = <decimal>time:utcNow()[0];
    lock {
        if tokenCache.token != "" && now < tokenCache.expiry - 30d {
            return tokenCache.token;
        }
    }
    http:Client idp = check new (env("AMP_AGENTID_TOKEN_ENDPOINT"), {httpVersion: http:HTTP_1_1});
    string body = "grant_type=client_credentials";
    string scopes = env("AMP_AGENTID_SCOPES");
    if scopes != "" {
        body += "&scope=" + scopes;
    }
    string basic = (env("AMP_AGENTID_CLIENT_ID") + ":" + env("AMP_AGENTID_CLIENT_SECRET")).toBytes().toBase64();
    http:Request req = new;
    req.setTextPayload(body, "application/x-www-form-urlencoded");
    req.setHeader("Authorization", "Basic " + basic);
    json resp = check idp->post("", req);
    string token = check resp.access_token;
    json|error exp = resp.expires_in;
    lock {
        tokenCache = {token, expiry: now + (exp is int ? <decimal>exp : 300d)};
    }
    log:printInfo("Minted AgentID access token for the MCP proxy");
    return token;
}

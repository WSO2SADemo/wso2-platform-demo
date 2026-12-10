// Minimal MCP (streamable HTTP) client for the githubmcp proxy: an is740 client_credentials token
// (cached), one MCP session (re-initialised when the gateway forgets it), JSON or SSE answers.
import ballerina/http;
import ballerina/time;

final http:Client isClient = check new (isBaseUrl, {
    timeout: 30,
    secureSocket: isUseTruststore ? {cert: {path: truststorePath, password: truststorePassword}} : ()
});
final http:Client mcpClient = check new (githubMcpUrl, {timeout: 90});

type CachedToken record {|
    string token;
    decimal expiry;
|};

isolated CachedToken cached = {token: "", expiry: 0};
isolated string mcpSessionId = "";
isolated int rpcId = 0;
isolated json[] toolCache = [];

isolated function nowSeconds() returns decimal => <decimal>time:utcNow()[0];

isolated function mcpToken() returns string|error {
    decimal now = nowSeconds();
    lock {
        if cached.token != "" && now < cached.expiry {
            return cached.token;
        }
    }
    http:Request req = new;
    req.setTextPayload("grant_type=client_credentials", "application/x-www-form-urlencoded");
    req.setHeader("Authorization", "Basic " + (mcpClientId + ":" + mcpClientSecret).toBytes().toBase64());
    http:Response res = check isClient->post("/oauth2/token", req);
    if res.statusCode != 200 {
        return error(string `is740 token: HTTP ${res.statusCode}`);
    }
    json body = check res.getJsonPayload();
    string token = check body.access_token;
    json expiresIn = check body.expires_in;
    decimal ttl = expiresIn is int ? <decimal>expiresIn : 3600;
    lock {
        cached = {token, expiry: now + ttl - 60};
    }
    return token;
}

isolated function mcpPost(json body, string token, string sessionId) returns http:Response|error {
    map<string> headers = {"Authorization": "Bearer " + token, "Accept": "application/json, text/event-stream"};
    if sessionId != "" {
        headers["Mcp-Session-Id"] = sessionId;
    }
    return mcpClient->post("", body, headers);
}

// The JSON-RPC result of an answer that is either plain JSON or SSE ("data: {...}" lines).
isolated function rpcResult(http:Response res) returns json|error {
    string text = check res.getTextPayload();
    if res.statusCode >= 400 {
        return error(string `MCP HTTP ${res.statusCode}: ${text.length() > 300 ? text.substring(0, 300) : text}`);
    }
    string payload = text;
    foreach string line in re `\r?\n`.split(text) {
        if line.startsWith("data: ") {
            payload = line.substring(6);
        }
    }
    json msg = check payload.fromJsonString();
    json|error err = msg.'error;
    if err is map<json> {
        return error(string `MCP error: ${err.toJsonString()}`);
    }
    return msg.result;
}

isolated function initSession(string token) returns string|error {
    json init = {
        jsonrpc: "2.0",
        id: 0,
        method: "initialize",
        params: {protocolVersion: "2025-06-18", capabilities: {}, clientInfo: {name: "retail_issue_agent", version: "0.1.0"}}
    };
    http:Response res = check mcpPost(init, token, "");
    _ = check rpcResult(res);
    string|http:HeaderNotFoundError sid = res.getHeader("Mcp-Session-Id");
    string sessionId = sid is string ? sid : "";
    _ = check mcpPost({jsonrpc: "2.0", method: "notifications/initialized"}, token, sessionId);
    lock {
        mcpSessionId = sessionId;
    }
    return sessionId;
}

isolated function mcpRequest(string method, json params) returns json|error {
    string token = check mcpToken();
    string sessionId;
    lock {
        sessionId = mcpSessionId;
    }
    if sessionId == "" {
        sessionId = check initSession(token);
    }
    int id;
    lock {
        rpcId += 1;
        id = rpcId;
    }
    json body = {jsonrpc: "2.0", id, method, params};
    http:Response res = check mcpPost(body, token, sessionId);
    if res.statusCode == 404 || res.statusCode == 401 {  // session or token no longer known: start over once
        lock {
            cached = {token: "", expiry: 0};
        }
        token = check mcpToken();
        sessionId = check initSession(token);
        res = check mcpPost(body, token, sessionId);
    }
    return rpcResult(res);
}

// The tools the gateway lists for this client: only the approved ones (mcp-acl-list).
isolated function listTools() returns json[]|error {
    lock {
        if toolCache.length() > 0 {
            return toolCache.clone();
        }
    }
    json result = check mcpRequest("tools/list", {});
    json[] tools = check (check result.tools).ensureType();
    lock {
        toolCache = tools.clone();
    }
    return tools;
}

// Calls one GitHub tool through the gateway; the tool's text output (GitHub JSON as a string).
isolated function callTool(string name, map<json> arguments) returns string|error {
    json result = check mcpRequest("tools/call", {name, arguments});
    json[] content = check (check result.content).ensureType();
    string out = "";
    foreach json part in content {
        json|error text = part.text;
        if text is string {
            out += text;
        }
    }
    json|error isError = result.isError;
    if isError == true {
        return error(out == "" ? string `${name} failed` : out);
    }
    return out;
}

isolated function toolJson(string name, map<json> arguments) returns json|error {
    string text = check callTool(name, arguments);
    return text.fromJsonString();
}

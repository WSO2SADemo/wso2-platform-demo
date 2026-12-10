// retail_issue_agent — the employee portal's "Issue management" page (2026-12-11).
//
// Shows, in the portal's own agent, the same governance the Claude Code demo shows:
//   - GitHub only through the AI Gateway's githubmcp MCP proxy (PAT on the gateway, mcp-auth, mcp-acl-list:
//     17 approved read-only tools; list_branches is NOT one of them, so "list the branches" has no tool)
//   - Claude only through the AI Gateway's generic Claude Code proxy (/retail/claudecodeproxy): its prompt
//     decorator politely declines requests unrelated to web development
// REST for the page: issues and commits of ramindu90/ai-governance-demo (read via the same MCP tools).
// Published on both gateways: RetailIssueAPI (classic, Dev Portal) and PlatformRetailIssueAPI (API Portal).
// No Agent Manager tracing and no ICP registration (by choice).
import ballerina/http;
import ballerina/log;
import ballerina/uuid;

type ChatRequest record {|
    string message;
    string sessionId?;
|};

type ChatResponse record {|
    string message;
    string session_id;
|};

listener http:Listener issueListener = new (9090);

isolated function failure(error e) returns http:InternalServerError {
    log:printError("request failed", e);
    return {body: {message: e.message()}};
}

service /retail_issues on issueListener {

    resource function get health() returns json => {status: "UP", repository: string `${repoOwner}/${repoName}`};

    // state: OPEN (default) or CLOSED
    resource function get issues(string state = "OPEN") returns json|http:InternalServerError {
        string s = state.toUpperAscii() == "CLOSED" ? "CLOSED" : "OPEN";
        json|error r = toolJson("list_issues", {owner: repoOwner, repo: repoName, state: s, perPage: 30});
        return r is error ? failure(r) : r;
    }

    resource function get issues/[int number]() returns json|http:InternalServerError {
        json|error r = toolJson("issue_read", {method: "get", owner: repoOwner, repo: repoName, issue_number: number});
        return r is error ? failure(r) : r;
    }

    resource function get commits() returns json|http:InternalServerError {
        json|error r = toolJson("list_commits", {owner: repoOwner, repo: repoName, perPage: 10});
        return r is error ? failure(r) : r;
    }

    // The is740 token this agent currently sends to the githubmcp proxy (client_credentials of github.mcpClient),
    // shown in the portal's token panel so it can be pasted into the API Portal's MCP playground. Demo only.
    resource function get agent_token() returns json|http:InternalServerError {
        string|error token = mcpToken();
        if token is error {
            return failure(token);
        }
        return {access_token: token, token_type: "Bearer", mcp_url: publicGithubMcpUrl};
    }

    resource function post chat(ChatRequest req) returns ChatResponse|http:InternalServerError {
        string sessionId = req.sessionId ?: uuid:createType4AsString();
        string|error answer = chat(sessionId, req.message);
        if answer is error {
            log:printWarn("chat failed", 'error = answer);
            return {message: answer.message(), session_id: sessionId};
        }
        return {message: answer, session_id: sessionId};
    }
}

// The issue-management chat agent: Claude (through the gateway's Claude Code proxy) with the GitHub
// tools the gateway lists (through the githubmcp proxy). A plain tool-use loop over the Anthropic
// Messages API, so the request has the shape the Claude Code proxy's regex guardrail checks
// ($.messages[0].content[0].text = "Primary working directory: ...claude-code-demo").
import ballerina/http;
import ballerina/log;

final http:Client llmClient = check new (claudeProxyUrl, {timeout: 120});

const int MAX_TURNS = 8;
const int MAX_TOOL_OUTPUT = 6000;

isolated map<json[]> sessions = {};

isolated function systemPrompt() returns string =>
    string `You are the issue management assistant of the Nordvik Studio web team. The team's code lives in the
GitHub repository ${repoOwner}/${repoName}. You reach GitHub only through the tools you are given (they come
from the company's AI gateway, which decides which GitHub tools exist). Use them for issues, commits, pull
requests and files of that repository. If a request needs a GitHub tool you don't have, say plainly that you
don't have a tool for it through the gateway; never claim to have run git or gh, and never invent data.
Keep answers short; use bullet lists for issues and commits.`;

isolated function anthropicTools() returns json[]|error {
    json[] out = [];
    foreach json t in check listTools() {
        json|error description = t.description;
        out.push({
            name: check t.name,
            description: description is string ? description : "",
            input_schema: check t.inputSchema
        });
    }
    return out;
}

isolated function textOf(json[] content) returns string {
    string out = "";
    foreach json block in content {
        json|error kind = block.'type;
        json|error text = block.text;
        if kind == "text" && text is string {
            out += (out == "" ? "" : "\n") + text;
        }
    }
    return out;
}

isolated function chat(string sessionId, string message) returns string|error {
    json[] history = [];
    lock {
        json[]? previous = sessions[sessionId];
        if previous is json[] {
            history = previous.clone();
        }
    }
    json[] userContent = [{"type": "text", "text": message}];
    if history.length() == 0 {
        // first message of the conversation carries the Claude Code environment line the guardrail expects
        userContent = [{"type": "text", "text": string `Primary working directory: ${workingDirectory}`}, ...userContent];
    }
    history.push({role: "user", content: userContent});
    json[] tools = check anthropicTools();

    foreach int turn in 0 ..< MAX_TURNS {
        json body = {model: claudeModel, max_tokens: 1024, system: systemPrompt(), tools, messages: history};
        http:Response res = check llmClient->post("/v1/messages", body,
            {"X-API-Key": claudeProxyKey, "anthropic-version": "2023-06-01"});
        string raw = check res.getTextPayload();
        if res.statusCode != 200 {
            log:printWarn("Claude Code proxy refused the call", status = res.statusCode, body = raw);
            return error(string `The AI gateway refused the request (HTTP ${res.statusCode}).`);
        }
        json resp = check raw.fromJsonString();
        json[] content = check (check resp.content).ensureType();
        history.push({role: "assistant", content});
        json|error stop = resp.stop_reason;
        if stop != "tool_use" {
            lock {
                sessions[sessionId] = history.clone();
            }
            string answer = textOf(content);
            return answer == "" ? "No answer." : answer;
        }
        json[] results = [];
        foreach json block in content {
            json|error kind = block.'type;
            if kind != "tool_use" {
                continue;
            }
            string id = check block.id;
            string name = check block.name;
            map<json> input = check (check block.input).ensureType();
            string|error output = callTool(name, input);
            log:printInfo("tool call", tool = name, ok = output is string);
            string text = output is string ? output : output.message();
            if text.length() > MAX_TOOL_OUTPUT {
                text = text.substring(0, MAX_TOOL_OUTPUT) + "…";
            }
            results.push({"type": "tool_result", "tool_use_id": id, "content": text, "is_error": output is error});
        }
        history.push({role: "user", content: results});
    }
    return error("The agent needed too many steps for this request.");
}

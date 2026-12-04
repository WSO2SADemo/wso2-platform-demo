import ballerina/lang.regexp;

// Turns an agent-run failure into a short message the chat can show, instead of a bare HTTP 500.
// The model call goes through the AI Gateway LLM proxy, so its errors arrive as HTTP status codes and
// provider bodies somewhere in the error chain (message, detail or a cause): e.g. OpenAI's
// 429 insufficient_quota when the credits ran out (2026-11-24), a guardrail's 4xx, a timeout.
// The same file is in every pack's customer and internal agent.

# Short, user-facing reason for a failed agent run. The full error is logged by the caller.
#
# + err - the error returned by agent.run()
# + return - the message to show in the chat
isolated function friendlyAgentError(error err) returns string {
    string all = errorText(err).toLowerAscii();
    if matches(all, "insufficient_quota|quota|credit|429|rate.?limit|too many requests") {
        return "The AI service is not available right now (usage quota or rate limit reached). Please try again later.";
    }
    if matches(all, "guardrail|intervened|content.?policy|422|blocked") {
        return "Your message was blocked by a content policy. Please rephrase it and try again.";
    }
    if matches(all, "timed? ?out|timeout|connection refused|connection reset|unavailable|502|503|504") {
        return "The AI service didn't respond in time. Please try again in a moment.";
    }
    if matches(all, "401|403|unauthori[sz]ed|forbidden|invalid.?api.?key") {
        return "The AI service rejected the request (authorisation). Please tell the administrator.";
    }
    if matches(all, "max(imum)?.?iteration") {
        return "That request needed too many steps. Please ask for one thing at a time.";
    }
    return "Sorry, I couldn't complete that request this time. Please try again.";
}

isolated function matches(string text, string pattern) returns boolean {
    regexp:RegExp|error re = regexp:fromString(pattern);
    return re is regexp:RegExp && re.find(text) is regexp:Span;
}

// message + detail + causes, so a status code or provider error code deep in the chain is still seen
isolated function errorText(error err) returns string {
    string text = err.message() + " " + err.detail().toString();
    error? cause = err.cause();
    int depth = 0;
    while cause is error && depth < 5 {
        text += " " + cause.message() + " " + cause.detail().toString();
        cause = cause.cause();
        depth += 1;
    }
    return text;
}

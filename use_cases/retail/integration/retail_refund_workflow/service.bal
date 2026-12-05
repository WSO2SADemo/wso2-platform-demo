import ballerina/http;
import ballerina/lang.array;
import ballerina/jwt;
import ballerina/log;
import ballerina/time;
import ballerina/uuid;
import ballerina/workflow;

// Customer-facing return-refunds API — exposed through the Platform Gateway (jwt-auth), which has
// already validated the customer's access token. jwt-auth (v1.3) removes `Authorization` and
// forwards the token as `x-forwarded-authorization` (full "Bearer ..." value) — read that first,
// then `Authorization` (direct in-cluster calls). The caller is resolved from that token:
// a `username`/`email` claim if present, otherwise is740 userinfo (cached per subject).

final http:Client userinfoClient = check new (userinfoUrl, {
    secureSocket: {cert: {path: truststorePath, password: truststorePassword}}
});
isolated map<string> usernameBySub = {};

listener http:Listener refundsListener = new (9090);

service /retail_refunds on refundsListener {

    function init() returns error? {
        check initSchema();
        log:printInfo("retail_refund_workflow: refunds store ready");
    }

    resource function get health() returns json => {"status": "UP", "service": "retail_refund_workflow"};

    # Submits a return refund to the standard (rules-based) workflow.
    resource function post refunds/standard(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload NewRefund refund)
            returns http:Created|http:BadRequest|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        string? invalid = validateNewRefund(refund);
        if invalid is string {
            return <http:BadRequest>{body: {message: invalid}};
        }
        string refundId = newRefundId();
        check insertRefund(refundId, username, "STANDARD", refund);
        RefundRequest input = {
            refundId, username, orderId: refund.orderId, sku: refund.sku, refundType: refund.refundType, amount: refund.amount,
            reason: refund.reason, autoApproveLimit, reviewTimeoutHours, documentsTimeoutMinutes, payoutTimeoutMinutes
        };
        // Workflow id = refund id, so data events and ICP entries line up with the portal's refund
        _ = check workflow:runWithId(processRefund, refundId, input);
        log:printInfo("refund workflow started", refundId = refundId, username = username);
        return <http:Created>{body: {refundId, status: SUBMITTED}};
    }

    # Lists the caller's return refunds (newest first).
    resource function get refunds(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser) returns RefundSummary[]|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        return listRefunds(username);
    }

    # One refund with its timeline and uploaded documents.
    resource function get refunds/[string refundId](@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser)
            returns RefundDetail|http:NotFound|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        RefundDetail? detail = check getRefund(refundId, username);
        return detail ?: <http:NotFound>{body: {message: "No such refund"}};
    }

    # Uploads the photo or packing slip the Returns Agent (or the AI agent) asked for — delivered to the waiting workflow.
    resource function post refunds/[string refundId]/documents(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload DocumentUpload upload)
            returns http:Accepted|http:NotFound|http:Conflict|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        RefundDetail? detail = check getRefund(refundId, username);
        if detail is () {
            return <http:NotFound>{body: {message: "No such refund"}};
        }
        // Standard flow: only while the workflow waits for documents. Agent flow: any open status — the model
        // may be waiting for a document without having said so (it once waited silently after "we will
        // proceed"), and the customer must always be able to unblock it.
        boolean closed = detail.status == PAID || detail.status == REJECTED || detail.status == EXPIRED;
        if (detail.flow != "AI" && detail.status != NEEDS_DOCUMENTS) || (detail.flow == "AI" && closed) {
            return <http:Conflict>{body: {message: string `Refund is ${detail.status}, not waiting for documents`}};
        }
        DocumentSubmission doc = {fileName: upload.fileName, contentType: upload.contentType,
                                  note: upload.note, content: upload.content};
        if detail.flow == "AI" {
            // Agent flow: store the file here and hand the agent a readable summary (it can't read base64)
            check insertDocument(refundId, doc);
            check sendToAgent(refundId, username, detail, "awaitSupportingDocument", documentSummary(doc, detail.orderId, detail.amount));
            return <http:Accepted>{body: {refundId, message: "Document sent to the refunds agent"}};
        }
        check workflow:sendData(processRefund, refundId, "documents", doc);
        return <http:Accepted>{body: {refundId, message: "Documents sent to the refund workflow"}};
    }

    # Submits a return refund to the durable AI agent (refundsAgent).
    resource function post refunds/ai(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload NewRefund refund)
            returns http:Created|http:BadRequest|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        string? invalid = validateNewRefund(refund);
        if invalid is string {
            return <http:BadRequest>{body: {message: invalid}};
        }
        string refundId = newRefundId();
        check insertRefund(refundId, username, "AI", refund);
        // The limit comparison is done here, not by the model (in the insurance pack gpt-4o-mini once escalated
        // a 300 USD claim "for exceeding" a 1000 USD limit) — the agent gets the answer as a fact.
        boolean withinAutoApproveLimit = refund.amount <= autoApproveLimit;
        // Completeness is also checked in code — left to the model it asked about details already given.
        string[] missingDetails = findMissingDetails(refund.refundType, refund.reason);
        AgentRefundInput input = {refundId, username, orderId: refund.orderId, sku: refund.sku, refundType: refund.refundType,
                                  amount: refund.amount, reason: refund.reason, autoApproveLimit, withinAutoApproveLimit,
                                  missingDetails, documentNeeded: documentFor(refund.refundType)};
        string query = agentQuery(string `New ${refund.refundType} return refund ${refundId} from ${username}`, refund.orderId,
                refund.sku, refund.amount, refund.reason, withinAutoApproveLimit, missingDetails);
        // Agent instance id = refund id, like the standard flow
        _ = check refundsAgent.runWithId(refundId, query, input);
        log:printInfo("refunds agent started", refundId = refundId, username = username);
        return <http:Created>{body: {refundId, status: SUBMITTED}};
    }

    # Sends one chat message to the refund's agent (its answer arrives via notifyCustomer).
    resource function post refunds/[string refundId]/messages(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload ChatMessage chat)
            returns http:Accepted|http:NotFound|http:Conflict|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        RefundDetail? detail = check getRefund(refundId, username);
        if detail is () {
            return <http:NotFound>{body: {message: "No such refund"}};
        }
        if detail.flow != "AI" {
            return <http:Conflict>{body: {message: "Chat is only available for agent-handled refunds"}};
        }
        if detail.status == PAID || detail.status == REJECTED || detail.status == EXPIRED {
            return <http:Conflict>{body: {message: string `This refund is closed (${detail.status}) — the agent is no longer listening.`}};
        }
        check insertMessage(refundId, "customer", chat.message);
        // Fire-and-forget: the agent answers through notifyCustomer (a status/message in the refund's
        // timeline), which the portal shows in the conversation. Reading the turn's reply back with
        // getDataResult/waitForDataResult does not work in ballerina/workflow 1.0.1 — it always fails
        // with "Failed to read the event result ... runId=''" even after the update completed (2026-10-19).
        check sendToAgent(refundId, username, detail, "chat", chat.message);
        return <http:Accepted>{body: {refundId, message: "Message delivered to the agent — its answer will appear in the conversation."}};
    }
}

// The return reasons (refundType).
final string[] & readonly REFUND_TYPES = ["DAMAGED", "WRONG_ITEM", "NOT_AS_DESCRIBED", "CHANGED_MIND"];

function validateNewRefund(NewRefund r) returns string? {
    if r.orderId.trim() == "" || r.sku.trim() == "" || r.amount <= 0d {
        return "orderId, sku and a positive amount are required";
    }
    if REFUND_TYPES.indexOf(r.refundType) is () {
        return "refundType must be one of " + string:'join(", ", ...REFUND_TYPES);
    }
    return ();
}

function newRefundId() returns string {
    string day = time:utcToString(time:utcNow()).substring(0, 10);
    return "RFD-" + day.substring(0, 4) + day.substring(5, 7) + day.substring(8, 10) + "-"
        + uuid:createType4AsString().substring(0, 8).toUpperAscii();
}

// The facts the agent is told up front (amounts in EUR, limit decided in code).
function agentQuery(string opening, string orderId, string sku, decimal amount, string reason,
        boolean withinAutoApproveLimit, string[] missingDetails) returns string {
    return string `${opening} for item ${sku} on order ${orderId}, €${amount}: ${reason}. `
        + (withinAutoApproveLimit ? string `The amount is WITHIN the automatic refund limit of €${autoApproveLimit}.`
                                  : string `The amount EXCEEDS the automatic refund limit of €${autoApproveLimit}.`)
        + (missingDetails.length() == 0 ? " Nothing is missing from the request."
                                        : string ` MISSING from the request: ${string:'join(", ", ...missingDetails)}.`);
}

function resolveUser(string? authorization, string? demoUser) returns string|http:Unauthorized {
    if allowDemoUserHeader && demoUser is string && demoUser != "" {
        return demoUser;
    }
    if authorization is () || !authorization.toLowerAscii().startsWith("bearer ") {
        return <http:Unauthorized>{body: {message: "Bearer token required"}};
    }
    string token = authorization.substring(7).trim();
    [jwt:Header, jwt:Payload]|jwt:Error decoded = jwt:decode(token);
    if decoded is jwt:Error {
        return <http:Unauthorized>{body: {message: "Malformed token"}};
    }
    jwt:Payload payload = decoded[1];
    foreach string claimName in ["username", "email"] {
        anydata v = payload[claimName];
        if v is string && v != "" {
            return v;
        }
    }
    string sub = payload.sub ?: "";
    lock {
        string? cached = usernameBySub[sub];
        if cached is string {
            return cached;
        }
    }
    json|error info = userinfoClient->get("", {"Authorization": "Bearer " + token});
    if info is error {
        log:printError("userinfo lookup failed", info);
        return <http:Unauthorized>{body: {message: "Could not resolve user"}};
    }
    json|error name = info.username;
    json|error email = info.email;
    string? resolved = name is string ? name : email is string ? email : ();
    if resolved is () {
        return <http:Unauthorized>{body: {message: "Token has no username"}};
    }
    lock {
        usernameBySub[sub] = resolved;
    }
    return resolved;
}

// Very small completeness check for the agent flow: a DAMAGED or NOT_AS_DESCRIBED return should say what is
// wrong — a reason of fewer than four words ("damaged", "not as shown") makes the agent ask once.
final string:RegExp WORDS = re `\s+`;

function findMissingDetails(string refundType, string reason) returns string[] {
    if (refundType == "DAMAGED" || refundType == "NOT_AS_DESCRIBED")
            && WORDS.split(reason.trim()).filter(w => w != "").length() < 4 {
        return ["what is wrong"];
    }
    return [];
}

// What the agent sees of an uploaded document: name, note and (for text files) the content.
function documentSummary(DocumentSubmission d, string orderId, decimal requestedAmount) returns string {
    string body = "(binary file — content not readable as text)";
    if d.contentType.startsWith("text/") || d.fileName.toLowerAscii().endsWith(".txt") {
        byte[]|error raw = array:fromBase64(d.content);
        if raw is byte[] {
            string|error text = string:fromBytes(raw);
            if text is string {
                body = text.length() > 3000 ? text.substring(0, 3000) + "\n…(truncated)" : text;
            }
        }
    }
    boolean isText = !body.startsWith("(binary file");
    return string `Document uploaded by the customer.
File: ${d.fileName} (${d.contentType})
Customer note: ${d.note == "" ? "(none)" : d.note}
${isText ? orderCheck(body, orderId) : "ORDER CHECK (computed by the system): not applicable (image)."}
${isText ? amountCheck(body, requestedAmount) : "AMOUNT CHECK (computed by the system): not applicable (image)."}
Content:
${body}`;
}

// Delivers a chat message or document to the refund's agent run. Safety net: if the model ended its run
// early (it once called endConversation right after asking a question) while the refund is NOT finished,
// start a new run under the same refund id (Temporal allows a new run once the previous one has closed)
// carrying everything known so far — the customer never sees a dead conversation.
function sendToAgent(string refundId, string username, RefundDetail detail, string eventName, string payload) returns error? {
    string|error sent = refundsAgent.sendData(refundId, eventName, payload);
    if sent is string {
        return;
    }
    if !sent.message().includes("already completed") {
        return sent;
    }
    log:printWarn("agent run had ended early — resuming the refund in a new run", refundId = refundId, event = eventName);
    string[] customerSaid = from RefundMessage m in detail.messages where m.role == "customer" select m.text;
    if eventName == "chat" && (customerSaid.length() == 0 || customerSaid[customerSaid.length() - 1] != payload) {
        customerSaid.push(payload);
    }
    string fullReason = detail.reason
        + (customerSaid.length() > 0 ? " — customer added: " + string:'join("; ", ...customerSaid) : "");
    boolean withinAutoApproveLimit = detail.amount <= autoApproveLimit;
    string[] missingDetails = findMissingDetails(detail.refundType, fullReason);
    AgentRefundInput input = {refundId, username, orderId: detail.orderId, sku: detail.sku, refundType: detail.refundType,
        amount: detail.amount, reason: fullReason, autoApproveLimit, withinAutoApproveLimit, missingDetails,
        documentNeeded: documentFor(detail.refundType)};
    string query = string `CONTINUING refund ${refundId} (your previous run ended before the refund was finished). `
        + "Start again from STAGE 1 and go through every stage in order. "
        + agentQuery(string `Return refund ${detail.refundType}`, detail.orderId, detail.sku, detail.amount, fullReason,
                withinAutoApproveLimit, missingDetails)
        + (eventName == "awaitSupportingDocument"
            ? " The customer has ALREADY uploaded this document — use it for stage 4 instead of asking again:\n" + payload
            : "");
    check updateStatus(refundId, "ASSESSING", "Resuming your refund with the refunds agent.", "system");
    _ = check refundsAgent.runWithId(refundId, query, input);
}

// Money amounts next to a currency marker: "€42.05", "EUR 42,05", "42.05 €", "42.05 EUR".
// A decimal comma (common in European documents) is read as a decimal point when it is followed by exactly 2 digits.
final string:RegExp MONEY = re `(€|EUR) ?[0-9][0-9.,]*|[0-9][0-9.,]* ?(€|EUR)`;
final string:RegExp NUMBER = re `[0-9][0-9.,]*[0-9]|[0-9]`;
final string:RegExp COMMA = re `,`;
final string:RegExp DOT = re `\.`;
final string:RegExp DECIMAL_COMMA = re `,[0-9]{2}$`;

// "42,05" / "1.250,00" (European) -> "42.05" / "1250.00"; "1,250.00" -> "1250.00"; trailing "." or "," dropped.
function normaliseAmount(string raw) returns string {
    string n = raw;
    while n.endsWith(".") || n.endsWith(",") {
        n = n.substring(0, n.length() - 1);
    }
    if DECIMAL_COMMA.find(n) !is () {
        int i = <int>n.lastIndexOf(",");
        return DOT.replaceAll(n.substring(0, i), "") + "." + n.substring(i + 1);
    }
    return COMMA.replaceAll(n, "");
}

// Every euro amount in a text ("€2,000", "EUR 8000", "300 €").
function moneyAmounts(string text) returns decimal[] {
    decimal[] found = [];
    foreach var span in MONEY.findAll(text) {
        var num = NUMBER.find(span.substring());
        if num is () {
            continue;
        }
        decimal|error v = decimal:fromString(normaliseAmount(num.substring()));
        if v is decimal {
            found.push(v);
        }
    }
    return found;
}

// The comparisons are done in code (in the insurance pack gpt-4o-mini read "$4,500.00" as not matching 4500.0)
// and given to the agent as facts it is told to trust. A packing slip shows the order number and the item's price.
function orderCheck(string text, string orderId) returns string {
    string digits = orderId.startsWith("NV-") ? orderId.substring(3) : orderId;
    if text.includes(orderId) || text.includes("NV" + digits) || text.includes("#" + digits) {
        return string `ORDER CHECK (computed by the system): the document mentions order ${orderId} — MATCHES.`;
    }
    return string `ORDER CHECK (computed by the system): order ${orderId} is NOT mentioned in the document.`;
}

function amountCheck(string text, decimal requestedAmount) returns string {
    decimal[] found = moneyAmounts(text);
    string requested = requestedAmount.toString();
    if found.length() == 0 {
        return string `AMOUNT CHECK (computed by the system): no euro amount found in the document (requested ${requested}).`;
    }
    if found.some(v => v == requestedAmount) {
        return string `AMOUNT CHECK (computed by the system): the document shows ${requested} — MATCHES the requested refund.`;
    }
    string shown = string:'join(", ", ...found.map(v => v.toString()));
    return string `AMOUNT CHECK (computed by the system): the document shows ${shown} — does NOT match the requested ${requested}.`;
}

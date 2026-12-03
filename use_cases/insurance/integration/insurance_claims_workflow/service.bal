import ballerina/http;
import ballerina/lang.array;
import ballerina/jwt;
import ballerina/log;
import ballerina/time;
import ballerina/uuid;
import ballerina/workflow;

// Customer-facing claims API — exposed through the Platform Gateway (jwt-auth), which has
// already validated the customer's access token. jwt-auth (v1.3) removes `Authorization` and
// forwards the token as `x-forwarded-authorization` (full "Bearer ..." value) — read that first,
// then `Authorization` (direct in-cluster calls). The caller is resolved from that token:
// a `username`/`email` claim if present, otherwise is740 userinfo (cached per subject).

final http:Client userinfoClient = check new (userinfoUrl, {
    secureSocket: {cert: {path: truststorePath, password: truststorePassword}}
});
isolated map<string> usernameBySub = {};

listener http:Listener claimsListener = new (9090);

service /insurance_claims on claimsListener {

    function init() returns error? {
        check initSchema();
        log:printInfo("insurance_claims_workflow: claims store ready");
    }

    resource function get health() returns json => {"status": "UP", "service": "insurance_claims_workflow"};

    # Submits a claim to the standard (rules-based) workflow.
    resource function post claims/standard(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload NewClaim claim)
            returns http:Created|http:BadRequest|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        if claim.amount <= 0d || claim.claimType.trim() == "" {
            return <http:BadRequest>{body: {message: "claimType and a positive amount are required"}};
        }
        string claimId = newClaimId();
        check insertClaim(claimId, username, "STANDARD", claim);
        ClaimRequest input = {
            claimId, username, claimType: claim.claimType, amount: claim.amount,
            description: claim.description, autoApproveLimit, adjusterTimeoutHours,
            documentsTimeoutMinutes, payoutTimeoutMinutes
        };
        // Workflow id = claim id, so data events and ICP entries line up with the portal's claim
        _ = check workflow:runWithId(processClaim, claimId, input);
        log:printInfo("claim workflow started", claimId = claimId, username = username);
        return <http:Created>{body: {claimId, status: SUBMITTED}};
    }

    # Lists the caller's claims (newest first).
    resource function get claims(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser) returns ClaimSummary[]|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        return listClaims(username);
    }

    # One claim with its timeline and uploaded documents.
    resource function get claims/[string claimId](@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser)
            returns ClaimDetail|http:NotFound|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        ClaimDetail? detail = check getClaim(claimId, username);
        return detail ?: <http:NotFound>{body: {message: "No such claim"}};
    }

    # Uploads the documents the adjuster asked for — delivered to the waiting workflow.
    resource function post claims/[string claimId]/documents(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload DocumentUpload upload)
            returns http:Accepted|http:NotFound|http:Conflict|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        ClaimDetail? detail = check getClaim(claimId, username);
        if detail is () {
            return <http:NotFound>{body: {message: "No such claim"}};
        }
        // Standard flow: only while the workflow waits for documents. Agent flow: any open status — the model
        // may be waiting for a document without having said so (it once waited silently after "we will
        // proceed"), and the customer must always be able to unblock it.
        boolean closed = detail.status == PAID || detail.status == REJECTED || detail.status == EXPIRED;
        if (detail.flow != "AI" && detail.status != NEEDS_DOCUMENTS) || (detail.flow == "AI" && closed) {
            return <http:Conflict>{body: {message: string `Claim is ${detail.status}, not waiting for documents`}};
        }
        DocumentSubmission doc = {fileName: upload.fileName, contentType: upload.contentType,
                                  note: upload.note, content: upload.content};
        if detail.flow == "AI" {
            // Agent flow: store the file here and hand the agent a readable summary (it can't read base64)
            check insertDocument(claimId, doc);
            check sendToAgent(claimId, username, detail, "awaitSupportingDocument", documentSummary(doc, detail.amount));
            return <http:Accepted>{body: {claimId, message: "Document sent to the claims agent"}};
        }
        check workflow:sendData(processClaim, claimId, "documents", doc);
        return <http:Accepted>{body: {claimId, message: "Documents sent to the claim workflow"}};
    }

    # Submits a claim to the durable AI agent (claimsAgent).
    resource function post claims/ai(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload NewClaim claim)
            returns http:Created|http:BadRequest|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        if claim.amount <= 0d || claim.claimType.trim() == "" {
            return <http:BadRequest>{body: {message: "claimType and a positive amount are required"}};
        }
        string claimId = newClaimId();
        check insertClaim(claimId, username, "AI", claim);
        // The limit comparison is done here, not by the model (gpt-4o-mini once escalated a 300 USD
        // claim "for exceeding" a 1000 USD limit) — the agent gets the answer as a fact.
        boolean withinAutoApproveLimit = claim.amount <= autoApproveLimit;
        // Completeness is also checked in code — left to the model it either asked about details the
        // customer had given, or accepted "doctor visit" as complete.
        string[] missingDetails = findMissingDetails(claim.description);
        AgentClaimInput input = {claimId, username, claimType: claim.claimType, amount: claim.amount,
                                 description: claim.description, autoApproveLimit, withinAutoApproveLimit, missingDetails};
        string query = string `New ${claim.claimType} claim ${claimId} from ${username} for ${claim.amount} USD: ${claim.description}. `
            + (withinAutoApproveLimit ? string `The amount is WITHIN the auto-approve limit of ${autoApproveLimit} USD.`
                                      : string `The amount EXCEEDS the auto-approve limit of ${autoApproveLimit} USD.`)
            + (missingDetails.length() == 0 ? " The description names the provider and the date."
                                            : string ` MISSING from the description: ${string:'join(", ", ...missingDetails)}.`);
        // Agent instance id = claim id, like the standard flow
        _ = check claimsAgent.runWithId(claimId, query, input);
        log:printInfo("claims agent started", claimId = claimId, username = username);
        return <http:Created>{body: {claimId, status: SUBMITTED}};
    }

    # Sends one chat message to the claim's agent (its answer arrives via notifyCustomer).
    resource function post claims/[string claimId]/messages(@http:Header {name: "Authorization"} string? authorization,
            @http:Header {name: "x-forwarded-authorization"} string? fwdAuthorization,
            @http:Header {name: "x-demo-user"} string? demoUser, @http:Payload ChatMessage chat)
            returns http:Accepted|http:NotFound|http:Conflict|http:Unauthorized|error {
        string|http:Unauthorized username = resolveUser(fwdAuthorization ?: authorization, demoUser);
        if username is http:Unauthorized {
            return username;
        }
        ClaimDetail? detail = check getClaim(claimId, username);
        if detail is () {
            return <http:NotFound>{body: {message: "No such claim"}};
        }
        if detail.flow != "AI" {
            return <http:Conflict>{body: {message: "Chat is only available for agent-handled claims"}};
        }
        if detail.status == PAID || detail.status == REJECTED || detail.status == EXPIRED {
            return <http:Conflict>{body: {message: string `This claim is closed (${detail.status}) — the agent is no longer listening.`}};
        }
        check insertMessage(claimId, "customer", chat.message);
        // Fire-and-forget: the agent answers through notifyCustomer (a status/message in the claim's
        // timeline), which the portal shows in the conversation. Reading the turn's reply back with
        // getDataResult/waitForDataResult does not work in ballerina/workflow 1.0.1 — it always fails
        // with "Failed to read the event result ... runId=''" even after the update completed (2026-10-19).
        check sendToAgent(claimId, username, detail, "chat", chat.message);
        return <http:Accepted>{body: {claimId, message: "Message delivered to the agent — its answer will appear in the conversation."}};
    }
}

function newClaimId() returns string {
    string day = time:utcToString(time:utcNow()).substring(0, 10);
    return "CLM-" + day.substring(0, 4) + day.substring(5, 7) + day.substring(8, 10) + "-"
        + uuid:createType4AsString().substring(0, 8).toUpperAscii();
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

// Very small completeness check for the agent flow: is a provider and a date mentioned?
// Word-based on purpose (substring matching would see "oct" in "doctor").
final string[] & readonly PROVIDER_WORDS = ["clinic", "hospital", "pharmacy", "laboratory", "laboratories", "lab",
    "labs", "centre", "center", "medical", "dental", "surgery", "practice", "physio", "physiotherapy", "dispensary"];
final string[] & readonly DATE_WORDS = ["jan", "january", "feb", "february", "mar", "march", "apr", "april", "may",
    "jun", "june", "jul", "july", "aug", "august", "sep", "sept", "september", "oct", "october", "nov", "november",
    "dec", "december", "yesterday", "today", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"];
final string:RegExp NAMED_DOCTOR = re `(Dr\.?|Doctor) [A-Z]`;
final string:RegExp NUMERIC_DATE = re `[0-9]{1,2}[/.-][0-9]{1,2}|[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{1,2}(st|nd|rd|th)`;
final string:RegExp NON_WORD = re `[^a-z0-9]+`;

function findMissingDetails(string description) returns string[] {
    string[] words = NON_WORD.split(description.toLowerAscii());
    string[] missing = [];
    boolean hasProvider = NAMED_DOCTOR.find(description) !is () || words.some(w => PROVIDER_WORDS.indexOf(w) !is ());
    if !hasProvider {
        missing.push("provider");
    }
    boolean hasDate = NUMERIC_DATE.find(description) !is () || words.some(w => DATE_WORDS.indexOf(w) !is ());
    if !hasDate {
        missing.push("date");
    }
    return missing;
}

// What the agent sees of an uploaded document: name, note and (for text files) the content.
function documentSummary(DocumentSubmission d, decimal claimedAmount) returns string {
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
    return string `Supporting document uploaded by the customer.
File: ${d.fileName} (${d.contentType})
Customer note: ${d.note == "" ? "(none)" : d.note}
${amountCheck(body, claimedAmount)}
Content:
${body}`;
}

// Delivers a chat message or document to the claim's agent run. Safety net: if the model ended its run
// early (it once called endConversation right after asking a question) while the claim is NOT finished,
// start a new run under the same claim id (Temporal allows a new run once the previous one has closed)
// carrying everything known so far — the customer never sees a dead conversation.
function sendToAgent(string claimId, string username, ClaimDetail detail, string eventName, string payload) returns error? {
    string|error sent = claimsAgent.sendData(claimId, eventName, payload);
    if sent is string {
        return;
    }
    if !sent.message().includes("already completed") {
        return sent;
    }
    log:printWarn("agent run had ended early — resuming the claim in a new run", claimId = claimId, event = eventName);
    string[] customerSaid = from ClaimMessage m in detail.messages where m.role == "customer" select m.text;
    if eventName == "chat" && (customerSaid.length() == 0 || customerSaid[customerSaid.length() - 1] != payload) {
        customerSaid.push(payload);
    }
    string fullDescription = detail.description
        + (customerSaid.length() > 0 ? " — customer added: " + string:'join("; ", ...customerSaid) : "");
    boolean withinAutoApproveLimit = detail.amount <= autoApproveLimit;
    AgentClaimInput input = {claimId, username, claimType: detail.claimType, amount: detail.amount,
        description: fullDescription, autoApproveLimit, withinAutoApproveLimit,
        missingDetails: findMissingDetails(fullDescription)};
    string query = string `CONTINUING claim ${claimId} (your previous run ended before the claim was finished). `
        + "Start again from STAGE 1 and go through every stage in order. "
        + string `Claim: ${detail.claimType} for ${detail.amount} USD: ${fullDescription}. `
        + (withinAutoApproveLimit ? string `The amount is WITHIN the auto-approve limit of ${autoApproveLimit} USD.`
                                  : string `The amount EXCEEDS the auto-approve limit of ${autoApproveLimit} USD.`)
        + (eventName == "awaitSupportingDocument"
            ? " The customer has ALREADY uploaded this supporting document — use it for stage 3 instead of asking again:\n" + payload
            : "");
    check updateStatus(claimId, "ASSESSING", "Resuming your claim with the claims agent.", "system");
    _ = check claimsAgent.runWithId(claimId, query, input);
}

// Money amounts next to a currency marker: "$4,500.00", "USD 240.00", "Rs. 1500", "4500 USD".
final string:RegExp MONEY = re `(\$|USD|LKR|Rs\.?) ?[0-9][0-9,]*(\.[0-9]+)?|[0-9][0-9,]*(\.[0-9]+)? ?(USD|LKR)`;
final string:RegExp NUMBER = re `[0-9][0-9,]*(\.[0-9]+)?`;
final string:RegExp COMMA = re `,`;

// The amount comparison is done in code (gpt-4o-mini read "$4,500.00" as not matching 4500.0) and given
// to the agent as a fact it is told to trust.
function amountCheck(string text, decimal claimedAmount) returns string {
    decimal[] found = [];
    foreach var span in MONEY.findAll(text) {
        var num = NUMBER.find(span.substring());
        if num is () {
            continue;
        }
        decimal|error v = decimal:fromString(COMMA.replaceAll(num.substring(), ""));
        if v is decimal {
            found.push(v);
        }
    }
    string claimed = claimedAmount.toString();
    if found.length() == 0 {
        return string `AMOUNT CHECK (computed by the system): no amount found in the document (claimed ${claimed}).`;
    }
    if found.some(v => v == claimedAmount) {
        return string `AMOUNT CHECK (computed by the system): the document shows ${claimed} — MATCHES the claimed amount.`;
    }
    string shown = string:'join(", ", ...found.map(v => v.toString()));
    return string `AMOUNT CHECK (computed by the system): the document shows ${shown} — does NOT match the claimed ${claimed}.`;
}

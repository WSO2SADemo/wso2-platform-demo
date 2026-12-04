import ballerina/http;
import ballerina/log;
import ballerina/workflow;

// ════════════════════════════════════════════════════════════════════════════
//  Activities — every side effect (backend calls, DB writes) lives here, so the
//  engine records its result and never repeats it when the workflow replays.
// ════════════════════════════════════════════════════════════════════════════

final http:Client backendClient = check new (backendCustomerUrl);

type BackendReturn record {
    string returnId;
    int retailYear;
    string status;
    decimal retailPaidEur;
    decimal resultEur;
};

// A refund can be requested on an assessed (or amended) return, up to the retail paid that year.
final string[] & readonly REFUNDABLE_STATUSES = ["ASSESSED", "AMENDED"];

# Looks up the return in the retail backend and checks the refund fits it.
#
# + username - The retailpayer
# + returnId - The return the refund is for
# + amount - Requested refund (EUR)
# + return - Validation result, or an error if the backend is unreachable (retried)
@workflow:Activity
function validateReturn(string username, string returnId, decimal amount) returns ReturnCheck|error =>
    validateReturnNow(username, returnId, amount);

// Plain function behind validateReturn, also used by the agent's payRefund safeguard.
function validateReturnNow(string username, string returnId, decimal amount) returns ReturnCheck|error {
    http:Response res = check backendClient->post("/retail/customer/returns", {username});
    // The backend's `post returns` resource answers 201 (Ballerina's default for POST) with the return list,
    // or an error object for an unknown retailpayer
    if res.statusCode < 200 || res.statusCode > 299 {
        return {valid: false, returnId, retailYear: 0, retailPaid: 0, refundDue: 0, reason: "No retailpayer record found for " + username};
    }
    json body = check res.getJsonPayload();
    BackendReturn[]|error retailReturns = body.cloneWithType();
    if retailReturns is error {
        return {valid: false, returnId, retailYear: 0, retailPaid: 0, refundDue: 0, reason: "No retailpayer record found for " + username};
    }
    BackendReturn[] matching = retailReturns.filter(r => r.returnId == returnId);
    if matching.length() == 0 {
        return {valid: false, returnId, retailYear: 0, retailPaid: 0, refundDue: 0,
                reason: string `Return ${returnId} is not a return of ${username}`};
    }
    BackendReturn r = matching[0];
    if REFUNDABLE_STATUSES.indexOf(r.status) is () {
        return {valid: false, returnId, retailYear: r.retailYear, retailPaid: r.retailPaidEur, refundDue: r.resultEur,
                reason: string `Return ${returnId} is ${r.status}; a refund needs an ASSESSED or AMENDED return`};
    }
    if amount > r.retailPaidEur {
        return {valid: false, returnId, retailYear: r.retailYear, retailPaid: r.retailPaidEur, refundDue: r.resultEur,
                reason: string `Refund €${amount} exceeds the retail paid for ${r.retailYear}, €${r.retailPaidEur}`};
    }
    return {valid: true, returnId, retailYear: r.retailYear, retailPaid: r.retailPaidEur, refundDue: r.resultEur,
            reason: string `Return ${returnId} (${r.retailYear}, ${r.status}): retail paid €${r.retailPaidEur}, refund due per the return €${r.resultEur}`};
}

# Rules-based assessment: small refunds are approved automatically.
#
# + amount - Requested refund
# + autoApproveLimit - Refunds up to this amount need no human
# + return - Assessment
@workflow:Activity
function assessRefund(decimal amount, decimal autoApproveLimit) returns Assessment {
    if amount <= autoApproveLimit {
        return {autoApproved: true, reason: string `€${amount} is within the automatic refund limit of €${autoApproveLimit}`};
    }
    return {autoApproved: false, reason: string `€${amount} exceeds the automatic refund limit of €${autoApproveLimit} — retail officer review required`};
}

# Records a status change for the portal's refund list and timeline.
#
# + refundId - Refund
# + status - New status
# + message - Human-readable explanation
# + actor - Who/what caused it
# + return - An error if the DB write fails (retried)
@workflow:Activity
function recordStatus(string refundId, string status, string message, string actor) returns error? {
    check updateStatus(refundId, status, message, actor);
    log:printInfo("refund status", refundId = refundId, status = status, actor = actor);
}

# Stores the documents the customer uploaded.
#
# + refundId - Refund
# + document - The uploaded file
# + return - An error if the DB write fails (retried)
@workflow:Activity
function storeDocument(string refundId, DocumentSubmission document) returns error? {
    check insertDocument(refundId, document);
}

# Pays the refund out (mock — returns a payment reference).
#
# + refundId - Refund
# + amount - Amount to pay back
# + return - Payment reference
@workflow:Activity
function processRefundPayment(string refundId, decimal amount) returns string => mockPayout(refundId, amount);

# Mock payment (shared by processRefundPayment and the agent's payRefund — activities can't call each other).
function mockPayout(string refundId, decimal amount) returns string {
    string reference = "PAY-" + refundId.substring(refundId.length() - 8);
    log:printInfo("refund paid (mock)", refundId = refundId, amount = amount, reference = reference);
    return reference;
}

// ════════════════════════════════════════════════════════════════════════════
//  The standard (rules-based) refund workflow
//
//  validate return → assess
//      ├─ ≤ autoApproveLimit (€500) ── approved automatically ─► pay ─► PAID   (no human)
//      └─ above the limit → retail officer review [RetailOfficer]
//            ├─ REJECT ─────────────────────────────────────────────► REJECTED
//            ├─ NEED_DOCUMENTS → customer uploads (data event `documents`,
//            │      timeout → EXPIRED) → document review
//            │      [RetailOfficer]: APPROVE_REFUND / REJECT_REFUND
//            └─ APPROVE
//        → release refund [RevenueFinance, timeout → EXPIRED] → pay → PAID
// ════════════════════════════════════════════════════════════════════════════

final workflow:AutoRetry & readonly AUTO_RETRY = {maxRetries: 5, retryDelay: 2, retryBackoff: 2};

# Standard retail refund: rules-based, with retail officer review and finance human tasks in ICP above the limit.
#
# + ctx - Workflow context
# + refund - The submitted refund request
# + events - `documents`: files the customer uploads when the reviewer asks for them
# + return - Final outcome
@workflow:Workflow
function processRefund(workflow:Context ctx, RefundRequest refund,
        record {| future<DocumentSubmission> documents; |} events) returns RefundOutcome|error {
    string id = refund.refundId;

    // 1. Return
    ReturnCheck ret = check ctx->callActivity(validateReturn,
            {"username": refund.username, "returnId": refund.returnId, "amount": refund.amount}, retryPolicy = AUTO_RETRY);
    if !ret.valid {
        return finish(ctx, id, REJECTED, ret.reason, "system");
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": RETURN_VALIDATED,
            "message": ret.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);

    map<json> taskInput = {
        refundId: id, retailpayer: refund.username, returnId: refund.returnId, retailYear: ret.retailYear, retailPaid: ret.retailPaid,
        refundDuePerReturn: ret.refundDue, refundType: refund.refundType, amount: refund.amount, reason: refund.reason
    };

    // 2. Assessment — within the limit the refund is approved and paid with no human involved
    Assessment assessment = check ctx->callActivity(assessRefund,
            {"amount": refund.amount, "autoApproveLimit": refund.autoApproveLimit});
    if assessment.autoApproved {
        () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": AWAITING_PAYOUT,
                "message": "Approved automatically: " + assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
        string autoRef = check ctx->callActivity(processRefundPayment, {"refundId": id, "amount": refund.amount},
                retryPolicy = AUTO_RETRY);
        return finish(ctx, id, PAID, string `Refunded €${refund.amount} automatically (reference ${autoRef})`, "system");
    }

    // 3. Retail officer review (ICP task inbox)
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": PENDING_REVIEW,
            "message": assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
    ReviewDecision|workflow:HumanTaskError review = ctx->awaitHumanTask("ReviewRefund", taskInput,
            userRoles = reviewerRole,
            title = string `Review refund ${id} — €${refund.amount} on return ${refund.returnId}`,
            description = string `${refund.username} (${refund.refundType}): ${refund.reason}. Approve, reject, or ask the retailpayer for documents (e.g. receipts).`,
            timeout = {hours: refund.reviewTimeoutHours});
    if review is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, review, "retail officer review");
    }
    string reviewerNote = review.comment ?: "";
    if review.action == REJECT {
        return finish(ctx, id, REJECTED, "Rejected by retail officer review. " + reviewerNote, "RetailOfficer");
    }
    if review.action == NEED_DOCUMENTS {
        // 4. Customer uploads documents (data event), then a second review
        () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": NEEDS_DOCUMENTS,
                "message": "Retail officer review requested documents: " + reviewerNote, "actor": "RetailOfficer"},
                retryPolicy = AUTO_RETRY);
        [DocumentSubmission]|error uploaded = ctx->await([events.documents],
                timeout = {minutes: refund.documentsTimeoutMinutes});
        if uploaded is error {
            return finish(ctx, id, EXPIRED,
                    string `No documents received within ${refund.documentsTimeoutMinutes} minutes`, "system");
        }
        DocumentSubmission doc = uploaded[0];
        () _ = check ctx->callActivity(storeDocument, {"refundId": id, "document": doc}, retryPolicy = AUTO_RETRY);
        () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": PENDING_DOCUMENT_REVIEW,
                "message": "Documents received: " + doc.fileName, "actor": refund.username}, retryPolicy = AUTO_RETRY);
        map<json> docTaskInput = taskInput.clone();
        docTaskInput["reviewerRequest"] = reviewerNote;
        docTaskInput["documentName"] = doc.fileName;
        docTaskInput["documentType"] = doc.contentType;
        docTaskInput["customerNote"] = doc.note;
        docTaskInput["documentContent"] = doc.content;
        DocumentReviewDecision|workflow:HumanTaskError docReview = ctx->awaitHumanTask("ReviewRefundDocuments",
                docTaskInput, userRoles = reviewerRole,
                title = string `Review documents for refund ${id}`,
                description = string `${refund.username} uploaded ${doc.fileName}. Approve or reject the refund.`,
                timeout = {hours: refund.reviewTimeoutHours});
        if docReview is workflow:HumanTaskError {
            return finishOnTaskError(ctx, id, docReview, "document review");
        }
        if docReview.action == REJECT_REFUND {
            return finish(ctx, id, REJECTED, "Rejected after document review. " + (docReview.comment ?: ""),
                    "RetailOfficer");
        }
        reviewerNote = docReview.comment ?: reviewerNote;
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": AWAITING_PAYOUT,
            "message": "Approved by retail officer review. " + reviewerNote, "actor": "RetailOfficer"}, retryPolicy = AUTO_RETRY);

    // 5. Revenue finance releases the refund — or nobody does and it expires
    PayoutDecision|workflow:HumanTaskError payout = ctx->awaitHumanTask("ReleaseRefund", taskInput,
            userRoles = financeRole,
            title = string `Release refund €${refund.amount} for ${id}`,
            description = string `Approved by retail officer review. Release within ${refund.payoutTimeoutMinutes} minutes or the refund expires.`,
            timeout = {minutes: refund.payoutTimeoutMinutes});
    if payout is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, payout, "refund release");
    }
    if !payout.release {
        return finish(ctx, id, REJECTED, "Refund declined by revenue finance. " + (payout.comment ?: ""), "RevenueFinance");
    }
    string reference = check ctx->callActivity(processRefundPayment, {"refundId": id, "amount": refund.amount},
            retryPolicy = AUTO_RETRY);
    return finish(ctx, id, PAID, string `Refunded €${refund.amount} (reference ${reference})`, "RevenueFinance");
}

function finish(workflow:Context ctx, string refundId, RefundStatus status, string message, string actor)
        returns RefundOutcome|error {
    () _ = check ctx->callActivity(recordStatus, {"refundId": refundId, "status": status, "message": message,
            "actor": actor}, retryPolicy = AUTO_RETRY);
    return {refundId, status, message};
}

function finishOnTaskError(workflow:Context ctx, string refundId, workflow:HumanTaskError e, string step)
        returns RefundOutcome|error {
    if e is workflow:HumanTaskTimeoutError {
        return finish(ctx, refundId, EXPIRED, string `No ${step} within ${e.detail().timedOutAfter}`, "system");
    }
    if e is workflow:HumanTaskRejectedError {
        return finish(ctx, refundId, REJECTED, string `${step} task rejected: ${e.detail().reason}`,
                e.detail().rejectedBy ?: "reviewer");
    }
    return finish(ctx, refundId, REJECTED, string `${step} failed: ${e.message()}`, "system");
}

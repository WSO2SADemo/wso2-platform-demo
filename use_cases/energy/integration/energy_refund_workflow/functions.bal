import ballerina/http;
import ballerina/log;
import ballerina/workflow;

// ════════════════════════════════════════════════════════════════════════════
//  Activities — every side effect (backend calls, DB writes) lives here, so the
//  engine records its result and never repeats it when the workflow replays.
// ════════════════════════════════════════════════════════════════════════════

final http:Client backendClient = check new (backendCustomerUrl);

type BackendBill record {
    string billId;
    decimal amountEur;
    boolean estimated;
    string status;
};

# Looks up the bill in the energy backend and checks the refund fits it.
#
# + username - The customer
# + billId - The bill the refund is for
# + amount - Requested refund (EUR)
# + return - Validation result, or an error if the backend is unreachable (retried)
@workflow:Activity
function validateBill(string username, string billId, decimal amount) returns BillCheck|error =>
    validateBillNow(username, billId, amount);

// Plain function behind validateBill, also used by the agent's payRefund safeguard.
function validateBillNow(string username, string billId, decimal amount) returns BillCheck|error {
    http:Response res = check backendClient->post("/energy/customer/bills", {username});
    // The backend's `post bills` resource answers 201 (Ballerina's default for POST) with the bill list,
    // or an error object for an unknown customer
    if res.statusCode < 200 || res.statusCode > 299 {
        return {valid: false, billId, billAmount: 0, estimated: false, reason: "No account found for " + username};
    }
    json body = check res.getJsonPayload();
    BackendBill[]|error bills = body.cloneWithType();
    if bills is error {
        return {valid: false, billId, billAmount: 0, estimated: false, reason: "No account found for " + username};
    }
    BackendBill[] matching = bills.filter(b => b.billId == billId);
    if matching.length() == 0 {
        return {valid: false, billId, billAmount: 0, estimated: false,
                reason: string `Bill ${billId} is not a bill of ${username}`};
    }
    BackendBill b = matching[0];
    if amount > b.amountEur {
        return {valid: false, billId, billAmount: b.amountEur, estimated: b.estimated,
                reason: string `Refund €${amount} exceeds the bill amount €${b.amountEur}`};
    }
    return {valid: true, billId, billAmount: b.amountEur, estimated: b.estimated,
            reason: string `Bill ${billId} €${b.amountEur}${b.estimated ? " (estimated reading)" : ""}, status ${b.status}`};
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
    return {autoApproved: false, reason: string `€${amount} exceeds the automatic refund limit of €${autoApproveLimit} — billing review required`};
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
//  validate bill → assess
//      ├─ ≤ autoApproveLimit (€50) ── approved automatically ─► pay ─► PAID   (no human)
//      └─ above the limit → billing review [BillingReviewer]
//            ├─ REJECT ─────────────────────────────────────────────► REJECTED
//            ├─ NEED_DOCUMENTS → customer uploads (data event `documents`,
//            │      timeout → EXPIRED) → document review
//            │      [BillingReviewer]: APPROVE_REFUND / REJECT_REFUND
//            └─ APPROVE
//        → release refund [BillingFinance, timeout → EXPIRED] → pay → PAID
// ════════════════════════════════════════════════════════════════════════════

final workflow:AutoRetry & readonly AUTO_RETRY = {maxRetries: 5, retryDelay: 2, retryBackoff: 2};

# Standard bill refund: rules-based, with billing review and finance human tasks in ICP above the limit.
#
# + ctx - Workflow context
# + refund - The submitted refund request
# + events - `documents`: files the customer uploads when the reviewer asks for them
# + return - Final outcome
@workflow:Workflow
function processRefund(workflow:Context ctx, RefundRequest refund,
        record {| future<DocumentSubmission> documents; |} events) returns RefundOutcome|error {
    string id = refund.refundId;

    // 1. Bill
    BillCheck bill = check ctx->callActivity(validateBill,
            {"username": refund.username, "billId": refund.billId, "amount": refund.amount}, retryPolicy = AUTO_RETRY);
    if !bill.valid {
        return finish(ctx, id, REJECTED, bill.reason, "system");
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": BILL_VALIDATED,
            "message": bill.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);

    map<json> taskInput = {
        refundId: id, customer: refund.username, billId: refund.billId, billAmount: bill.billAmount,
        estimatedReading: bill.estimated, refundType: refund.refundType, amount: refund.amount, reason: refund.reason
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

    // 3. Billing review (ICP task inbox)
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": PENDING_REVIEW,
            "message": assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
    ReviewDecision|workflow:HumanTaskError review = ctx->awaitHumanTask("ReviewRefund", taskInput,
            userRoles = reviewerRole,
            title = string `Review refund ${id} — €${refund.amount} on bill ${refund.billId}`,
            description = string `${refund.username} (${refund.refundType}): ${refund.reason}. Approve, reject, or ask the customer for documents (e.g. a meter photo).`,
            timeout = {hours: refund.reviewTimeoutHours});
    if review is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, review, "billing review");
    }
    string reviewerNote = review.comment ?: "";
    if review.action == REJECT {
        return finish(ctx, id, REJECTED, "Rejected by billing review. " + reviewerNote, "BillingReviewer");
    }
    if review.action == NEED_DOCUMENTS {
        // 4. Customer uploads documents (data event), then a second review
        () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": NEEDS_DOCUMENTS,
                "message": "Billing review requested documents: " + reviewerNote, "actor": "BillingReviewer"},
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
                    "BillingReviewer");
        }
        reviewerNote = docReview.comment ?: reviewerNote;
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": AWAITING_PAYOUT,
            "message": "Approved by billing review. " + reviewerNote, "actor": "BillingReviewer"}, retryPolicy = AUTO_RETRY);

    // 5. Billing finance releases the refund — or nobody does and it expires
    PayoutDecision|workflow:HumanTaskError payout = ctx->awaitHumanTask("ReleaseRefund", taskInput,
            userRoles = financeRole,
            title = string `Release refund €${refund.amount} for ${id}`,
            description = string `Approved by billing review. Release within ${refund.payoutTimeoutMinutes} minutes or the refund expires.`,
            timeout = {minutes: refund.payoutTimeoutMinutes});
    if payout is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, payout, "refund release");
    }
    if !payout.release {
        return finish(ctx, id, REJECTED, "Refund declined by billing finance. " + (payout.comment ?: ""), "BillingFinance");
    }
    string reference = check ctx->callActivity(processRefundPayment, {"refundId": id, "amount": refund.amount},
            retryPolicy = AUTO_RETRY);
    return finish(ctx, id, PAID, string `Refunded €${refund.amount} (reference ${reference})`, "BillingFinance");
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

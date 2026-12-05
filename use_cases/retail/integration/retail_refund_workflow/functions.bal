import ballerina/http;
import ballerina/log;
import ballerina/workflow;

// ════════════════════════════════════════════════════════════════════════════
//  Activities — every side effect (backend calls, DB writes) lives here, so the
//  engine records its result and never repeats it when the workflow replays.
// ════════════════════════════════════════════════════════════════════════════

final http:Client backendClient = check new (backendCustomerUrl);

type BackendItem record {
    string sku;
    string name;
    decimal priceEur;
    string returnStatus;
};

type BackendOrder record {
    string orderId;
    string channel;
    BackendItem[] items;
};

# Checks the receipt in the retail backend: the order is the customer's own, the item is on it, it has not
# been returned already, and the amount is at most the price paid. No date windows (a short demo).
#
# + refundId - This refund (another open or paid refund of the same item counts as "already returned")
# + username - The customer
# + orderId - The order number = the receipt
# + sku - The item on that order
# + amount - Requested refund (EUR)
# + return - Validation result, or an error if the backend is unreachable (retried)
@workflow:Activity
function validateReceipt(string refundId, string username, string orderId, string sku, decimal amount)
        returns ReceiptCheck|error => validateReceiptNow(refundId, username, orderId, sku, amount);

// Plain function behind validateReceipt, also used by the agent's payment safeguards.
function validateReceiptNow(string refundId, string username, string orderId, string sku, decimal amount)
        returns ReceiptCheck|error {
    function (boolean, string, string, decimal, string) returns ReceiptCheck result =
        (valid, itemName, channel, pricePaid, reason) => {valid, orderId, sku, itemName, channel, pricePaid, reason};
    http:Response res = check backendClient->post("/retail/customer/orders", {username});
    // The backend's `post orders` answers 201 (Ballerina's default for POST) with the order list, or an error
    // object for an unknown customer
    if res.statusCode < 200 || res.statusCode > 299 {
        return result(false, "", "", 0, "No Nordvik Studio member found for " + username);
    }
    json body = check res.getJsonPayload();
    BackendOrder[]|error orders = body.cloneWithType();
    if orders is error {
        return result(false, "", "", 0, "No Nordvik Studio member found for " + username);
    }
    BackendOrder[] matching = orders.filter(o => o.orderId == orderId);
    if matching.length() == 0 {
        return result(false, "", "", 0, string `Order ${orderId} is not an order of ${username} — not a valid receipt`);
    }
    BackendOrder o = matching[0];
    BackendItem[] items = o.items.filter(i => i.sku == sku);
    if items.length() == 0 {
        return result(false, "", o.channel, 0, string `Item ${sku} is not on order ${orderId}`);
    }
    BackendItem item = items[0];
    if item.returnStatus != "NONE" {
        return result(false, item.name, o.channel, item.priceEur,
                string `${item.name} on order ${orderId} has already been returned (${item.returnStatus})`);
    }
    string other = check otherRefundOfItem(username, orderId, sku, refundId);
    if other != "" {
        return result(false, item.name, o.channel, item.priceEur,
                string `${item.name} on order ${orderId} already has refund ${other}`);
    }
    if amount > item.priceEur {
        return result(false, item.name, o.channel, item.priceEur,
                string `Refund €${amount} is more than the €${item.priceEur} paid for ${item.name}`);
    }
    return result(true, item.name, o.channel, item.priceEur,
            string `Receipt ${orderId} (${o.channel == "ONLINE" ? "online" : "store"} order): ${item.name}, paid €${item.priceEur}`);
}

// The document a refund above the limit needs, per return reason ("" = none).
function documentFor(string refundType) returns string {
    match refundType {
        "DAMAGED" => {
            return "a photo of the damage";
        }
        "WRONG_ITEM" => {
            return "the packing slip";
        }
        "NOT_AS_DESCRIBED" => {
            return "a photo of the item";
        }
    }
    return "";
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
    return {autoApproved: false, reason: string `€${amount} exceeds the automatic refund limit of €${autoApproveLimit} — Returns Agent review required`};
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
//  The standard (rules-based) return-refund workflow
//
//  validate receipt → assess
//      ├─ ≤ autoApproveLimit (€100) ── approved automatically ─► pay ─► PAID   (no human)
//      └─ above the limit → Returns Agent review [ReturnsAgent]
//            ├─ REJECT ─────────────────────────────────────────────► REJECTED
//            ├─ NEED_DOCUMENTS → customer uploads (data event `documents`,
//            │      timeout → EXPIRED) → document review
//            │      [ReturnsAgent]: APPROVE_REFUND / REJECT_REFUND
//            └─ APPROVE
//        → release refund [StoreFinance, timeout → EXPIRED] → pay → PAID
// ════════════════════════════════════════════════════════════════════════════

final workflow:AutoRetry & readonly AUTO_RETRY = {maxRetries: 5, retryDelay: 2, retryBackoff: 2};

# Standard return refund: rules-based, with Returns Agent review and Store Finance human tasks in ICP above the limit.
#
# + ctx - Workflow context
# + refund - The submitted refund request
# + events - `documents`: files the customer uploads when the reviewer asks for them
# + return - Final outcome
@workflow:Workflow
function processRefund(workflow:Context ctx, RefundRequest refund,
        record {| future<DocumentSubmission> documents; |} events) returns RefundOutcome|error {
    string id = refund.refundId;

    // 1. Receipt
    ReceiptCheck receipt = check ctx->callActivity(validateReceipt, {"refundId": id, "username": refund.username,
            "orderId": refund.orderId, "sku": refund.sku, "amount": refund.amount}, retryPolicy = AUTO_RETRY);
    if !receipt.valid {
        return finish(ctx, id, REJECTED, receipt.reason, "system");
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": RECEIPT_VALIDATED,
            "message": receipt.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);

    string documentNeeded = documentFor(refund.refundType);
    map<json> taskInput = {
        refundId: id, customer: refund.username, orderId: refund.orderId, sku: refund.sku, item: receipt.itemName,
        channel: receipt.channel, pricePaid: receipt.pricePaid, returnReason: refund.refundType, amount: refund.amount,
        description: refund.reason, documentToAskFor: documentNeeded == "" ? "none (change of mind)" : documentNeeded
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

    // 3. Returns Agent review (ICP task inbox)
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": PENDING_REVIEW,
            "message": assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
    ReviewDecision|workflow:HumanTaskError review = ctx->awaitHumanTask("ReviewRefund", taskInput,
            userRoles = reviewerRole,
            title = string `Review return refund ${id} — €${refund.amount} for ${receipt.itemName} (${refund.orderId})`,
            description = string `${refund.username} (${refund.refundType}): ${refund.reason}. Approve, reject, or ask the customer for ${documentNeeded == "" ? "a document" : documentNeeded}.`,
            timeout = {hours: refund.reviewTimeoutHours});
    if review is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, review, "Returns Agent review");
    }
    string reviewerNote = review.comment ?: "";
    if review.action == REJECT {
        return finish(ctx, id, REJECTED, "Rejected by the Returns Agent. " + reviewerNote, "ReturnsAgent");
    }
    if review.action == NEED_DOCUMENTS {
        // 4. Customer uploads documents (data event), then a second review
        () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": NEEDS_DOCUMENTS,
                "message": "The Returns Agent asked for a document: " + reviewerNote, "actor": "ReturnsAgent"},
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
                    "ReturnsAgent");
        }
        reviewerNote = docReview.comment ?: reviewerNote;
    }
    () _ = check ctx->callActivity(recordStatus, {"refundId": id, "status": AWAITING_PAYOUT,
            "message": "Approved by the Returns Agent. " + reviewerNote, "actor": "ReturnsAgent"}, retryPolicy = AUTO_RETRY);

    // 5. Store Finance releases the refund — or nobody does and it expires
    PayoutDecision|workflow:HumanTaskError payout = ctx->awaitHumanTask("ReleaseRefund", taskInput,
            userRoles = financeRole,
            title = string `Release refund €${refund.amount} for ${id}`,
            description = string `${receipt.itemName} (${refund.orderId}), approved by the Returns Agent. Release within ${refund.payoutTimeoutMinutes} minutes or the refund expires.`,
            timeout = {minutes: refund.payoutTimeoutMinutes});
    if payout is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, payout, "refund release");
    }
    if !payout.release {
        return finish(ctx, id, REJECTED, "Refund declined by Store Finance. " + (payout.comment ?: ""), "StoreFinance");
    }
    string reference = check ctx->callActivity(processRefundPayment, {"refundId": id, "amount": refund.amount},
            retryPolicy = AUTO_RETRY);
    return finish(ctx, id, PAID, string `Refunded €${refund.amount} (reference ${reference})`, "StoreFinance");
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

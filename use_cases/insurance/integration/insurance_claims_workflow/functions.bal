import ballerina/http;
import ballerina/log;
import ballerina/workflow;

// ════════════════════════════════════════════════════════════════════════════
//  Activities — every side effect (backend calls, DB writes) lives here, so the
//  engine records its result and never repeats it when the workflow replays.
// ════════════════════════════════════════════════════════════════════════════

final http:Client backendClient = check new (backendCustomerUrl);

type BackendPolicy record {
    string policyNumber;
    decimal coverageAmount;
    string status;
};

# Looks up the customer's policy in the insurance backend and checks it can cover the claim.
#
# + username - Policy holder
# + amount - Claimed amount
# + return - Validation result, or an error if the backend is unreachable (retried)
@workflow:Activity
function validatePolicy(string username, decimal amount) returns PolicyCheck|error => validatePolicyNow(username, amount);

// Plain function behind validatePolicy, also used by the agent's payClaim safeguard.
function validatePolicyNow(string username, decimal amount) returns PolicyCheck|error {
    http:Response res = check backendClient->post("/insurance/customer/policy", {username});
    // The backend's `post policy` resource answers 201 (Ballerina's default for POST)
    if res.statusCode < 200 || res.statusCode > 299 {
        return {valid: false, policyNumber: "", coverageAmount: 0, reason: "No policy found for " + username};
    }
    json body = check res.getJsonPayload();
    BackendPolicy|error p = body.cloneWithType();
    if p is error {
        return {valid: false, policyNumber: "", coverageAmount: 0, reason: "No policy found for " + username};
    }
    if p.status != "ACTIVE" {
        return {valid: false, policyNumber: p.policyNumber, coverageAmount: p.coverageAmount,
                reason: string `Policy ${p.policyNumber} is ${p.status}`};
    }
    if amount > p.coverageAmount {
        return {valid: false, policyNumber: p.policyNumber, coverageAmount: p.coverageAmount,
                reason: string `Claimed ${amount} exceeds coverage ${p.coverageAmount}`};
    }
    return {valid: true, policyNumber: p.policyNumber, coverageAmount: p.coverageAmount,
            reason: string `Policy ${p.policyNumber} active, coverage ${p.coverageAmount}`};
}

# Rules-based assessment: small claims are approved automatically.
#
# + amount - Claimed amount
# + autoApproveLimit - Claims up to this amount skip the adjuster
# + return - Assessment
@workflow:Activity
function assessClaim(decimal amount, decimal autoApproveLimit) returns Assessment {
    if amount <= autoApproveLimit {
        return {autoApproved: true, reason: string `Amount ${amount} is within the auto-approve limit ${autoApproveLimit}`};
    }
    return {autoApproved: false, reason: string `Amount ${amount} exceeds ${autoApproveLimit} — adjuster review required`};
}

# Records a status change for the portal's claim list and timeline.
#
# + claimId - Claim
# + status - New status
# + message - Human-readable explanation
# + actor - Who/what caused it
# + policyNumber - Set once the policy is known
# + return - An error if the DB write fails (retried)
@workflow:Activity
function recordStatus(string claimId, string status, string message, string actor,
        string? policyNumber = ()) returns error? {
    check updateStatus(claimId, status, message, actor, policyNumber);
    log:printInfo("claim status", claimId = claimId, status = status, actor = actor);
}

# Stores the documents the customer uploaded.
#
# + claimId - Claim
# + document - The uploaded file
# + return - An error if the DB write fails (retried)
@workflow:Activity
function storeDocument(string claimId, DocumentSubmission document) returns error? {
    check insertDocument(claimId, document);
}

# Pays the claim out (mock — returns a payment reference).
#
# + claimId - Claim
# + amount - Amount to pay
# + return - Payment reference
@workflow:Activity
function processPayout(string claimId, decimal amount) returns string => mockPayout(claimId, amount);

# Mock payment (shared by processPayout and the agent's payClaim — activities can't call each other).
function mockPayout(string claimId, decimal amount) returns string {
    string reference = "PAY-" + claimId.substring(claimId.length() - 8);
    log:printInfo("payout processed (mock)", claimId = claimId, amount = amount, reference = reference);
    return reference;
}

// ════════════════════════════════════════════════════════════════════════════
//  The standard (rules-based) claim workflow
//
//  validate policy → assess (≤ limit: auto) → adjuster review [ClaimsAdjuster]
//      ├─ REJECT ───────────────────────────────────────────────► REJECTED
//      ├─ NEED_DOCUMENTS → customer uploads (data event `documents`,
//      │      timeout → EXPIRED) → adjuster document review
//      │      [ClaimsAdjuster]: APPROVE_CLAIM / REJECT_CLAIM
//      └─ APPROVE
//  → release payout [ClaimsFinance, timeout → EXPIRED] → processPayout → PAID
// ════════════════════════════════════════════════════════════════════════════

final workflow:AutoRetry & readonly AUTO_RETRY = {maxRetries: 5, retryDelay: 2, retryBackoff: 2};

# Standard insurance claim: rules-based, with adjuster and finance human tasks in ICP.
#
# + ctx - Workflow context
# + claim - The submitted claim
# + events - `documents`: files the customer uploads when the adjuster asks for them
# + return - Final outcome
@workflow:Workflow
function processClaim(workflow:Context ctx, ClaimRequest claim,
        record {| future<DocumentSubmission> documents; |} events) returns ClaimOutcome|error {
    string id = claim.claimId;

    // 1. Policy
    PolicyCheck policy = check ctx->callActivity(validatePolicy,
            {"username": claim.username, "amount": claim.amount}, retryPolicy = AUTO_RETRY);
    if !policy.valid {
        return finish(ctx, id, REJECTED, policy.reason, "system");
    }
    () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": POLICY_VALIDATED,
            "message": policy.reason, "actor": "system", "policyNumber": policy.policyNumber}, retryPolicy = AUTO_RETRY);

    map<json> taskInput = {
        claimId: id, customer: claim.username, policyNumber: policy.policyNumber,
        claimType: claim.claimType, amount: claim.amount, description: claim.description
    };

    // 2. Assessment
    Assessment assessment = check ctx->callActivity(assessClaim,
            {"amount": claim.amount, "autoApproveLimit": claim.autoApproveLimit});
    if assessment.autoApproved {
        () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": AWAITING_PAYOUT,
                "message": "Auto-approved: " + assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
    } else {
        // 3. Adjuster review (ICP task inbox)
        () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": PENDING_REVIEW,
                "message": assessment.reason, "actor": "system"}, retryPolicy = AUTO_RETRY);
        AdjusterDecision|workflow:HumanTaskError review = ctx->awaitHumanTask("ReviewClaim", taskInput,
                userRoles = adjusterRole,
                title = string `Review claim ${id} — ${claim.claimType} ${claim.amount}`,
                description = string `${claim.username}: ${claim.description}. Approve, reject, or ask the customer for documents.`,
                timeout = {hours: claim.adjusterTimeoutHours});
        if review is workflow:HumanTaskError {
            return finishOnTaskError(ctx, id, review, "adjuster review");
        }
        string adjusterNote = review.comment ?: "";
        if review.action == REJECT {
            return finish(ctx, id, REJECTED, "Rejected by adjuster. " + adjusterNote, "ClaimsAdjuster");
        }
        if review.action == NEED_DOCUMENTS {
            // 4. Customer uploads documents (data event), then a second adjuster review
            () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": NEEDS_DOCUMENTS,
                    "message": "Adjuster requested documents: " + adjusterNote, "actor": "ClaimsAdjuster"},
                    retryPolicy = AUTO_RETRY);
            [DocumentSubmission]|error uploaded = ctx->await([events.documents],
                    timeout = {minutes: claim.documentsTimeoutMinutes});
            if uploaded is error {
                return finish(ctx, id, EXPIRED,
                        string `No documents received within ${claim.documentsTimeoutMinutes} minutes`, "system");
            }
            DocumentSubmission doc = uploaded[0];
            () _ = check ctx->callActivity(storeDocument, {"claimId": id, "document": doc}, retryPolicy = AUTO_RETRY);
            () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": PENDING_DOCUMENT_REVIEW,
                    "message": "Documents received: " + doc.fileName, "actor": claim.username}, retryPolicy = AUTO_RETRY);
            map<json> docTaskInput = taskInput.clone();
            docTaskInput["adjusterRequest"] = adjusterNote;
            docTaskInput["documentName"] = doc.fileName;
            docTaskInput["documentType"] = doc.contentType;
            docTaskInput["customerNote"] = doc.note;
            docTaskInput["documentContent"] = doc.content;
            DocumentReviewDecision|workflow:HumanTaskError docReview = ctx->awaitHumanTask("ReviewClaimDocuments",
                    docTaskInput, userRoles = adjusterRole,
                    title = string `Review documents for claim ${id}`,
                    description = string `${claim.username} uploaded ${doc.fileName}. Approve or reject the claim.`,
                    timeout = {hours: claim.adjusterTimeoutHours});
            if docReview is workflow:HumanTaskError {
                return finishOnTaskError(ctx, id, docReview, "document review");
            }
            if docReview.action == REJECT_CLAIM {
                return finish(ctx, id, REJECTED, "Rejected after document review. " + (docReview.comment ?: ""),
                        "ClaimsAdjuster");
            }
            adjusterNote = docReview.comment ?: adjusterNote;
        }
        () _ = check ctx->callActivity(recordStatus, {"claimId": id, "status": AWAITING_PAYOUT,
                "message": "Approved by adjuster. " + adjusterNote, "actor": "ClaimsAdjuster"}, retryPolicy = AUTO_RETRY);
    }

    // 5. Finance releases the payout — or nobody does and the claim expires
    map<json> payoutTaskInput = taskInput.clone();
    payoutTaskInput["approval"] = assessment.autoApproved ? "auto-approved" : "approved by adjuster";
    PayoutDecision|workflow:HumanTaskError payout = ctx->awaitHumanTask("ReleasePayout", payoutTaskInput,
            userRoles = financeRole,
            title = string `Release payout ${claim.amount} for claim ${id}`,
            description = string `Release within ${claim.payoutTimeoutMinutes} minutes or the claim expires.`,
            timeout = {minutes: claim.payoutTimeoutMinutes});
    if payout is workflow:HumanTaskError {
        return finishOnTaskError(ctx, id, payout, "payout release");
    }
    if !payout.release {
        return finish(ctx, id, REJECTED, "Payout declined by finance. " + (payout.comment ?: ""), "ClaimsFinance");
    }
    string reference = check ctx->callActivity(processPayout, {"claimId": id, "amount": claim.amount},
            retryPolicy = AUTO_RETRY);
    return finish(ctx, id, PAID, string `Paid ${claim.amount} (reference ${reference})`, "ClaimsFinance");
}

function finish(workflow:Context ctx, string claimId, ClaimStatus status, string message, string actor)
        returns ClaimOutcome|error {
    () _ = check ctx->callActivity(recordStatus, {"claimId": claimId, "status": status, "message": message,
            "actor": actor}, retryPolicy = AUTO_RETRY);
    return {claimId, status, message};
}

function finishOnTaskError(workflow:Context ctx, string claimId, workflow:HumanTaskError e, string step)
        returns ClaimOutcome|error {
    if e is workflow:HumanTaskTimeoutError {
        return finish(ctx, claimId, EXPIRED, string `No ${step} within ${e.detail().timedOutAfter}`, "system");
    }
    if e is workflow:HumanTaskRejectedError {
        return finish(ctx, claimId, REJECTED, string `${step} task rejected: ${e.detail().reason}`,
                e.detail().rejectedBy ?: "reviewer");
    }
    return finish(ctx, claimId, REJECTED, string `${step} failed: ${e.message()}`, "system");
}

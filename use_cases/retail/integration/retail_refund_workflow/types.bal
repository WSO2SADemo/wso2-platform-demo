// ─── Workflow input / output ──────────────────────────────────────────────────

# Input of the standard refund workflow. The rules are copied in at start, so a running
# refund keeps the rules it was submitted under even if the config-map changes later.
public type RefundRequest record {|
    string refundId;
    string username;
    string returnId;
    string refundType;
    decimal amount;
    string reason;
    decimal autoApproveLimit;
    int reviewTimeoutHours;
    int documentsTimeoutMinutes;
    int payoutTimeoutMinutes;
|};

public type RefundOutcome record {|
    string refundId;
    RefundStatus status;
    string message;
|};

public enum RefundStatus {
    SUBMITTED,
    RETURN_VALIDATED,
    PENDING_REVIEW,
    NEEDS_DOCUMENTS,
    DOCUMENTS_SUBMITTED,
    PENDING_DOCUMENT_REVIEW,
    AWAITING_PAYOUT,
    PAID,
    REJECTED,
    EXPIRED
}

// ─── Activity results ─────────────────────────────────────────────────────────

public type ReturnCheck record {|
    boolean valid;
    string returnId;
    int retailYear;
    decimal retailPaid;
    # What the return itself says is owed back (retailPaid − retailDue), after any amendment
    decimal refundDue;
    string reason;
|};

public type Assessment record {|
    boolean autoApproved;
    string reason;
|};

// ─── Human-task decisions (these types drive the ICP task forms) ──────────────

public enum ReviewAction {
    APPROVE,
    REJECT,
    NEED_DOCUMENTS
}

# The retail officer's first look at a refund above the auto-approve limit.
public type ReviewDecision record {|
    ReviewAction action;
    # What to tell the retailpayer (required when asking for documents, e.g. receipts)
    string comment?;
|};

public enum DocumentReviewAction {
    APPROVE_REFUND,
    REJECT_REFUND
}

# The retail officer's second look, after the customer uploaded the requested documents.
public type DocumentReviewDecision record {|
    DocumentReviewAction action;
    string comment?;
|};

# Revenue finance releases the refund payment.
public type PayoutDecision record {|
    boolean release;
    string comment?;
|};

// ─── Data event: documents uploaded by the customer ───────────────────────────

public type DocumentSubmission record {|
    string fileName;
    string contentType;
    string note;
    # Base64 content (small demo files only)
    string content;
|};

// ─── REST API payloads ────────────────────────────────────────────────────────

# A refund request on one return. refundType: MISSED_DEDUCTION (a deduction left off the return),
# OVERPAYMENT (paid more than the assessment), DUPLICATE_PAYMENT (the same payment taken twice) or OTHER.
public type NewRefund record {|
    string returnId;
    string refundType;
    decimal amount;
    string reason;
|};

public type DocumentUpload record {|
    string fileName;
    string contentType = "text/plain";
    string note = "";
    string content;
|};

public type RefundEvent record {|
    string status;
    string message;
    string actor;
    string createdAt;
|};

public type RefundDocument record {|
    string fileName;
    string contentType;
    string note;
    string uploadedAt;
|};

public type RefundSummary record {|
    string refundId;
    string flow;
    string returnId;
    string refundType;
    decimal amount;
    string reason;
    string status;
    string statusMessage;
    string createdAt;
    string updatedAt;
|};

public type RefundDetail record {|
    *RefundSummary;
    RefundEvent[] events;
    RefundDocument[] documents;
    RefundMessage[] messages;
|};

// ─── Refunds AI agent ─────────────────────────────────────────────────────────

# Structured input of an agent-handled refund (the free-text query carries the same facts).
public type AgentRefundInput record {|
    string refundId;
    string username;
    string returnId;
    string refundType;
    decimal amount;
    string reason;
    decimal autoApproveLimit;
    # Precomputed: amount <= autoApproveLimit
    boolean withinAutoApproveLimit;
    # Precomputed from the reason: "expenses" when a missed-deduction refund gives no expense amount
    string[] missingDetails;
|};

# Statuses the agent may report to the customer through `notifyCustomer`.
public type AgentRefundStatus "ASSESSING"|"NEEDS_INFO"|"NEEDS_DOCUMENTS"|"ESCALATED"|"AWAITING_PAYOUT"|"PAID"|"REJECTED"|"EXPIRED";

# The retail officer's decision when the agent escalates a refund.
public type AgentReviewDecision record {|
    # true = approve the refund for payment, false = reject it
    boolean approve;
    string comment?;
|};

public type ChatMessage record {|
    string message;
|};

public type RefundMessage record {|
    string role;
    string text;
    string createdAt;
|};

// ─── Workflow input / output ──────────────────────────────────────────────────

# Input of the standard refund workflow. The rules are copied in at start, so a running
# refund keeps the rules it was submitted under even if the config-map changes later.
public type RefundRequest record {|
    string refundId;
    string username;
    string billId;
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
    BILL_VALIDATED,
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

public type BillCheck record {|
    boolean valid;
    string billId;
    decimal billAmount;
    boolean estimated;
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

# Billing reviewer's first look at a refund above the auto-approve limit.
public type ReviewDecision record {|
    ReviewAction action;
    # What to tell the customer (required when asking for documents, e.g. a meter photo)
    string comment?;
|};

public enum DocumentReviewAction {
    APPROVE_REFUND,
    REJECT_REFUND
}

# Billing reviewer's second look, after the customer uploaded the requested documents.
public type DocumentReviewDecision record {|
    DocumentReviewAction action;
    string comment?;
|};

# Billing finance releases the refund payment.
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

# A refund request on one bill. refundType: ESTIMATED_READING (billed on an estimate higher than the real
# meter reading), DOUBLE_CHARGE, WRONG_TARIFF or OTHER.
public type NewRefund record {|
    string billId;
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
    string billId;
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
    string billId;
    string refundType;
    decimal amount;
    string reason;
    decimal autoApproveLimit;
    # Precomputed: amount <= autoApproveLimit
    boolean withinAutoApproveLimit;
    # Precomputed from the reason: "meterReading" when an estimated-reading refund gives no reading
    string[] missingDetails;
|};

# Statuses the agent may report to the customer through `notifyCustomer`.
public type AgentRefundStatus "ASSESSING"|"NEEDS_INFO"|"NEEDS_DOCUMENTS"|"ESCALATED"|"AWAITING_PAYOUT"|"PAID"|"REJECTED"|"EXPIRED";

# The billing reviewer's decision when the agent escalates a refund.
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

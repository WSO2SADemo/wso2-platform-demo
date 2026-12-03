// ─── Workflow input / output ──────────────────────────────────────────────────

# Input of the standard claim workflow. The timings are copied in at start, so a running
# claim keeps the rules it was submitted under even if the config-map changes later.
public type ClaimRequest record {|
    string claimId;
    string username;
    string claimType;
    decimal amount;
    string description;
    decimal autoApproveLimit;
    int adjusterTimeoutHours;
    int documentsTimeoutMinutes;
    int payoutTimeoutMinutes;
|};

public type ClaimOutcome record {|
    string claimId;
    ClaimStatus status;
    string message;
|};

public enum ClaimStatus {
    SUBMITTED,
    POLICY_VALIDATED,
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

public type PolicyCheck record {|
    boolean valid;
    string policyNumber;
    decimal coverageAmount;
    string reason;
|};

public type Assessment record {|
    boolean autoApproved;
    string reason;
|};

// ─── Human-task decisions (these types drive the ICP task forms) ──────────────

public enum AdjusterAction {
    APPROVE,
    REJECT,
    NEED_DOCUMENTS
}

# Adjuster's first review of a claim above the auto-approve limit.
public type AdjusterDecision record {|
    AdjusterAction action;
    # What to tell the customer (required when asking for documents)
    string comment?;
|};

public enum DocumentReviewAction {
    APPROVE_CLAIM,
    REJECT_CLAIM
}

# Adjuster's second review, after the customer uploaded the requested documents.
public type DocumentReviewDecision record {|
    DocumentReviewAction action;
    string comment?;
|};

# Finance's payout release.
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

public type NewClaim record {|
    string claimType;
    decimal amount;
    string description;
|};

public type DocumentUpload record {|
    string fileName;
    string contentType = "text/plain";
    string note = "";
    string content;
|};

public type ClaimEvent record {|
    string status;
    string message;
    string actor;
    string createdAt;
|};

public type ClaimDocument record {|
    string fileName;
    string contentType;
    string note;
    string uploadedAt;
|};

public type ClaimSummary record {|
    string claimId;
    string flow;
    string claimType;
    decimal amount;
    string description;
    string status;
    string statusMessage;
    string? policyNumber;
    string createdAt;
    string updatedAt;
|};

public type ClaimDetail record {|
    *ClaimSummary;
    ClaimEvent[] events;
    ClaimDocument[] documents;
    ClaimMessage[] messages;
|};

// ─── Claims AI agent ──────────────────────────────────────────────────────────

# Structured input of an agent-handled claim (the free-text query carries the same facts).
public type AgentClaimInput record {|
    string claimId;
    string username;
    string claimType;
    decimal amount;
    string description;
    decimal autoApproveLimit;
    # Precomputed: amount <= autoApproveLimit
    boolean withinAutoApproveLimit;
    # Precomputed from the description: "provider" and/or "date" when not mentioned
    string[] missingDetails;
|};

# Statuses the agent may report to the customer through `notifyCustomer`.
public type AgentClaimStatus "ASSESSING"|"NEEDS_INFO"|"NEEDS_DOCUMENTS"|"ESCALATED"|"AWAITING_PAYOUT"|"PAID"|"REJECTED"|"EXPIRED";

# The adjuster's decision when the agent escalates a claim.
public type AgentAdjusterDecision record {|
    # true = approve the claim for payment, false = reject it
    boolean approve;
    string comment?;
|};

public type ChatMessage record {|
    string message;
|};

public type ClaimMessage record {|
    string role;
    string text;
    string createdAt;
|};

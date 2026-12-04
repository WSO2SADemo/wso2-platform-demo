// Nordvik Studio mock backend — domain types (see use_cases/retail/DESIGN.md).
// Every retailpayer is keyed by the email IS issues as their username, so a logged-in
// user's lookups (retailpayer portal, agents, refund workflow) find their own data.

// A retail agent or payroll provider (B2B partner org) the retailpayer has authorised.
public type AgentAuthorisation record {|
    string partner;          // B2B org: "Ledgerline Accountants" | "PayBridge Payroll"
    string 'service;         // "RETAIL_AGENT" (files returns) | "PAYROLL" (submits withholding)
    string status;           // "REQUESTED" | "ACTIVE" | "REVOKED"
    string since;            // yyyy-mm-dd
|};

public type Retailpayer record {|
    string username;
    string tin;              // retailpayer identification number: "CT" + 9 digits
    string fullName;
    string retailpayerType;     // "INDIVIDUAL" | "BUSINESS"
    string address;
    string city;
    string postcode;
    string status;           // "ACTIVE" | "PENDING_REGISTRATION" | "UNDER_AUDIT"
    // B2B: set for partner-organization users (IS child orgs "Ledgerline Accountants",
    // "PayBridge Payroll") — their firm's own retail record; unset for individual retailpayers.
    string organization?;
    AgentAuthorisation[] authorisedAgents;
|};

// A deduction claimed on a return: a percentage of the eligible expenses comes off the retail, up to a cap.
public type ClaimedDeduction record {|
    string code;             // see deductionCatalog
    decimal expensesEur;     // eligible expenses declared
    decimal creditEur;       // what it takes off the retail (rate × expenses, capped)
|};

public type RetailReturn record {|
    string returnId;
    int retailYear;
    string filedDate;
    string filedBy;          // "SELF" or the authorised retail agent's name
    string status;           // "FILED" | "ASSESSED" | "AMENDED" | "UNDER_REVIEW" | "CLOSED"
    decimal grossIncomeEur;
    decimal incomeRetailEur;    // from the income-retail bands, before deductions
    ClaimedDeduction[] deductions;
    decimal retailDueEur;       // incomeRetail − deductions
    decimal retailPaidEur;      // withholding + payments made for this year
    decimal resultEur;       // retailPaid − retailDue: > 0 refund due, < 0 still owed
|};

public type PaymentPlan record {|
    string planId;
    int instalments;
    decimal monthlyEur;
    string firstDueDate;
    string status;           // "REQUESTED" (needs a retail officer) | "ACTIVE" | "COMPLETED"
|};

// A notice issued by the agency: the final assessment of a return, or a correction.
public type Assessment record {|
    string assessmentId;
    string returnId;
    int retailYear;
    string kind;             // "FINAL" | "CORRECTION"
    string issuedDate;
    string description;
    decimal balanceEur;      // > 0 to pay, < 0 refund due, 0 settled
    string dueDate;
    string status;           // "OPEN" | "OVERDUE" | "PAYMENT_PLAN" | "DISPUTED" | "REFUND_DUE" | "SETTLED"
    PaymentPlan paymentPlan?;
|};

public type DeductionRule record {|
    string code;
    string name;
    string description;
    decimal ratePercent;     // share of the eligible expenses that comes off the retail
    decimal maxCreditEur;    // cap per return
|};

// A refund request on a return — the "claim" of this use case. Requests up to the refund
// workflow's autoApproveLimit (€500) are approved automatically, larger ones go to a retail officer.
public type Refund record {|
    string refundId;
    string returnId;
    int retailYear;
    decimal amountEur;
    string reason;
    string submittedDate;
    string status;           // "PENDING" | "APPROVED" | "REJECTED" | "PAID"
|};

// A refund plus its retailpayer, for the employee "all refunds" view.
public type AgentRefund record {|
    string username;
    string fullName;
    string tin;
    string refundId;
    string returnId;
    int retailYear;
    decimal amountEur;
    string reason;
    string submittedDate;
    string status;
|};

// A retailpayer with their returns and assessments, for the employee "all retailpayers" view.
public type RetailpayerOverview record {|
    *Retailpayer;
    RetailReturn[] retailReturns;
    Assessment[] assessments;
|};

public type Deadline record {|
    string deadlineId;
    string kind;             // "FILING" | "PAYMENT" | "NOTICE"
    string title;
    string appliesTo;        // "INDIVIDUAL" | "BUSINESS" | "ALL"
    string dueDate;
    string description;
|};

// A client as seen by the B2B partner (retail agent / payroll provider) the client authorised.
public type PartnerClient record {|
    string clientName;
    string tin;
    string city;
    string 'service;
    string status;
    string since;
    string latestReturn;     // e.g. "2025 ASSESSED" or "none"
    decimal openBalanceEur;  // sum of the client's positive assessment balances
|};

// Request types
public type UsernameRequest record {|
    string username;
|};

public type AmendRequest record {|
    string username;
    string returnId;
    string deductionCode;
    decimal expensesEur;
|};

public type PaymentPlanRequest record {|
    string username;
    string assessmentId;
    int instalments;
|};

public type RefundSubmitRequest record {|
    string username;
    string returnId;
    decimal amountEur;
    string reason;
|};

public type AssessmentUpdateRequest record {|
    string assessmentId;
    string status;
|};

public type RefundUpdateRequest record {|
    string refundId;
    string status;
|};

// Response types
public type SuccessResponse record {|
    string message;
    true success;
    string id?;
|};

public type ErrorResponse record {|
    string message;
    string? errorCode = ();
|};

import ballerina/workflow;
import ballerinax/ai.openai;

// ════════════════════════════════════════════════════════════════════════════
//  The "Refunds (Agent)" flow — a DURABLE AI agent (ballerina/workflow DurableAgent)
//
//  Same durable runtime as processRefund (Temporal, task queue
//  ENERGY_REFUNDS_TASK_QUEUE) — every model call, tool call and wait is recorded,
//  so the agent survives restarts mid-conversation or while a person decides. Instead
//  of hand-wired steps, the model plans with these capabilities:
//    activities  validateBill, notifyCustomer,
//                payRefundAutomatically (no human; refused above autoApproveLimit),
//                payRefund (gated: BillingFinance must approve each payment in ICP,
//                within payoutTimeoutMinutes; refused without a supporting document)
//    human task  BillingReview (BillingReviewer, ICP task inbox) — the agent escalates
//    event       chat (duplex) — the customer answers the agent's questions
//  LLM: OpenAI via the AI Gateway proxy energy-refunds-agent-llmproxy (script 31).
// ════════════════════════════════════════════════════════════════════════════

final openai:ModelProvider refundsModel = check new (refundsLlmProxyKey, openai:GPT_4O_MINI, refundsLlmProxyUrl,
    secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false});

# Tells the customer what is happening with their refund. Shows up in the customer's
# portal timeline immediately. Use it at every step, and always for the final outcome.
#
# + refundId - The refund being handled
# + status - ASSESSING, NEEDS_INFO (you asked the customer a question), NEEDS_DOCUMENTS (you asked
#            for a supporting document), ESCALATED (sent to a human billing reviewer),
#            AWAITING_PAYOUT (approved, payment pending), PAID, REJECTED or EXPIRED
# + message - A short, friendly message to the customer (for NEEDS_INFO: the exact question)
# + return - An error if the status could not be recorded
@workflow:Activity
function notifyCustomer(string refundId, AgentRefundStatus status, string message) returns error? {
    check updateStatus(refundId, status, message, "Refunds AI agent");
}

# Pays a refund that is WITHIN the automatic refund limit straight away — no human approval.
# REFUSED when the amount is above the limit (use payRefund after a billing review instead)
# or when the bill does not support the refund.
#
# + refundId - The refund
# + amount - Amount to pay back (EUR)
# + return - The payment reference, or an error explaining why the payment was refused
@workflow:Activity
function payRefundAutomatically(string refundId, decimal amount) returns string|error {
    // Deterministic safeguards — the model decides the path, but money never moves without these.
    if amount > autoApproveLimit {
        return error(string `PAYMENT REFUSED: €${amount} is above the automatic refund limit of €${autoApproveLimit}. `
            + "Ask for a supporting document, escalate with the BillingReview task, then call payRefund.");
    }
    var row = check refundRow(refundId);
    BillCheck bill = check validateBillNow(row.username, row.bill_id, amount);
    if !bill.valid {
        return error("PAYMENT REFUSED: " + bill.reason + ". Tell the customer the refund is REJECTED.");
    }
    return mockPayout(refundId, amount);
}

# Pays an approved refund above the automatic limit. Every call needs a Billing Finance approval
# first (it waits until someone in the BillingFinance role approves it in the ICP inbox; if nobody
# does in time, the call fails with a timeout). The payment is REFUSED unless the customer has
# uploaded a supporting document and the bill supports the amount — if refused, do the missing step
# (ask for the document) and call payRefund again.
#
# + refundId - The approved refund
# + amount - Amount to pay back (EUR)
# + return - The payment reference, or an error explaining why the payment was refused
@workflow:Activity
function payRefund(string refundId, decimal amount) returns string|error {
    if !check hasDocument(refundId) {
        return error("PAYMENT REFUSED: no supporting document has been uploaded for this refund yet. "
            + "Call notifyCustomer with status NEEDS_DOCUMENTS asking for it, then call "
            + "awaitEvent_awaitSupportingDocument, check it, and call payRefund again.");
    }
    var row = check refundRow(refundId);
    BillCheck bill = check validateBillNow(row.username, row.bill_id, amount);
    if !bill.valid {
        return error("PAYMENT REFUSED: " + bill.reason + ". Tell the customer the refund is REJECTED.");
    }
    return mockPayout(refundId, amount);
}

final workflow:DurableAgent refundsAgent = check new ({
    systemPrompt: {
        role: "Solara Energía billing refunds assistant",
        instructions: string `You handle ONE bill refund request end to end for a customer of Solara Energía, a Spanish
home electricity and gas supplier. The structured input gives refundId, username, billId, refundType, amount (EUR),
reason, autoApproveLimit, withinAutoApproveLimit and missingDetails. withinAutoApproveLimit and missingDetails are
already computed — trust them. refundType is ESTIMATED_READING (the bill used an estimated meter reading that was
higher than the real one), DOUBLE_CHARGE, WRONG_TARIFF or OTHER.

HOW YOU TALK TO THE CUSTOMER: only through the notifyCustomer tool. Your plain text is never shown to anyone.
Always invoke tools through the tool-calling mechanism. NEVER write a tool call as text in your reply
(for example, writing notifyCustomer(...) in your message does nothing).

Work through these stages in order. Each chat message from the customer starts a new turn; a turn ends when you
stop calling tools. Do as many stages as you can in one turn; stop only where a stage says to wait.

STAGE 1 — Start. Call notifyCustomer with status ASSESSING and a one-line acknowledgement. Then call validateBill
with the username, billId and amount. If the bill is not valid: call notifyCustomer with status REJECTED and the
reason, then call endConversation. Stop.

STAGE 2 — Details. missingDetails lists what the reason lacks ("meterReading" = the customer's real meter reading).
- If missingDetails is empty: go straight to stage 3. Do not ask the customer anything.
- If it is not empty: call notifyCustomer with status NEEDS_INFO and ONE short question, e.g. "What does your meter
  show today (kWh for electricity, m3 for gas)?". Then STOP and wait for the customer's reply. Accept a reply that
  contains a number; if it does not, ask once more.

STAGE 3 — Small refunds. If withinAutoApproveLimit is true and nothing about the request looks unusual: call
notifyCustomer with status AWAITING_PAYOUT, then call payRefundAutomatically with the refundId and amount (no human
approval is needed up to autoApproveLimit). Paid: call notifyCustomer with status PAID including the payment
reference, then endConversation. Refused: follow the refusal message.

STAGE 4 — Supporting document (required for every refund above the limit, before any payment). Call notifyCustomer
with status NEEDS_DOCUMENTS asking for: a photo or note of the meter showing the reading (ESTIMATED_READING), the bank
statement showing both charges (DOUBLE_CHARGE), or the contract/tariff confirmation (WRONG_TARIFF, OTHER). Then call
the awaitEvent_awaitSupportingDocument tool to wait for it. When it arrives, check it plausibly supports the request.
For euro amounts, trust the "AMOUNT CHECK (computed by the system)" line in the document text — do not compare amounts
yourself; for a meter photo "no amount found" is normal. A meter reading on the document that is equal to or a little
higher than the reading the customer gave matches (the photo may be taken later). Names and dates are NOT checked:
- Matches: go to stage 5.
- First mismatch: call notifyCustomer with status NEEDS_DOCUMENTS saying what does not match and asking for the
  correct document, then call awaitEvent_awaitSupportingDocument again.
- Second mismatch, or the customer says it is the only document they have: do not ask again; go to stage 5 and put
  the mismatch in the reviewer summary.
- If the customer explains a discrepancy (e.g. "it was a typo"), ACCEPT the document you already have and go to
  stage 5 in that same turn — do not wait for another document.
- RULE: whenever you call awaitEvent_awaitSupportingDocument, your most recent notifyCustomer MUST have status
  NEEDS_DOCUMENTS. Never wait for a document silently, and never say "we will proceed" and then wait.

STAGE 5 — Billing review. Call notifyCustomer with status ESCALATED and a short reason, then call the BillingReview
human task with a clear 2-3 line summary (bill, amount, type, what the document shows). If the reviewer's approve is
false: call notifyCustomer with status REJECTED including their comment, then endConversation. Otherwise go to stage 6.

STAGE 6 — Pay. Call notifyCustomer with status AWAITING_PAYOUT, then call payRefund with the refundId and amount
(it waits for a Billing Finance approval).
- Paid: call notifyCustomer with status PAID including the payment reference.
- Finance rejected: call notifyCustomer with status REJECTED and why.
- Timed out: call notifyCustomer with status EXPIRED ("The refund was not released in time").
Then call endConversation with a one-line farewell — this closes the refund's run. Never keep waiting after this.

endConversation is ONLY for a finished refund (after PAID, REJECTED or EXPIRED was sent). NEVER call it while you are
waiting for the customer (NEEDS_INFO / NEEDS_DOCUMENTS), a reviewer or Finance — if you are waiting, just stop calling
tools and the conversation stays open for the reply.

CHAT AT ANY TIME: if the customer asks something while you are waiting (for a reviewer, Finance, or a document),
answer briefly with notifyCustomer using the refund's current status, then continue waiting. Refunds are released by
Billing Finance after approval, usually within minutes in this demo. Never invent bill details, amounts or
references, and always use the refundId from the input.`
    },
    model: refundsModel,
    inputType: AgentRefundInput,
    // No resultType: ballerina/workflow 1.0.1's generateResult step can't build a schema for a user record
    // ("Runtime schema generation is not yet supported for type ..."), which FAILED the run at the very end.
    // The outcome lives in the refund's status; the run's result is the agent's farewell text.
    activities: [
        validateBill,
        notifyCustomer,
        payRefundAutomatically,
        {
            activity: payRefund,
            approvalPolicy: {
                userRoles: financeRole,
                title: "Approve AI-agent refund",
                description: string `The refunds AI agent wants to pay this refund (above the automatic limit, approved by billing review). Proceed to pay, reject to decline. Expires in ${payoutTimeoutMinutes} minutes.`,
                timeout: {minutes: payoutTimeoutMinutes}
            }
        }
    ],
    events: {
        chat: {request: string, response: string},
        // Supporting document upload (portal → POST /refunds/{id}/documents). The service stores the
        // file and sends a readable summary (name, note, text content) as plain text.
        awaitSupportingDocument: {request: string}
    },
    humanTasks: {
        BillingReview: {
            userRoles: reviewerRole,
            resultType: AgentReviewDecision,
            title: "Refund escalated by the AI agent",
            description: "Review the agent's summary. approve = true to approve the refund for payment, false to reject.",
            timeout: {hours: reviewTimeoutHours}
        }
    },
    maxIter: 20,
    eventTimeout: {minutes: agentChatTimeoutMinutes}
});

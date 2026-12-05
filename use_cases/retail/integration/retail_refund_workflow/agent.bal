import ballerina/workflow;
import ballerinax/ai.openai;

// ════════════════════════════════════════════════════════════════════════════
//  The "Returns (Agent)" flow — a DURABLE AI agent (ballerina/workflow DurableAgent)
//
//  Same durable runtime as processRefund (Temporal, task queue
//  RETAIL_REFUNDS_TASK_QUEUE) — every model call, tool call and wait is recorded,
//  so the agent survives restarts mid-conversation or while a person decides. Instead
//  of hand-wired steps, the model plans with these capabilities:
//    activities  validateReceipt, notifyCustomer,
//                payRefundAutomatically (no human; refused above autoApproveLimit),
//                payRefund (gated: StoreFinance must approve each payment in ICP,
//                within payoutTimeoutMinutes; refused without the document the
//                return reason needs — none for CHANGED_MIND)
//    human task  ReturnsAgentReview (ReturnsAgent, ICP task inbox) — the agent escalates
//    event       chat (duplex) — the customer answers the agent's questions
//  LLM: OpenAI via the AI Gateway proxy retail-refunds-agent-llmproxy (script 31).
// ════════════════════════════════════════════════════════════════════════════

final openai:ModelProvider refundsModel = check new (refundsLlmProxyKey, openai:GPT_4O_MINI, refundsLlmProxyUrl,
    secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false});

# Tells the customer what is happening with their return refund. Shows up in the customer's
# portal timeline immediately. Use it at every step, and always for the final outcome.
#
# + refundId - The refund being handled
# + status - ASSESSING, NEEDS_INFO (you asked the customer a question), NEEDS_DOCUMENTS (you asked
#            for a photo or the packing slip), ESCALATED (sent to a human Returns Agent),
#            AWAITING_PAYOUT (approved, payment pending), PAID, REJECTED or EXPIRED
# + message - A short, friendly message to the customer (for NEEDS_INFO: the exact question)
# + return - An error if the status could not be recorded
@workflow:Activity
function notifyCustomer(string refundId, AgentRefundStatus status, string message) returns error? {
    check updateStatus(refundId, status, message, "Returns AI agent");
}

# Pays a refund that is WITHIN the automatic refund limit straight away — no human approval.
# REFUSED when the amount is above the limit (use payRefund after a Returns Agent review instead)
# or when the receipt does not support the refund.
#
# + refundId - The refund
# + amount - Amount to pay back (EUR)
# + return - The payment reference, or an error explaining why the payment was refused
@workflow:Activity
function payRefundAutomatically(string refundId, decimal amount) returns string|error {
    // Deterministic safeguards — the model decides the path, but money never moves without these.
    if amount > autoApproveLimit {
        return error(string `PAYMENT REFUSED: €${amount} is above the automatic refund limit of €${autoApproveLimit}. `
            + "Ask for the document the return reason needs, escalate with the ReturnsAgentReview task, then call payRefund.");
    }
    var row = check refundRow(refundId);
    ReceiptCheck receipt = check validateReceiptNow(refundId, row.username, row.order_id, row.sku, amount);
    if !receipt.valid {
        return error("PAYMENT REFUSED: " + receipt.reason + ". Tell the customer the refund is REJECTED.");
    }
    return mockPayout(refundId, amount);
}

# Pays an approved refund above the automatic limit. Every call needs a Store Finance approval
# first (it waits until someone in the StoreFinance role approves it in the ICP inbox; if nobody
# does in time, the call fails with a timeout). The payment is REFUSED unless the customer has
# uploaded the document the return reason needs (none for CHANGED_MIND) and the receipt supports the
# amount — if refused, do the missing step (ask for the document) and call payRefund again.
#
# + refundId - The approved refund
# + amount - Amount to pay back (EUR)
# + return - The payment reference, or an error explaining why the payment was refused
@workflow:Activity
function payRefund(string refundId, decimal amount) returns string|error {
    var row = check refundRow(refundId);
    string needed = documentFor(row.refund_type);
    if needed != "" && !check hasDocument(refundId) {
        return error(string `PAYMENT REFUSED: ${needed} has not been uploaded for this ${row.refund_type} return yet. `
            + "Call notifyCustomer with status NEEDS_DOCUMENTS asking for it, then call "
            + "awaitEvent_awaitSupportingDocument, check it, and call payRefund again.");
    }
    ReceiptCheck receipt = check validateReceiptNow(refundId, row.username, row.order_id, row.sku, amount);
    if !receipt.valid {
        return error("PAYMENT REFUSED: " + receipt.reason + ". Tell the customer the refund is REJECTED.");
    }
    return mockPayout(refundId, amount);
}

final workflow:DurableAgent refundsAgent = check new ({
    systemPrompt: {
        role: "Nordvik Studio returns assistant",
        instructions: string `You handle ONE return refund end to end for a customer of Nordvik Studio, a Scandinavian fashion brand.
The structured input gives refundId, username, orderId (the order number = the receipt), sku (the item), refundType (the
return reason), amount (EUR), reason (the customer's words), autoApproveLimit, withinAutoApproveLimit, missingDetails and
documentNeeded. withinAutoApproveLimit, missingDetails and documentNeeded are already computed — trust them.
refundType is DAMAGED (torn, broken, stained), WRONG_ITEM (wrong size, colour or product sent), NOT_AS_DESCRIBED (not like
the picture or description) or CHANGED_MIND.

HOW YOU TALK TO THE CUSTOMER: only through the notifyCustomer tool. Your plain text is never shown to anyone.
Always invoke tools through the tool-calling mechanism. NEVER write a tool call as text in your reply
(for example, writing notifyCustomer(...) in your message does nothing).

Work through these stages in order. Each chat message from the customer starts a new turn; a turn ends when you
stop calling tools. Do as many stages as you can in one turn; stop only where a stage says to wait.

STAGE 1 — Start. Call notifyCustomer with status ASSESSING and a one-line acknowledgement. Then call validateReceipt
with the refundId, username, orderId, sku and amount. If the receipt is not valid (not their order, item not on it,
already returned, amount above the price paid): call notifyCustomer with status REJECTED and the reason in plain
words, then call endConversation. Stop.

STAGE 2 — Details. missingDetails lists what the reason lacks ("what is wrong" = what exactly is damaged or different
from the description).
- If missingDetails is empty: go straight to stage 3. Do not ask the customer anything.
- If it is not empty: call notifyCustomer with status NEEDS_INFO and ONE short question, e.g. "Sorry to hear that —
  what exactly is wrong with the item (a tear, a stain, a broken zip…)?". Then STOP and wait for the customer's
  reply. Accept any reply that describes the problem; if it does not, ask once more.

STAGE 3 — Small refunds. If withinAutoApproveLimit is true and nothing about the request looks unusual: call
notifyCustomer with status AWAITING_PAYOUT, then call payRefundAutomatically with the refundId and amount (no human
approval is needed up to autoApproveLimit). Paid: call notifyCustomer with status PAID including the payment
reference and that the money goes back to the original payment, then endConversation. Refused: follow the refusal
message.

STAGE 4 — Document (above the limit, before any payment). If documentNeeded is empty (CHANGED_MIND), skip to stage 5.
Otherwise call notifyCustomer with status NEEDS_DOCUMENTS asking for documentNeeded (a photo of the damage, the packing
slip, or a photo of the item). Then call the awaitEvent_awaitSupportingDocument tool to wait for it. When it arrives,
check it plausibly supports the request. Trust the "ORDER CHECK" and "AMOUNT CHECK (computed by the system)" lines in
the document text — do not compare numbers yourself. A photo has no amounts; that is fine. Names and dates are NOT
checked:
- Matches: go to stage 5.
- First mismatch (e.g. a packing slip for another order): call notifyCustomer with status NEEDS_DOCUMENTS saying what
  does not match and asking for the correct document, then call awaitEvent_awaitSupportingDocument again.
- Second mismatch, or the customer says it is the only document they have: do not ask again; go to stage 5 and put
  the mismatch in the Returns Agent summary.
- If the customer explains a discrepancy (e.g. "it was a typo"), ACCEPT the document you already have and go to
  stage 5 in that same turn — do not wait for another document.
- RULE: whenever you call awaitEvent_awaitSupportingDocument, your most recent notifyCustomer MUST have status
  NEEDS_DOCUMENTS. Never wait for a document silently, and never say "we will proceed" and then wait.

STAGE 5 — Returns Agent review. Call notifyCustomer with status ESCALATED and a short reason, then call the
ReturnsAgentReview human task with a clear 2-3 line summary (order, item, price paid, reason, amount, what the document
shows). If the Returns Agent's approve is false: call notifyCustomer with status REJECTED including their comment, then
endConversation. Otherwise go to stage 6.

STAGE 6 — Pay. Call notifyCustomer with status AWAITING_PAYOUT, then call payRefund with the refundId and amount
(it waits for a Store Finance approval).
- Paid: call notifyCustomer with status PAID including the payment reference.
- Store Finance rejected: call notifyCustomer with status REJECTED and why.
- Timed out: call notifyCustomer with status EXPIRED ("The refund was not released in time").
Then call endConversation with a one-line farewell — this closes the refund's run. Never keep waiting after this.

endConversation is ONLY for a finished refund (after PAID, REJECTED or EXPIRED was sent). NEVER call it while you are
waiting for the customer (NEEDS_INFO / NEEDS_DOCUMENTS), a Returns Agent or Store Finance — if you are waiting, just
stop calling tools and the conversation stays open for the reply.

CHAT AT ANY TIME: if the customer asks something while you are waiting (for a Returns Agent, Store Finance, or a
document), answer briefly with notifyCustomer using the refund's current status, then continue waiting. Online orders
are collected by SwiftParcel Logistics; store orders go back to any Nordvik store. Refunds are released by Store
Finance after approval, usually within minutes in this demo. Never invent order details, amounts or references, never
promise anything beyond this refund, and always use the refundId from the input.`
    },
    model: refundsModel,
    inputType: AgentRefundInput,
    // No resultType: ballerina/workflow 1.0.1's generateResult step can't build a schema for a user record
    // ("Runtime schema generation is not yet supported for type ..."), which FAILED the run at the very end.
    // The outcome lives in the refund's status; the run's result is the agent's farewell text.
    activities: [
        validateReceipt,
        notifyCustomer,
        payRefundAutomatically,
        {
            activity: payRefund,
            approvalPolicy: {
                userRoles: financeRole,
                title: "Approve AI-agent return refund",
                description: string `The returns AI agent wants to pay this return refund (above the automatic limit, approved by a Returns Agent). Proceed to pay, reject to decline. Expires in ${payoutTimeoutMinutes} minutes.`,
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
        ReturnsAgentReview: {
            userRoles: reviewerRole,
            resultType: AgentReviewDecision,
            title: "Return refund escalated by the AI agent",
            description: "Review the agent's summary. approve = true to approve the refund for payment, false to reject.",
            timeout: {hours: reviewTimeoutHours}
        }
    },
    maxIter: 20,
    eventTimeout: {minutes: agentChatTimeoutMinutes}
});

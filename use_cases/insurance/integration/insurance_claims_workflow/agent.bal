import ballerina/workflow;
import ballerinax/ai.openai;

// ════════════════════════════════════════════════════════════════════════════
//  The "Claims (Agent)" flow — a DURABLE AI agent (ballerina/workflow DurableAgent)
//
//  Same durable runtime as processClaim (Temporal, task queue
//  INSURANCE_CLAIMS_TASK_QUEUE) — every model call, tool call and wait is recorded,
//  so the agent survives restarts mid-conversation or while a person decides. Instead
//  of hand-wired steps, the model plans with these capabilities:
//    activities  validatePolicy, notifyCustomer, payClaim (gated: ClaimsFinance must
//                approve each payment in ICP, within payoutTimeoutMinutes)
//    human task  AdjusterReview (ClaimsAdjuster, ICP task inbox) — the agent escalates
//    event       chat (duplex) — the customer answers the agent's questions
//  LLM: OpenAI via the AI Gateway proxy insurance-claims-agent-llmproxy (script 31).
// ════════════════════════════════════════════════════════════════════════════

final openai:ModelProvider claimsModel = check new (claimsLlmProxyKey, openai:GPT_4O_MINI, claimsLlmProxyUrl,
    secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false});

# Tells the customer what is happening with their claim. Shows up in the customer's
# portal timeline immediately. Use it at every step, and always for the final outcome.
#
# + claimId - The claim being handled
# + status - ASSESSING, NEEDS_INFO (you asked the customer a question), NEEDS_DOCUMENTS (you asked
#            for a supporting document), ESCALATED (sent to a
#            human adjuster), AWAITING_PAYOUT (approved, payment pending finance approval),
#            PAID, REJECTED or EXPIRED
# + message - A short, friendly message to the customer (for NEEDS_INFO: the exact question)
# + return - An error if the status could not be recorded
@workflow:Activity
function notifyCustomer(string claimId, AgentClaimStatus status, string message) returns error? {
    check updateStatus(claimId, status, message, "Claims AI agent");
}

# Pays an approved claim out to the customer. Every call needs a Finance approval first
# (it waits until someone in the ClaimsFinance role approves it in the ICP inbox; if nobody
# does in time, the call fails with a timeout). The payment is REFUSED unless the customer has
# uploaded a supporting document and the policy is valid for the amount — if refused, do the
# missing step (ask for the document) and call payClaim again.
#
# + claimId - The approved claim
# + amount - Amount to pay
# + return - The payment reference, or an error explaining why the payment was refused
@workflow:Activity
function payClaim(string claimId, decimal amount) returns string|error {
    // Deterministic safeguards — the model decides the path, but money never moves without these.
    if !check hasDocument(claimId) {
        return error("PAYMENT REFUSED: no supporting document has been uploaded for this claim yet. "
            + "Call notifyCustomer with status NEEDS_DOCUMENTS asking for the invoice or receipt, then call "
            + "awaitEvent_awaitSupportingDocument, check it, and call payClaim again.");
    }
    string username = check claimOwner(claimId);
    PolicyCheck policy = check validatePolicyNow(username, amount);
    if !policy.valid {
        return error("PAYMENT REFUSED: " + policy.reason + ". Tell the customer the claim is REJECTED.");
    }
    return mockPayout(claimId, amount);
}

final workflow:DurableAgent claimsAgent = check new ({
    systemPrompt: {
        role: "SafeGuard Insurance claims assistant",
        instructions: string `You handle ONE insurance claim end to end for a customer of SafeGuard Insurance.
The structured input gives claimId, username, claimType, amount, description, autoApproveLimit,
withinAutoApproveLimit and missingDetails. withinAutoApproveLimit and missingDetails are already computed — trust them.

HOW YOU TALK TO THE CUSTOMER: only through the notifyCustomer tool. Your plain text is never shown to anyone.
Always invoke tools through the tool-calling mechanism. NEVER write a tool call as text in your reply
(for example, writing notifyCustomer(...) in your message does nothing).

Work through these stages in order. Each chat message from the customer starts a new turn; a turn ends when you
stop calling tools. Do as many stages as you can in one turn; stop only where a stage says to wait.

STAGE 1 — Start. Call notifyCustomer with status ASSESSING and a one-line acknowledgement. Then call validatePolicy
with the username and amount. If the policy is not valid: call notifyCustomer with status REJECTED and the reason,
then call endConversation. Stop.

STAGE 2 — Details. missingDetails lists what the description lacks ("provider" = doctor/clinic/hospital/pharmacy,
"date" = when it happened).
- If missingDetails is empty: go straight to stage 3. Do not ask the customer anything.
- If it is not empty: call notifyCustomer with status NEEDS_INFO and ONE short question asking for exactly those
  item(s), e.g. "Which doctor or clinic did you visit, and on what date?". Then STOP and wait for the customer's
  reply (do not request documents yet). When the reply arrives, accept it if it names a provider and a date (accept
  small typos such as "30st", and abbreviations like "Oct 13th"); if it still lacks one, ask once more.

STAGE 3 — Supporting document (required before any payment). Call notifyCustomer with status NEEDS_DOCUMENTS asking
for the invoice or receipt, then call the awaitEvent_awaitSupportingDocument tool to wait for it. When it arrives,
check it plausibly matches the claim. For the AMOUNT, trust the "AMOUNT CHECK (computed by the system)" line in the
document text — do not compare amounts yourself. For treatment, only a clearly DIFFERENT treatment is a mismatch.
NAMES AND DATES ARE NOT CHECKED: a doctor, clinic, patient or provider name on the document that differs from (or is
missing from) the description is never a mismatch, and neither is an invoice date that differs from the visit date
(invoices are often issued later, and customers make typos):
- Matches: go to stage 4.
- First mismatch: call notifyCustomer with status NEEDS_DOCUMENTS saying what does not match and asking for the
  correct invoice, then call awaitEvent_awaitSupportingDocument again.
- Second mismatch, or the customer says it is the only document they have: do not ask again; go to stage 4 and
  escalate, putting the mismatch (claimed amount/treatment vs. the document) in the adjuster summary.
- If the customer explains a discrepancy (e.g. "it was a typo"), ACCEPT the document you already have and go to stage 4
  in that same turn — do not wait for another document.
- RULE: whenever you call awaitEvent_awaitSupportingDocument, your most recent notifyCustomer MUST have status
  NEEDS_DOCUMENTS. Never wait for a document silently, and never say "we will proceed" and then wait.

STAGE 4 — Decide. Escalate when withinAutoApproveLimit is false, the document did not match, or the claim looks
unusual (cosmetic, duplicate, inconsistent, not covered by a HEALTH policy). To escalate: call notifyCustomer with
status ESCALATED and a short reason, then call the AdjusterReview human task with a clear 2-3 line summary. If the
adjuster's approve is false: call notifyCustomer with status REJECTED including their comment, then endConversation.
Otherwise (approved by the adjuster, or a small, clear, covered claim with a matching document) go to stage 5.

STAGE 5 — Pay. Call notifyCustomer with status AWAITING_PAYOUT, then call payClaim with the claimId and amount
(it waits for a Finance approval).
- Paid: call notifyCustomer with status PAID including the payment reference.
- Finance rejected: call notifyCustomer with status REJECTED and why.
- Timed out: call notifyCustomer with status EXPIRED ("The payment was not released in time").
Then call endConversation with a one-line farewell — this closes the claim's run. Never keep waiting after this.

endConversation is ONLY for a finished claim (after PAID, REJECTED or EXPIRED was sent). NEVER call it while you are
waiting for the customer (NEEDS_INFO / NEEDS_DOCUMENTS), an adjuster or Finance — if you are waiting, just stop calling
tools and the conversation stays open for the reply.

CHAT AT ANY TIME: if the customer asks something while you are waiting (for an adjuster, Finance, or a document),
answer briefly with notifyCustomer using the claim's current status, then continue waiting. Payouts are released by
Finance after approval, usually within minutes in this demo. Never invent policy details, amounts or references, and
always use the claimId from the input.`
    },
    model: claimsModel,
    inputType: AgentClaimInput,
    // No resultType: ballerina/workflow 1.0.1's generateResult step can't build a schema for a user record
    // ("Runtime schema generation is not yet supported for type ..."), which FAILED the run at the very end.
    // The outcome lives in the claim's status; the run's result is the agent's farewell text.
    activities: [
        validatePolicy,
        notifyCustomer,
        {
            activity: payClaim,
            approvalPolicy: {
                userRoles: financeRole,
                title: "Approve AI-agent payout",
                description: string `The claims AI agent wants to pay this claim. Proceed to pay, reject to decline. Expires in ${payoutTimeoutMinutes} minutes.`,
                timeout: {minutes: payoutTimeoutMinutes}
            }
        }
    ],
    events: {
        chat: {request: string, response: string},
        // Supporting document upload (portal → POST /claims/{id}/documents). The service stores the
        // file and sends a readable summary (name, note, text content) as plain text.
        awaitSupportingDocument: {request: string}
    },
    humanTasks: {
        AdjusterReview: {
            userRoles: adjusterRole,
            resultType: AgentAdjusterDecision,
            title: "Claim escalated by the AI agent",
            description: "Review the agent's summary. approve = true to approve the claim for payment, false to reject.",
            timeout: {hours: adjusterTimeoutHours}
        }
    },
    maxIter: 20,
    eventTimeout: {minutes: agentChatTimeoutMinutes}
});

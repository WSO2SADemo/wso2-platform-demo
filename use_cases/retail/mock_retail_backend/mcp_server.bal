import ballerina/mcp;

// Nordvik Studio MCP server (:8084 /mcp), proxied by the AI Gateway (retail-mcp) with per-tool scopes
// (mcp-authz in scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh):
//   retail_agent_ops                getRetailpayer, getReturns, getAssessments, getRefunds, listDeductions, getDeadlines, getPartnerClients
//   user_action  (customer OBO)  fileAmendment, requestPaymentPlan, requestRefund
//   retail_agent_list_assessments   listAllRetailpayers, getAllRefunds
//   update_assessment (manager)  updateAssessmentStatus, updateRefund
@mcp:ServiceConfig {
    info: {
        name: "Nordvik Studio MCP Server",
        version: "1.0.0"
    },
    sessionMode: mcp:STATELESS
}
service mcp:Service /mcp on new mcp:StreamableHttpListener(8084) {

    // ─── Retailpayer read tools (retail_agent_ops) ─────────────────────────────

    @mcp:Tool {
        description: "Get a Nordvik Studio retailpayer's record for a username (email): TIN (retailpayer identification number), name, INDIVIDUAL or BUSINESS, address, status (ACTIVE, PENDING_REGISTRATION, UNDER_AUDIT), B2B organization, and the retail agents or payroll providers the retailpayer has authorised."
    }
    remote function getRetailpayer(string username) returns Retailpayer|string {
        return findRetailpayer(username);
    }

    @mcp:Tool {
        description: "Get a retailpayer's income retail returns, newest retail year first: return id, retail year, filed date and by whom, status (FILED, ASSESSED, AMENDED, UNDER_REVIEW, CLOSED), gross income, income retail from the bands, the deductions claimed (expenses and how much each takes off the retail), retail due, retail paid (withholding + payments) and the result (positive = refund due, negative = still owed). Use it to explain how a retail amount was calculated."
    }
    remote function getReturns(string username) returns RetailReturn[]|string {
        return getReturnsOf(username);
    }

    @mcp:Tool {
        description: "Get a retailpayer's assessment notices, newest first: assessment id, return id, retail year, FINAL or CORRECTION, issued date, explanation, balance in EUR (positive = to pay, negative = refund due, 0 = settled), due date, status (OPEN, OVERDUE, PAYMENT_PLAN, DISPUTED, REFUND_DUE, SETTLED) and any payment plan."
    }
    remote function getAssessments(string username) returns Assessment[]|string {
        return getAssessmentsOf(username);
    }

    @mcp:Tool {
        description: "Get a retailpayer's refund requests: refund id, return id, retail year, amount in EUR, reason, submitted date and status (PENDING, APPROVED, REJECTED, PAID)."
    }
    remote function getRefunds(string username) returns Refund[]|string {
        return getRefundsOf(username);
    }

    @mcp:Tool {
        description: "List the deductions a retailpayer can claim on a return: code (MEDICAL, HOME_OFFICE, EDUCATION, DONATIONS, PENSION, CHILDCARE), name, what counts, the percentage of the eligible expenses that comes off the retail, and the cap per return."
    }
    remote function listDeductions() returns DeductionRule[] {
        return deductionCatalog.toArray();
    }

    @mcp:Tool {
        description: "Get upcoming filing and payment deadlines and service notices: id, FILING / PAYMENT / NOTICE, title, who it applies to, due date and description. Pass INDIVIDUAL or BUSINESS to filter, or an empty string for all."
    }
    remote function getDeadlines(string appliesTo) returns Deadline[] {
        return deadlinesFor(appliesTo);
    }

    @mcp:Tool {
        description: "For a B2B partner-organization user (retail-agent firm Ledgerline Accountants or payroll provider PayBridge Payroll): list the clients who authorised their organization — client name, TIN, city, service (RETAIL_AGENT or PAYROLL), authorisation status and date, latest return and open balance."
    }
    remote function getPartnerClients(string username) returns PartnerClient[]|string {
        return partnerClientsOf(username);
    }

    // ─── Retailpayer actions (user_action — only on the retailpayer's behalf, OBO) ─

    @mcp:Tool {
        description: "Amend one of the retailpayer's own returns by adding a missed deduction: return id, deduction code from listDeductions and the eligible expenses in EUR. The result says how much less retail is due and the refund amount the retailpayer can then request with requestRefund. Only returns from 2025 on that are not CLOSED or UNDER_REVIEW can be amended."
    }
    remote function fileAmendment(string username, string returnId, string deductionCode, decimal expensesEur) returns string {
        return amendReturn(username, returnId, deductionCode, expensesEur);
    }

    @mcp:Tool {
        description: "Set up a payment plan for one of the retailpayer's OPEN or OVERDUE assessments with a balance to pay: assessment id and 2 to 12 monthly instalments. Up to €5,000 the plan is active at once; above it a retail officer approves it."
    }
    remote function requestPaymentPlan(string username, string assessmentId, int instalments) returns string {
        return requestPaymentPlanOf(username, assessmentId, instalments);
    }

    @mcp:Tool {
        description: "Request a retail refund on one of the retailpayer's ASSESSED or AMENDED returns: return id, amount in EUR (at most the retail paid for that year) and the reason. Creates a PENDING refund request; Nordvik's refund workflow pays up to €500 automatically and sends larger amounts to a retail officer."
    }
    remote function requestRefund(string username, string returnId, decimal amountEur, string reason) returns string {
        SuccessResponse|string r = requestRefundOf(username, returnId, amountEur, reason);
        return r is string ? r : r.message;
    }

    // ─── Staff tools (retail_agent_list_assessments / update_assessment) ─────

    @mcp:Tool {
        description: "List every Nordvik Studio retailpayer with their TIN, status, authorised agents, returns and assessments. Intended for retail officers and supervisors."
    }
    remote function listAllRetailpayers() returns RetailpayerOverview[] {
        return allRetailpayers();
    }

    @mcp:Tool {
        description: "List every refund request across all retailpayers (username, name, TIN, refund id, return id, retail year, amount, reason, date, status), PENDING first. Intended for retail officers and supervisors."
    }
    remote function getAllRefunds() returns AgentRefund[] {
        return allRefunds();
    }

    @mcp:Tool {
        description: "Update an assessment's status by assessment id: OPEN, OVERDUE, PAYMENT_PLAN, DISPUTED, REFUND_DUE or SETTLED. Supervisor (manager) action."
    }
    remote function updateAssessmentStatus(string assessmentId, string status) returns string {
        return updateAssessment(assessmentId, status);
    }

    @mcp:Tool {
        description: "Update a refund request's status by refund id: PENDING, APPROVED, REJECTED or PAID. Supervisor (manager) action."
    }
    remote function updateRefund(string refundId, string status) returns string {
        return updateRefund(refundId, status);
    }
}

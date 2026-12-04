import ballerina/http;
import ballerina/io;
import wso2/icp.runtime.bridge as _;

// Nordvik Studio mock backend — REST APIs (the MCP server is in mcp_server.bal, the logic in logic.bal).
//   customer API  :8082 /retail/customer — a retailpayer's own data, keyed by the username (email) in the body
//   agent API     :8083 /retail/agent    — retail officer / supervisor views across all retailpayers
// Fronted by APIM (RetailCustomerAPI / RetailInternalAPI) and the Platform Gateway (PlatformRetail*API).

listener http:Listener customerListener = check new http:Listener(8082);
listener http:Listener agentListener = check new http:Listener(8083);

function err(string message) returns ErrorResponse => {message};

function ok(string message, string marker) returns SuccessResponse|ErrorResponse =>
    message.includes(marker) ? {message, success: true} : err(message);

service http:InterceptableService /retail/customer on customerListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Nordvik Studio customer service initialized on port 8082");
    }

    resource function get health() returns http:Ok => {body: {status: "UP"}};

    // Retailpayer: TIN, name, address, status and authorised retail agents / payroll providers
    resource function post retailpayer(@http:Payload UsernameRequest req) returns Retailpayer|ErrorResponse {
        Retailpayer|string t = findRetailpayer(req.username);
        return t is string ? err(t) : t;
    }

    resource function post 'returns(@http:Payload UsernameRequest req) returns RetailReturn[]|ErrorResponse {
        RetailReturn[]|string r = getReturnsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post 'returns/amend(@http:Payload AmendRequest req) returns SuccessResponse|ErrorResponse =>
        ok(amendReturn(req.username, req.returnId, req.deductionCode, req.expensesEur), " amended: ");

    resource function post assessments(@http:Payload UsernameRequest req) returns Assessment[]|ErrorResponse {
        Assessment[]|string r = getAssessmentsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post assessments/plan(@http:Payload PaymentPlanRequest req) returns SuccessResponse|ErrorResponse =>
        ok(requestPaymentPlanOf(req.username, req.assessmentId, req.instalments), "Payment plan PP-");

    resource function get deductions() returns DeductionRule[] => deductionCatalog.toArray();

    resource function post refunds(@http:Payload UsernameRequest req) returns Refund[]|ErrorResponse {
        Refund[]|string r = getRefundsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post refunds/submit(@http:Payload RefundSubmitRequest req) returns SuccessResponse|ErrorResponse {
        SuccessResponse|string r = requestRefundOf(req.username, req.returnId, req.amountEur, req.reason);
        return r is string ? err(r) : r;
    }

    // B2B: the clients who authorised the caller's partner organization (retail agent / payroll provider)
    resource function post partner/clients(@http:Payload UsernameRequest req) returns PartnerClient[]|ErrorResponse {
        PartnerClient[]|string r = partnerClientsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function get deadlines(string appliesTo = "") returns Deadline[] => deadlinesFor(appliesTo);
}

service http:InterceptableService /retail/agent on agentListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Nordvik Studio agent service initialized on port 8083");
    }

    resource function get health() returns http:Ok => {body: {status: "UP"}};

    // Every retailpayer with their returns and assessments
    resource function get retailpayers() returns RetailpayerOverview[] => allRetailpayers();

    resource function post assessment/update(@http:Payload AssessmentUpdateRequest req) returns SuccessResponse|ErrorResponse =>
        ok(updateAssessment(req.assessmentId, req.status), " updated to ");

    // All refund requests, PENDING first
    resource function get refunds() returns AgentRefund[] => allRefunds();

    resource function post refund/update(@http:Payload RefundUpdateRequest req) returns SuccessResponse|ErrorResponse =>
        ok(updateRefund(req.refundId, req.status), " updated to ");

    resource function get deadlines(string appliesTo = "") returns Deadline[] => deadlinesFor(appliesTo);
}

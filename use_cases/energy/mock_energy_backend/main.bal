import ballerina/http;
import ballerina/io;
import wso2/icp.runtime.bridge as _;

// Solara Energía mock backend — REST APIs (the MCP server is in mcp_server.bal, the logic in logic.bal).
//   customer API  :8082 /energy/customer — a customer's own data, keyed by the username (email) in the body
//   agent API     :8083 /energy/agent    — employee/supervisor views across all customers
// Fronted by APIM (EnergyCustomerAPI / EnergyInternalAPI) and the Platform Gateway (PlatformEnergy*API).

listener http:Listener customerListener = check new http:Listener(8082);
listener http:Listener agentListener = check new http:Listener(8083);

function err(string message) returns ErrorResponse => {message};

service http:InterceptableService /energy/customer on customerListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Solara Energía customer service initialized on port 8082");
    }

    resource function get health() returns http:Ok => {body: {status: "UP"}};

    // Account: customer details and supply points (contracts, tariffs, add-ons)
    resource function post account(@http:Payload UsernameRequest req) returns Account|ErrorResponse {
        Account|string a = findAccount(req.username);
        return a is string ? err(a) : a;
    }

    resource function post bills(@http:Payload UsernameRequest req) returns Bill[]|ErrorResponse {
        Bill[]|string r = getBillsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post readings(@http:Payload UsernameRequest req) returns MeterReading[]|ErrorResponse {
        MeterReading[]|string r = getReadingsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post readings/submit(@http:Payload ReadingSubmitRequest req) returns SuccessResponse|ErrorResponse {
        string m = submitReading(req.username, req.cups, req.reading);
        return m.includes(" recorded for ") ? {message: m, success: true} : err(m);
    }

    resource function get tariffs() returns Tariff[] => tariffCatalog.toArray();

    resource function post tariff/change(@http:Payload TariffChangeRequest req) returns SuccessResponse|ErrorResponse {
        string m = changeTariffOf(req.username, req.cups, req.tariffCode);
        return m.includes(" changed from ") ? {message: m, success: true} : err(m);
    }

    resource function post refunds(@http:Payload UsernameRequest req) returns Refund[]|ErrorResponse {
        Refund[]|string r = getRefundsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post refunds/submit(@http:Payload RefundSubmitRequest req) returns SuccessResponse|ErrorResponse {
        SuccessResponse|string r = requestRefundOf(req.username, req.billId, req.amountEur, req.reason);
        return r is string ? err(r) : r;
    }

    // B2B: add-on orders installed/operated by the caller's partner organization
    resource function post partner/orders(@http:Payload UsernameRequest req) returns PartnerOrder[]|ErrorResponse {
        PartnerOrder[]|string r = partnerOrdersOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function get outages(string city = "") returns Outage[] => outagesIn(city);
}

service http:InterceptableService /energy/agent on agentListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Solara Energía agent service initialized on port 8083");
    }

    resource function get health() returns http:Ok => {body: {status: "UP"}};

    resource function get accounts() returns Account[] => accountDatabase.toArray();

    resource function post contract/update(@http:Payload ContractUpdateRequest req) returns SuccessResponse|ErrorResponse {
        string m = updateContract(req.cups, req.status);
        return m.includes(" updated to ") ? {message: m, success: true} : err(m);
    }

    // All refund requests, PENDING first
    resource function get refunds() returns AgentRefund[] => allRefunds();

    resource function post refund/update(@http:Payload RefundUpdateRequest req) returns SuccessResponse|ErrorResponse {
        string m = updateRefund(req.refundId, req.status);
        return m.includes(" updated to ") ? {message: m, success: true} : err(m);
    }

    resource function get outages(string city = "") returns Outage[] => outagesIn(city);
}

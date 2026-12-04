import ballerina/http;
import ballerina/io;
import wso2/icp.runtime.bridge as _;

// Nordvik Studio mock backend — REST APIs (the MCP server is in mcp_server.bal, the logic in logic.bal).
//   customer API  :8082 /retail/customer — a customer's own data, keyed by the username (email) in the body
//   agent API     :8083 /retail/agent    — Returns Agent / Store Finance views across all customers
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

    // Member: member id, name, city, status (and the B2B organization for partner users)
    resource function post member(@http:Payload UsernameRequest req) returns Member|ErrorResponse {
        Member|string m = findMember(req.username);
        return m is string ? err(m) : m;
    }

    // Orders (the receipts), newest first, with each item's return status
    resource function post orders(@http:Payload UsernameRequest req) returns Order[]|ErrorResponse {
        Order[]|string r = getOrdersOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post orders/place(@http:Payload PlaceOrderRequest req) returns SuccessResponse|ErrorResponse {
        SuccessResponse|string r = placeOrderOf(req.username, req.sku, req.size);
        return r is string ? err(r) : r;
    }

    // Catalogue search: query matches name/category/colour/material, size keeps products in stock in that size
    resource function get products(string query = "", string size = "") returns Product[] =>
        searchProductsFor(query, size);

    resource function post 'returns(@http:Payload UsernameRequest req) returns ReturnRequest[]|ErrorResponse {
        ReturnRequest[]|string r = getReturnsOf(req.username);
        return r is string ? err(r) : r;
    }

    resource function post 'returns/'start(@http:Payload StartReturnRequest req) returns SuccessResponse|ErrorResponse {
        SuccessResponse|string r = startReturnOf(req.username, req.orderId, req.sku, req.reason, req.description, req.amountEur);
        return r is string ? err(r) : r;
    }

    // B2B: SwiftParcel's return pickups / Baltic Fashion Franchise's store orders
    resource function post partner/records(@http:Payload UsernameRequest req) returns PartnerRecord[]|ErrorResponse {
        PartnerRecord[]|string r = partnerRecordsOf(req.username);
        return r is string ? err(r) : r;
    }
}

service http:InterceptableService /retail/agent on agentListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }

    function init() {
        io:println("Nordvik Studio agent service initialized on port 8083");
    }

    resource function get health() returns http:Ok => {body: {status: "UP"}};

    // Every customer with their orders and returns
    resource function get orders() returns MemberOverview[] => allOrders();

    // All returns, PENDING first
    resource function get 'returns() returns AgentReturn[] => allReturns();

    resource function post 'return/update(@http:Payload ReturnUpdateRequest req) returns SuccessResponse|ErrorResponse =>
        ok(updateReturn(req.returnId, req.status), " updated to ");

    resource function get products(string query = "", string size = "") returns Product[] =>
        searchProductsFor(query, size);
}

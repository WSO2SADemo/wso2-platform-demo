import ballerina/mcp;

// Nordvik Studio MCP server (:8084 /mcp), proxied by the AI Gateway (retail-mcp) with per-tool scopes
// (mcp-authz in scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh):
//   retail_agent_ops                getMember, getOrders, getReturns, searchProducts, getPartnerRecords
//   user_action  (customer OBO)     placeOrder, startReturn
//   retail_agent_list_returns       listAllOrders, getAllReturns
//   update_return (manager)         updateReturnStatus
@mcp:ServiceConfig {
    info: {
        name: "Nordvik Studio MCP Server",
        version: "1.0.0"
    },
    sessionMode: mcp:STATELESS
}
service mcp:Service /mcp on new mcp:StreamableHttpListener(8084) {

    // ─── Customer read tools (retail_agent_ops) ─────────────────────────────

    @mcp:Tool {
        description: "Get a Nordvik Studio member's record for a username (email): member id (NV + 8 digits), name, city, country, member since, status (ACTIVE or PENDING_REGISTRATION) and, for B2B partner users, their organization."
    }
    remote function getMember(string username) returns Member|string {
        return findMember(username);
    }

    @mcp:Tool {
        description: "Get a customer's orders, newest first. The order number is the receipt a return refers to. Each order has date, ONLINE or STORE and the store, status (PLACED, DELIVERED, COLLECTED), total, and its items: SKU, name, colour, size, price paid and return status (NONE, RETURN_REQUESTED, RETURNED, RETURN_REJECTED)."
    }
    remote function getOrders(string username) returns Order[]|string {
        return getOrdersOf(username);
    }

    @mcp:Tool {
        description: "Get a customer's returns: return id, order number, SKU and item, reason (DAMAGED, WRONG_ITEM, NOT_AS_DESCRIBED, CHANGED_MIND), description, refund amount in EUR, submitted date, who collects it (SwiftParcel Logistics or In store) and status (PENDING, APPROVED, REJECTED, REFUNDED)."
    }
    remote function getReturns(string username) returns ReturnRequest[]|string {
        return getReturnsOf(username);
    }

    @mcp:Tool {
        description: "Search the Nordvik Studio catalogue. query matches product name, category, colour or material (every word must match, e.g. 'linen shirt white'); size (e.g. M, 32, 38) keeps only products in stock in that size. Either may be an empty string. Returns SKU, name, category, colour, material, price in EUR and stock per size. Use the SKU with placeOrder."
    }
    remote function searchProducts(string query, string size) returns Product[] {
        return searchProductsFor(query, size);
    }

    @mcp:Tool {
        description: "For a B2B partner-organization user: SwiftParcel Logistics users get the return pickups they collect for Nordvik; Baltic Fashion Franchise users get the orders placed in their franchise stores (Riga, Tallinn). Each record: kind, reference, order number, customer name, member id, city, items, amount, status, date."
    }
    remote function getPartnerRecords(string username) returns PartnerRecord[]|string {
        return partnerRecordsOf(username);
    }

    // ─── Customer actions (user_action — only on the customer's behalf, OBO) ─

    @mcp:Tool {
        description: "Buy one product for the customer: SKU (from searchProducts) and size. Places an ONLINE order paid with the card on file and returns the new order number. Fails if the size is sold out or does not exist."
    }
    remote function placeOrder(string username, string sku, string size) returns string {
        SuccessResponse|string r = placeOrderOf(username, sku, size);
        return r is string ? r : r.message;
    }

    @mcp:Tool {
        description: "Start a return of one item from one of the customer's own orders: order number (the receipt), SKU of the item, reason (DAMAGED, WRONG_ITEM, NOT_AS_DESCRIBED or CHANGED_MIND), a short description, and the refund amount in EUR (pass 0 for the full price paid). Checks that the order is the customer's, the item is on it and not returned already, and the amount is at most the price paid. Creates a PENDING return; Nordvik's return-refund workflow refunds up to €100 automatically and sends larger amounts to a Returns Agent."
    }
    remote function startReturn(string username, string orderId, string sku, string reason, string description,
            decimal amountEur) returns string {
        SuccessResponse|string r = startReturnOf(username, orderId, sku, reason, description, amountEur > 0d ? amountEur : ());
        return r is string ? r : r.message;
    }

    // ─── Staff tools (retail_agent_list_returns / update_return) ─────

    @mcp:Tool {
        description: "List every Nordvik Studio customer with their member id, orders (items and return status) and returns. Intended for Returns Agents and Store Finance."
    }
    remote function listAllOrders() returns MemberOverview[] {
        return allOrders();
    }

    @mcp:Tool {
        description: "List every return across all customers (username, name, member id, return id, order number, item, reason, description, amount, date, pickup, status), PENDING first. Intended for Returns Agents and Store Finance."
    }
    remote function getAllReturns() returns AgentReturn[] {
        return allReturns();
    }

    @mcp:Tool {
        description: "Update a return's status by return id: PENDING, APPROVED, REJECTED or REFUNDED. The order line follows (RETURNED, or RETURN_REJECTED). Store Finance (manager) action."
    }
    remote function updateReturnStatus(string returnId, string status) returns string {
        return updateReturn(returnId, status);
    }
}

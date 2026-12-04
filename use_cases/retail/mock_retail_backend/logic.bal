// Business logic shared by the REST services (main.bal) and the MCP server (mcp_server.bal).
// Functions return a plain string for "not found / not allowed" so both callers can pass
// it straight back (REST wraps it in ErrorResponse, MCP returns it as the tool result).
//
// Return checks are deliberately insurance-style, with NO date windows (a short demo cannot wait 30 days):
// the receipt (order) must exist and belong to the customer, the item must be on it and not returned yet,
// and the amount must be > €0 and at most the price paid. Whether it is refunded automatically (≤ €100) or
// reviewed by a Returns Agent is the return-refund workflow's decision, not the backend's.
import ballerina/time;

function today() returns string => time:utcToString(time:utcNow()).substring(0, 10);

// New order / return numbers continue after the seeded ones (in memory, so they restart with the data).
int nextId = 2001;

function newId(string prefix) returns string {
    lock {
        nextId += 1;
        return prefix + "-" + (nextId - 1).toString();
    }
}

// "€1,249" / "€42.50" — decimal:toString() would give "1.249E+3" after arithmetic.
function eur(decimal d) returns string {
    string s = (<float>d.abs().round(2)).toFixedString(2);
    string whole = s.substring(0, s.length() - 3);
    string cents = s.substring(s.length() - 2);
    string grouped = "";
    int n = whole.length();
    foreach int i in 0 ..< n {
        if i > 0 && (n - i) % 3 == 0 {
            grouped += ",";
        }
        grouped += whole[i];
    }
    return (d < 0d ? "-€" : "€") + grouped + (cents == "00" ? "" : "." + cents);
}

function noMember(string username) returns string => "No Nordvik Studio member found for username: " + username;

function findMember(string username) returns Member|string {
    Member? m = memberDatabase[username];
    return m is () ? noMember(username) : m;
}

function getOrdersOf(string username) returns Order[]|string {
    Member|string m = findMember(username);
    return m is string ? m : orderDatabase[username] ?: [];
}

function getReturnsOf(string username) returns ReturnRequest[]|string {
    Member|string m = findMember(username);
    return m is string ? m : returnDatabase[username] ?: [];
}

// query matches name, category, colour or material (case-insensitive, every word must match); size keeps only
// products with that size in stock. Both may be empty.
function searchProductsFor(string query, string size) returns Product[] {
    string[] words = from string w in re `\s+`.split(query.trim().toLowerAscii()) where w != "" select w;
    string sz = size.trim().toUpperAscii();
    return from Product p in productCatalog
        let string text = (p.name + " " + p.category + " " + p.colour + " " + p.material).toLowerAscii()
        where words.every(w => text.includes(w)) && (sz == "" || (p.stock[sz] ?: 0) > 0)
        select p;
}

function placeOrderOf(string username, string sku, string size) returns SuccessResponse|string {
    Member|string m = findMember(username);
    if m is string {
        return m;
    }
    if m?.organization is string {
        return username + " is a partner-organization user and cannot place customer orders.";
    }
    Product? p = productCatalog[sku.trim().toUpperAscii()];
    if p is () {
        return string `Unknown product ${sku}. Use searchProducts to find the SKU.`;
    }
    string sz = size.trim().toUpperAscii();
    int? units = p.stock[sz];
    if units is () {
        return string `${p.name} (${p.colour}) does not come in size ${size}. Sizes: ${string:'join(", ", ...p.stock.keys())}.`;
    }
    if units <= 0 {
        string[] inStock = from [string, int] [s, n] in p.stock.entries() where n > 0 select s;
        return string `${p.name} (${p.colour}) is sold out in size ${sz}. In stock: ${inStock.length() == 0 ? "none" : string:'join(", ", ...inStock)}.`;
    }
    p.stock[sz] = units - 1;
    string id = newId("NV");
    Order[] orders = orderDatabase[username] ?: [];
    orders.unshift({orderId: id, orderDate: today(), channel: "ONLINE", store: "Online", status: "PLACED",
        items: [{sku: p.sku, name: p.name, colour: p.colour, size: sz, priceEur: p.priceEur, returnStatus: "NONE"}],
        totalEur: p.priceEur});
    orderDatabase[username] = orders;
    return {message: string `Order ${id} placed: ${p.name} (${p.colour}, ${sz}) for ${eur(p.priceEur)}, paid with the card on file. Delivered to ${m.fullName}'s home address.`,
        success: true, id};
}

final string[] & readonly RETURN_REASONS = ["DAMAGED", "WRONG_ITEM", "NOT_AS_DESCRIBED", "CHANGED_MIND"];

// The order (receipt) + item a return refers to, after the ownership checks.
function findOrderItem(string username, string orderId, string sku) returns [Order, OrderItem]|string {
    string oid = orderId.trim().toUpperAscii();
    Order[] own = orderDatabase[username] ?: [];
    foreach Order o in own {
        if o.orderId == oid {
            foreach OrderItem it in o.items {
                if it.sku == sku.trim().toUpperAscii() {
                    return [o, it];
                }
            }
            return string `Item ${sku} is not on order ${oid}. Items: ${string:'join(", ", ...o.items.map(i => i.sku + " " + i.name))}.`;
        }
    }
    foreach Order[] others in orderDatabase {
        foreach Order o in others {
            if o.orderId == oid {
                return string `Order ${oid} does not belong to ${username}; a return needs the customer's own receipt.`;
            }
        }
    }
    return string `No order ${oid} found. ${username}'s orders: ${own.length() == 0 ? "none" : string:'join(", ", ...own.map(o => o.orderId))}.`;
}

function startReturnOf(string username, string orderId, string sku, string reason, string description, decimal? amountEur)
        returns SuccessResponse|string {
    Member|string m = findMember(username);
    if m is string {
        return m;
    }
    [Order, OrderItem]|string found = findOrderItem(username, orderId, sku);
    if found is string {
        return found;
    }
    var [o, item] = found;
    if item.returnStatus != "NONE" {
        return string `${item.name} on order ${o.orderId} cannot be returned again: its return status is ${item.returnStatus}.`;
    }
    string r = reason.trim().toUpperAscii();
    if RETURN_REASONS.indexOf(r) is () {
        return string `Unknown reason ${reason}. Reasons: ${string:'join(", ", ...RETURN_REASONS)}.`;
    }
    decimal amount = amountEur ?: item.priceEur;
    if amount <= 0d || amount > item.priceEur {
        return string `The refund amount must be more than €0 and at most the ${eur(item.priceEur)} paid for ${item.name}.`;
    }
    string id = newId("RET");
    string pickupBy = o.channel == "ONLINE" ? SWIFTPARCEL : "In store";
    ReturnRequest[] rs = returnDatabase[username] ?: [];
    rs.unshift({returnId: id, orderId: o.orderId, sku: item.sku, itemName: item.name, reason: r, description,
        amountEur: amount, submittedDate: today(), pickupBy, status: "PENDING"});
    returnDatabase[username] = rs;
    item.returnStatus = "RETURN_REQUESTED";
    return {message: string `Return ${id} for ${item.name} (${eur(amount)}) on order ${o.orderId} submitted and pending review. ${
        pickupBy == SWIFTPARCEL ? "SwiftParcel Logistics will collect the parcel." : "Bring the item to any Nordvik store."}`,
        success: true, id};
}

function partnerRecordsOf(string username) returns PartnerRecord[]|string {
    Member|string m = findMember(username);
    if m is string {
        return m;
    }
    string? org = m?.organization;
    if org is () {
        return username + " is not a partner-organization user.";
    }
    PartnerRecord[] out = [];
    foreach [string, Member] [u, c] in memberDatabase.entries() {
        if org == SWIFTPARCEL {
            foreach ReturnRequest r in returnDatabase[u] ?: [] {
                if r.pickupBy == SWIFTPARCEL {
                    out.push({kind: "RETURN_PICKUP", reference: r.returnId, orderId: r.orderId, customerName: c.fullName,
                        memberId: c.memberId, city: c.city, items: r.itemName, amountEur: r.amountEur, status: r.status,
                        date: r.submittedDate});
                }
            }
        } else if org == BALTIC {
            foreach Order o in orderDatabase[u] ?: [] {
                if o.store.includes(BALTIC) {
                    out.push({kind: "FRANCHISE_ORDER", reference: o.orderId, orderId: o.orderId, customerName: c.fullName,
                        memberId: c.memberId, city: c.city,
                        items: string:'join(", ", ...o.items.map(i => i.name + " (" + i.colour + ", " + i.size + ")")),
                        amountEur: o.totalEur, status: o.status, date: o.orderDate});
                }
            }
        }
    }
    return out;
}

function allOrders() returns MemberOverview[] =>
    from Member m in memberDatabase
    where m?.organization is ()
    select {...m, orders: orderDatabase[m.username] ?: [], 'returns: returnDatabase[m.username] ?: []};

final string[] & readonly RETURN_STATUSES = ["PENDING", "APPROVED", "REJECTED", "REFUNDED"];

function allReturns() returns AgentReturn[] {
    AgentReturn[] pending = [];
    AgentReturn[] others = [];
    foreach [string, ReturnRequest[]] [username, rs] in returnDatabase.entries() {
        Member? m = memberDatabase[username];
        foreach ReturnRequest r in rs {
            AgentReturn ar = {username, fullName: m?.fullName ?: username, memberId: m?.memberId ?: "", ...r};
            if r.status == "PENDING" {
                pending.push(ar);
            } else {
                others.push(ar);
            }
        }
    }
    pending.push(...others);
    return pending;
}

function updateReturn(string returnId, string status) returns string {
    string st = status.trim().toUpperAscii();
    if RETURN_STATUSES.indexOf(st) is () {
        return "Invalid status " + status + ". Valid: " + string:'join(", ", ...RETURN_STATUSES);
    }
    foreach [string, ReturnRequest[]] [username, rs] in returnDatabase.entries() {
        foreach ReturnRequest r in rs {
            if r.returnId == returnId.trim().toUpperAscii() {
                r.status = st;
                // keep the order line in step, so a refunded item cannot be returned twice
                [Order, OrderItem]|string found = findOrderItem(username, r.orderId, r.sku);
                if found is [Order, OrderItem] {
                    found[1].returnStatus = st == "REJECTED" ? "RETURN_REJECTED"
                        : st == "PENDING" ? "RETURN_REQUESTED" : "RETURNED";
                }
                string name = (memberDatabase[username]?.fullName) ?: username;
                return string `Return ${r.returnId} (${name}, ${r.itemName}, ${eur(r.amountEur)}) updated to ${st}.`;
            }
        }
    }
    return "Return not found: " + returnId;
}

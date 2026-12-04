// Nordvik Studio mock backend — domain types (see use_cases/retail/DESIGN.md).
// Every member is keyed by the email IS issues as their username, so a logged-in
// user's lookups (customer portal, agents, return-refund workflow) find their own data.
// Deliberately small: orders and returns only — no deliveries, exchanges, loyalty or date windows.

public type Member record {|
    string username;
    string memberId;         // "NV" + 8 digits
    string fullName;
    string city;
    string country;
    string memberSince;      // yyyy-mm-dd
    string status;           // "ACTIVE" | "PENDING_REGISTRATION"
    // B2B: set for partner-organization users (IS child orgs "SwiftParcel Logistics",
    // "Baltic Fashion Franchise"); unset for customers.
    string organization?;
|};

// A product in the catalogue. Each colour is its own SKU; stock is per size.
public type Product record {|
    string sku;
    string name;
    string category;         // "T-shirts" | "Shirts" | "Jeans" | "Knitwear" | "Coats & jackets" | "Shoes" | "Accessories"
    string colour;
    string material;
    decimal priceEur;
    map<int> stock;          // size → units in stock (0 = sold out in that size)
|};

public type OrderItem record {|
    string sku;
    string name;
    string colour;
    string size;
    decimal priceEur;        // what the customer paid for it
    string returnStatus;     // "NONE" | "RETURN_REQUESTED" | "RETURNED" | "RETURN_REJECTED"
|};

// An order — also the receipt a return refers to (the order number).
public type Order record {|
    string orderId;          // "NV-" + 4 digits
    string orderDate;
    string channel;          // "ONLINE" | "STORE"
    string store;            // "Online" | the store, e.g. "Nordvik Stockholm Drottninggatan", "Riga (Baltic Fashion Franchise)"
    string status;           // "PLACED" | "DELIVERED" | "COLLECTED"
    OrderItem[] items;
    decimal totalEur;
|};

// A return of one item of an order — the "claim" of this use case. Refunds up to the return-refund
// workflow's autoApproveLimit (€100) are approved automatically, larger ones go to a Returns Agent.
public type ReturnRequest record {|
    string returnId;         // "RET-" + digits
    string orderId;
    string sku;
    string itemName;
    string reason;           // "DAMAGED" | "WRONG_ITEM" | "NOT_AS_DESCRIBED" | "CHANGED_MIND"
    string description;
    decimal amountEur;
    string submittedDate;
    string pickupBy;         // "SwiftParcel Logistics" (online orders) | "In store"
    string status;           // "PENDING" | "APPROVED" | "REJECTED" | "REFUNDED"
|};

// A return plus its customer, for the employee "all returns" view.
public type AgentReturn record {|
    string username;
    string fullName;
    string memberId;
    *ReturnRequest;
|};

// A customer with their orders and returns, for the employee "all orders" view.
public type MemberOverview record {|
    *Member;
    Order[] orders;
    ReturnRequest[] 'returns;
|};

// What a B2B partner sees: SwiftParcel Logistics the return pickups it collects,
// Baltic Fashion Franchise the orders placed in its franchise stores.
public type PartnerRecord record {|
    string kind;             // "RETURN_PICKUP" | "FRANCHISE_ORDER"
    string reference;        // return id or order id
    string orderId;
    string customerName;
    string memberId;
    string city;
    string items;            // e.g. "Wool Blend Coat (Camel, M)"
    decimal amountEur;
    string status;
    string date;
|};

// Request types
public type UsernameRequest record {|
    string username;
|};

public type PlaceOrderRequest record {|
    string username;
    string sku;
    string size;
|};

public type StartReturnRequest record {|
    string username;
    string orderId;
    string sku;
    string reason;
    string description;
    decimal? amountEur = ();  // default: the price paid for the item
|};

public type ReturnUpdateRequest record {|
    string returnId;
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

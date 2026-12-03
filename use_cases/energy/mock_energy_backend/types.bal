// Solara Energía mock backend — domain types (see use_cases/energy/DESIGN.md).
// Every customer is keyed by the email IS issues as their username, so a logged-in
// user's lookups (customer portal, agents, refund workflow) find their own data.

// An add-on contracted on a supply point, installed/operated by a B2B partner org.
public type Addon record {|
    string addonType;        // "SOLAR" | "EV_CHARGER"
    string partner;          // B2B org that installs/operates it: "SolTech Instaladores" | "VoltCharge"
    string status;           // "ORDERED" | "INSTALLED" | "ACTIVE"
    string since;            // order or activation date (yyyy-mm-dd)
    decimal capacityKw;      // panel peak power or charger power
|};

// A supply point (CUPS = Spanish universal supply-point code) with its contract.
public type SupplyPoint record {|
    string cups;
    string energyType;       // "ELECTRICITY" | "GAS"
    string address;
    string city;
    string postcode;
    string tariffCode;       // see tariffCatalog
    decimal contractedPowerKw; // electricity only (0 for gas)
    string status;           // "ACTIVE" | "SUSPENDED" | "PENDING_SWITCH" | "TERMINATED"
    Addon[] addons;
|};

public type Account record {|
    string username;
    string customerId;
    string fullName;
    string segment;          // "RESIDENTIAL" | "BUSINESS"
    boolean socialBonus;     // vulnerable consumer discount ("bono social")
    // B2B: set for partner-organization users (IS child orgs "SolTech Instaladores",
    // "VoltCharge") — their company's business supply; unset for residential customers.
    string organization?;
    SupplyPoint[] supplyPoints;
|};

public type Bill record {|
    string billId;
    string cups;
    string energyType;
    string periodStart;
    string periodEnd;
    decimal consumptionKwh;
    boolean estimated;       // true = based on an estimated meter reading
    decimal amountEur;       // incl. 21% VAT
    string dueDate;
    string status;           // "PAID" | "DUE" | "OVERDUE" | "DISPUTED"
|};

public type MeterReading record {|
    string cups;
    string date;
    decimal value;
    string unit;             // "kWh" (electricity) | "m3" (gas)
    string 'source;          // "ACTUAL" | "ESTIMATED" | "CUSTOMER"
|};

public type Tariff record {|
    string code;
    string name;
    string energyType;
    string description;
    decimal fixedMonthlyEur;
    decimal energyPriceEur;      // €/kWh (peak price for time-of-use tariffs)
    decimal offPeakPriceEur;     // €/kWh off-peak (= energyPriceEur when flat)
    decimal surplusCompensationEur; // €/kWh paid for solar surplus (0 when n/a)
|};

// A refund request on a bill — the "claim" of this use case. Requests up to the refund
// workflow's autoApproveLimit are approved automatically, larger ones go to a human.
public type Refund record {|
    string refundId;
    string billId;
    string cups;
    decimal amountEur;
    string reason;
    string submittedDate;
    string status;           // "PENDING" | "APPROVED" | "REJECTED" | "PAID"
|};

// A refund plus its customer's username, for the employee "all refunds" view.
public type AgentRefund record {|
    string username;
    string fullName;
    string refundId;
    string billId;
    string cups;
    decimal amountEur;
    string reason;
    string submittedDate;
    string status;
|};

public type Outage record {|
    string outageId;
    string city;
    string[] postcodes;
    string energyType;
    string status;           // "ONGOING" | "PLANNED" | "RESOLVED"
    string startedAt;
    string estimatedRestore;
    string description;
|};

// An add-on order as seen by the B2B partner that installs/operates it.
public type PartnerOrder record {|
    string customerName;
    string city;
    string cups;
    string addonType;
    string status;
    string since;
    decimal capacityKw;
|};

// Request types
public type UsernameRequest record {|
    string username;
|};

public type ReadingSubmitRequest record {|
    string username;
    string cups;
    decimal reading;
|};

public type TariffChangeRequest record {|
    string username;
    string cups;
    string tariffCode;
|};

public type RefundSubmitRequest record {|
    string username;
    string billId;
    decimal amountEur;
    string reason;
|};

public type ContractUpdateRequest record {|
    string cups;
    string status;
|};

public type RefundUpdateRequest record {|
    string refundId;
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

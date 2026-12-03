// Business logic shared by the REST services (main.bal) and the MCP server (mcp_server.bal).
// Functions return a plain string for "not found / not allowed" so both callers can pass
// it straight back (REST wraps it in ErrorResponse, MCP returns it as the tool result).
import ballerina/time;

function today() returns string => time:utcToString(time:utcNow()).substring(0, 10);

function newId(string prefix) returns string => prefix + "-" + time:utcNow()[0].toString();

function noAccount(string username) returns string => "No Solara Energía account found for username: " + username;

function findAccount(string username) returns Account|string {
    Account? a = accountDatabase[username];
    return a is () ? noAccount(username) : a;
}

function findSupplyPoint(Account a, string cups) returns SupplyPoint|string {
    foreach SupplyPoint sp in a.supplyPoints {
        if sp.cups == cups {
            return sp;
        }
    }
    return string `Supply point ${cups} does not belong to ${a.username}. Their supply points: ${
        string:'join(", ", ...a.supplyPoints.map(sp => sp.cups + " (" + sp.energyType + ")"))}`;
}

function getBillsOf(string username) returns Bill[]|string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    return billDatabase[username] ?: [];
}

function getReadingsOf(string username) returns MeterReading[]|string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    return readingDatabase[username] ?: [];
}

function getRefundsOf(string username) returns Refund[]|string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    return refundDatabase[username] ?: [];
}

function outagesIn(string city) returns Outage[] {
    string c = city.trim().toLowerAscii();
    if c == "" || c == "all" {
        return outageDatabase;
    }
    return from Outage o in outageDatabase where o.city.toLowerAscii() == c select o;
}

// Records a customer meter reading. When the latest reading on that supply point was ESTIMATED,
// also works out how much the estimated bill overcharged (or undercharged) the customer.
function submitReading(string username, string cups, decimal reading) returns string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    SupplyPoint|string sp = findSupplyPoint(a, cups);
    if sp is string {
        return sp;
    }
    MeterReading[] all = readingDatabase[username] ?: [];
    MeterReading[] mine = from MeterReading r in all where r.cups == cups select r;
    MeterReading? lastActual = ();
    MeterReading? latest = mine.length() > 0 ? mine[mine.length() - 1] : ();
    foreach MeterReading r in mine {
        if r.'source != "ESTIMATED" {
            lastActual = r;
        }
    }
    if lastActual is MeterReading && reading < lastActual.value {
        return string `Reading ${reading} is lower than the last actual reading ${lastActual.value} ${lastActual.unit} on ${lastActual.date} — please check the meter.`;
    }
    string unit = sp.energyType == "GAS" ? "m3" : "kWh";
    all.push({cups, date: today(), value: reading, unit, 'source: "CUSTOMER"});
    readingDatabase[username] = all;

    string msg = string `Reading ${reading} ${unit} recorded for ${cups}.`;
    if latest is MeterReading && latest.'source == "ESTIMATED" && lastActual is MeterReading {
        decimal diff = latest.value - reading;   // estimated minus real, in the meter's unit
        decimal kwh = sp.energyType == "GAS" ? diff * GAS_KWH_PER_M3 : diff;
        decimal price = (tariffCatalog[sp.tariffCode]?.energyPriceEur) ?: 0;
        decimal eur = (kwh * price * VAT).round(2);
        string billId = "";
        foreach Bill b in billDatabase[username] ?: [] {
            if b.cups == cups && b.estimated {
                billId = b.billId;
                break;
            }
        }
        if eur > 0d {
            msg += string ` The last bill${billId == "" ? "" : " (" + billId + ")"} used an ESTIMATED reading of ${latest.value} ${unit}, ${diff} ${unit} more than the real one: you were overcharged about €${eur} (incl. VAT). You can request a refund of €${eur} for that bill.`;
        } else if eur < 0d {
            msg += string ` The last bill used an ESTIMATED reading of ${latest.value} ${unit}, lower than the real one: about €${-eur} will be added to the next bill.`;
        }
    }
    return msg;
}

function changeTariffOf(string username, string cups, string tariffCode) returns string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    SupplyPoint|string sp = findSupplyPoint(a, cups);
    if sp is string {
        return sp;
    }
    Tariff? t = tariffCatalog[tariffCode];
    if t is () {
        return string `Unknown tariff ${tariffCode}. Tariffs: ${string:'join(", ", ...tariffCatalog.keys())}`;
    }
    if t.energyType != sp.energyType {
        return string `Tariff ${t.name} is for ${t.energyType}, but ${cups} is a ${sp.energyType} supply point.`;
    }
    if sp.status != "ACTIVE" {
        return string `Cannot change the tariff: supply point ${cups} is ${sp.status}.`;
    }
    if sp.tariffCode == tariffCode {
        return string `${cups} is already on ${t.name}.`;
    }
    string old = sp.tariffCode;
    sp.tariffCode = tariffCode;
    return string `Tariff for ${cups} changed from ${old} to ${t.name} (${tariffCode}), effective from the next billing period.`;
}

function requestRefundOf(string username, string billId, decimal amountEur, string reason) returns SuccessResponse|string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    Bill? bill = ();
    foreach Bill b in billDatabase[username] ?: [] {
        if b.billId == billId {
            bill = b;
        }
    }
    if bill is () {
        return string `Bill ${billId} not found for ${username}.`;
    }
    if amountEur <= 0d || amountEur > bill.amountEur {
        return string `The refund amount must be more than €0 and at most the bill amount €${bill.amountEur}.`;
    }
    Refund[] refunds = refundDatabase[username] ?: [];
    foreach Refund r in refunds {
        if r.billId == billId && r.status == "PENDING" {
            return string `Bill ${billId} already has a pending refund request (${r.refundId}).`;
        }
    }
    string id = newId("REF");
    refunds.unshift({refundId: id, billId, cups: bill.cups, amountEur, reason, submittedDate: today(), status: "PENDING"});
    refundDatabase[username] = refunds;
    return {message: string `Refund request ${id} for €${amountEur} on bill ${billId} submitted and pending review.`, success: true, id};
}

function partnerOrdersOf(string username) returns PartnerOrder[]|string {
    Account|string a = findAccount(username);
    if a is string {
        return a;
    }
    string? org = a?.organization;
    if org is () {
        return username + " is not a partner-organization user.";
    }
    PartnerOrder[] orders = [];
    foreach Account c in accountDatabase {
        foreach SupplyPoint sp in c.supplyPoints {
            foreach Addon ad in sp.addons {
                if ad.partner == org {
                    orders.push({customerName: c.fullName, city: sp.city, cups: sp.cups, addonType: ad.addonType,
                        status: ad.status, since: ad.since, capacityKw: ad.capacityKw});
                }
            }
        }
    }
    return orders;
}

final string[] & readonly CONTRACT_STATUSES = ["ACTIVE", "SUSPENDED", "PENDING_SWITCH", "TERMINATED"];
final string[] & readonly REFUND_STATUSES = ["PENDING", "APPROVED", "REJECTED", "PAID"];

function updateContract(string cups, string status) returns string {
    if CONTRACT_STATUSES.indexOf(status) is () {
        return "Invalid status " + status + ". Valid: " + string:'join(", ", ...CONTRACT_STATUSES);
    }
    foreach Account a in accountDatabase {
        foreach SupplyPoint sp in a.supplyPoints {
            if sp.cups == cups {
                sp.status = status;   // B2B users sharing a business supply see it too
                return string `Contract for supply point ${cups} (${a.fullName}) updated to ${status}.`;
            }
        }
    }
    return "Supply point not found: " + cups;
}

function allRefunds() returns AgentRefund[] {
    AgentRefund[] pending = [];
    AgentRefund[] others = [];
    foreach [string, Refund[]] [username, refunds] in refundDatabase.entries() {
        string name = (accountDatabase[username]?.fullName) ?: username;
        foreach Refund r in refunds {
            AgentRefund ar = {username, fullName: name, refundId: r.refundId, billId: r.billId, cups: r.cups,
                amountEur: r.amountEur, reason: r.reason, submittedDate: r.submittedDate, status: r.status};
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

function updateRefund(string refundId, string status) returns string {
    if REFUND_STATUSES.indexOf(status) is () {
        return "Invalid status " + status + ". Valid: " + string:'join(", ", ...REFUND_STATUSES);
    }
    foreach Refund[] refunds in refundDatabase {
        foreach Refund r in refunds {
            if r.refundId == refundId {
                r.status = status;
                return string `Refund ${refundId} updated to ${status}.`;
            }
        }
    }
    return "Refund not found: " + refundId;
}

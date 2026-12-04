// Business logic shared by the REST services (main.bal) and the MCP server (mcp_server.bal).
// Functions return a plain string for "not found / not allowed" so both callers can pass
// it straight back (REST wraps it in ErrorResponse, MCP returns it as the tool result).
import ballerina/time;

// Fill every seeded return's derived amounts from the rules (bands, deduction rates and caps).
function init() {
    foreach RetailReturn[] rs in returnDatabase {
        foreach RetailReturn r in rs {
            recomputeReturn(r);
        }
    }
}

function today() returns string => time:utcToString(time:utcNow()).substring(0, 10);

function newId(string prefix) returns string => prefix + "-" + time:utcNow()[0].toString();

// "€9,300" / "€42.50" / "-€180" — decimal:toString() would give "9.30E+3" after arithmetic.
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

function noRetailpayer(string username) returns string => "No Nordvik Studio retailpayer record found for username: " + username;

// Income retail on a gross income, marginally over RETAIL_BANDS.
function incomeRetail(decimal gross) returns decimal {
    decimal retail = 0;
    foreach int i in 0 ..< RETAIL_BANDS.length() {
        var [lower, rate] = RETAIL_BANDS[i];
        decimal upper = i + 1 < RETAIL_BANDS.length() ? RETAIL_BANDS[i + 1][0] : gross;
        if gross > lower {
            decimal top = gross < upper ? gross : upper;
            retail += (top - lower) * rate / 100;
        }
    }
    return retail.round(2);
}

function creditFor(string code, decimal expensesEur) returns decimal {
    DeductionRule? rule = deductionCatalog[code];
    if rule is () {
        return 0;
    }
    decimal c = (expensesEur * rule.ratePercent / 100).round(2);
    return c > rule.maxCreditEur ? rule.maxCreditEur : c;
}

function recomputeReturn(RetailReturn r) {
    r.incomeRetailEur = incomeRetail(r.grossIncomeEur);
    decimal credits = 0;
    foreach ClaimedDeduction d in r.deductions {
        d.creditEur = creditFor(d.code, d.expensesEur);
        credits += d.creditEur;
    }
    decimal due = r.incomeRetailEur - credits;
    r.retailDueEur = due < 0d ? 0 : due;
    r.resultEur = r.retailPaidEur - r.retailDueEur;
}

function findRetailpayer(string username) returns Retailpayer|string {
    Retailpayer? t = retailpayerDatabase[username];
    return t is () ? noRetailpayer(username) : t;
}

function findReturn(string username, string returnId) returns RetailReturn|string {
    RetailReturn[] rs = returnDatabase[username] ?: [];
    foreach RetailReturn r in rs {
        if r.returnId == returnId {
            return r;
        }
    }
    return string `Return ${returnId} does not belong to ${username}. Their returns: ${
        rs.length() == 0 ? "none" : string:'join(", ", ...rs.map(r => r.returnId + " (" + r.retailYear.toString() + ", " + r.status + ")"))}`;
}

function getReturnsOf(string username) returns RetailReturn[]|string {
    Retailpayer|string t = findRetailpayer(username);
    return t is string ? t : returnDatabase[username] ?: [];
}

function getAssessmentsOf(string username) returns Assessment[]|string {
    Retailpayer|string t = findRetailpayer(username);
    return t is string ? t : assessmentDatabase[username] ?: [];
}

function getRefundsOf(string username) returns Refund[]|string {
    Retailpayer|string t = findRetailpayer(username);
    return t is string ? t : refundDatabase[username] ?: [];
}

function deadlinesFor(string appliesTo) returns Deadline[] {
    string a = appliesTo.trim().toUpperAscii();
    if a == "" || a == "ALL" {
        return deadlineDatabase;
    }
    return from Deadline d in deadlineDatabase where d.appliesTo == a || d.appliesTo == "ALL" select d;
}

// Adds a missed deduction to a return (or more expenses to one already claimed) and works out how
// much the retail goes down — the amount the retailpayer can then request as a refund.
function amendReturn(string username, string returnId, string deductionCode, decimal expensesEur) returns string {
    Retailpayer|string t = findRetailpayer(username);
    if t is string {
        return t;
    }
    RetailReturn|string r = findReturn(username, returnId);
    if r is string {
        return r;
    }
    string code = deductionCode.trim().toUpperAscii();
    DeductionRule? rule = deductionCatalog[code];
    if rule is () {
        return string `Unknown deduction ${deductionCode}. Deductions: ${string:'join(", ", ...deductionCatalog.keys())}`;
    }
    if expensesEur <= 0d {
        return "The expenses must be more than €0.";
    }
    if r.retailYear < OLDEST_AMENDABLE_YEAR || r.status == "CLOSED" {
        return string `Return ${returnId} (${r.retailYear}) is closed and can no longer be amended; returns from ${OLDEST_AMENDABLE_YEAR} on can.`;
    }
    if r.status == "UNDER_REVIEW" {
        return string `Return ${returnId} is under review by a retail officer and cannot be amended online right now.`;
    }
    decimal before = r.retailDueEur;
    ClaimedDeduction? existing = ();
    foreach ClaimedDeduction d in r.deductions {
        if d.code == code {
            existing = d;
        }
    }
    if existing is ClaimedDeduction {
        existing.expensesEur += expensesEur;
    } else {
        r.deductions.push({code, expensesEur, creditEur: 0});
    }
    recomputeReturn(r);
    decimal saved = before - r.retailDueEur;
    if r.status != "FILED" {
        r.status = "AMENDED";
    }
    string msg = string `Return ${returnId} (${r.retailYear}) amended: ${rule.name} ${eur(expensesEur)} → ${rule.ratePercent}% = ${
        eur(saved)} less retail${saved < (expensesEur * rule.ratePercent / 100).round(2) ? " (capped at " + eur(rule.maxCreditEur) + " for this deduction)" : ""}. Retail due ${
        eur(before)} → ${eur(r.retailDueEur)}; paid ${eur(r.retailPaidEur)}.`;
    // refunds already requested on this return (not rejected) are not owed twice
    decimal requested = 0;
    foreach Refund x in refundDatabase[username] ?: [] {
        if x.returnId == returnId && x.status != "REJECTED" {
            requested += x.amountEur;
        }
    }
    decimal owed = r.resultEur - requested;
    if owed > 0d {
        msg += string ` You can request a refund of ${eur(owed)} for return ${returnId}${
            requested > 0d ? " (" + eur(requested) + " already requested)" : ""}.`;
    }
    return msg;
}

function addMonth(string yyyyMmDd, int day) returns string {
    int y = checkpanic int:fromString(yyyyMmDd.substring(0, 4));
    int m = checkpanic int:fromString(yyyyMmDd.substring(5, 7)) + 1;
    if m > 12 {
        m = 1;
        y += 1;
    }
    return string `${y}-${m < 10 ? "0" : ""}${m}-${day < 10 ? "0" : ""}${day}`;
}

function requestPaymentPlanOf(string username, string assessmentId, int instalments) returns string {
    Retailpayer|string t = findRetailpayer(username);
    if t is string {
        return t;
    }
    Assessment? found = ();
    foreach Assessment a in assessmentDatabase[username] ?: [] {
        if a.assessmentId == assessmentId {
            found = a;
        }
    }
    if found is () {
        return string `Assessment ${assessmentId} not found for ${username}.`;
    }
    if found.balanceEur <= 0d {
        return string `Assessment ${assessmentId} has nothing to pay (balance ${eur(found.balanceEur)}).`;
    }
    if found.status != "OPEN" && found.status != "OVERDUE" {
        return string `Cannot set up a payment plan: assessment ${assessmentId} is ${found.status}.`;
    }
    if instalments < 2 || instalments > 12 {
        return "A payment plan has 2 to 12 monthly instalments.";
    }
    decimal monthly = (found.balanceEur / <decimal>instalments).round(2);
    boolean auto = found.balanceEur <= PLAN_AUTO_LIMIT_EUR;
    string id = newId("PP");
    found.paymentPlan = {planId: id, instalments, monthlyEur: monthly, firstDueDate: addMonth(today(), 15),
        status: auto ? "ACTIVE" : "REQUESTED"};
    found.status = "PAYMENT_PLAN";
    return auto
        ? string `Payment plan ${id} is active: ${eur(found.balanceEur)} for assessment ${assessmentId} in ${instalments} monthly instalments of ${eur(monthly)}, the first on ${addMonth(today(), 15)}. No late-payment interest while the plan is kept.`
        : string `Payment plan ${id} requested: ${eur(found.balanceEur)} is above ${eur(PLAN_AUTO_LIMIT_EUR)}, so a retail officer will approve the ${instalments} instalments of ${eur(monthly)}.`;
}

final string[] & readonly REFUNDABLE_RETURN_STATUSES = ["ASSESSED", "AMENDED"];

function requestRefundOf(string username, string returnId, decimal amountEur, string reason) returns SuccessResponse|string {
    Retailpayer|string t = findRetailpayer(username);
    if t is string {
        return t;
    }
    RetailReturn|string r = findReturn(username, returnId);
    if r is string {
        return r;
    }
    if REFUNDABLE_RETURN_STATUSES.indexOf(r.status) is () {
        return string `Return ${returnId} is ${r.status}; a refund can be requested once it is ASSESSED or AMENDED.`;
    }
    if amountEur <= 0d || amountEur > r.retailPaidEur {
        return string `The refund amount must be more than €0 and at most the retail paid for ${r.retailYear}, ${eur(r.retailPaidEur)}.`;
    }
    Refund[] refunds = refundDatabase[username] ?: [];
    foreach Refund x in refunds {
        if x.returnId == returnId && x.status == "PENDING" {
            return string `Return ${returnId} already has a pending refund request (${x.refundId}).`;
        }
    }
    string id = newId("REF");
    refunds.unshift({refundId: id, returnId, retailYear: r.retailYear, amountEur, reason, submittedDate: today(), status: "PENDING"});
    refundDatabase[username] = refunds;
    return {message: string `Refund request ${id} for ${eur(amountEur)} on return ${returnId} (${r.retailYear}) submitted and pending review.`, success: true, id};
}

function partnerClientsOf(string username) returns PartnerClient[]|string {
    Retailpayer|string t = findRetailpayer(username);
    if t is string {
        return t;
    }
    string? org = t?.organization;
    if org is () {
        return username + " is not a partner-organization user.";
    }
    PartnerClient[] clients = [];
    foreach Retailpayer c in retailpayerDatabase {
        foreach AgentAuthorisation au in c.authorisedAgents {
            if au.partner == org {
                RetailReturn[] rs = returnDatabase[c.username] ?: [];
                decimal open = 0;
                foreach Assessment a in assessmentDatabase[c.username] ?: [] {
                    if a.balanceEur > 0d {
                        open += a.balanceEur;
                    }
                }
                clients.push({clientName: c.fullName, tin: c.tin, city: c.city, 'service: au.'service, status: au.status,
                    since: au.since, latestReturn: rs.length() == 0 ? "none" : rs[0].retailYear.toString() + " " + rs[0].status,
                    openBalanceEur: open});
            }
        }
    }
    return clients;
}

function allRetailpayers() returns RetailpayerOverview[] =>
    from Retailpayer t in retailpayerDatabase
    select {...t, retailReturns: returnDatabase[t.username] ?: [], assessments: assessmentDatabase[t.username] ?: []};

final string[] & readonly ASSESSMENT_STATUSES = ["OPEN", "OVERDUE", "PAYMENT_PLAN", "DISPUTED", "REFUND_DUE", "SETTLED"];
final string[] & readonly REFUND_STATUSES = ["PENDING", "APPROVED", "REJECTED", "PAID"];

function updateAssessment(string assessmentId, string status) returns string {
    if ASSESSMENT_STATUSES.indexOf(status) is () {
        return "Invalid status " + status + ". Valid: " + string:'join(", ", ...ASSESSMENT_STATUSES);
    }
    foreach [string, Assessment[]] [username, list] in assessmentDatabase.entries() {
        foreach Assessment a in list {
            if a.assessmentId == assessmentId {
                a.status = status;
                string name = (retailpayerDatabase[username]?.fullName) ?: username;
                return string `Assessment ${assessmentId} (${name}, ${a.retailYear}) updated to ${status}.`;
            }
        }
    }
    return "Assessment not found: " + assessmentId;
}

function allRefunds() returns AgentRefund[] {
    AgentRefund[] pending = [];
    AgentRefund[] others = [];
    foreach [string, Refund[]] [username, refunds] in refundDatabase.entries() {
        Retailpayer? t = retailpayerDatabase[username];
        foreach Refund r in refunds {
            AgentRefund ar = {username, fullName: t?.fullName ?: username, tin: t?.tin ?: "", refundId: r.refundId,
                returnId: r.returnId, retailYear: r.retailYear, amountEur: r.amountEur, reason: r.reason,
                submittedDate: r.submittedDate, status: r.status};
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

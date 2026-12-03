// Civica Tax Agency mock data (in memory, reset on every restart).
//
// Login users (provisioned in IS by setup-is-identity-resources.sh from identity.json) are keyed by the
// email IS uses as their username; the rest are demo taxpayers for the employee "all taxpayers" view.
// incomeTaxEur / creditEur / taxDueEur / resultEur are recomputed from the rules at start-up
// (logic.bal init), so the seeds below only have to get grossIncome, expenses and taxPaid right.
//
// Demo stories built into the data (see openapi-specs.md):
//  * sam@gmail.com — 2025 return TR-2025-1001 ASSESSED, tax €9,300 = paid, nothing due.
//    "I forgot €2,000 of medical expenses" → fileAmendment (OBO, user_action) → 15% = €300 less tax →
//    requestRefund €300 (≤ €500, approved automatically). "I forgot my home office — €8,000 of costs" →
//    30% = €2,400 (→ tax officer review in ICP, then Revenue Finance).
//    2024 correction AS-2024-0877: €1,200 to pay by 15 Dec 2026 → requestPaymentPlan (OBO).
//    Has asked Ledgerline Accountants to act for him (REQUESTED).
//  * pam@gmail.com — February payment debited twice: PENDING €180 refund REF-1002 (human review example).
//  * manager@ctax.demo.choreolabs.com — also a taxpayer (SSO showcase); return filed by Ledgerline; a REJECTED refund.
//  * mark.taylor@example.com — new taxpayer from the wallet (VC) sign-up: PENDING_REGISTRATION, no returns.
//  * B2B: Ledgerline Accountants users see the clients who authorised the firm; PayBridge Payroll users
//    see the employees whose withholding the firm submits (getPartnerClients).
//  * Deadlines: 2025 amendments close 31 Dec 2026; 2026 returns due 30 Jun 2027; online-filing maintenance notice.
//  * "$googleDemoUser" — the demo presenter's own Gmail (credentials.json demoUsers.googleUser): return filed
//    by Ledgerline, €150 education refund PAID. setup-is-identity-resources.sh creates the matching local IS
//    user that "Sign in with Google" links to; logic.bal init() re-keys this data to that address (default
//    rami.desilva@gmail.com, see rekeyGoogleDemoUser below).

// The demo presenter's Gmail address and display name (credentials.json demoUsers.googleUser /
// googleUserName, rendered into Config.toml / the ConfigMap). Empty address = the default, rami.desilva@gmail.com.
configurable string googleDemoUser = "rami.desilva@gmail.com";
configurable string googleDemoUserName = "";
const GOOGLE_DEMO_KEY = "$googleDemoUser";

// Re-key the GOOGLE_DEMO_KEY entries to googleDemoUser, (default rami.desilva@gmail.com) (called by init()).
function rekeyGoogleDemoUser() {
    string email = googleDemoUser.trim().toLowerAscii();
    if email == "" {
        email = "rami.desilva@gmail.com";
    }
    Taxpayer? taxpayer = taxpayerDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    TaxReturn[]? taxReturns = returnDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    Assessment[]? assessments = assessmentDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    Refund[]? refunds = refundDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    if taxpayer is Taxpayer {
        string name = googleDemoUserName.trim();
        taxpayer.username = email;
        if name != "" {
            taxpayer.fullName = name;
        }
        taxpayerDatabase[email] = taxpayer;
    }
    if taxReturns is TaxReturn[] {
        returnDatabase[email] = taxReturns;
    }
    if assessments is Assessment[] {
        assessmentDatabase[email] = assessments;
    }
    if refunds is Refund[] {
        refundDatabase[email] = refunds;
    }
}

// Income-tax bands (fictional): [from €, rate %], applied marginally to the gross income.
final [decimal, decimal][] & readonly TAX_BANDS = [[0, 0], [12000, 20], [30000, 30], [60000, 40]];

// Returns of these tax years can still be amended (2025 amendments close 31 Dec 2026).
const int OLDEST_AMENDABLE_YEAR = 2025;

// A payment plan up to this balance is approved at once; above it a tax officer must approve it.
const decimal PLAN_AUTO_LIMIT_EUR = 5000;

final readonly & map<DeductionRule> deductionCatalog = {
    "MEDICAL": {code: "MEDICAL", name: "Medical expenses",
        description: "Doctor, dentist, hospital, pharmacy and therapy costs not reimbursed by an insurer.",
        ratePercent: 15, maxCreditEur: 1500},
    "HOME_OFFICE": {code: "HOME_OFFICE", name: "Home office",
        description: "Share of rent/energy, equipment and internet for a dedicated home workspace, when the employer does not reimburse it.",
        ratePercent: 30, maxCreditEur: 3000},
    "EDUCATION": {code: "EDUCATION", name: "Education and training",
        description: "Tuition and course fees for the taxpayer or a dependant child.",
        ratePercent: 15, maxCreditEur: 800},
    "DONATIONS": {code: "DONATIONS", name: "Charitable donations",
        description: "Gifts to registered charities, with the charity's receipt.",
        ratePercent: 25, maxCreditEur: 1000},
    "PENSION": {code: "PENSION", name: "Private pension contributions",
        description: "Contributions to a registered private pension plan.",
        ratePercent: 20, maxCreditEur: 1200},
    "CHILDCARE": {code: "CHILDCARE", name: "Childcare",
        description: "Registered nursery or childminder costs for children under 12.",
        ratePercent: 20, maxCreditEur: 1000}
};

function ag(string partner, string 'service, string status, string since) returns AgentAuthorisation =>
    {partner, 'service, status, since};

function ded(string code, decimal expensesEur) returns ClaimedDeduction => {code, expensesEur, creditEur: 0};

// A return seed: the derived fields are filled in by recomputeReturn() at start-up.
function ret(string returnId, int taxYear, string filedDate, string filedBy, string status, decimal grossIncomeEur,
        ClaimedDeduction[] deductions, decimal taxPaidEur) returns TaxReturn =>
    {returnId, taxYear, filedDate, filedBy, status, grossIncomeEur, incomeTaxEur: 0, deductions, taxDueEur: 0,
        taxPaidEur, resultEur: 0};

const LEDGERLINE = "Ledgerline Accountants";
const PAYBRIDGE = "PayBridge Payroll";

map<Taxpayer> taxpayerDatabase = {
    "sam@gmail.com": {username: "sam@gmail.com", tin: "CT418205736", fullName: "Sam Customer",
        taxpayerType: "INDIVIDUAL", address: "Linden Avenue 12, apt 3B", city: "Aurelia", postcode: "1010",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "TAX_AGENT", "REQUESTED", "2026-11-18")]},
    "jane@gmail.com": {username: "jane@gmail.com", tin: "CT527310984", fullName: "Jane Doe",
        taxpayerType: "INDIVIDUAL", address: "Harbour Street 55", city: "Porto Selva", postcode: "4620",
        status: "ACTIVE", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2024-03-01")]},
    "mark.taylor@example.com": {username: "mark.taylor@example.com", tin: "CT630481257", fullName: "Mark Taylor",
        taxpayerType: "INDIVIDUAL", address: "Mill Lane 18", city: "Valmont", postcode: "7130",
        status: "PENDING_REGISTRATION", authorisedAgents: []},
    "pam@gmail.com": {username: "pam@gmail.com", tin: "CT301958462", fullName: "Pam Williams",
        taxpayerType: "INDIVIDUAL", address: "Chestnut Road 210", city: "Kestria", postcode: "3044",
        status: "ACTIVE", authorisedAgents: []},
    [GOOGLE_DEMO_KEY]: {username: GOOGLE_DEMO_KEY, tin: "CT744120395", fullName: "Ramindu De Silva",
        taxpayerType: "INDIVIDUAL", address: "Quay Road 24", city: "Marenholt", postcode: "5811",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "TAX_AGENT", "ACTIVE", "2025-02-10")]},
    "emp@ctax.demo.choreolabs.com": {username: "emp@ctax.demo.choreolabs.com", tin: "CT215839406", fullName: "Emp Employee",
        taxpayerType: "INDIVIDUAL", address: "Station Square 77", city: "Aurelia", postcode: "1005",
        status: "ACTIVE", authorisedAgents: []},
    "manager@ctax.demo.choreolabs.com": {username: "manager@ctax.demo.choreolabs.com", tin: "CT902364718", fullName: "Mark Manager",
        taxpayerType: "INDIVIDUAL", address: "Parkview Terrace 45", city: "Aurelia", postcode: "1001",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "TAX_AGENT", "ACTIVE", "2023-01-15")]},
    // B2B partner-organization users: their firm's own tax record
    "ana@ledgerline.demo.choreolabs.com": {username: "ana@ledgerline.demo.choreolabs.com", tin: "CT880014523",
        fullName: "Ana Lopes", taxpayerType: "BUSINESS", address: "Exchange Square 3", city: "Aurelia", postcode: "1002",
        status: "ACTIVE", organization: LEDGERLINE, authorisedAgents: []},
    "luis@ledgerline.demo.choreolabs.com": {username: "luis@ledgerline.demo.choreolabs.com", tin: "CT880014523",
        fullName: "Luis Moreau", taxpayerType: "BUSINESS", address: "Exchange Square 3", city: "Aurelia", postcode: "1002",
        status: "ACTIVE", organization: LEDGERLINE, authorisedAgents: []},
    "carmen@paybridge.demo.choreolabs.com": {username: "carmen@paybridge.demo.choreolabs.com", tin: "CT880027691",
        fullName: "Carmen Ruiz", taxpayerType: "BUSINESS", address: "Innovation Park 40", city: "Valmont", postcode: "7102",
        status: "ACTIVE", organization: PAYBRIDGE, authorisedAgents: []},
    "diego@paybridge.demo.choreolabs.com": {username: "diego@paybridge.demo.choreolabs.com", tin: "CT880027691",
        fullName: "Diego Navarro", taxpayerType: "BUSINESS", address: "Innovation Park 40", city: "Valmont", postcode: "7102",
        status: "ACTIVE", organization: PAYBRIDGE, authorisedAgents: []},
    // demo taxpayers (no login) for the employee views
    "lucia_martin": {username: "lucia_martin", tin: "CT118402957", fullName: "Lucia Martin",
        taxpayerType: "INDIVIDUAL", address: "Rose Street 8", city: "Kestria", postcode: "3010",
        status: "ACTIVE", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2022-09-01")]},
    "jonas_weber": {username: "jonas_weber", tin: "CT229517384", fullName: "Jonas Weber",
        taxpayerType: "INDIVIDUAL", address: "Canal Walk 3", city: "Marenholt", postcode: "5803",
        status: "UNDER_AUDIT", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2025-01-01")]},
    "elena_rossi": {username: "elena_rossi", tin: "CT880039154", fullName: "Elena Rossi (Rossi Bakery)",
        taxpayerType: "BUSINESS", address: "Market Square 15", city: "Porto Selva", postcode: "4602",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "TAX_AGENT", "ACTIVE", "2021-05-20")]},
    "pieter_devries": {username: "pieter_devries", tin: "CT336905172", fullName: "Pieter de Vries",
        taxpayerType: "INDIVIDUAL", address: "Dyke Road 30", city: "Valmont", postcode: "7144",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "TAX_AGENT", "ACTIVE", "2024-11-02")]}
};

// Returns per username, newest tax year first
map<TaxReturn[]> returnDatabase = {
    "sam@gmail.com": [
        ret("TR-2025-1001", 2025, "2026-04-18", "SELF", "ASSESSED", 50000, [ded("PENSION", 1500)], 9300),
        ret("TR-2024-0877", 2024, "2025-04-22", "SELF", "CLOSED", 48000, [ded("PENSION", 1500)], 8700)
    ],
    "jane@gmail.com": [
        ret("TR-2025-1401", 2025, "2026-11-02", "SELF", "FILED", 38000, [], 6000)
    ],
    "pam@gmail.com": [
        ret("TR-2025-1201", 2025, "2026-05-06", "SELF", "ASSESSED", 21000, [], 1980)
    ],
    [GOOGLE_DEMO_KEY]: [
        ret("TR-2025-1301", 2025, "2026-03-30", LEDGERLINE, "ASSESSED", 30000, [ded("EDUCATION", 1000)], 3600)
    ],
    "emp@ctax.demo.choreolabs.com": [
        ret("TR-2025-1101", 2025, "2026-04-02", "SELF", "ASSESSED", 40000, [], 6600)
    ],
    "manager@ctax.demo.choreolabs.com": [
        ret("TR-2025-1151", 2025, "2026-03-12", LEDGERLINE, "ASSESSED", 72000,
            [ded("DONATIONS", 2000), ded("PENSION", 4000)], 16100)
    ],
    "ana@ledgerline.demo.choreolabs.com": [
        ret("TR-2025-2001", 2025, "2026-06-10", "SELF", "ASSESSED", 120000, [], 36600)
    ],
    "luis@ledgerline.demo.choreolabs.com": [
        ret("TR-2025-2001", 2025, "2026-06-10", "SELF", "ASSESSED", 120000, [], 36600)
    ],
    "carmen@paybridge.demo.choreolabs.com": [
        ret("TR-2025-2002", 2025, "2026-06-24", "SELF", "ASSESSED", 210000, [], 72600)
    ],
    "diego@paybridge.demo.choreolabs.com": [
        ret("TR-2025-2002", 2025, "2026-06-24", "SELF", "ASSESSED", 210000, [], 72600)
    ],
    "lucia_martin": [
        ret("TR-2025-0901", 2025, "2026-04-29", "SELF", "ASSESSED", 26000, [], 2200)
    ],
    "jonas_weber": [
        ret("TR-2025-0902", 2025, "2026-05-30", "SELF", "UNDER_REVIEW", 64000, [], 12000)
    ],
    "elena_rossi": [
        ret("TR-2025-0903", 2025, "2026-06-15", LEDGERLINE, "ASSESSED", 45000, [], 8100)
    ],
    "pieter_devries": [
        ret("TR-2025-0904", 2025, "2026-04-11", LEDGERLINE, "ASSESSED", 33000, [ded("HOME_OFFICE", 3000)], 4500)
    ]
};

// Assessments per username, newest first
map<Assessment[]> assessmentDatabase = {
    "sam@gmail.com": [
        {assessmentId: "AS-2024-0877", returnId: "TR-2024-0877", taxYear: 2024, kind: "CORRECTION", issuedDate: "2026-10-20",
            description: "Rental income of €4,000 not declared on the 2024 return, taxed at 30%.",
            balanceEur: 1200, dueDate: "2026-12-15", status: "OPEN"},
        {assessmentId: "AS-2025-1001", returnId: "TR-2025-1001", taxYear: 2025, kind: "FINAL", issuedDate: "2026-06-02",
            description: "Final assessment of the 2025 return: tax withheld equals the tax due.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "pam@gmail.com": [
        {assessmentId: "AS-2025-1201", returnId: "TR-2025-1201", taxYear: 2025, kind: "FINAL", issuedDate: "2026-06-20",
            description: "Final assessment of the 2025 return: €180 paid twice in February is due back.",
            balanceEur: -180, dueDate: "2026-08-31", status: "REFUND_DUE"}
    ],
    [GOOGLE_DEMO_KEY]: [
        {assessmentId: "AS-2025-1301", returnId: "TR-2025-1301", taxYear: 2025, kind: "FINAL", issuedDate: "2026-05-14",
            description: "Final assessment of the 2025 return: education deduction accepted, €150 refunded.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "emp@ctax.demo.choreolabs.com": [
        {assessmentId: "AS-2025-1101", returnId: "TR-2025-1101", taxYear: 2025, kind: "FINAL", issuedDate: "2026-05-20",
            description: "Final assessment of the 2025 return: tax withheld equals the tax due.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "manager@ctax.demo.choreolabs.com": [
        {assessmentId: "AS-2025-1151", returnId: "TR-2025-1151", taxYear: 2025, kind: "FINAL", issuedDate: "2026-04-28",
            description: "Final assessment of the 2025 return (filed by Ledgerline Accountants).",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "lucia_martin": [
        {assessmentId: "AS-2025-0901", returnId: "TR-2025-0901", taxYear: 2025, kind: "FINAL", issuedDate: "2026-06-05",
            description: "Final assessment of the 2025 return: a second job's income was not withheld.",
            balanceEur: 600, dueDate: "2026-09-30", status: "OVERDUE"}
    ],
    "jonas_weber": [
        {assessmentId: "AS-2025-0902", returnId: "TR-2025-0902", taxYear: 2025, kind: "CORRECTION", issuedDate: "2026-09-12",
            description: "Under audit: foreign consulting income; the taxpayer disputes the amount.",
            balanceEur: 2200, dueDate: "2026-11-30", status: "DISPUTED"}
    ],
    "elena_rossi": [
        {assessmentId: "AS-2025-0903", returnId: "TR-2025-0903", taxYear: 2025, kind: "FINAL", issuedDate: "2026-07-01",
            description: "Final assessment of the 2025 business return.",
            balanceEur: 0, dueDate: "2026-08-31", status: "SETTLED"}
    ],
    "pieter_devries": [
        {assessmentId: "AS-2025-0904", returnId: "TR-2025-0904", taxYear: 2025, kind: "FINAL", issuedDate: "2026-05-08",
            description: "Final assessment of the 2025 return: home-office deduction accepted, €900 due back.",
            balanceEur: -900, dueDate: "2026-07-31", status: "REFUND_DUE"}
    ]
};

// Refund requests per username, newest first
map<Refund[]> refundDatabase = {
    "pam@gmail.com": [
        {refundId: "REF-1002", returnId: "TR-2025-1201", taxYear: 2025, amountEur: 180.00,
            reason: "My February instalment of €180 was debited twice; bank statement attached.",
            submittedDate: "2026-11-12", status: "PENDING"}
    ],
    [GOOGLE_DEMO_KEY]: [
        {refundId: "REF-1003", returnId: "TR-2025-1301", taxYear: 2025, amountEur: 150.00,
            reason: "Education deduction for my evening course (€1,000 fees).",
            submittedDate: "2026-05-15", status: "PAID"}
    ],
    "pieter_devries": [
        {refundId: "REF-0904", returnId: "TR-2025-0904", taxYear: 2025, amountEur: 900.00,
            reason: "Home-office deduction accepted in the final assessment.",
            submittedDate: "2026-05-09", status: "APPROVED"}
    ],
    "manager@ctax.demo.choreolabs.com": [
        {refundId: "REF-1004", returnId: "TR-2025-1151", taxYear: 2025, amountEur: 900.00,
            reason: "Home office for 2025 (turned out my employer had already reimbursed it).",
            submittedDate: "2026-10-12", status: "REJECTED"}
    ]
};

final readonly & Deadline[] deadlineDatabase = [
    {deadlineId: "DL-2025-AMEND", kind: "FILING", title: "Last day to amend a 2025 return", appliesTo: "ALL",
        dueDate: "2026-12-31", description: "Missed deductions on a 2025 return can be added online until this date; after it the 2025 return is closed."},
    {deadlineId: "DL-2026-12-PAYROLL", kind: "PAYMENT", title: "December payroll withholding", appliesTo: "BUSINESS",
        dueDate: "2027-01-15", description: "Employers (or their payroll provider) pay the income tax withheld from December salaries."},
    {deadlineId: "DL-2026-Q4-VAT", kind: "FILING", title: "Q4 2026 VAT return", appliesTo: "BUSINESS",
        dueDate: "2027-01-20", description: "VAT return and payment for October–December 2026."},
    {deadlineId: "DL-2026-RETURN", kind: "FILING", title: "2026 income tax return", appliesTo: "ALL",
        dueDate: "2027-06-30", description: "Individuals and businesses file their 2026 return; a tax agent filing for a client has until 31 October 2027."},
    {deadlineId: "NOT-2611-301", kind: "NOTICE", title: "Online filing maintenance", appliesTo: "ALL",
        dueDate: "2026-11-29", description: "The online filing service is unavailable on 29 November 2026 from 22:00 to 02:00 for planned maintenance."}
];

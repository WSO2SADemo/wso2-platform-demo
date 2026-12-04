// Nordvik Studio mock data (in memory, reset on every restart).
//
// Login users (provisioned in IS by setup-is-identity-resources.sh from identity.json) are keyed by the
// email IS uses as their username; the rest are demo retailpayers for the employee "all retailpayers" view.
// incomeRetailEur / creditEur / retailDueEur / resultEur are recomputed from the rules at start-up
// (logic.bal init), so the seeds below only have to get grossIncome, expenses and retailPaid right.
//
// Demo stories built into the data (see openapi-specs.md):
//  * sam@gmail.com — 2025 return TR-2025-1001 ASSESSED, retail €9,300 = paid, nothing due.
//    "I forgot €2,000 of medical expenses" → fileAmendment (OBO, user_action) → 15% = €300 less retail →
//    requestRefund €300 (≤ €500, approved automatically). "I forgot my home office — €8,000 of costs" →
//    30% = €2,400 (→ retail officer review in ICP, then Revenue Finance).
//    2024 correction AS-2024-0877: €1,200 to pay by 15 Dec 2026 → requestPaymentPlan (OBO).
//    Has asked Ledgerline Accountants to act for him (REQUESTED).
//  * pam@gmail.com — February payment debited twice: PENDING €180 refund REF-1002 (human review example).
//  * manager@nvk.demo.choreolabs.com — also a retailpayer (SSO showcase); return filed by Ledgerline; a REJECTED refund.
//  * mark.taylor@example.com — new retailpayer from the wallet (VC) sign-up: PENDING_REGISTRATION, no returns.
//  * B2B: Ledgerline Accountants users see the clients who authorised the firm; PayBridge Payroll users
//    see the employees whose withholding the firm submits (getPartnerClients).
//  * Deadlines: 2025 amendments close 31 Dec 2026; 2026 returns due 30 Jun 2027; online-filing maintenance notice.

// Income-retail bands (fictional): [from €, rate %], applied marginally to the gross income.
final [decimal, decimal][] & readonly RETAIL_BANDS = [[0, 0], [12000, 20], [30000, 30], [60000, 40]];

// Returns of these retail years can still be amended (2025 amendments close 31 Dec 2026).
const int OLDEST_AMENDABLE_YEAR = 2025;

// A payment plan up to this balance is approved at once; above it a retail officer must approve it.
const decimal PLAN_AUTO_LIMIT_EUR = 5000;

final readonly & map<DeductionRule> deductionCatalog = {
    "MEDICAL": {code: "MEDICAL", name: "Medical expenses",
        description: "Doctor, dentist, hospital, pharmacy and therapy costs not reimbursed by an insurer.",
        ratePercent: 15, maxCreditEur: 1500},
    "HOME_OFFICE": {code: "HOME_OFFICE", name: "Home office",
        description: "Share of rent/energy, equipment and internet for a dedicated home workspace, when the employer does not reimburse it.",
        ratePercent: 30, maxCreditEur: 3000},
    "EDUCATION": {code: "EDUCATION", name: "Education and training",
        description: "Tuition and course fees for the retailpayer or a dependant child.",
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
function ret(string returnId, int retailYear, string filedDate, string filedBy, string status, decimal grossIncomeEur,
        ClaimedDeduction[] deductions, decimal retailPaidEur) returns RetailReturn =>
    {returnId, retailYear, filedDate, filedBy, status, grossIncomeEur, incomeRetailEur: 0, deductions, retailDueEur: 0,
        retailPaidEur, resultEur: 0};

const LEDGERLINE = "Ledgerline Accountants";
const PAYBRIDGE = "PayBridge Payroll";

map<Retailpayer> retailpayerDatabase = {
    "sam@gmail.com": {username: "sam@gmail.com", tin: "CT418205736", fullName: "Sam Customer",
        retailpayerType: "INDIVIDUAL", address: "Linden Avenue 12, apt 3B", city: "Aurelia", postcode: "1010",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "RETAIL_AGENT", "REQUESTED", "2026-11-18")]},
    "jane@gmail.com": {username: "jane@gmail.com", tin: "CT527310984", fullName: "Jane Doe",
        retailpayerType: "INDIVIDUAL", address: "Harbour Street 55", city: "Porto Selva", postcode: "4620",
        status: "ACTIVE", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2024-03-01")]},
    "mark.taylor@example.com": {username: "mark.taylor@example.com", tin: "CT630481257", fullName: "Mark Taylor",
        retailpayerType: "INDIVIDUAL", address: "Mill Lane 18", city: "Valmont", postcode: "7130",
        status: "PENDING_REGISTRATION", authorisedAgents: []},
    "pam@gmail.com": {username: "pam@gmail.com", tin: "CT301958462", fullName: "Pam Williams",
        retailpayerType: "INDIVIDUAL", address: "Chestnut Road 210", city: "Kestria", postcode: "3044",
        status: "ACTIVE", authorisedAgents: []},
    "rami.desilva@gmail.com": {username: "rami.desilva@gmail.com", tin: "CT744120395", fullName: "Ramindu De Silva",
        retailpayerType: "INDIVIDUAL", address: "Quay Road 24", city: "Marenholt", postcode: "5811",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "RETAIL_AGENT", "ACTIVE", "2025-02-10")]},
    "emp@nvk.demo.choreolabs.com": {username: "emp@nvk.demo.choreolabs.com", tin: "CT215839406", fullName: "Emp Employee",
        retailpayerType: "INDIVIDUAL", address: "Station Square 77", city: "Aurelia", postcode: "1005",
        status: "ACTIVE", authorisedAgents: []},
    "manager@nvk.demo.choreolabs.com": {username: "manager@nvk.demo.choreolabs.com", tin: "CT902364718", fullName: "Mark Manager",
        retailpayerType: "INDIVIDUAL", address: "Parkview Terrace 45", city: "Aurelia", postcode: "1001",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "RETAIL_AGENT", "ACTIVE", "2023-01-15")]},
    // B2B partner-organization users: their firm's own retail record
    "ana@ledgerline.demo.choreolabs.com": {username: "ana@ledgerline.demo.choreolabs.com", tin: "CT880014523",
        fullName: "Ana Lopes", retailpayerType: "BUSINESS", address: "Exchange Square 3", city: "Aurelia", postcode: "1002",
        status: "ACTIVE", organization: LEDGERLINE, authorisedAgents: []},
    "luis@ledgerline.demo.choreolabs.com": {username: "luis@ledgerline.demo.choreolabs.com", tin: "CT880014523",
        fullName: "Luis Moreau", retailpayerType: "BUSINESS", address: "Exchange Square 3", city: "Aurelia", postcode: "1002",
        status: "ACTIVE", organization: LEDGERLINE, authorisedAgents: []},
    "carmen@paybridge.demo.choreolabs.com": {username: "carmen@paybridge.demo.choreolabs.com", tin: "CT880027691",
        fullName: "Carmen Ruiz", retailpayerType: "BUSINESS", address: "Innovation Park 40", city: "Valmont", postcode: "7102",
        status: "ACTIVE", organization: PAYBRIDGE, authorisedAgents: []},
    "diego@paybridge.demo.choreolabs.com": {username: "diego@paybridge.demo.choreolabs.com", tin: "CT880027691",
        fullName: "Diego Navarro", retailpayerType: "BUSINESS", address: "Innovation Park 40", city: "Valmont", postcode: "7102",
        status: "ACTIVE", organization: PAYBRIDGE, authorisedAgents: []},
    // demo retailpayers (no login) for the employee views
    "lucia_martin": {username: "lucia_martin", tin: "CT118402957", fullName: "Lucia Martin",
        retailpayerType: "INDIVIDUAL", address: "Rose Street 8", city: "Kestria", postcode: "3010",
        status: "ACTIVE", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2022-09-01")]},
    "jonas_weber": {username: "jonas_weber", tin: "CT229517384", fullName: "Jonas Weber",
        retailpayerType: "INDIVIDUAL", address: "Canal Walk 3", city: "Marenholt", postcode: "5803",
        status: "UNDER_AUDIT", authorisedAgents: [ag(PAYBRIDGE, "PAYROLL", "ACTIVE", "2025-01-01")]},
    "elena_rossi": {username: "elena_rossi", tin: "CT880039154", fullName: "Elena Rossi (Rossi Bakery)",
        retailpayerType: "BUSINESS", address: "Market Square 15", city: "Porto Selva", postcode: "4602",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "RETAIL_AGENT", "ACTIVE", "2021-05-20")]},
    "pieter_devries": {username: "pieter_devries", tin: "CT336905172", fullName: "Pieter de Vries",
        retailpayerType: "INDIVIDUAL", address: "Dyke Road 30", city: "Valmont", postcode: "7144",
        status: "ACTIVE", authorisedAgents: [ag(LEDGERLINE, "RETAIL_AGENT", "ACTIVE", "2024-11-02")]}
};

// Returns per username, newest retail year first
map<RetailReturn[]> returnDatabase = {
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
    "rami.desilva@gmail.com": [
        ret("TR-2025-1301", 2025, "2026-03-30", LEDGERLINE, "ASSESSED", 30000, [ded("EDUCATION", 1000)], 3600)
    ],
    "emp@nvk.demo.choreolabs.com": [
        ret("TR-2025-1101", 2025, "2026-04-02", "SELF", "ASSESSED", 40000, [], 6600)
    ],
    "manager@nvk.demo.choreolabs.com": [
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
        {assessmentId: "AS-2024-0877", returnId: "TR-2024-0877", retailYear: 2024, kind: "CORRECTION", issuedDate: "2026-10-20",
            description: "Rental income of €4,000 not declared on the 2024 return, retailed at 30%.",
            balanceEur: 1200, dueDate: "2026-12-15", status: "OPEN"},
        {assessmentId: "AS-2025-1001", returnId: "TR-2025-1001", retailYear: 2025, kind: "FINAL", issuedDate: "2026-06-02",
            description: "Final assessment of the 2025 return: retail withheld equals the retail due.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "pam@gmail.com": [
        {assessmentId: "AS-2025-1201", returnId: "TR-2025-1201", retailYear: 2025, kind: "FINAL", issuedDate: "2026-06-20",
            description: "Final assessment of the 2025 return: €180 paid twice in February is due back.",
            balanceEur: -180, dueDate: "2026-08-31", status: "REFUND_DUE"}
    ],
    "rami.desilva@gmail.com": [
        {assessmentId: "AS-2025-1301", returnId: "TR-2025-1301", retailYear: 2025, kind: "FINAL", issuedDate: "2026-05-14",
            description: "Final assessment of the 2025 return: education deduction accepted, €150 refunded.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "emp@nvk.demo.choreolabs.com": [
        {assessmentId: "AS-2025-1101", returnId: "TR-2025-1101", retailYear: 2025, kind: "FINAL", issuedDate: "2026-05-20",
            description: "Final assessment of the 2025 return: retail withheld equals the retail due.",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "manager@nvk.demo.choreolabs.com": [
        {assessmentId: "AS-2025-1151", returnId: "TR-2025-1151", retailYear: 2025, kind: "FINAL", issuedDate: "2026-04-28",
            description: "Final assessment of the 2025 return (filed by Ledgerline Accountants).",
            balanceEur: 0, dueDate: "2026-07-31", status: "SETTLED"}
    ],
    "lucia_martin": [
        {assessmentId: "AS-2025-0901", returnId: "TR-2025-0901", retailYear: 2025, kind: "FINAL", issuedDate: "2026-06-05",
            description: "Final assessment of the 2025 return: a second job's income was not withheld.",
            balanceEur: 600, dueDate: "2026-09-30", status: "OVERDUE"}
    ],
    "jonas_weber": [
        {assessmentId: "AS-2025-0902", returnId: "TR-2025-0902", retailYear: 2025, kind: "CORRECTION", issuedDate: "2026-09-12",
            description: "Under audit: foreign consulting income; the retailpayer disputes the amount.",
            balanceEur: 2200, dueDate: "2026-11-30", status: "DISPUTED"}
    ],
    "elena_rossi": [
        {assessmentId: "AS-2025-0903", returnId: "TR-2025-0903", retailYear: 2025, kind: "FINAL", issuedDate: "2026-07-01",
            description: "Final assessment of the 2025 business return.",
            balanceEur: 0, dueDate: "2026-08-31", status: "SETTLED"}
    ],
    "pieter_devries": [
        {assessmentId: "AS-2025-0904", returnId: "TR-2025-0904", retailYear: 2025, kind: "FINAL", issuedDate: "2026-05-08",
            description: "Final assessment of the 2025 return: home-office deduction accepted, €900 due back.",
            balanceEur: -900, dueDate: "2026-07-31", status: "REFUND_DUE"}
    ]
};

// Refund requests per username, newest first
map<Refund[]> refundDatabase = {
    "pam@gmail.com": [
        {refundId: "REF-1002", returnId: "TR-2025-1201", retailYear: 2025, amountEur: 180.00,
            reason: "My February instalment of €180 was debited twice; bank statement attached.",
            submittedDate: "2026-11-12", status: "PENDING"}
    ],
    "rami.desilva@gmail.com": [
        {refundId: "REF-1003", returnId: "TR-2025-1301", retailYear: 2025, amountEur: 150.00,
            reason: "Education deduction for my evening course (€1,000 fees).",
            submittedDate: "2026-05-15", status: "PAID"}
    ],
    "pieter_devries": [
        {refundId: "REF-0904", returnId: "TR-2025-0904", retailYear: 2025, amountEur: 900.00,
            reason: "Home-office deduction accepted in the final assessment.",
            submittedDate: "2026-05-09", status: "APPROVED"}
    ],
    "manager@nvk.demo.choreolabs.com": [
        {refundId: "REF-1004", returnId: "TR-2025-1151", retailYear: 2025, amountEur: 900.00,
            reason: "Home office for 2025 (turned out my employer had already reimbursed it).",
            submittedDate: "2026-10-12", status: "REJECTED"}
    ]
};

final readonly & Deadline[] deadlineDatabase = [
    {deadlineId: "DL-2025-AMEND", kind: "FILING", title: "Last day to amend a 2025 return", appliesTo: "ALL",
        dueDate: "2026-12-31", description: "Missed deductions on a 2025 return can be added online until this date; after it the 2025 return is closed."},
    {deadlineId: "DL-2026-12-PAYROLL", kind: "PAYMENT", title: "December payroll withholding", appliesTo: "BUSINESS",
        dueDate: "2027-01-15", description: "Employers (or their payroll provider) pay the income retail withheld from December salaries."},
    {deadlineId: "DL-2026-Q4-VAT", kind: "FILING", title: "Q4 2026 VAT return", appliesTo: "BUSINESS",
        dueDate: "2027-01-20", description: "VAT return and payment for October–December 2026."},
    {deadlineId: "DL-2026-RETURN", kind: "FILING", title: "2026 income retail return", appliesTo: "ALL",
        dueDate: "2027-06-30", description: "Individuals and businesses file their 2026 return; a retail agent filing for a client has until 31 October 2027."},
    {deadlineId: "NOT-2611-301", kind: "NOTICE", title: "Online filing maintenance", appliesTo: "ALL",
        dueDate: "2026-11-29", description: "The online filing service is unavailable on 29 November 2026 from 22:00 to 02:00 for planned maintenance."}
];

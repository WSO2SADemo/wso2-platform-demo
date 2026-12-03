// Solara Energía mock data (in memory, reset on every restart).
//
// Login users (provisioned in IS by setup-is-identity-resources.sh from identity.json) are keyed by the
// email IS uses as their username; the rest are demo customers for the employee "all accounts" view.
//
// Demo stories built into the data (see openapi-specs.md):
//  * sam@gmail.com — October electricity bill FAC-2026-10-1001 is ESTIMATED (652 kWh vs ~280 usual):
//    "why is my bill higher?" → estimated reading → submit the real reading (OBO, user_action) → the
//    reading tool computes the overcharge → request a refund (OBO): a reading of 10900 gives ~€42
//    (≤ €50, approved automatically), 10840 gives ~€52 (human review in ICP).
//    His solar add-on is ORDERED from SolTech Instaladores (partner order view).
//  * pam@gmail.com — social-bonus customer with a PENDING €180 gas refund (human review example).
//  * manager@enrg.demo.choreolabs.com — also a customer (SSO showcase); EV charger ordered from VoltCharge.
//  * mark.taylor@example.com — new customer from the wallet (VC) sign-up: switch PENDING.
//  * B2B: SolTech Instaladores / VoltCharge users see their company's business supply and the
//    add-on orders they install/operate (partner orders).
//  * An ONGOING electricity outage in central Madrid (sam, emp, manager live there).
//  * "$googleDemoUser" — the demo presenter's own Gmail (credentials.json demoUsers.googleUser): solar
//    self-consumption customer in Bilbao. setup-is-identity-resources.sh creates the matching local IS user
//    that "Sign in with Google" links to; init() below re-keys this data to that address (default rami.desilva@gmail.com).

// The demo presenter's Gmail address and display name (credentials.json demoUsers.googleUser /
// googleUserName, rendered into Config.toml / the ConfigMap). Empty address = the default, rami.desilva@gmail.com.
configurable string googleDemoUser = "rami.desilva@gmail.com";
configurable string googleDemoUserName = "";
const GOOGLE_DEMO_KEY = "$googleDemoUser";

// Re-key the GOOGLE_DEMO_KEY entries to googleDemoUser, (default rami.desilva@gmail.com).
function init() {
    string email = googleDemoUser.trim().toLowerAscii();
    if email == "" {
        email = "rami.desilva@gmail.com";
    }
    Account? account = accountDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    Bill[]? bills = billDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    MeterReading[]? readings = readingDatabase.removeIfHasKey(GOOGLE_DEMO_KEY);
    if account is Account {
        string name = googleDemoUserName.trim();
        account.username = email;
        if name != "" {
            account.fullName = name;
        }
        accountDatabase[email] = account;
    }
    if bills is Bill[] {
        billDatabase[email] = bills;
    }
    if readings is MeterReading[] {
        readingDatabase[email] = readings;
    }
}

const decimal VAT = 1.21;
const decimal GAS_KWH_PER_M3 = 11.0;

map<Tariff> tariffCatalog = {
    "FIX-24": {code: "FIX-24", name: "Fixed Price 24h", energyType: "ELECTRICITY",
        description: "Same price every hour of the day, fixed for 12 months.",
        fixedMonthlyEur: 12.50, energyPriceEur: 0.1390, offPeakPriceEur: 0.1390, surplusCompensationEur: 0.0},
    "NIGHT-SAVER": {code: "NIGHT-SAVER", name: "Night Saver", energyType: "ELECTRICITY",
        description: "Time-of-use: cheaper from 00:00 to 08:00 and all weekend.",
        fixedMonthlyEur: 12.50, energyPriceEur: 0.1890, offPeakPriceEur: 0.0890, surplusCompensationEur: 0.0},
    "SOLAR-COMP": {code: "SOLAR-COMP", name: "Solar Self-Consumption", energyType: "ELECTRICITY",
        description: "For homes with solar panels: surplus energy fed to the grid is discounted from the bill.",
        fixedMonthlyEur: 12.50, energyPriceEur: 0.1450, offPeakPriceEur: 0.1450, surplusCompensationEur: 0.0600},
    "EV-DRIVE": {code: "EV-DRIVE", name: "EV Drive", energyType: "ELECTRICITY",
        description: "For electric-car owners: super off-peak price from 01:00 to 07:00 for overnight charging.",
        fixedMonthlyEur: 14.00, energyPriceEur: 0.1650, offPeakPriceEur: 0.0690, surplusCompensationEur: 0.0},
    "GAS-RL1": {code: "GAS-RL1", name: "Gas Home RL.1", energyType: "GAS",
        description: "Gas for cooking and hot water (up to 5,000 kWh a year), variable price.",
        fixedMonthlyEur: 5.20, energyPriceEur: 0.0790, offPeakPriceEur: 0.0790, surplusCompensationEur: 0.0},
    "GAS-FIX": {code: "GAS-FIX", name: "Gas Fixed Price", energyType: "GAS",
        description: "Gas at a fixed price for 12 months, for homes with gas heating.",
        fixedMonthlyEur: 6.90, energyPriceEur: 0.0850, offPeakPriceEur: 0.0850, surplusCompensationEur: 0.0}
};

SupplyPoint SOLTECH_SUPPLY = {cups: "ES0021000077001100BS", energyType: "ELECTRICITY",
    address: "Polígono Industrial Sur, Nave 12", city: "Toledo", postcode: "45007", tariffCode: "FIX-24",
    contractedPowerKw: 15.0, status: "ACTIVE", addons: []};
SupplyPoint VOLTCHARGE_SUPPLY = {cups: "ES0031000088002200VC", energyType: "ELECTRICITY",
    address: "Calle de la Energía 40", city: "Getafe", postcode: "28906", tariffCode: "EV-DRIVE",
    contractedPowerKw: 50.0, status: "ACTIVE", addons: []};

map<Account> accountDatabase = {
    "sam@gmail.com": {username: "sam@gmail.com", customerId: "SOL-C-1001", fullName: "Sam Customer",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000012345678SA", energyType: "ELECTRICITY", address: "Calle de Alcalá 120, 3ºB",
                city: "Madrid", postcode: "28009", tariffCode: "FIX-24", contractedPowerKw: 4.6, status: "ACTIVE",
                addons: [{addonType: "SOLAR", partner: "SolTech Instaladores", status: "ORDERED", since: "2026-11-10", capacityKw: 3.2}]},
            {cups: "ES0230000098765432SG", energyType: "GAS", address: "Calle de Alcalá 120, 3ºB",
                city: "Madrid", postcode: "28009", tariffCode: "GAS-RL1", contractedPowerKw: 0, status: "ACTIVE", addons: []}
        ]},
    "jane@gmail.com": {username: "jane@gmail.com", customerId: "SOL-C-1014", fullName: "Jane Doe",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000023456789JD", energyType: "ELECTRICITY", address: "Avenida del Puerto 55, 6ºA",
                city: "Valencia", postcode: "46023", tariffCode: "EV-DRIVE", contractedPowerKw: 7.4, status: "ACTIVE",
                addons: [{addonType: "EV_CHARGER", partner: "VoltCharge", status: "ACTIVE", since: "2026-04-02", capacityKw: 7.4}]}
        ]},
    "mark.taylor@example.com": {username: "mark.taylor@example.com", customerId: "SOL-C-1015", fullName: "Mark Taylor",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0031000034567890MT", energyType: "ELECTRICITY", address: "Calle Sierpes 18, 2º",
                city: "Sevilla", postcode: "41004", tariffCode: "FIX-24", contractedPowerKw: 3.45, status: "PENDING_SWITCH", addons: []}
        ]},
    "pam@gmail.com": {username: "pam@gmail.com", customerId: "SOL-C-1012", fullName: "Pam Williams",
        segment: "RESIDENTIAL", socialBonus: true, supplyPoints: [
            {cups: "ES0031000045678901PW", energyType: "ELECTRICITY", address: "Carrer de Sants 210, 1º2ª",
                city: "Barcelona", postcode: "08028", tariffCode: "NIGHT-SAVER", contractedPowerKw: 3.45, status: "ACTIVE", addons: []},
            {cups: "ES0230000056789012PG", energyType: "GAS", address: "Carrer de Sants 210, 1º2ª",
                city: "Barcelona", postcode: "08028", tariffCode: "GAS-FIX", contractedPowerKw: 0, status: "ACTIVE", addons: []}
        ]},
    [GOOGLE_DEMO_KEY]: {username: GOOGLE_DEMO_KEY, customerId: "SOL-C-1013", fullName: "Ramindu De Silva",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000067890123RS", energyType: "ELECTRICITY", address: "Calle Ercilla 24, 4ºD",
                city: "Bilbao", postcode: "48011", tariffCode: "SOLAR-COMP", contractedPowerKw: 5.75, status: "ACTIVE",
                addons: [{addonType: "SOLAR", partner: "SolTech Instaladores", status: "ACTIVE", since: "2025-06-15", capacityKw: 4.1}]}
        ]},
    "emp@enrg.demo.choreolabs.com": {username: "emp@enrg.demo.choreolabs.com", customerId: "SOL-C-1010", fullName: "Emp Employee",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000078901234EE", energyType: "ELECTRICITY", address: "Calle de Toledo 77, 1ºC",
                city: "Madrid", postcode: "28005", tariffCode: "NIGHT-SAVER", contractedPowerKw: 3.45, status: "ACTIVE", addons: []}
        ]},
    "manager@enrg.demo.choreolabs.com": {username: "manager@enrg.demo.choreolabs.com", customerId: "SOL-C-1011", fullName: "Mark Manager",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000089012345MM", energyType: "ELECTRICITY", address: "Calle de Serrano 45, 5ºA",
                city: "Madrid", postcode: "28001", tariffCode: "FIX-24", contractedPowerKw: 5.75, status: "ACTIVE",
                addons: [{addonType: "EV_CHARGER", partner: "VoltCharge", status: "ORDERED", since: "2026-11-05", capacityKw: 7.4}]},
            {cups: "ES0230000090123456MG", energyType: "GAS", address: "Calle de Serrano 45, 5ºA",
                city: "Madrid", postcode: "28001", tariffCode: "GAS-FIX", contractedPowerKw: 0, status: "ACTIVE", addons: []}
        ]},
    // B2B partner-organization users: their company's business supply
    "ana@soltech.demo.choreolabs.com": {username: "ana@soltech.demo.choreolabs.com", customerId: "SOL-B-2001", fullName: "Ana López",
        segment: "BUSINESS", socialBonus: false, organization: "SolTech Instaladores", supplyPoints: [SOLTECH_SUPPLY]},
    "luis@soltech.demo.choreolabs.com": {username: "luis@soltech.demo.choreolabs.com", customerId: "SOL-B-2001", fullName: "Luis Moreno",
        segment: "BUSINESS", socialBonus: false, organization: "SolTech Instaladores", supplyPoints: [SOLTECH_SUPPLY]},
    "carmen@voltcharge.demo.choreolabs.com": {username: "carmen@voltcharge.demo.choreolabs.com", customerId: "SOL-B-2002", fullName: "Carmen Ruiz",
        segment: "BUSINESS", socialBonus: false, organization: "VoltCharge", supplyPoints: [VOLTCHARGE_SUPPLY]},
    "diego@voltcharge.demo.choreolabs.com": {username: "diego@voltcharge.demo.choreolabs.com", customerId: "SOL-B-2002", fullName: "Diego Navarro",
        segment: "BUSINESS", socialBonus: false, organization: "VoltCharge", supplyPoints: [VOLTCHARGE_SUPPLY]},
    // demo customers (no login) for the employee views
    "lucia_martin": {username: "lucia_martin", customerId: "SOL-C-0901", fullName: "Lucía Martín",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0021000011112222LM", energyType: "ELECTRICITY", address: "Paseo de la Independencia 8",
                city: "Zaragoza", postcode: "50004", tariffCode: "FIX-24", contractedPowerKw: 4.6, status: "ACTIVE", addons: []}
        ]},
    "javier_ruiz": {username: "javier_ruiz", customerId: "SOL-C-0902", fullName: "Javier Ruiz",
        segment: "RESIDENTIAL", socialBonus: false, supplyPoints: [
            {cups: "ES0031000022223333JR", energyType: "ELECTRICITY", address: "Calle Larios 3",
                city: "Málaga", postcode: "29005", tariffCode: "FIX-24", contractedPowerKw: 3.45, status: "SUSPENDED", addons: []}
        ]},
    "elena_garcia": {username: "elena_garcia", customerId: "SOL-B-0903", fullName: "Elena García (Panadería García)",
        segment: "BUSINESS", socialBonus: false, supplyPoints: [
            {cups: "ES0021000033334444EG", energyType: "ELECTRICITY", address: "Calle Recogidas 15",
                city: "Granada", postcode: "18002", tariffCode: "NIGHT-SAVER", contractedPowerKw: 10.0, status: "ACTIVE", addons: []},
            {cups: "ES0230000044445555EG", energyType: "GAS", address: "Calle Recogidas 15",
                city: "Granada", postcode: "18002", tariffCode: "GAS-FIX", contractedPowerKw: 0, status: "ACTIVE", addons: []}
        ]},
    "pablo_sanchez": {username: "pablo_sanchez", customerId: "SOL-C-0904", fullName: "Pablo Sánchez",
        segment: "RESIDENTIAL", socialBonus: true, supplyPoints: [
            {cups: "ES0031000055556666PS", energyType: "ELECTRICITY", address: "Avenida de Maisonnave 30",
                city: "Alicante", postcode: "03003", tariffCode: "SOLAR-COMP", contractedPowerKw: 4.6, status: "ACTIVE",
                addons: [{addonType: "SOLAR", partner: "SolTech Instaladores", status: "INSTALLED", since: "2026-10-28", capacityKw: 2.8}]}
        ]}
};

// Bills per username, newest first
map<Bill[]> billDatabase = {
    "sam@gmail.com": [
        {billId: "FAC-2026-10-1001", cups: "ES0021000012345678SA", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 652, estimated: true, amountEur: 124.78, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-10-1002", cups: "ES0230000098765432SG", energyType: "GAS", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 260, estimated: false, amountEur: 31.15, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-09-1001", cups: "ES0021000012345678SA", energyType: "ELECTRICITY", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 268, estimated: false, amountEur: 60.20, dueDate: "2026-10-25", status: "PAID"},
        {billId: "FAC-2026-09-1002", cups: "ES0230000098765432SG", energyType: "GAS", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 180, estimated: false, amountEur: 23.50, dueDate: "2026-10-25", status: "PAID"},
        {billId: "FAC-2026-08-1001", cups: "ES0021000012345678SA", energyType: "ELECTRICITY", periodStart: "2026-08-01",
            periodEnd: "2026-08-31", consumptionKwh: 300, estimated: false, amountEur: 65.58, dueDate: "2026-09-25", status: "PAID"}
    ],
    "jane@gmail.com": [
        {billId: "FAC-2026-10-1401", cups: "ES0021000023456789JD", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 410, estimated: false, amountEur: 61.85, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-09-1401", cups: "ES0021000023456789JD", energyType: "ELECTRICITY", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 395, estimated: false, amountEur: 60.12, dueDate: "2026-10-25", status: "PAID"}
    ],
    "pam@gmail.com": [
        {billId: "FAC-2026-10-1201", cups: "ES0230000056789012PG", energyType: "GAS", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 2950, estimated: true, amountEur: 311.75, dueDate: "2026-11-25", status: "DISPUTED"},
        {billId: "FAC-2026-10-1202", cups: "ES0031000045678901PW", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 210, estimated: false, amountEur: 29.40, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-09-1201", cups: "ES0230000056789012PG", energyType: "GAS", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 980, estimated: false, amountEur: 109.15, dueDate: "2026-10-25", status: "PAID"}
    ],
    [GOOGLE_DEMO_KEY]: [
        {billId: "FAC-2026-10-1301", cups: "ES0021000067890123RS", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 190, estimated: false, amountEur: 41.80, dueDate: "2026-11-25", status: "DUE"}
    ],
    "emp@enrg.demo.choreolabs.com": [
        {billId: "FAC-2026-10-1101", cups: "ES0021000078901234EE", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 240, estimated: false, amountEur: 46.30, dueDate: "2026-11-25", status: "PAID"}
    ],
    "manager@enrg.demo.choreolabs.com": [
        {billId: "FAC-2026-10-1151", cups: "ES0021000089012345MM", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 355, estimated: false, amountEur: 74.83, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-10-1152", cups: "ES0230000090123456MG", energyType: "GAS", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 620, estimated: false, amountEur: 72.11, dueDate: "2026-11-25", status: "DUE"},
        {billId: "FAC-2026-09-1151", cups: "ES0021000089012345MM", energyType: "ELECTRICITY", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 330, estimated: false, amountEur: 70.63, dueDate: "2026-10-25", status: "PAID"}
    ],
    "ana@soltech.demo.choreolabs.com": [
        {billId: "FAC-2026-10-2001", cups: "ES0021000077001100BS", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 2140, estimated: false, amountEur: 375.08, dueDate: "2026-11-25", status: "DUE"}
    ],
    "luis@soltech.demo.choreolabs.com": [
        {billId: "FAC-2026-10-2001", cups: "ES0021000077001100BS", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 2140, estimated: false, amountEur: 375.08, dueDate: "2026-11-25", status: "DUE"}
    ],
    "carmen@voltcharge.demo.choreolabs.com": [
        {billId: "FAC-2026-10-2002", cups: "ES0031000088002200VC", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 9800, estimated: false, amountEur: 1210.54, dueDate: "2026-11-25", status: "DUE"}
    ],
    "diego@voltcharge.demo.choreolabs.com": [
        {billId: "FAC-2026-10-2002", cups: "ES0031000088002200VC", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 9800, estimated: false, amountEur: 1210.54, dueDate: "2026-11-25", status: "DUE"}
    ],
    "lucia_martin": [
        {billId: "FAC-2026-09-0901", cups: "ES0021000011112222LM", energyType: "ELECTRICITY", periodStart: "2026-09-01",
            periodEnd: "2026-09-30", consumptionKwh: 290, estimated: false, amountEur: 63.90, dueDate: "2026-10-25", status: "OVERDUE"}
    ],
    "javier_ruiz": [
        {billId: "FAC-2026-08-0902", cups: "ES0031000022223333JR", energyType: "ELECTRICITY", periodStart: "2026-08-01",
            periodEnd: "2026-08-31", consumptionKwh: 340, estimated: false, amountEur: 72.30, dueDate: "2026-09-25", status: "OVERDUE"}
    ],
    "elena_garcia": [
        {billId: "FAC-2026-10-0903", cups: "ES0021000033334444EG", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 1450, estimated: false, amountEur: 238.41, dueDate: "2026-11-25", status: "DUE"}
    ],
    "pablo_sanchez": [
        {billId: "FAC-2026-10-0904", cups: "ES0031000055556666PS", energyType: "ELECTRICITY", periodStart: "2026-10-01",
            periodEnd: "2026-10-31", consumptionKwh: 160, estimated: false, amountEur: 33.10, dueDate: "2026-11-25", status: "PAID"}
    ]
};

// Meter readings per username, oldest first (electricity kWh, gas m3)
map<MeterReading[]> readingDatabase = {
    "sam@gmail.com": [
        {cups: "ES0021000012345678SA", date: "2026-07-31", value: 9930, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0021000012345678SA", date: "2026-08-31", value: 10230, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0021000012345678SA", date: "2026-09-30", value: 10498, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0021000012345678SA", date: "2026-10-31", value: 11150, unit: "kWh", 'source: "ESTIMATED"},
        {cups: "ES0230000098765432SG", date: "2026-09-30", value: 1536.4, unit: "m3", 'source: "ACTUAL"},
        {cups: "ES0230000098765432SG", date: "2026-10-31", value: 1560.0, unit: "m3", 'source: "ACTUAL"}
    ],
    "jane@gmail.com": [
        {cups: "ES0021000023456789JD", date: "2026-09-30", value: 6120, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0021000023456789JD", date: "2026-10-31", value: 6530, unit: "kWh", 'source: "ACTUAL"}
    ],
    "pam@gmail.com": [
        {cups: "ES0230000056789012PG", date: "2026-09-30", value: 4210.0, unit: "m3", 'source: "ACTUAL"},
        {cups: "ES0230000056789012PG", date: "2026-10-31", value: 4478.2, unit: "m3", 'source: "ESTIMATED"},
        {cups: "ES0031000045678901PW", date: "2026-10-31", value: 3820, unit: "kWh", 'source: "ACTUAL"}
    ],
    [GOOGLE_DEMO_KEY]: [
        {cups: "ES0021000067890123RS", date: "2026-10-31", value: 8410, unit: "kWh", 'source: "ACTUAL"}
    ],
    "emp@enrg.demo.choreolabs.com": [
        {cups: "ES0021000078901234EE", date: "2026-10-31", value: 5240, unit: "kWh", 'source: "ACTUAL"}
    ],
    "manager@enrg.demo.choreolabs.com": [
        {cups: "ES0021000089012345MM", date: "2026-09-30", value: 12025, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0021000089012345MM", date: "2026-10-31", value: 12380, unit: "kWh", 'source: "ACTUAL"},
        {cups: "ES0230000090123456MG", date: "2026-10-31", value: 2894.5, unit: "m3", 'source: "ACTUAL"}
    ]
};

// Refund requests per username, newest first
map<Refund[]> refundDatabase = {
    "sam@gmail.com": [
        {refundId: "REF-1001", billId: "FAC-2026-08-1001", cups: "ES0021000012345678SA", amountEur: 18.40,
            reason: "Standing charge billed twice in August", submittedDate: "2026-09-04", status: "PAID"}
    ],
    "pam@gmail.com": [
        {refundId: "REF-1002", billId: "FAC-2026-10-1201", cups: "ES0230000056789012PG", amountEur: 180.00,
            reason: "Gas reading estimated at three times my usual use; the meter photo shows 4,296 m3",
            submittedDate: "2026-11-12", status: "PENDING"}
    ],
    "lucia_martin": [
        {refundId: "REF-0903", billId: "FAC-2026-09-0901", cups: "ES0021000011112222LM", amountEur: 35.00,
            reason: "Contracted power billed at 5.75 kW instead of 4.6 kW", submittedDate: "2026-10-08", status: "APPROVED"}
    ],
    "manager@enrg.demo.choreolabs.com": [
        {refundId: "REF-1004", billId: "FAC-2026-09-1151", cups: "ES0021000089012345MM", amountEur: 72.50,
            reason: "Thought September was overcharged (it matched the actual reading)", submittedDate: "2026-10-12", status: "REJECTED"}
    ]
};

Outage[] outageDatabase = [
    {outageId: "OUT-2611-301", city: "Madrid", postcodes: ["28001", "28005", "28009"], energyType: "ELECTRICITY",
        status: "ONGOING", startedAt: "2026-11-21T07:40:00+01:00", estimatedRestore: "2026-11-21T13:00:00+01:00",
        description: "Fault at a medium-voltage substation in central Madrid; the distribution company is rerouting supply."},
    {outageId: "OUT-2611-302", city: "Barcelona", postcodes: ["08028", "08014"], energyType: "GAS",
        status: "PLANNED", startedAt: "2026-11-25T09:00:00+01:00", estimatedRestore: "2026-11-25T14:00:00+01:00",
        description: "Planned network maintenance in Sants; gas supply interrupted for about five hours."},
    {outageId: "OUT-2611-298", city: "Valencia", postcodes: ["46023"], energyType: "ELECTRICITY",
        status: "RESOLVED", startedAt: "2026-11-18T19:10:00+01:00", estimatedRestore: "2026-11-18T21:30:00+01:00",
        description: "Storm damage to an overhead line near the port; supply restored."}
];

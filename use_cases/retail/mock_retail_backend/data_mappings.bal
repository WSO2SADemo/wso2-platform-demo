// Nordvik Studio mock data (in memory, reset on every restart).
//
// Login users (provisioned in IS by setup-is-identity-resources.sh from identity.json) are keyed by the
// email IS uses as their username; the rest are demo customers for the employee "all orders" view.
//
// Demo stories built into the data (see openapi-specs.md). The return-refund workflow approves ≤ €100 itself:
//  * sam@gmail.com — order NV-1042 (online): Organic Cotton T-shirt €39, "wrong colour" → startReturn (OBO) →
//    refunded automatically. Order NV-1057 (online): Wool Blend Coat €249 "arrived with a torn seam" → Returns
//    Agent review in ICP (asks for a photo) → Store Finance. Order NV-0988 (store): Linen Shirt already RETURNED →
//    a second return is rejected. Trying Pam's order NV-1063 → rejected (not his receipt).
//    "Do you have the Linen Shirt in white, size M?" → searchProducts → "buy it" → placeOrder (OBO).
//  * pam@gmail.com — Leather Ankle Boots €159 DAMAGED: PENDING return RET-1002 (the human-review example).
//  * manager@nvk.demo.choreolabs.com — also a customer (SSO showcase); a REJECTED return (worn, tags removed).
//  * jane@gmail.com — wallet (VC) user; bought in the Riga franchise store (Baltic Fashion Franchise).
//  * mark.taylor@example.com — new member from the wallet (VC) sign-up: PENDING_REGISTRATION, no orders.
//  * B2B: SwiftParcel Logistics users see the return pickups they collect; Baltic Fashion Franchise users see
//    the orders placed in its franchise stores (getPartnerRecords).

const SWIFTPARCEL = "SwiftParcel Logistics";
const BALTIC = "Baltic Fashion Franchise";
const STOCKHOLM = "Nordvik Stockholm Drottninggatan";
const RIGA = "Riga (Baltic Fashion Franchise)";
const TALLINN = "Tallinn (Baltic Fashion Franchise)";

// Catalogue: each colour is its own SKU, stock per size. Prices in EUR.
map<Product> productCatalog = {
    "TS-ORG-BLK": {sku: "TS-ORG-BLK", name: "Organic Cotton T-shirt", category: "T-shirts", colour: "Black",
        material: "100% organic cotton", priceEur: 39, stock: {"XS": 6, "S": 12, "M": 15, "L": 9, "XL": 4}},
    "TS-ORG-WHT": {sku: "TS-ORG-WHT", name: "Organic Cotton T-shirt", category: "T-shirts", colour: "White",
        material: "100% organic cotton", priceEur: 39, stock: {"XS": 3, "S": 8, "M": 11, "L": 7, "XL": 2}},
    "SH-LIN-WHT": {sku: "SH-LIN-WHT", name: "Linen Shirt", category: "Shirts", colour: "White",
        material: "100% linen", priceEur: 45, stock: {"S": 4, "M": 6, "L": 3, "XL": 0}},
    "SH-LIN-BLU": {sku: "SH-LIN-BLU", name: "Linen Shirt", category: "Shirts", colour: "Light blue",
        material: "100% linen", priceEur: 45, stock: {"S": 2, "M": 0, "L": 5, "XL": 1}},
    "JN-SLM-IND": {sku: "JN-SLM-IND", name: "Slim Jeans", category: "Jeans", colour: "Indigo",
        material: "98% cotton, 2% elastane", priceEur: 59, stock: {"28": 5, "30": 8, "32": 10, "34": 6, "36": 2}},
    "JK-DEN-BLU": {sku: "JK-DEN-BLU", name: "Denim Jacket", category: "Coats & jackets", colour: "Mid blue",
        material: "100% cotton denim", priceEur: 89, stock: {"S": 3, "M": 5, "L": 4, "XL": 2}},
    "KN-CRW-CRM": {sku: "KN-CRW-CRM", name: "Chunky Knit Sweater", category: "Knitwear", colour: "Cream",
        material: "70% wool, 30% recycled polyamide", priceEur: 79, stock: {"XS": 2, "S": 4, "M": 6, "L": 3, "XL": 1}},
    "CT-WOL-CML": {sku: "CT-WOL-CML", name: "Wool Blend Coat", category: "Coats & jackets", colour: "Camel",
        material: "60% wool, 40% recycled polyester", priceEur: 249, stock: {"XS": 1, "S": 2, "M": 3, "L": 2, "XL": 1}},
    "CT-WOL-BLK": {sku: "CT-WOL-BLK", name: "Wool Blend Coat", category: "Coats & jackets", colour: "Black",
        material: "60% wool, 40% recycled polyester", priceEur: 249, stock: {"XS": 0, "S": 0, "M": 2, "L": 3, "XL": 1}},
    "JK-RAN-OLV": {sku: "JK-RAN-OLV", name: "Rain Jacket", category: "Coats & jackets", colour: "Olive",
        material: "100% recycled polyester, water-repellent", priceEur: 129, stock: {"S": 3, "M": 4, "L": 4, "XL": 2}},
    "SH-BOO-BLK": {sku: "SH-BOO-BLK", name: "Leather Ankle Boots", category: "Shoes", colour: "Black",
        material: "Leather upper, rubber sole", priceEur: 159, stock: {"37": 2, "38": 3, "39": 4, "40": 3, "41": 2, "42": 1}},
    "AC-SCF-GRY": {sku: "AC-SCF-GRY", name: "Merino Scarf", category: "Accessories", colour: "Grey melange",
        material: "100% merino wool", priceEur: 35, stock: {"ONE SIZE": 20}}
};

function item(string sku, string size, string returnStatus = "NONE") returns OrderItem {
    Product p = <Product>productCatalog[sku];
    return {sku, name: p.name, colour: p.colour, size, priceEur: p.priceEur, returnStatus};
}

function ord(string orderId, string orderDate, string store, string status, OrderItem[] items) returns Order {
    decimal total = 0;
    foreach OrderItem i in items {
        total += i.priceEur;
    }
    return {orderId, orderDate, channel: store == "Online" ? "ONLINE" : "STORE", store, status, items, totalEur: total};
}

map<Member> memberDatabase = {
    "sam@gmail.com": {username: "sam@gmail.com", memberId: "NV40218573", fullName: "Sam Customer",
        city: "Stockholm", country: "Sweden", memberSince: "2021-03-14", status: "ACTIVE"},
    "jane@gmail.com": {username: "jane@gmail.com", memberId: "NV52731098", fullName: "Jane Doe",
        city: "Riga", country: "Latvia", memberSince: "2023-08-02", status: "ACTIVE"},
    "mark.taylor@example.com": {username: "mark.taylor@example.com", memberId: "NV63048125", fullName: "Mark Taylor",
        city: "Gothenburg", country: "Sweden", memberSince: "2026-12-01", status: "PENDING_REGISTRATION"},
    "pam@gmail.com": {username: "pam@gmail.com", memberId: "NV30195846", fullName: "Pam Williams",
        city: "Copenhagen", country: "Denmark", memberSince: "2022-05-20", status: "ACTIVE"},
    "rami.desilva@gmail.com": {username: "rami.desilva@gmail.com", memberId: "NV74412039", fullName: "Ramindu De Silva",
        city: "Tallinn", country: "Estonia", memberSince: "2024-02-10", status: "ACTIVE"},
    "emp@nvk.demo.choreolabs.com": {username: "emp@nvk.demo.choreolabs.com", memberId: "NV21583940", fullName: "Emp Employee",
        city: "Stockholm", country: "Sweden", memberSince: "2020-09-01", status: "ACTIVE"},
    "manager@nvk.demo.choreolabs.com": {username: "manager@nvk.demo.choreolabs.com", memberId: "NV90236471", fullName: "Mark Manager",
        city: "Stockholm", country: "Sweden", memberSince: "2019-01-15", status: "ACTIVE"},
    // B2B partner-organization users (no customer orders of their own)
    "ana@swiftparcel.demo.choreolabs.com": {username: "ana@swiftparcel.demo.choreolabs.com", memberId: "NV88001452",
        fullName: "Ana Lopes", city: "Malmö", country: "Sweden", memberSince: "2022-01-01", status: "ACTIVE",
        organization: SWIFTPARCEL},
    "luis@swiftparcel.demo.choreolabs.com": {username: "luis@swiftparcel.demo.choreolabs.com", memberId: "NV88001453",
        fullName: "Luis Moreau", city: "Malmö", country: "Sweden", memberSince: "2022-01-01", status: "ACTIVE",
        organization: SWIFTPARCEL},
    "carmen@balticfashion.demo.choreolabs.com": {username: "carmen@balticfashion.demo.choreolabs.com", memberId: "NV88002769",
        fullName: "Carmen Ruiz", city: "Riga", country: "Latvia", memberSince: "2023-06-01", status: "ACTIVE",
        organization: BALTIC},
    "diego@balticfashion.demo.choreolabs.com": {username: "diego@balticfashion.demo.choreolabs.com", memberId: "NV88002770",
        fullName: "Diego Navarro", city: "Tallinn", country: "Estonia", memberSince: "2023-06-01", status: "ACTIVE",
        organization: BALTIC},
    // demo customers (no login) for the employee views
    "lucia_martin": {username: "lucia_martin", memberId: "NV11840295", fullName: "Lucia Martin",
        city: "Oslo", country: "Norway", memberSince: "2022-11-03", status: "ACTIVE"},
    "jonas_weber": {username: "jonas_weber", memberId: "NV22951738", fullName: "Jonas Weber",
        city: "Riga", country: "Latvia", memberSince: "2024-04-18", status: "ACTIVE"},
    "elena_rossi": {username: "elena_rossi", memberId: "NV88003915", fullName: "Elena Rossi",
        city: "Helsinki", country: "Finland", memberSince: "2021-07-07", status: "ACTIVE"},
    "pieter_devries": {username: "pieter_devries", memberId: "NV33690517", fullName: "Pieter de Vries",
        city: "Tallinn", country: "Estonia", memberSince: "2025-01-22", status: "ACTIVE"}
};

// Orders per username, newest first
map<Order[]> orderDatabase = {
    "sam@gmail.com": [
        ord("NV-1057", "2026-11-28", "Online", "DELIVERED", [item("CT-WOL-CML", "M")]),
        ord("NV-1042", "2026-11-21", "Online", "DELIVERED", [item("TS-ORG-BLK", "M"), item("JN-SLM-IND", "32")]),
        ord("NV-0988", "2026-10-30", STOCKHOLM, "COLLECTED", [item("SH-LIN-BLU", "M", "RETURNED"), item("AC-SCF-GRY", "ONE SIZE")])
    ],
    "pam@gmail.com": [
        ord("NV-1063", "2026-11-25", "Online", "DELIVERED", [item("SH-BOO-BLK", "38", "RETURN_REQUESTED"), item("KN-CRW-CRM", "S")])
    ],
    "jane@gmail.com": [
        ord("NV-1071", "2026-11-29", RIGA, "COLLECTED", [item("JK-DEN-BLU", "S"), item("TS-ORG-WHT", "S")])
    ],
    "rami.desilva@gmail.com": [
        ord("NV-1015", "2026-11-08", TALLINN, "COLLECTED", [item("KN-CRW-CRM", "L")]),
        ord("NV-0954", "2026-10-12", "Online", "DELIVERED", [item("JK-RAN-OLV", "L", "RETURNED")])
    ],
    "emp@nvk.demo.choreolabs.com": [
        ord("NV-1033", "2026-11-17", STOCKHOLM, "COLLECTED", [item("TS-ORG-WHT", "L"), item("JN-SLM-IND", "34")])
    ],
    "manager@nvk.demo.choreolabs.com": [
        ord("NV-1048", "2026-11-23", "Online", "DELIVERED", [item("CT-WOL-BLK", "L")]),
        ord("NV-0971", "2026-10-21", "Online", "DELIVERED", [item("JK-RAN-OLV", "M", "RETURN_REJECTED")])
    ],
    "lucia_martin": [
        ord("NV-1066", "2026-11-26", "Online", "DELIVERED", [item("SH-LIN-WHT", "S", "RETURN_REQUESTED")])
    ],
    "jonas_weber": [
        ord("NV-1059", "2026-11-24", RIGA, "COLLECTED", [item("CT-WOL-BLK", "M", "RETURN_REQUESTED")])
    ],
    "elena_rossi": [
        ord("NV-1021", "2026-11-12", "Online", "DELIVERED", [item("KN-CRW-CRM", "M", "RETURNED"), item("AC-SCF-GRY", "ONE SIZE")])
    ],
    "pieter_devries": [
        ord("NV-1069", "2026-11-27", TALLINN, "COLLECTED", [item("SH-BOO-BLK", "42"), item("JN-SLM-IND", "34")])
    ]
};

// Returns per username, newest first
map<ReturnRequest[]> returnDatabase = {
    "sam@gmail.com": [
        {returnId: "RET-0991", orderId: "NV-0988", sku: "SH-LIN-BLU", itemName: "Linen Shirt", reason: "CHANGED_MIND",
            description: "Colour looked different in the store light.", amountEur: 45, submittedDate: "2026-11-02",
            pickupBy: "In store", status: "REFUNDED"}
    ],
    "pam@gmail.com": [
        {returnId: "RET-1002", orderId: "NV-1063", sku: "SH-BOO-BLK", itemName: "Leather Ankle Boots", reason: "DAMAGED",
            description: "The sole of the left boot came loose after two days; photo attached.", amountEur: 159,
            submittedDate: "2026-12-01", pickupBy: SWIFTPARCEL, status: "PENDING"}
    ],
    "rami.desilva@gmail.com": [
        {returnId: "RET-0960", orderId: "NV-0954", sku: "JK-RAN-OLV", itemName: "Rain Jacket", reason: "NOT_AS_DESCRIBED",
            description: "Not water-repellent as described — soaked through in light rain.", amountEur: 129,
            submittedDate: "2026-10-19", pickupBy: SWIFTPARCEL, status: "REFUNDED"}
    ],
    "manager@nvk.demo.choreolabs.com": [
        {returnId: "RET-0978", orderId: "NV-0971", sku: "JK-RAN-OLV", itemName: "Rain Jacket", reason: "CHANGED_MIND",
            description: "Don't need it after all.", amountEur: 129, submittedDate: "2026-11-20", pickupBy: SWIFTPARCEL,
            status: "REJECTED"}
    ],
    "lucia_martin": [
        {returnId: "RET-1004", orderId: "NV-1066", sku: "SH-LIN-WHT", itemName: "Linen Shirt", reason: "WRONG_ITEM",
            description: "Received size L instead of S.", amountEur: 45, submittedDate: "2026-11-30",
            pickupBy: SWIFTPARCEL, status: "PENDING"}
    ],
    "jonas_weber": [
        {returnId: "RET-1003", orderId: "NV-1059", sku: "CT-WOL-BLK", itemName: "Wool Blend Coat", reason: "DAMAGED",
            description: "Moth hole on the left sleeve.", amountEur: 249, submittedDate: "2026-11-29",
            pickupBy: "In store", status: "APPROVED"}
    ],
    "elena_rossi": [
        {returnId: "RET-1025", orderId: "NV-1021", sku: "KN-CRW-CRM", itemName: "Chunky Knit Sweater", reason: "CHANGED_MIND",
            description: "Too warm for me.", amountEur: 79, submittedDate: "2026-11-15", pickupBy: SWIFTPARCEL,
            status: "REFUNDED"}
    ]
};

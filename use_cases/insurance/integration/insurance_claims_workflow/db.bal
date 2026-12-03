import ballerina/sql;
import ballerinax/mysql;
import ballerinax/mysql.driver as _;

// Claim status store for the portal (list + timeline). Written ONLY through workflow
// activities (and once by the service when a claim is created), so every write is part of
// the durable history and is not repeated on replay. The workflow engine (Temporal) stays
// the source of truth for execution; this is the customer-facing projection of it.
final mysql:Client claimsDb = check new (host = dbHost, port = dbPort, user = dbUser,
    password = dbPassword, database = dbName, connectionPool = {maxOpenConnections: 5});

function initSchema() returns error? {
    _ = check claimsDb->execute(`CREATE TABLE IF NOT EXISTS claims (
        claim_id VARCHAR(64) PRIMARY KEY,
        username VARCHAR(255) NOT NULL,
        flow VARCHAR(16) NOT NULL,
        claim_type VARCHAR(64) NOT NULL,
        amount DECIMAL(12,2) NOT NULL,
        description TEXT,
        status VARCHAR(32) NOT NULL,
        status_message TEXT,
        policy_number VARCHAR(64),
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        updated_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
        INDEX idx_claims_user (username))`);
    _ = check claimsDb->execute(`CREATE TABLE IF NOT EXISTS claim_events (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        claim_id VARCHAR(64) NOT NULL,
        status VARCHAR(32) NOT NULL,
        message TEXT,
        actor VARCHAR(255),
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_events_claim (claim_id))`);
    _ = check claimsDb->execute(`CREATE TABLE IF NOT EXISTS claim_documents (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        claim_id VARCHAR(64) NOT NULL,
        file_name VARCHAR(255) NOT NULL,
        content_type VARCHAR(128),
        note TEXT,
        content MEDIUMTEXT,
        uploaded_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_docs_claim (claim_id))`);
    _ = check claimsDb->execute(`CREATE TABLE IF NOT EXISTS claim_messages (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        claim_id VARCHAR(64) NOT NULL,
        role VARCHAR(16) NOT NULL,
        text TEXT,
        token VARCHAR(255),
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_msgs_claim (claim_id))`);
}

// Chat transcript of the agent flow: the customer's messages. The agent's answers are its
// notifyCustomer events (claim_events), merged into the conversation by the portal.
function insertMessage(string claimId, string role, string text, string? token = ()) returns error? {
    _ = check claimsDb->execute(`INSERT INTO claim_messages (claim_id, role, text, token)
        VALUES (${claimId}, ${role}, ${text}, ${token})`);
}

function listMessages(string claimId) returns ClaimMessage[]|error {
    stream<ClaimMessage, sql:Error?> rows = claimsDb->query(`SELECT role, COALESCE(text, '') AS text,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%s.%fZ') AS createdAt FROM claim_messages
        WHERE claim_id = ${claimId} ORDER BY id`);
    return from ClaimMessage m in rows select m;
}

function insertClaim(string claimId, string username, string flow, NewClaim c) returns error? {
    _ = check claimsDb->execute(`INSERT INTO claims (claim_id, username, flow, claim_type, amount,
        description, status, status_message) VALUES (${claimId}, ${username}, ${flow}, ${c.claimType},
        ${c.amount}, ${c.description}, ${SUBMITTED}, 'Claim submitted')`);
    _ = check claimsDb->execute(`INSERT INTO claim_events (claim_id, status, message, actor)
        VALUES (${claimId}, ${SUBMITTED}, 'Claim submitted', ${username})`);
}

function updateStatus(string claimId, string status, string message, string actor,
        string? policyNumber = ()) returns error? {
    if policyNumber is string {
        _ = check claimsDb->execute(`UPDATE claims SET status = ${status}, status_message = ${message},
            policy_number = ${policyNumber} WHERE claim_id = ${claimId}`);
    } else {
        _ = check claimsDb->execute(`UPDATE claims SET status = ${status}, status_message = ${message}
            WHERE claim_id = ${claimId}`);
    }
    _ = check claimsDb->execute(`INSERT INTO claim_events (claim_id, status, message, actor)
        VALUES (${claimId}, ${status}, ${message}, ${actor})`);
}

function insertDocument(string claimId, DocumentSubmission d) returns error? {
    // Same file name again (e.g. "Use a sample document" clicked twice) replaces the earlier upload instead of listing it twice.
    _ = check claimsDb->execute(`DELETE FROM claim_documents WHERE claim_id = ${claimId} AND file_name = ${d.fileName}`);
    _ = check claimsDb->execute(`INSERT INTO claim_documents (claim_id, file_name, content_type, note, content)
        VALUES (${claimId}, ${d.fileName}, ${d.contentType}, ${d.note}, ${d.content})`);
}

type ClaimRow record {|
    string claim_id;
    string flow;
    string claim_type;
    decimal amount;
    string? description;
    string status;
    string? status_message;
    string? policy_number;
    string created_at;
    string updated_at;
|};

function toSummary(ClaimRow r) returns ClaimSummary => {
    claimId: r.claim_id, flow: r.flow, claimType: r.claim_type, amount: r.amount,
    description: r.description ?: "", status: r.status, statusMessage: r.status_message ?: "",
    policyNumber: r.policy_number, createdAt: r.created_at, updatedAt: r.updated_at
};

function listClaims(string username) returns ClaimSummary[]|error {
    stream<ClaimRow, sql:Error?> rows = claimsDb->query(`SELECT claim_id, flow, claim_type, amount, description, status, status_message, policy_number,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at, DATE_FORMAT(updated_at, '%Y-%m-%dT%H:%i:%sZ') AS updated_at
        FROM claims WHERE username = ${username} ORDER BY created_at DESC`);
    return from ClaimRow r in rows select toSummary(r);
}

function getClaim(string claimId, string username) returns ClaimDetail|error? {
    ClaimRow|sql:Error row = claimsDb->queryRow(`SELECT claim_id, flow, claim_type, amount, description, status, status_message, policy_number,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at, DATE_FORMAT(updated_at, '%Y-%m-%dT%H:%i:%sZ') AS updated_at
        FROM claims WHERE claim_id = ${claimId} AND username = ${username}`);
    if row is sql:NoRowsError {
        return ();
    }
    ClaimSummary s = toSummary(check row);
    stream<ClaimEvent, sql:Error?> ev = claimsDb->query(`SELECT status, COALESCE(message, '') AS message,
        COALESCE(actor, '') AS actor, DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%s.%fZ') AS createdAt
        FROM claim_events WHERE claim_id = ${claimId} ORDER BY id`);
    ClaimEvent[] events = check from ClaimEvent e in ev select e;
    stream<ClaimDocument, sql:Error?> docs = claimsDb->query(`SELECT file_name AS fileName,
        COALESCE(content_type, '') AS contentType, COALESCE(note, '') AS note,
        DATE_FORMAT(uploaded_at, '%Y-%m-%dT%H:%i:%sZ') AS uploadedAt
        FROM claim_documents WHERE claim_id = ${claimId} ORDER BY id`);
    ClaimDocument[] documents = check from ClaimDocument d in docs select d;
    ClaimMessage[] messages = check listMessages(claimId);
    return {...s, events, documents, messages};
}

function hasDocument(string claimId) returns boolean|error {
    int n = check claimsDb->queryRow(`SELECT COUNT(*) FROM claim_documents WHERE claim_id = ${claimId}`);
    return n > 0;
}

function claimOwner(string claimId) returns string|error {
    return claimsDb->queryRow(`SELECT username FROM claims WHERE claim_id = ${claimId}`);
}

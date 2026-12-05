import ballerina/sql;
import ballerinax/mysql;
import ballerinax/mysql.driver as _;

// Refund status store for the portal (list + timeline). Written ONLY through workflow
// activities (and once by the service when a refund is created), so every write is part of
// the durable history and is not repeated on replay. The workflow engine (Temporal) stays
// the source of truth for execution; this is the customer-facing projection of it.
final mysql:Client refundsDb = check new (host = dbHost, port = dbPort, user = dbUser,
    password = dbPassword, database = dbName, connectionPool = {maxOpenConnections: 5});

function initSchema() returns error? {
    _ = check refundsDb->execute(`CREATE TABLE IF NOT EXISTS refunds (
        refund_id VARCHAR(64) PRIMARY KEY,
        username VARCHAR(255) NOT NULL,
        flow VARCHAR(16) NOT NULL,
        order_id VARCHAR(64) NOT NULL,
        sku VARCHAR(64) NOT NULL,
        refund_type VARCHAR(64) NOT NULL,
        amount DECIMAL(12,2) NOT NULL,
        reason TEXT,
        status VARCHAR(32) NOT NULL,
        status_message TEXT,
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        updated_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
        INDEX idx_refunds_user (username))`);
    _ = check refundsDb->execute(`CREATE TABLE IF NOT EXISTS refund_events (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        refund_id VARCHAR(64) NOT NULL,
        status VARCHAR(32) NOT NULL,
        message TEXT,
        actor VARCHAR(255),
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_events_refund (refund_id))`);
    _ = check refundsDb->execute(`CREATE TABLE IF NOT EXISTS refund_documents (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        refund_id VARCHAR(64) NOT NULL,
        file_name VARCHAR(255) NOT NULL,
        content_type VARCHAR(128),
        note TEXT,
        content MEDIUMTEXT,
        uploaded_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_docs_refund (refund_id))`);
    _ = check refundsDb->execute(`CREATE TABLE IF NOT EXISTS refund_messages (
        id BIGINT AUTO_INCREMENT PRIMARY KEY,
        refund_id VARCHAR(64) NOT NULL,
        role VARCHAR(16) NOT NULL,
        text TEXT,
        token VARCHAR(255),
        created_at TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3),
        INDEX idx_msgs_refund (refund_id))`);
}

// Chat transcript of the agent flow: the customer's messages. The agent's answers are its
// notifyCustomer events (refund_events), merged into the conversation by the portal.
function insertMessage(string refundId, string role, string text, string? token = ()) returns error? {
    _ = check refundsDb->execute(`INSERT INTO refund_messages (refund_id, role, text, token)
        VALUES (${refundId}, ${role}, ${text}, ${token})`);
}

function listMessages(string refundId) returns RefundMessage[]|error {
    stream<RefundMessage, sql:Error?> rows = refundsDb->query(`SELECT role, COALESCE(text, '') AS text,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%s.%fZ') AS createdAt FROM refund_messages
        WHERE refund_id = ${refundId} ORDER BY id`);
    return from RefundMessage m in rows select m;
}

function insertRefund(string refundId, string username, string flow, NewRefund r) returns error? {
    _ = check refundsDb->execute(`INSERT INTO refunds (refund_id, username, flow, order_id, sku, refund_type, amount,
        reason, status, status_message) VALUES (${refundId}, ${username}, ${flow}, ${r.orderId}, ${r.sku}, ${r.refundType},
        ${r.amount}, ${r.reason}, ${SUBMITTED}, 'Refund requested')`);
    _ = check refundsDb->execute(`INSERT INTO refund_events (refund_id, status, message, actor)
        VALUES (${refundId}, ${SUBMITTED}, 'Refund requested', ${username})`);
}

function updateStatus(string refundId, string status, string message, string actor) returns error? {
    _ = check refundsDb->execute(`UPDATE refunds SET status = ${status}, status_message = ${message}
        WHERE refund_id = ${refundId}`);
    _ = check refundsDb->execute(`INSERT INTO refund_events (refund_id, status, message, actor)
        VALUES (${refundId}, ${status}, ${message}, ${actor})`);
}

function insertDocument(string refundId, DocumentSubmission d) returns error? {
    // Same file name again (e.g. "Use a sample document" clicked twice) replaces the earlier upload instead of listing it twice.
    _ = check refundsDb->execute(`DELETE FROM refund_documents WHERE refund_id = ${refundId} AND file_name = ${d.fileName}`);
    _ = check refundsDb->execute(`INSERT INTO refund_documents (refund_id, file_name, content_type, note, content)
        VALUES (${refundId}, ${d.fileName}, ${d.contentType}, ${d.note}, ${d.content})`);
}

type RefundRow record {|
    string refund_id;
    string flow;
    string order_id;
    string sku;
    string refund_type;
    decimal amount;
    string? reason;
    string status;
    string? status_message;
    string created_at;
    string updated_at;
|};

function toSummary(RefundRow r) returns RefundSummary => {
    refundId: r.refund_id, flow: r.flow, orderId: r.order_id, sku: r.sku, refundType: r.refund_type, amount: r.amount,
    reason: r.reason ?: "", status: r.status, statusMessage: r.status_message ?: "",
    createdAt: r.created_at, updatedAt: r.updated_at
};

function listRefunds(string username) returns RefundSummary[]|error {
    stream<RefundRow, sql:Error?> rows = refundsDb->query(`SELECT refund_id, flow, order_id, sku, refund_type, amount, reason, status, status_message,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at, DATE_FORMAT(updated_at, '%Y-%m-%dT%H:%i:%sZ') AS updated_at
        FROM refunds WHERE username = ${username} ORDER BY created_at DESC`);
    return from RefundRow r in rows select toSummary(r);
}

function getRefund(string refundId, string username) returns RefundDetail|error? {
    RefundRow|sql:Error row = refundsDb->queryRow(`SELECT refund_id, flow, order_id, sku, refund_type, amount, reason, status, status_message,
        DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at, DATE_FORMAT(updated_at, '%Y-%m-%dT%H:%i:%sZ') AS updated_at
        FROM refunds WHERE refund_id = ${refundId} AND username = ${username}`);
    if row is sql:NoRowsError {
        return ();
    }
    RefundSummary s = toSummary(check row);
    stream<RefundEvent, sql:Error?> ev = refundsDb->query(`SELECT status, COALESCE(message, '') AS message,
        COALESCE(actor, '') AS actor, DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%s.%fZ') AS createdAt
        FROM refund_events WHERE refund_id = ${refundId} ORDER BY id`);
    RefundEvent[] events = check from RefundEvent e in ev select e;
    stream<RefundDocument, sql:Error?> docs = refundsDb->query(`SELECT file_name AS fileName,
        COALESCE(content_type, '') AS contentType, COALESCE(note, '') AS note,
        DATE_FORMAT(uploaded_at, '%Y-%m-%dT%H:%i:%sZ') AS uploadedAt
        FROM refund_documents WHERE refund_id = ${refundId} ORDER BY id`);
    RefundDocument[] documents = check from RefundDocument d in docs select d;
    RefundMessage[] messages = check listMessages(refundId);
    return {...s, events, documents, messages};
}

function hasDocument(string refundId) returns boolean|error {
    int n = check refundsDb->queryRow(`SELECT COUNT(*) FROM refund_documents WHERE refund_id = ${refundId}`);
    return n > 0;
}

function refundRow(string refundId) returns record {|string username; string order_id; string sku; string refund_type;|}|error {
    return refundsDb->queryRow(`SELECT username, order_id, sku, refund_type FROM refunds WHERE refund_id = ${refundId}`);
}

// Another refund of the same item that is still open or already paid (REJECTED / EXPIRED ones don't count) —
// the workflow's own guard against refunding one item twice. Empty string = none.
function otherRefundOfItem(string username, string orderId, string sku, string exceptRefundId) returns string|error {
    stream<record {|string refund_id;|}, sql:Error?> rows = refundsDb->query(`SELECT refund_id FROM refunds
        WHERE username = ${username} AND order_id = ${orderId} AND sku = ${sku} AND refund_id <> ${exceptRefundId}
        AND status NOT IN ('REJECTED', 'EXPIRED') ORDER BY created_at LIMIT 1`);
    record {|string refund_id;|}[] found = check from var r in rows select r;
    return found.length() > 0 ? found[0].refund_id : "";
}

import ballerina/http;

// Direct RAG query service, mirroring vectordbingectionintegration/main.bal's
// standalone `/taxGuidanceRAG` service — exposes the same vector-DB
// document lookup the chat agent already uses internally as a tool
// (getTaxInfoFromVectorDB, agents.bal; queryVectorDBInformation,
// functions.bal) as its own HTTP contract, for callers that want a direct
// RAG answer without going through the conversational chat/OBO flow.
// Mounted on the same listener as every other service in this package — a
// new base path, not a new port. Published on APIM AIO as
// TaxGuidanceRAGAPI, see scripts/02.1-...sh.
//
// Endpoint:
//   POST /taxGuidanceRAG/query — direct RAG query, no chat/session state
service /taxGuidanceRAG on tax_agentListener {

    resource function post query(@http:Payload string userQuery) returns json|error {
        do {
            string response = check queryVectorDBInformation(userQuery);
            return response;
        } on fail error err {
            return error("unhandled error", err);
        }
    }

}

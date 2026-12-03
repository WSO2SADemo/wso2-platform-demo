import ballerina/ai;
import ballerina/log;

public function main() returns error? {
    if !enableIngestion {
        log:printInfo("Ingestion is disabled. Set 'enableIngestion' to true to run.");
        return;
    }
    do {
        ai:Document[]|ai:Document aiDocumentAiDocument = check aiTextdataloader.load();
        // [ADDED] Log after data is successfully loaded
        log:printInfo("All data read by aiTextdataloader successfully.");
        // [ADDED] Use OpenAI embedding provider path
        check aiVectorknowledgebase.ingest(aiDocumentAiDocument);
        // [COMMENTED-OUT] WSO2 provider ingest call
        // check pineconeWso2aiVectorknowledgebaseResult.ingest(aiDocumentAiDocument);
        // [ADDED] Log after data is uploaded to the vector DB
        log:printInfo("All data uploaded to the vector DB successfully.");
    } on fail error e {
        log:printError("Error occurred", 'error = e);
        return e;
    }
}

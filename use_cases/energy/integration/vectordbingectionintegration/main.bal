import ballerina/ai;
import ballerina/http;

listener http:Listener httpDefaultListener = http:getDefaultListener();

service /tariffAssistanceRAG on httpDefaultListener {
    resource function post query(@http:Payload string userQuery) returns json|error {
        do {
            // [COMMENTED-OUT] WSO2 provider retrieve call
            // ai:QueryMatch[] aiQuerymatch = check pineconeWso2aiVectorknowledgebaseResult.retrieve(string `${userQuery}`);
            // [ADDED] Use OpenAI-backed VectorKnowledgeBase for retrieval
            ai:QueryMatch[] aiQuerymatch = check aiVectorknowledgebase.retrieve(string `${userQuery}`);
            ai:ChatUserMessage aiChatusermessage = ai:augmentUserQuery(aiQuerymatch, string `${userQuery}`);
            // [COMMENTED-OUT] WSO2 model provider generate call
            // string response = check aiWso2modelproviderNew->generate(check aiChatusermessage.content.ensureType());
            // [ADDED] OpenAI model provider generate call
            string response = check openaiModelprovider->generate(check aiChatusermessage.content.ensureType());
            return response;
        } on fail error err {
            // handle error
            return error("unhandled error", err);
        }
    }

    resource function post agent_chat() returns json|error {
        do {

        } on fail error err {
            // handle error
            return error("unhandled error", err);
        }
    }

}

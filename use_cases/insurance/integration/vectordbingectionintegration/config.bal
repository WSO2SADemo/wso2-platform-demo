import ballerina/os;
configurable string pineconeKey = os:getEnv("pineconeKey");
configurable string pineconeURL = os:getEnv("pineconeURL");
configurable string pineconeWso2ProviderURL = os:getEnv("pineconeWso2ProviderURL");
configurable string pineconeOpenAiProviderURL = os:getEnv("pineconeOpenAiProviderURL");
configurable string openAIKey = os:getEnv("openAIKey");
configurable boolean enableIngestion = check boolean:fromString(os:getEnv("enableIngestion"));
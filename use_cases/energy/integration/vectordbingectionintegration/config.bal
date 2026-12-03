import ballerina/os;
configurable string pineconeKey = os:getEnv("pineconeKey");
configurable string pineconeURL = os:getEnv("pineconeURL");
configurable string pineconeWso2ProviderURL = os:getEnv("pineconeWso2ProviderURL");
configurable string pineconeOpenAiProviderURL = os:getEnv("pineconeOpenAiProviderURL");

// Pinecone namespace of this use case's documents. All packs share one index (credentials.json pinecone.url);
// each pack has its own namespace so the agents never retrieve another industry's text (insurance = default "").
configurable string pineconeNamespace = "energy";
configurable string openAIKey = os:getEnv("openAIKey");
configurable boolean enableIngestion = check boolean:fromString(os:getEnv("enableIngestion"));
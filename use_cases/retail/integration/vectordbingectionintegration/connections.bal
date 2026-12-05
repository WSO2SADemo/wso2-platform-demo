import ballerina/ai;
import ballerinax/ai.openai;
import ballerinax/ai.pinecone;

final pinecone:VectorStore pineconeVectorstore = check new (string `${pineconeURL}`, string `${pineconeKey}`,
    config = {namespace: pineconeNamespace});
// [COMMENTED-OUT] WSO2 provider path — aiVectorknowledgebase was backed by pineconeURL (OpenAI dims)
// final ai:VectorKnowledgeBase aiVectorknowledgebase = new (pineconeVectorstore, openaiEmbeddingprovider);

// [ADDED] OpenAI provider path — backed by pineconeOpenAiProviderURL
final pinecone:VectorStore pineconeOpenAiVectorstore = check new (string `${pineconeOpenAiProviderURL}`, string `${pineconeKey}`,
    config = {namespace: pineconeNamespace});
final ai:VectorKnowledgeBase aiVectorknowledgebase = new (pineconeOpenAiVectorstore, openaiEmbeddingprovider);
final ai:TextDataLoader aiTextdataloader = check new ("./resources/NordvikStudio-Customer-Care-Guide.md");
final openai:EmbeddingProvider openaiEmbeddingprovider = check new (string `${openAIKey}`, "text-embedding-3-small");

// [COMMENTED-OUT] WSO2 embedding provider and its VectorKnowledgeBase
// final pinecone:VectorStore pineconeWso2AiProviderVectorstoreResult = check new (string `${pineconeWso2ProviderURL}`, string `${pineconeKey}`);
// final ai:Wso2EmbeddingProvider aiWso2embeddingprovider = check ai:getDefaultEmbeddingProvider();
// final ai:VectorKnowledgeBase pineconeWso2aiVectorknowledgebaseResult = new (pineconeWso2AiProviderVectorstoreResult, aiWso2embeddingprovider, ai:AUTO);
// [COMMENTED-OUT] WSO2 model provider for chat generation
// final ai:Wso2ModelProvider aiWso2modelproviderNew = check ai:getDefaultModelProvider();

// [ADDED] OpenAI model provider for chat generation
final openai:ModelProvider openaiModelprovider = check new (string `${openAIKey}`, openai:GPT_4O);
// [REMOVED 2026-11-22] aiWso2modelprovider (ai:getDefaultModelProvider()) and the unused TestAgent in agents.bal:
// they made every run fail unless a Config.toml carried [ballerina.ai.wso2ProviderConfig].

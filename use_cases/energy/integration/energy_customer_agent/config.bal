import ballerina/os;

configurable string mcpServerTokenURL = os:getEnv("mcpServerTokenURL");
configurable string agentAppClientId = os:getEnv("agentAppClientId");
configurable string agentAppClientSecret = os:getEnv("agentAppClientSecret");
configurable string redirectUri = os:getEnv("redirectUri");
configurable string mcpServerClientSecret = os:getEnv("mcpServerClientSecret");
configurable string keystorePath = os:getEnv("keystorePath");
configurable string keystorePassword = os:getEnv("keystorePassword");
configurable string truststorePath = os:getEnv("truststorePath");
configurable string truststorePassword = os:getEnv("truststorePassword");
configurable string energyMcpServerURL = os:getEnv("energyMcpServerURL");
configurable string agentID = os:getEnv("agentID");
configurable string agentSecret = os:getEnv("agentSecret");
configurable string mistralKey = os:getEnv("mistralKey");
// Generic proxy-scoped access token for whichever model provider is
// currently active in connections.bal (openaiModelprovider, as of
// 2026-09-09 — mistralModelprovider is the commented-out alternative) —
// renamed from mistralAccessToken since it now backs either provider,
// not just Mistral's.
configurable string llmProxyAccessToken = os:getEnv("llmProxyAccessToken");
configurable string wso2aigw_llmEnergyProxyURL = os:getEnv("wso2aigw_llmEnergyProxyURL");
configurable string wso2ProviderConfigServiceUrl = os:getEnv("wso2ProviderConfigServiceUrl");
configurable string wso2ProviderConfigAccessToken = os:getEnv("wso2ProviderConfigAccessToken");

configurable string pineConeKey = os:getEnv("pineConeKey");
configurable string pineconeURL = os:getEnv("pineconeURL");

// Pinecone namespace of this use case's documents. All packs share one index (credentials.json pinecone.url);
// each pack has its own namespace so the agents never retrieve another industry's text (insurance = default "").
configurable string pineconeNamespace = "energy";
configurable string openAIKey = os:getEnv("openAIKey");

// OBO flow config
configurable string oboIsBaseUrl = os:getEnv("oboIsBaseUrl");
configurable string oboCallbackUrl = os:getEnv("oboCallbackUrl");

// true when oboIsBaseUrl / mcpServerTokenURL is the on-prem WSO2 IS (self-signed wso2carbon
// cert, trusted via truststorePath); false for Asgardeo (public CA). See idpSecureSocket().
configurable boolean idpUseTruststore = false;

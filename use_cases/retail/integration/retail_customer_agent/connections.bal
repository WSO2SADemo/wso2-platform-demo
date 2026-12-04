import ballerina/ai;
import ballerina/http;
// [COMMENTED-OUT] only needed by the commented-out mistralModelprovider
// alternative below — uncomment together with that block.
// import ballerinax/ai.mistral;
import ballerinax/ai.openai;
import ballerinax/ai.pinecone;
// Agent Manager tracing via ballerina/otel (ballerinax/amp has no Ballerina 2201.14 release; see
// configure-agent-manager-integration.sh). Config: [ballerina.otel] in Config.toml/config-map.
import ballerina/otel as _;

// Model access is per-key/account on Mistral's Free plan, not a flat
// rate limit — confirmed live 2026-09-06 with a raw curl straight to
// api.mistral.ai (bypassing retail-llmproxy entirely) using the
// current mistral_key: mistral-large-latest 403s ("This model is not
// available in your subscription tier" — see README.md Step 14) and
// mistral-small-latest gets a 429 with `x-ratelimit-limit-req-minute: 0`
// (i.e. the Free plan doesn't include it at all — a hard model-access
// gate dressed up as a rate-limit error, not "too many requests"; tried
// 3 different keys across 2 different Mistral accounts, all identical).
// ministral-8b-latest (what the legacy "mistral-tiny" alias resolves to
// server-side) DOES work — confirmed 200 with a real quota
// (`x-ratelimit-limit-req-minute: 188`) on the exact same key/environment
// that 429s on mistral-small-latest. Use this exact enum value, not the
// "mistral-tiny" alias string itself — ballerinax/ai.mistral 1.2.4's
// ModelProvider takes a MISTRAL_AI_MODEL_NAMES enum, not an arbitrary
// string, and "mistral-tiny" isn't one of its defined literals (a build
// error: "incompatible types: expected '...:MISTRAL_AI_MODEL_NAMES',
// found 'string'") even though Mistral's own API accepts it fine.
// [COMMENTED-OUT] Mistral model provider alternative — via the AI
// Gateway's Mistral LLM proxy (retail-llmproxy,
// scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh). To switch back:
// comment out openaiModelprovider below, uncomment this block, update
// functions.bal's/obo_service.bal's model references back to
// mistralModelprovider, then re-run
// scripts/12-deploy-integration-retail-customer-agent.sh and answer
// "no" to its OpenAI-key prompt — that sources llmProxyAccessToken /
// wso2aigw_llmRetailProxyURL from credentials.json's
// mistral.retail_app_customer_llm_proxy(_url) instead of the openAI.*
// equivalents used below.
// final mistral:ModelProvider mistralModelprovider = check new (llmProxyAccessToken, mistral:MINISTRAL_8B_LATEST, string `${wso2aigw_llmRetailProxyURL}`,
//     secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
// );

// [ACTIVE] OpenAI model provider — via the AI Gateway's OpenAI LLM proxy
// (retail-llmproxy-openai,
// scripts/02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh).
// llmProxyAccessToken / wso2aigw_llmRetailProxyURL are sourced from
// credentials.json's openAI.retail_app_customer_llm_proxy(_url) at
// deploy time (scripts/12-deploy-integration-retail-customer-agent.sh,
// answering "yes" to its OpenAI-key prompt) whenever this is the active
// model provider. Paired with openaiEmbeddingprovider below — both use
// OpenAI now that a valid key is available in credentials.json.
final openai:ModelProvider openaiModelprovider = check new (llmProxyAccessToken, openai:GPT_4O_MINI, string `${wso2aigw_llmRetailProxyURL}`,
    secureSocket = {cert: {path: truststorePath, password: truststorePassword}, verifyHostName: false}
);

final pinecone:VectorStore pineconeVectorstore = check new (string `${pineconeURL}`, string `${pineConeKey}`,
    config = {namespace: pineconeNamespace});

// [ACTIVE] OpenAI embedding provider — used by aiVectorknowledgebase for
// RAG lookups (getRetailInfoFromVectorDB, agents.bal). openAIKey is
// sourced from credentials.json's openAI.wso2openAIKey at deploy time
// whenever this is the active embedding provider. httpVersion pinned to
// HTTP/1.1 — found live 2026-09-09 (retail_internal_agent): the
// default HTTP/2 client fails every call straight to api.openai.com
// (Cloudflare-fronted) with "Remote host closed the connection before
// initiating inbound response", even though a plain curl (also HTTP/2)
// from the same pod succeeds — an HTTP/2 client-implementation
// incompatibility, not a network/DNS/key problem (all confirmed
// separately). HTTP/1.1 works.
final ai:VectorKnowledgeBase aiVectorknowledgebase = new (pineconeVectorstore, openaiEmbeddingprovider);
final openai:EmbeddingProvider openaiEmbeddingprovider = check new (string `${openAIKey}`, "text-embedding-3-small", httpVersion = http:HTTP_1_1);

// [COMMENTED-OUT] WSO2-hosted embedding provider alternative (Choreo-backed
// — wso2ProviderConfigServiceUrl/wso2ProviderConfigAccessToken, config.bal).
// To switch: comment out BOTH the aiVectorknowledgebase and
// openaiEmbeddingprovider lines above, uncomment both lines below instead.
// wso2ProviderConfigAccessToken should then be sourced from credentials.json's
// wso2ModelProvider.aiKey (NOT openAI.wso2openAIKey) — its currently
// checked-in value is a known-expired Choreo credential.
// final ai:Wso2EmbeddingProvider aiWso2embeddingprovider = check new (wso2ProviderConfigServiceUrl, wso2ProviderConfigAccessToken);
// final ai:VectorKnowledgeBase aiVectorknowledgebase = new (pineconeVectorstore, aiWso2embeddingprovider);

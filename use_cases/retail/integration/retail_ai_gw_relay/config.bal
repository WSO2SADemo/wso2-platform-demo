import ballerina/os;

configurable string customerProxyBaseUrl = os:getEnv("customerProxyBaseUrl");
configurable string semanticGuardProxyBaseUrl = os:getEnv("semanticGuardProxyBaseUrl");
configurable string customerProxyKey = os:getEnv("customerProxyKey");
configurable string semanticGuardProxyKey = os:getEnv("semanticGuardProxyKey");
// Policy-lab proxies (2026-10-21): one dedicated ai-gw LLM proxy per demo policy, reached via
// POST /retail_ai_gw_relay/lab/{name}. name -> proxy base URL (incl. trailing /v1) comes from
// BAL_CONFIG_DATA; name -> proxy key is a JSON object in the labProxyKeys secret env. Both are
// rendered from credentials.json's aiGatewayLabProxies by scripts/20-deploy-retail-ai-gw-re.sh.
configurable map<string> labProxyBaseUrls = {};
configurable string labProxyKeys = os:getEnv("labProxyKeys");
configurable string truststorePath = os:getEnv("truststorePath");
configurable string truststorePassword = os:getEnv("truststorePassword");

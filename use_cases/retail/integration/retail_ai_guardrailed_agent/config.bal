import ballerina/os;

configurable string truststorePath = os:getEnv("truststorePath");
configurable string truststorePassword = os:getEnv("truststorePassword");

configurable string guardrailLlmProxyAccessToken = os:getEnv("guardrailLlmProxyAccessToken");
configurable string wso2aigw_llmGuardrailProxyURL = os:getEnv("wso2aigw_llmGuardrailProxyURL");

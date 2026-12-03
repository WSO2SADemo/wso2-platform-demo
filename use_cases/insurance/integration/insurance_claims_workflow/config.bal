import ballerina/os;

// ─── Demo timings / rules (all overridable in the config-map, no rebuild) ─────
// Claims up to this amount skip the adjuster review.
configurable decimal autoApproveLimit = 1000;
// How long the adjuster review (ICP task, role ClaimsAdjuster) may wait.
configurable int adjusterTimeoutHours = 24;
// How long the customer has to upload documents after an adjuster asks for them.
configurable int documentsTimeoutMinutes = 30;
// How long finance (ICP task, role ClaimsFinance) has to release the payout; then EXPIRED.
configurable int payoutTimeoutMinutes = 30;

// ICP role names. Human-task visibility in ICP is an exact role-name match, so these must
// equal the roles created by scripts/wso2_component_configurations/configure-icp-access-control.sh.
configurable string adjusterRole = "ClaimsAdjuster";
configurable string financeRole = "ClaimsFinance";

// ─── Downstream services ──────────────────────────────────────────────────────
// mock_insurance_backend's customer service (policy lookup by username).
configurable string backendCustomerUrl = "http://insurance-backend-svc.ballerina.svc.cluster.local:8082";
// is740 userinfo — resolves the caller's access token (sub) to a username.
configurable string userinfoUrl = "https://is740.demo.choreolabs.com/oauth2/userinfo";
configurable string truststorePath = "./bre/security/truststore.p12";
configurable string truststorePassword = os:getEnv("truststorePassword");

// LOCAL TESTING ONLY: trust an `x-demo-user` header instead of the bearer token.
configurable boolean allowDemoUserHeader = false;

// ─── Claims status store (existing wso2-mysql, database insurance_claims) ─────
configurable string dbHost = "wso2-mysql.databases.svc.cluster.local";
configurable int dbPort = 3306;
configurable string dbName = "insurance_claims";
configurable string dbUser = "insurance_claims";
configurable string dbPassword = os:getEnv("dbPassword");

// ─── Claims AI agent (claimsAgent) — LLM via the AI Gateway ───────────────────
// Dedicated OpenAI LLM proxy insurance-claims-agent-llmproxy
// (use_cases/insurance/scripts/31-create-claims-agent-llm-proxy-in-ai-gw.sh).
configurable string claimsLlmProxyUrl = "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/insurance/claimsagentllmproxy/v1";
configurable string claimsLlmProxyKey = os:getEnv("claimsLlmProxyKey");
// How long the agent waits for the customer's reply on the chat channel.
configurable int agentChatTimeoutMinutes = 30;

import ballerina/os;

// ─── Demo timings / rules (all overridable in the config-map, no rebuild) ─────
// Refunds up to this amount (EUR, VAT incl.) are approved and paid automatically — no human.
configurable decimal autoApproveLimit = 50;
// How long the billing review (ICP task, role BillingReviewer) may wait.
configurable int reviewTimeoutHours = 24;
// How long the customer has to upload documents after a reviewer asks for them.
configurable int documentsTimeoutMinutes = 30;
// How long billing finance (ICP task, role BillingFinance) has to release the refund; then EXPIRED.
configurable int payoutTimeoutMinutes = 30;

// ICP role names. Human-task visibility in ICP is an exact role-name match, so these must
// equal the roles created by scripts/wso2_component_configurations/configure-icp-access-control.sh.
configurable string reviewerRole = "BillingReviewer";
configurable string financeRole = "BillingFinance";

// ─── Downstream services ──────────────────────────────────────────────────────
// mock_energy_backend's customer service (the customer's bills, by username).
configurable string backendCustomerUrl = "http://energy-backend-svc.ballerina.svc.cluster.local:8082";
// is740 userinfo — resolves the caller's access token (sub) to a username.
configurable string userinfoUrl = "https://is740.demo.choreolabs.com/oauth2/userinfo";
configurable string truststorePath = "./bre/security/truststore.p12";
configurable string truststorePassword = os:getEnv("truststorePassword");

// LOCAL TESTING ONLY: trust an `x-demo-user` header instead of the bearer token.
configurable boolean allowDemoUserHeader = false;

// ─── Refund status store (existing wso2-mysql, database energy_refunds) ─────
configurable string dbHost = "wso2-mysql.databases.svc.cluster.local";
configurable int dbPort = 3306;
configurable string dbName = "energy_refunds";
configurable string dbUser = "energy_refunds";
configurable string dbPassword = os:getEnv("dbPassword");

// ─── Refunds AI agent (refundsAgent) — LLM via the AI Gateway ─────────────────
// Dedicated OpenAI LLM proxy energy-refunds-agent-llmproxy
// (use_cases/energy/scripts/31-create-refunds-agent-llm-proxy-in-ai-gw.sh).
configurable string refundsLlmProxyUrl = "https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/energy/refundsagentllmproxy/v1";
configurable string refundsLlmProxyKey = os:getEnv("refundsLlmProxyKey");
// How long the agent waits for the customer's reply on the chat channel.
configurable int agentChatTimeoutMinutes = 30;

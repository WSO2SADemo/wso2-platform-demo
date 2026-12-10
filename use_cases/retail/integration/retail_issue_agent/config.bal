import ballerina/os;

// GitHub through the AI Gateway's githubmcp MCP proxy (scripts/usecase/github-mcp-proxy.sh): the GitHub
// PAT stays on the gateway, mcp-acl-list decides which GitHub tools exist (17 read-only, no list_branches).
configurable string githubMcpUrl = "http://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18080/githubmcp/mcp";
// Claude through the AI Gateway's generic Claude Code proxy (scripts/usecase/claude-code-proxy.sh):
// prompt decorator (web development only), regex guardrail, token rate limit, llm-cost.
configurable string claudeProxyUrl = "http://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18080/retail/claudecodeproxy";
// The same proxy as seen from outside the cluster (shown next to the agent token in the portal).
configurable string publicGithubMcpUrl = "http://ai.gw.demo.choreolabs.com:18080/githubmcp/mcp";
configurable string claudeModel = "claude-haiku-4-5";
// The Claude Code proxy's regex guardrail only lets requests through whose first message names the
// claude-code-demo folder (a Claude Code environment line). This agent works on the same demo project.
configurable string workingDirectory = "/workspace/claude-code-demo";

// is740: client_credentials for the githubmcp proxy's mcp-auth (the M2M app github-mcp-proxy.sh made).
configurable string isBaseUrl = os:getEnv("isBaseUrl");
configurable string mcpClientId = os:getEnv("mcpClientId");
configurable string mcpClientSecret = os:getEnv("mcpClientSecret");
configurable string claudeProxyKey = os:getEnv("claudeProxyKey");

configurable string repoOwner = "ramindu90";
configurable string repoName = "ai-governance-demo";

// is740 behind the ngrok hostname resolves to the in-cluster IS service (CoreDNS), whose certificate is
// in the shared truststore (Secret ballerina-integration-secret, mounted at bre/security by the deploy script).
configurable boolean isUseTruststore = true;
configurable string truststorePath = "/home/ballerina/bre/security/truststore.p12";
configurable string truststorePassword = os:getEnv("truststorePassword");

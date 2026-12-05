import { getGateway } from './gateway';
// config.js
//
// Single place for this portal's identity (WSO2 IS 7.4.0) and backend gateway
// settings — every other file imports its URLs/clientId from here rather
// than hardcoding them inline.
//
// isBaseUrl/isClientId ARE managed by scripts/06-deploy-sample-ui-apps.sh
// (written into .env as VITE_IS_BASE_URL/VITE_IS_CLIENT_ID) — leave the
// `import.meta.env...` fallback pattern on these two alone, or the next
// script run's update won't take effect.
//
// The API base URLs below are NOT managed by any script — edit this file
// directly. Two gateways currently serve the SAME retail APIs (same
// backend, same resource paths), and only one can be active at a time:
//   - APIM AIO (classic gateway, aio.demo.choreolabs.com) — RetailCustomerAPI /
//     RetailAgentChatAPI, enforced via classic per-operation scopes
//     plus DevPortal Applications/Subscriptions
//     (scripts/02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh,
//     scripts/09-create-and-subscribe-devportal-applications.sh). ACTIVE
//     by default below — this is what's actually been tested end-to-end.
//   - API Platform Gateway (platform-gw) — PlatformRetailCustomerAPI,
//     same backend/paths, enforced via the gateway-native `jwt-auth`
//     policy instead (scripts/02.3-deploy-apis-to-platform-gw.sh) — does
//     NOT use DevPortal Applications/Subscriptions at all, so
//     scripts/09-...sh's setup is irrelevant to this path. Reachable at
//     platform.gw.demo.choreolabs.com:8443 — no Ingress in front of it (it's the
//     gateway-runtime Service's own LoadBalancer), just a CoreDNS hosts
//     entry (scripts/deployment/coredns-custom.yaml) pointing straight at
//     its ClusterIP, plus a matching /etc/hosts entry on the client
//     machine (Lima/colima auto-forwards the LB's listening port to
//     127.0.0.1) and this hostname in platform-gw-min.yaml's cert
//     dnsNames. Self-signed cert — expect a browser HTTPS warning to click
//     through the first time. PlatformRetailAgentChatAPI (the Platform Gateway
//     equivalent of RetailAgentChatAPI) was added 2026-09-07 — see
//     scripts/02.3-deploy-apis-to-platform-gw.sh — so oboChatApiBase now
//     has a toggle too, same pattern as customerApiBase.
//
// To switch customerApiBase/oboChatApiBase to the Platform Gateway:
// comment out the ACTIVE line and uncomment the one below it.
const isBaseUrl = import.meta.env.VITE_IS_BASE_URL || 'https://is740.demo.choreolabs.com';
const isClientId = import.meta.env.VITE_IS_CLIENT_ID || '';


// /retail_agent/chat (the non-OBO "AI Retail Assistant" chat) was
// removed 2026-09-06 — the OBO-delegated chat (below) is the only chat
// flow left; see obo_service.bal.

// MCP server the agent's tool calls (both its own identity and the OBO
// delegated flow) actually go through — the AI Gateway's
// CustomerEmployeeMcpServer proxy (scripts/02.2-deploy-mcp-and-llm-
// proxies-in-ai-gw.sh). This isn't called directly by the browser; it's
// shown in TokenInfoPanel.jsx purely so the demo can point at where the
// agent/OBO tokens are actually enforced.
const mcpServerUrl = 'https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/retail/customer-employee-mcp-server/mcp';

// Durable return refunds (retail_refund_workflow) — PlatformRetailRefundAPI on the Platform Gateway
// (scripts/02.3-deploy-apis-to-platform-gw.sh, scripts/30-deploy-integration-retail-refund-workflow.sh).
// refundsPayoutTimeoutMinutes / refundsAutoApproveLimit only drive UI texts and the countdown; the
// workflow's own values are the integration's payoutTimeoutMinutes / autoApproveLimit config (keep equal).
const refundsPayoutTimeoutMinutes = 30;
const refundsAutoApproveLimit = 100;

// ─── API bases per gateway (toggle in the sidebar, see gateway.js) ─────────
// platform: Platform* APIs (scripts/02.3-...sh, jwt-auth). classic: the APIM 4.7 classic-gateway twins
// (scripts/02.1-...sh / 07-...sh), subscribed by RetailCustomerPortalApp in the Dev Portal (scripts/09-...sh).
const API_BASES = {
  platform: {
    customerApiBase: 'https://platform.gw.demo.choreolabs.com:8443/platformretailcustomerapi/1.0.1',
    oboChatApiBase: 'https://platform.gw.demo.choreolabs.com:8443/platformretailagentchatapi/1.0.0/retail_obo',
    refundsApiBase: 'https://platform.gw.demo.choreolabs.com:8443/platformretailrefundapi/1.0.0/retail_refunds',
  },
  classic: {
    customerApiBase: 'https://aio.demo.choreolabs.com/retailcustomerapi/1.0.0',
    oboChatApiBase: 'https://aio.demo.choreolabs.com/retailagentchatapi/1.0.0/retail_obo',
    refundsApiBase: 'https://aio.demo.choreolabs.com/retailrefundapi/1.0.0/retail_refunds',
  },
};

const config = {
  isBaseUrl, isClientId, mcpServerUrl, refundsPayoutTimeoutMinutes, refundsAutoApproveLimit,
  get gateway() { return getGateway(); },
  get customerApiBase() { return API_BASES[getGateway()].customerApiBase; },
  get oboChatApiBase() { return API_BASES[getGateway()].oboChatApiBase; },
  get refundsApiBase() { return API_BASES[getGateway()].refundsApiBase; },
  // The classic gateway strips Authorization before the backend; the refund workflow then reads the user's
  // token from X-Forwarded-Authorization (allowed by RetailRefundAPI's CORS config).
  userTokenHeaders(token) {
    return getGateway() === 'classic' ? { 'X-Forwarded-Authorization': `Bearer ${token}` } : {};
  },
};

export default config;

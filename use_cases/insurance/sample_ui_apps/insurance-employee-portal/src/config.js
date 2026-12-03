import { getGateway } from './gateway';
// config.js
//
// Single place for this portal's identity (WSO2 IS 7.4.0) and backend gateway
// settings — every other file imports its URLs/clientId from here rather
// than hardcoding them inline. See insurance-customer-portal/src/config.js
// for the fuller explanation of the AIO-vs-Platform-Gateway toggle below;
// this file follows the exact same pattern for InsuranceInternalAPI.
//
// isBaseUrl/isClientId ARE managed by scripts/06-deploy-sample-ui-apps.sh
// (written into .env as VITE_IS_BASE_URL/VITE_IS_CLIENT_ID) — leave the
// `import.meta.env...` fallback pattern on these two alone.
//
// agentApiBase below was pointing at `/insuranceagentapi` — a context that
// no longer exists (the API was renamed InsuranceInternalAPI, context
// `/insuranceinternalapi`, during the customer/employee/manager scope-model
// migration — see README.md Step 8/"Current status"; APIM doesn't support
// renaming an API's context in place, so this was a delete+recreate).
// Every `/insurance/agent/*` call had been 404ing against the old path
// until this was fixed here.
const isBaseUrl = import.meta.env.VITE_IS_BASE_URL || 'https://is740.demo.choreolabs.com';
const isClientId = import.meta.env.VITE_IS_CLIENT_ID || '';

// ─── API Platform Gateway — ACTIVE (cut over 2026-09-08 so the new
// getAllClaims/updateClaim endpoints, only added to
// PlatformInsuranceInternalAPI, are actually reachable — mirrors the
// customer portal's own AIO->platform-gw cutover) ─────────────────────────
// Real hostname (platform.gw.demo.choreolabs.com), not the raw LoadBalancer IP — see
// insurance-customer-portal/src/config.js's fuller comment for why: the raw
// IP is colima-specific and the gateway's listener cert didn't even cover
// it. Requires scripts/deployment/coredns-custom.yaml's
// platform.gw.demo.choreolabs.com entry + a matching /etc/hosts entry on the client
// machine — see use_cases/insurance/README.md Step 17.

// oboChatApiBase (2026-09-08): cut over from the SHARED customer/employee
// endpoint (aio.demo.choreolabs.com/insuranceagentchatapi/.../insurance_obo — same
// backend the customer portal used) to this portal's own internal flow —
// separate agent identity, separate LLM proxy connection (see
// internal_obo_service.bal), published via platform-gw as
// PlatformInsuranceInternalAgentChatAPI (scripts/02.3-...sh). Mirrors the
// customer portal's own AIO->platform-gw cutover in its config.js.
// components/OBOChatAgent.jsx (rendered in pages/EmployeeDashboard.jsx)
// imports this.

// Same shared Insurance MCP server the customer portal points at (see its
// config.js) — the internal agent's own identity and OBO-delegated tool
// calls both go through this AI Gateway proxy. Not called directly by the
// browser; shown in TokenInfoPanel.jsx to indicate where the agent/OBO
// tokens are actually enforced.
const mcpServerUrl = 'https://ai-gw-gateway-runtime.ai-gw.svc.cluster.local:18443/insurance/customer-employee-mcp-server/mcp';

// ─── Curity Identity Server — second, OPTIONAL login ("Login to workspace via
// Curity" button in App.jsx), added 2026-11-10 for a customer demo. Curity runs
// as a plain docker container on colima (curity.demo.choreolabs.com:8444, mkcert TLS) and is
// the Platform Gateway's 4th trusted keymanager (scripts/deployment/platform-gw-min.yaml),
// so its access tokens call the same PlatformInsuranceInternalAPI as IS tokens.
// Public client + PKCE (no secret). The redirect is a dedicated /curity-callback
// path that main.jsx handles BEFORE <AsgardeoProvider> mounts, so the Asgardeo SDK
// never sees (and tries to redeem) Curity's ?code=. update_policy is only granted
// to Curity users whose SCIM role is "manager" (Curity token procedure).
// ─── API bases per gateway (toggle in the sidebar, see gateway.js) ─────────
// platform: Platform* APIs (scripts/02.3-...sh, jwt-auth). classic: the APIM 4.7 classic-gateway twins
// (scripts/02.1-...sh), subscribed by InsurancePortalApp in the Dev Portal (scripts/09-...sh).
const API_BASES = {
  platform: {
    agentApiBase: 'https://platform.gw.demo.choreolabs.com:8443/platforminsuranceinternalapi/1.0.1',
    oboChatApiBase: 'https://platform.gw.demo.choreolabs.com:8443/platforminsuranceinternalagentchatapi/1.0.0/internal_insurance_obo',
  },
  classic: {
    agentApiBase: 'https://aio.demo.choreolabs.com/insuranceinternalapi/1.0.0',
    oboChatApiBase: 'https://aio.demo.choreolabs.com/insuranceinternalagentchatapi/1.0.0/internal_insurance_obo',
  },
};

const curityBaseUrl = import.meta.env.VITE_CURITY_BASE_URL || 'https://curity.demo.choreolabs.com:8444';
const curity = {
  baseUrl: curityBaseUrl,
  clientId: import.meta.env.VITE_CURITY_CLIENT_ID || 'insurance-employee-portal-curity',
  authorizeEndpoint: `${curityBaseUrl}/oauth/v2/oauth-authorize`,
  tokenEndpoint: `${curityBaseUrl}/oauth/v2/oauth-token`,
  userinfoEndpoint: `${curityBaseUrl}/oauth/v2/oauth-userinfo`,
  logoutEndpoint: `${curityBaseUrl}/oauth/v2/oauth-session/logout`,
  // Shown only when the add-on feature is enabled for this pack (features/curity/portal-login/enable.sh <pack>);
  // scripts/06-deploy-sample-ui-apps.sh writes VITE_CURITY_ENABLED from credentials.json Curity.portalLogin.enabled.
  enabled: import.meta.env.VITE_CURITY_ENABLED === 'true',
  redirectPath: '/curity-callback',
  scopes: 'openid profile email list_policies update_policy',
  // API called in Curity mode: the same internal API as IS mode, on the gateway the toggle selects.
  // Platform GW: Curity is a jwt-auth key manager. Classic GW: Curity is an APIM key manager
  // (features/curity/apim-km) and portal-login maps this client to a Dev Portal app subscribed to
  // InsuranceInternalAPI. Curity side (client, scopes, roles): features/curity/portal-login.
  get apiBase() { return import.meta.env.VITE_CURITY_API_BASE || API_BASES[getGateway()].agentApiBase; },
};

const config = {
  isBaseUrl, isClientId, mcpServerUrl, curity,
  get gateway() { return getGateway(); },
  get agentApiBase() { return API_BASES[getGateway()].agentApiBase; },
  get oboChatApiBase() { return API_BASES[getGateway()].oboChatApiBase; },
};

export default config;

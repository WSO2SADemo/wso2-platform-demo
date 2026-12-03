import { getGateway } from './gateway.js';
const STORAGE_KEY = 'healthguard_ai_demo_config_v2';

export const BAKED_API_KEY = 'eyJ4NXQjUzI1NiI6Ik4yTmlZVFkxT1RWaE9UTmhPVEV6T1dKbU1qaGlPVEUwTm1ZMFl6RTJOVFUzTUdJeE9EZ3lPRFU0WlRCaVpHRXdNalZoT0RFNE1qaGpObVl4TVdKbFpRPT0iLCJraWQiOiJnYXRld2F5X2NlcnRpZmljYXRlX2FsaWFzIiwidHlwIjoiSldUIiwiYWxnIjoiUlMyNTYifQ==.eyJzdWIiOiJhZG1pbkBjYXJib24uc3VwZXIiLCJhcHBsaWNhdGlvbiI6eyJpZCI6NiwidXVpZCI6IjE4ODg4ZWJmLWVmMGYtNDVjNy1hYmQxLWZkMmU0N2ZiNzdiYiJ9LCJpc3MiOiJodHRwczpcL1wvY3Aud3NvMi5jb206NDQzXC9vYXV0aDJcL3Rva2VuIiwia2V5dHlwZSI6IlBST0RVQ1RJT04iLCJwZXJtaXR0ZWRSZWZlcmVyIjoiIiwidG9rZW5fdHlwZSI6ImFwaUtleSIsInBlcm1pdHRlZElQIjoiIiwiaWF0IjoxNzc1MDUyNTgyLCJqdGkiOiI3OGU5MDhkZS00NjkyLTQyOTEtOGM3ZC01YmMzYmU3YmNkODcifQ==.GRKm6VKBaKcYVF7xOs48eLDuesyTVYrBtnmns31DB-ldZf2YIAx1h7E6G6oTrFLFaHJHv3_IwPITUI6Wld7K_vgzjxJVjBP4DOT_r94BHlEryZrT97QPe4rXh4fySZi8bNpSO4urrhVMvN_RQeve8eMoXbBt88YPhF_q3TiObpt6Sy9HRE6KPgpo-pdXnjxjlQiALc2GZ2SJ8xr84w6EfyCFxr5bVd_q_G-FhKtfArI0qjMpBldeTE_a4Wei5QohZFvr1VLxo97RpDWcVGDKDpRgwBhlWv-qlIXmHm5WpbZj195x3KBoUQzwU9Fwfe29xudwP6E_19gNLoIQPn8yMQ==';

export const GW_BASE = 'https://gw.demo.choreolabs.com/azureopenaiserviceapi/2025-04-01-preview/openai/responses';

// ─── AI Gateway (ai-gw) access — used by the "Send AI Gw Request" /
// "Send Guardrailed AI Gw Request" buttons. Fixed URLs, not user-editable
// via Settings (unlike the per-feature endpoints below).
//
// AI_GW_CUSTOMER_URL/AI_GW_SEMANTIC_GUARD_URL route through
// insurance_ai_gw_relay (a plain HTTP passthrough Ballerina service,
// published as PlatformInsuranceAiGwRelayAPI) rather than calling
// ai.gw.demo.choreolabs.com directly — see use_cases/insurance/TODO.md for the full
// story on why (browser CORS preflight against ai-gw's LLM proxies gets
// rejected before any CORS policy runs). This relay holds both real ai-gw
// proxy keys server-side and forwards the request; its own API is
// published unauthenticated with working CORS, so no key or login is
// needed from the browser for these two.
// Gateway toggle (sidebar, see gateway.js; the page reloads on change, so these constants are re-read):
//   platform — PlatformInsuranceAiGwRelayAPI / PlatformInsuranceGuardrailChatAPI on the API Platform Gateway
//   classic  — their twins InsuranceAiGwRelayAPI / InsuranceGuardrailChatAPI on the APIM 4.7 classic gateway
//              (Dev Portal app InsuranceGuardrailApp subscribed to the chat API by 09-...sh)
const GATEWAY_BASES = {
  platform: {
    relay: 'https://platform.gw.demo.choreolabs.com:8443/platforminsuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay',
    guardrail: 'https://platform.gw.demo.choreolabs.com:8443/platforminsuranceguardrailchatapi/1.0.0/insurance_guardrail',
  },
  classic: {
    relay: 'https://aio.demo.choreolabs.com/insuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay',
    guardrail: 'https://aio.demo.choreolabs.com/insuranceguardrailchatapi/1.0.0/insurance_guardrail',
  },
};
const BASES = GATEWAY_BASES[getGateway()];
export const AI_GW_CUSTOMER_URL = `${BASES.relay}/customer`;
export const AI_GW_SEMANTIC_GUARD_URL = `${BASES.relay}/semanticguard`;

// Policy-lab proxies (2026-10-21): one dedicated ai-gw LLM proxy per policy page (so policies never
// collide on a shared proxy, the way semantic-cache and semantic-prompt-guard did), all relayed by
// insurance_ai_gw_relay at /lab/{name}. The name -> proxy mapping lives in credentials.json
// aiGatewayLabProxies; an unregistered name comes back as the relay's own 404. Call with callAIGw().
export const aiGwLabUrl = (name) => `${BASES.relay}/lab/${name}`;

// AI_GW_GUARDRAIL_URL: REPLACED 2026-09-13 — no longer routes through
// insurance_ai_gw_relay (that resource was removed) or the short-lived
// PlatformInsuranceGuardrailProxyAPI (also removed, once
// insurance_ai_guardrailed_agent itself became a thin passthrough,
// making that API redundant). Now points at PlatformInsuranceGuardrailChatAPI
// — a Platform Gateway API backed by insurance_ai_guardrailed_agent, which
// itself forwards as-is to insurance-guardrail-proxy (no MCP, no RAG),
// secured with jwt-auth. Use callGuardrailProxy() (api.js), not
// callAIGw(), for this URL — it needs a Bearer token, minted via
// GUARDRAIL_PROXY_* below.
export const AI_GW_GUARDRAIL_URL = `${BASES.guardrail}/chat`;

// InsuranceGuardrailApp's own client_credentials grant (WSO2 IS 7.4.0) — mints
// a Bearer token with no user login/consent step, matching this button's
// "no user involvement" security model. Same trust level as BAKED_API_KEY
// above (secret baked into the client bundle). App + grant come from
// scripts/wso2_component_configurations/setup-is-identity-resources.sh; the
// values are written into .env by scripts/06-deploy-sample-ui-apps.sh from
// credentials.json IdentityServer740.applications.InsuranceGuardrailApp.
export const GUARDRAIL_PROXY_TOKEN_URL = import.meta.env.VITE_GUARDRAIL_TOKEN_URL || '';
export const GUARDRAIL_PROXY_CLIENT_ID = import.meta.env.VITE_GUARDRAIL_CLIENT_ID || '';
export const GUARDRAIL_PROXY_CLIENT_SECRET = import.meta.env.VITE_GUARDRAIL_CLIENT_SECRET || ''; // no literal fallback: 06-deploy-sample-ui-apps.sh always writes it into .env

// Both ai-gw LLM proxies behind the relay route to an OpenAI provider — an
// OpenAI model name is required, not one of the Mistral model ids the rest
// of this app's per-feature "Model" selectors use.
export const AI_GW_MODEL = 'gpt-4o-mini';

export const DEFAULT_CONFIG = {
  apiKey: BAKED_API_KEY,
  endpoints: {
    azureGuardrail:    GW_BASE,
  },
};

export function loadConfig() {
  try {
    const saved = localStorage.getItem(STORAGE_KEY);
    if (saved) {
      const p = JSON.parse(saved);
      // Only restore apiKey from localStorage; endpoints always come from DEFAULT_CONFIG
      return { ...DEFAULT_CONFIG, apiKey: p.apiKey || DEFAULT_CONFIG.apiKey };
    }
  } catch {}
  return { ...DEFAULT_CONFIG };
}

export function saveConfig(config) {
  // Only persist apiKey; endpoints are managed in config.js
  localStorage.setItem(STORAGE_KEY, JSON.stringify({ apiKey: config.apiKey }));
}

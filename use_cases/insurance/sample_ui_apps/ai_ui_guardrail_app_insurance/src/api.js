import { GUARDRAIL_PROXY_CLIENT_ID, GUARDRAIL_PROXY_CLIENT_SECRET, GUARDRAIL_PROXY_TOKEN_URL } from './config.js';

async function post(url, headers, payload) {
  const start = performance.now();
  try {
    const res = await fetch(url, { method: 'POST', headers, body: JSON.stringify(payload) });
    const elapsed = Math.round(performance.now() - start);
    let data;
    try { data = await res.json(); } catch { data = null; }
    return { status: res.status, elapsed, data, ok: res.ok };
  } catch (err) {
    const elapsed = Math.round(performance.now() - start);
    return { status: 0, elapsed, data: { error: err.message }, ok: false };
  }
}

// APIM/Platform Gateway subscription auth — 'ApiKey' header.
export async function callAI(url, apiKey, payload) {
  return post(url, { 'Content-Type': 'application/json', 'ApiKey': apiKey }, payload);
}

// insurance_ai_gw_relay (PlatformInsuranceAiGwRelayAPI) — published
// unauthenticated, no header needed. See config.js's AI_GW_CUSTOMER_URL/
// AI_GW_SEMANTIC_GUARD_URL.
export async function callAIGw(url, payload) {
  return post(url, { 'Content-Type': 'application/json' }, payload);
}

// PlatformInsuranceGuardrailChatAPI — secured with jwt-auth (IS 7.4.0),
// but the token comes from InsuranceGuardrailApp's client_credentials
// grant, not a user login (setup-is-identity-resources.sh). Cached in memory and reused until ~30s before it expires; minted
// fresh on first use and after expiry. Same trust model as BAKED_API_KEY
// above — the client secret is baked into this bundle, no real security
// boundary, consistent with the rest of this demo app.
let _guardrailProxyTokenCache = null; // { token, expiresAt }

async function getGuardrailProxyToken() {
  const now = Date.now();
  if (_guardrailProxyTokenCache && _guardrailProxyTokenCache.expiresAt > now) {
    return _guardrailProxyTokenCache.token;
  }
  const basic = btoa(`${GUARDRAIL_PROXY_CLIENT_ID}:${GUARDRAIL_PROXY_CLIENT_SECRET}`);
  const res = await fetch(GUARDRAIL_PROXY_TOKEN_URL, {
    method: 'POST',
    headers: { Authorization: `Basic ${basic}`, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: 'grant_type=client_credentials',
  });
  const data = await res.json().catch(() => null);
  if (!data || !data.access_token) {
    throw new Error(`Failed to obtain a guardrail proxy token (status ${res.status})`);
  }
  const ttlMs = (data.expires_in ? Math.max(data.expires_in - 30, 30) : 55) * 1000;
  _guardrailProxyTokenCache = { token: data.access_token, expiresAt: now + ttlMs };
  return _guardrailProxyTokenCache.token;
}

export async function callGuardrailProxy(url, payload) {
  const token = await getGuardrailProxyToken();
  return post(url, { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, payload);
}

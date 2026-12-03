// curityAuth.js — minimal OIDC Authorization Code + PKCE client for Curity.
//
// Why not @asgardeo/react: that SDK assumes Asgardeo/WSO2 IS endpoint layouts
// (/oauth2/authorize, /oauth2/token, ...), Curity uses /oauth/v2/oauth-*. This
// is a small hand-rolled flow instead of a new dependency:
//   startCurityLogin()      -> redirect to Curity's authorize endpoint (PKCE S256)
//   completeCurityLogin()   -> on /curity-callback: verify state, redeem the code
//   getCuritySession()      -> tokens from sessionStorage (null if absent/expired)
//   curityLogout()          -> clear session + Curity end-session (RP-initiated logout)
// Tokens live in sessionStorage (tab-scoped, gone when the tab closes) — fine for
// a demo; production SPAs should prefer a backend-for-frontend / token handler.
import config from '../config';

const SESSION_KEY = 'curity_session';
const PENDING_KEY = 'curity_pending_login';

function redirectUri() {
  return `${window.location.origin}${config.curity.redirectPath}`;
}

function base64UrlEncode(bytes) {
  let s = '';
  bytes.forEach(b => { s += String.fromCharCode(b); });
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function randomString(byteLength = 32) {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return base64UrlEncode(bytes);
}

async function pkceChallenge(verifier) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
  return base64UrlEncode(new Uint8Array(digest));
}

export function decodeJwt(token) {
  try {
    const payload = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    const json = decodeURIComponent(atob(payload).split('').map(c =>
      '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)).join(''));
    return JSON.parse(json);
  } catch {
    return null;
  }
}

export function isCurityCallback() {
  return window.location.pathname === config.curity.redirectPath;
}

export async function startCurityLogin() {
  const state = randomString(16);
  const nonce = randomString(16);
  const verifier = randomString(48);
  sessionStorage.setItem(PENDING_KEY, JSON.stringify({ state, nonce, verifier }));

  const params = new URLSearchParams({
    client_id: config.curity.clientId,
    response_type: 'code',
    redirect_uri: redirectUri(),
    scope: config.curity.scopes,
    state,
    nonce,
    code_challenge: await pkceChallenge(verifier),
    code_challenge_method: 'S256',
    prompt: 'login', // always show Curity's login form, so switching emp <-> manager is easy in a demo
  });
  window.location.assign(`${config.curity.authorizeEndpoint}?${params.toString()}`);
}

// Runs on /curity-callback (from main.jsx, before React renders). Always ends by
// replacing the URL with "/" so neither a reload nor the Asgardeo SDK re-processes the code.
// Returns { ok: true } or { ok: false, error }.
export async function completeCurityLogin() {
  const params = new URLSearchParams(window.location.search);
  const pending = JSON.parse(sessionStorage.getItem(PENDING_KEY) || 'null');
  sessionStorage.removeItem(PENDING_KEY);
  window.history.replaceState({}, document.title, '/');

  if (params.get('error')) {
    return { ok: false, error: `${params.get('error')}: ${params.get('error_description') || ''}`.trim() };
  }
  const code = params.get('code');
  if (!code || !pending || params.get('state') !== pending.state) {
    return { ok: false, error: 'Invalid Curity login response (missing code or state mismatch). Please try again.' };
  }

  const res = await fetch(config.curity.tokenEndpoint, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      client_id: config.curity.clientId,
      code,
      redirect_uri: redirectUri(),
      code_verifier: pending.verifier,
    }),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok || !body.access_token) {
    return { ok: false, error: `Curity token request failed: ${body.error || res.status}` };
  }

  const idClaims = body.id_token ? decodeJwt(body.id_token) : null;
  if (idClaims && idClaims.nonce && idClaims.nonce !== pending.nonce) {
    return { ok: false, error: 'Curity ID token nonce mismatch.' };
  }

  const session = {
    accessToken: body.access_token,
    idToken: body.id_token || null,
    refreshToken: body.refresh_token || null,
    scope: body.scope || '',
    expiresAt: Date.now() + (Number(body.expires_in) || 3600) * 1000,
  };
  sessionStorage.setItem(SESSION_KEY, JSON.stringify(session));
  return { ok: true };
}

export function getCuritySession() {
  try {
    const session = JSON.parse(sessionStorage.getItem(SESSION_KEY) || 'null');
    if (!session || !session.accessToken || Date.now() >= session.expiresAt) return null;
    return session;
  } catch {
    return null;
  }
}

// RP-initiated logout identified by client_id, NOT id_token_hint: the client's
// audience is "platform-gw" (what the gateway expects in access tokens), and Curity
// puts that same value in the ID token's aud, so it rejects that ID token as a hint
// (400 invalid_request). client_id + a registered post_logout_redirect_uri is valid OIDC.
export function curityLogout() {
  sessionStorage.removeItem(SESSION_KEY);
  sessionStorage.removeItem('insurance_username');
  const params = new URLSearchParams({
    client_id: config.curity.clientId,
    post_logout_redirect_uri: `${window.location.origin}/`,
  });
  window.location.assign(`${config.curity.logoutEndpoint}?${params.toString()}`);
}

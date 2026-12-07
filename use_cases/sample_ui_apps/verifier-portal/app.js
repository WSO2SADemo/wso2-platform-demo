'use strict';
require('dotenv').config();

const express = require('express');
const path    = require('path');
const QRCode  = require('qrcode');
const { v4: uuidv4 } = require('uuid');
const https   = require('https');
const axios   = require('axios');

const app = express();
app.set('view engine', 'ejs');
app.set('views', path.join(__dirname, 'views'));
app.use(express.urlencoded({ extended: true }));
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public')));

// ── Config ────────────────────────────────────────────────────────────────────

const IS_BASE_URL        = process.env.IS_BASE_URL       || 'https://localhost:9443';
const CLIENT_ID          = process.env.CLIENT_ID;
const CLIENT_SECRET      = process.env.CLIENT_SECRET;
const ORG_ID             = process.env.ORG_ID            || '';
const DEFINITION_ID      = process.env.DEFINITION_ID     || '1c666a92-0acd-4fc6-a5e1-3bfde13ede42';
const PORT               = parseInt(process.env.APP_PORT || '3001', 10);

const TOKEN_ENDPOINT     = ORG_ID ? `/t/carbon.super/o/${ORG_ID}/oauth2/token` : '/oauth2/token';
// Verification API. product-is master (IS image -cds, 2026-12-03) moved it to the OpenID4VP webapp:
// POST {base}/verification-sessions, GET {base}/verification-sessions/{id}/status, GET {base}/verification-sessions/{id}
// (result: {status, credential:{vct, claims, issuer, ...}, keyBinding, verifiedAt}). Older builds: the management API
// below ({status, presentation, errors}). The portal tries the new API first and remembers which one answered.
const SESSIONS_API       = ORG_ID ? `/o/${ORG_ID}/oid4vp/verification-sessions` : '/oid4vp/verification-sessions';
const LEGACY_VERIFY_API  = ORG_ID ? '/t/carbon.super/o/api/server/v1/openid4vp/vc-verifications' : '/api/server/v1/openid4vp/vc-verifications';
let VERIFY_API           = SESSIONS_API;
const VERIFY_SCOPES      = ORG_ID ? 'internal_org_vc_verification_create%20internal_org_vc_verification_view' : 'internal_vc_verification_create%20internal_vc_verification_view';

// Axios client for IS — skips self-signed cert check (dev only)
const isClient = axios.create({
  baseURL: IS_BASE_URL,
  httpsAgent: new https.Agent({ rejectUnauthorized: false }),
  timeout: 10000,
});

// ── Token cache (optional — VP verification APIs are public) ──────────────────

let cachedToken    = null;
let tokenExpiresAt = 0;

async function getAccessToken() {
  if (!CLIENT_ID || !CLIENT_SECRET) return null;
  if (cachedToken && Date.now() < tokenExpiresAt - 10000) return cachedToken;

  const credentials = Buffer.from(`${CLIENT_ID}:${CLIENT_SECRET}`).toString('base64');
  const resp = await isClient.post(
    TOKEN_ENDPOINT,
    `grant_type=client_credentials&scope=${VERIFY_SCOPES}`,
    {
      headers: {
        'Authorization': `Basic ${credentials}`,
        'Content-Type': 'application/x-www-form-urlencoded',
      },
    }
  );

  cachedToken    = resp.data.access_token;
  tokenExpiresAt = Date.now() + (resp.data.expires_in * 1000);
  return cachedToken;
}

function authHeaders(token) {
  return token ? { Authorization: `Bearer ${token}` } : {};
}

// ── Session store: sessionId → { status, requestId, presentation, error } ────

const sessions = new Map();

// ── Routes ────────────────────────────────────────────────────────────────────

app.get('/', (req, res) => res.render('index'));

// Start verification — call IS to initiate VP session
app.post('/verify', async (req, res) => {
  const sessionId = uuidv4();
  sessions.set(sessionId, { status: 'pending', requestId: null, presentation: null, error: null });

  try {
    const token = await getAccessToken();

    const body = { presentationDefinitionIdentifier: DEFINITION_ID };
    let resp;
    try {
      resp = await isClient.post(VERIFY_API, body, { headers: authHeaders(token) });
    } catch (e) {
      // New API not there (older IS build): fall back to the legacy management API once.
      if (VERIFY_API !== SESSIONS_API || ![403, 404].includes(e.response?.status)) throw e;
      VERIFY_API = LEGACY_VERIFY_API;
      resp = await isClient.post(VERIFY_API, body, { headers: authHeaders(token) });
    }

    const { requestId, walletUrl } = resp.data;
    sessions.get(sessionId).requestId = requestId;

    const qrDataUrl = await QRCode.toDataURL(walletUrl, {
      width: 300,
      margin: 2,
      errorCorrectionLevel: 'M',
      color: { dark: '#000000', light: '#ffffff' },
    });

    res.render('verify', { sessionId, qrDataUrl, walletUrl });
  } catch (err) {
    console.error('Initiate error:', err.response?.data || err.message);
    sessions.delete(sessionId);
    res.status(500).render('error', {
      message: 'Could not initiate verification. Is WSO2 IS running and the M2M app configured?',
      detail: err.response?.data?.description || err.message,
    });
  }
});

// New-API result -> the legacy `presentation` shape that views/result.ejs renders.
function toPresentation(r) {
  const c = r.credential || {};
  return {
    format: c.format,
    submittedAt: r.verifiedAt,
    keyBinding: r.keyBinding,
    credentials: [{
      type: c.vct, claims: c.claims || {}, issuer: c.issuer, signingAlgorithm: c.signingAlgorithm,
      issuedAt: c.issuedAt, expiresAt: c.expiresAt, format: c.format,
    }],
  };
}

// Poll endpoint — browser calls this every 2s from the verify page
app.get('/session/:id', async (req, res) => {
  const session = sessions.get(req.params.id);
  if (!session) return res.status(404).json({ error: 'Unknown session' });

  if (session.status === 'pending' && session.requestId) {
    try {
      const token = await getAccessToken();
      const headers = { headers: authHeaders(token) };
      if (VERIFY_API === SESSIONS_API) {
        // New API: cheap status poll, then the full result once it is terminal.
        const st = (await isClient.get(`${VERIFY_API}/${session.requestId}/status`, headers)).data;
        if (st.status === 'VERIFIED' || st.status === 'FAILED') {
          const r = (await isClient.get(`${VERIFY_API}/${session.requestId}`, headers)).data;
          console.log('[VP RESULT RAW]', JSON.stringify(r, null, 2));
          if (r.status === 'VERIFIED') {
            session.status = 'verified';
            session.presentation = toPresentation(r);
          } else {
            session.status = 'error';
            session.error  = r.errorDescription || r.errorType || st.errorType || 'Verification failed';
          }
        }
      } else {
        const resp = await isClient.get(`${VERIFY_API}/${session.requestId}`, headers);
        console.log('[VP STATUS RAW]', JSON.stringify(resp.data, null, 2));
        const { status, presentation, errors } = resp.data;
        if (status === 'VERIFIED') {
          session.status = 'verified';
          session.presentation = presentation || null;
        } else if (status === 'FAILED') {
          session.status = 'error';
          session.error  = (errors && errors.length) ? errors[0] : 'Verification failed';
        }
      }
      // ACTIVE — keep polling
    } catch (err) {
      if (err.response?.status === 404) {
        session.status = 'error';
        session.error  = 'Verification session expired or not found';
      }
      // Other errors — silently continue polling
    }
  }

  res.json(session);
});

// Result page
app.get('/result/:id', (req, res) => {
  const session = sessions.get(req.params.id);
  if (!session) return res.status(404).render('error', { message: 'Session not found', detail: '' });
  // Upstream redirected to /verify-page/:id, a route that doesn't exist (404).
  if (session.status === 'pending') return res.status(409).render('error', { message: 'Verification still pending', detail: 'Scan the QR code with your wallet and share the requested details, then this page will show the result.' });

  res.render('result', { session, sessionId: req.params.id });
});

app.listen(PORT, () => {
  console.log(`\n  WSO2 IS Verifier Portal running at http://localhost:${PORT}`);
  console.log(`  IS URL:        ${IS_BASE_URL}`);
  console.log(`  Definition ID: ${DEFINITION_ID}\n`);

  if (!CLIENT_ID || !CLIENT_SECRET) {
    console.log('  Auth:          none (VP verification APIs are public)\n');
  } else {
    console.log('  Auth:          Bearer token (M2M client credentials)\n');
  }
});

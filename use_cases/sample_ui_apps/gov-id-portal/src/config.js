// config.js
//
// All values are written into .env by use_cases/sample_ui_apps/gov-id-portal/deploy.sh
// from credentials.json and baked into the bundle at build time (Vite has no runtime env).
//
// This portal SIMULATES a government digital-ID issuer (docs/README_verifiable_credentials.md,
// "separate issuers"): today it logs citizens in through the same WSO2 IS that also serves the
// insurer, because only one IS fits in the cluster.

// IS the citizen logs in to (the "eID" login). GovIdPortalApp: public SPA client, PKCE.
const isBaseUrl = import.meta.env.VITE_IS_BASE_URL || 'https://is740.demo.choreolabs.com';
const isClientId = import.meta.env.VITE_IS_CLIENT_ID || '';

// The Person Identity credential's offer link (openid-credential-offer://...). Created ONCE for the
// template and reused: it names the credential type, not the citizen, so the same link serves
// everyone. Who gets which credential is decided when the citizen logs in inside the wallet.
const personIdOfferUrl = import.meta.env.VITE_PID_OFFER_URL || '';

// The issuer every Person Identity credential carries (iss) — shown so it can be matched against
// the wallet's card details and the verifier's "trusted issuer" setting.
const credentialIssuer = `${isBaseUrl}/oid4vci`;  // isBaseUrl includes /t/<gov tenant>

export default { isBaseUrl, isClientId, personIdOfferUrl, credentialIssuer };

import React, { useEffect, useState } from 'react';
import { SignedIn, SignedOut, SignInButton, SignOutButton, useAsgardeo } from '@asgardeo/react';
import QRCode from 'qrcode';
import config from './config';

function Header({ children }) {
  return (
    <header className="gov-header">
      <div className="gov-header-inner">
        <div className="gov-crest" aria-hidden="true">◆</div>
        <div>
          <div className="gov-agency">National Digital ID Agency</div>
          <div className="gov-sub">Official citizen services · demo</div>
        </div>
        <div className="gov-header-actions">{children}</div>
      </div>
    </header>
  );
}

function Landing() {
  return (
    <>
      <Header />
      <main className="gov-main">
        <section className="gov-hero">
          <h1>Your digital identity, in your wallet</h1>
          <p>
            Sign in with your national eID to view your identity record and add a verifiable
            <strong> Person Identity Credential</strong> to your digital wallet. You decide which
            details to share whenever a service asks for proof.
          </p>
          <SignInButton className="gov-btn gov-btn-primary">Sign in with national eID</SignInButton>
          <ul className="gov-points">
            <li>Signed by the agency, checked by any service that trusts it</li>
            <li>Share only what is asked for (selective disclosure)</li>
            <li>The agency is not told where you use it</li>
          </ul>
        </section>
        <p className="gov-disclaimer">
          Demo environment. This fictional agency is simulated by the same WSO2 Identity Server that
          serves the insurer.
        </p>
      </main>
    </>
  );
}

function IdRecord() {
  const { getDecodedIdToken } = useAsgardeo();
  const [claims, setClaims] = useState(null);
  const [qr, setQr] = useState('');

  useEffect(() => {
    getDecodedIdToken().then(setClaims).catch(() => setClaims({}));
  }, [getDecodedIdToken]);

  useEffect(() => {
    if (!config.personIdOfferUrl) return;
    QRCode.toDataURL(config.personIdOfferUrl, { width: 280, margin: 1, errorCorrectionLevel: 'M' })
      .then(setQr)
      .catch(() => setQr(''));
  }, []);

  const name = [claims?.given_name, claims?.family_name].filter(Boolean).join(' ') || claims?.sub;

  return (
    <>
      <Header>
        <span className="gov-user">{name}</span>
        <SignOutButton className="gov-btn gov-btn-ghost">Sign out</SignOutButton>
      </Header>
      <main className="gov-main gov-grid">
        <section className="gov-card">
          <h2>Your identity record</h2>
          <dl className="gov-record">
            <dt>Given name</dt><dd>{claims?.given_name || '—'}</dd>
            <dt>Family name</dt><dd>{claims?.family_name || '—'}</dd>
            <dt>Email</dt><dd>{claims?.email || '—'}</dd>
            <dt>Citizenship status</dt><dd>{claims?.citizenship_status || '—'}</dd>
          </dl>
          <p className="gov-muted">
            These are the details the credential will carry, as <code>given_name</code>,{' '}
            <code>family_name</code>, <code>email</code> and <code>citizenship_status</code>.
          </p>
          <div className="gov-meta">
            <div><span>Format</span><code>dc+sd-jwt</code> (SD-JWT VC)</div>
            <div><span>Type (vct)</span><code>person-identity</code></div>
            <div><span>Issuer (iss)</span><code>{config.credentialIssuer}</code></div>
          </div>
        </section>

        <section className="gov-card gov-wallet">
          <h2>Add to your wallet</h2>
          {config.personIdOfferUrl ? (
            <>
              {qr && <img className="gov-qr" src={qr} alt="Credential offer QR code" />}
              <ol className="gov-steps">
                <li>Open your wallet app (e.g. Heidi) and scan this code.</li>
                <li>Accept the <strong>Person Identity Credential</strong> offer.</li>
                <li>Sign in again inside the wallet. This proves it's you, and the credential is built from that account.</li>
              </ol>
              <a className="gov-btn gov-btn-ghost" href={config.personIdOfferUrl}>Open in wallet on this device</a>
            </>
          ) : (
            <p className="gov-muted">No credential offer configured (VITE_PID_OFFER_URL).</p>
          )}
        </section>
      </main>
    </>
  );
}

export default function App() {
  return (
    <>
      <SignedOut><Landing /></SignedOut>
      <SignedIn><IdRecord /></SignedIn>
    </>
  );
}

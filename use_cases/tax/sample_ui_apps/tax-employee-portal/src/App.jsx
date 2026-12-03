import React, { useState } from 'react';
import { Routes, Route } from 'react-router-dom';
import { SignedIn, SignedOut, SignInButton } from '@asgardeo/react';
import EmployeePortal from './pages/EmployeePortal';
import { getCuritySession, startCurityLogin } from './auth/curityAuth';
import config from './config';

function App({ curityLoginError }) {
  // A Curity session (see auth/curityAuth.js) takes precedence over the
  // Asgardeo/IS one: the dashboard then uses the Curity access token for every
  // Platform Gateway call.
  // Read once (useState initializer): a fresh object per render would re-trigger
  // the dashboard's auth effect forever.
  const [curitySession] = useState(() => getCuritySession());
  if (curitySession) {
    return <EmployeePortal curitySession={curitySession} />;
  }

  return (
    <Routes>
      <Route path="/" element={
        <>
          <SignedOut>
            <div style={{
              minHeight: '100vh', width: '100%', display: 'flex',
              alignItems: 'center', justifyContent: 'center',
              background: 'linear-gradient(135deg, #f0f9ff 0%, #f5f9fc 45%, #f5f6fa 100%)',
            }}>
              <div style={{
                width: '100%', maxWidth: 400, textAlign: 'center',
                background: '#fff', borderRadius: 16, border: '1px solid #e0eef7',
                boxShadow: '0 24px 60px rgba(16,24,40,0.12)', padding: '40px 36px',
              }}>
                <div style={{
                  width: 56, height: 56, borderRadius: 14, margin: '0 auto 20px',
                  background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  fontSize: '1.6rem', boxShadow: '0 4px 14px rgba(30,58,95,0.3)',
                }}>☀️</div>
                <div style={{
                  color: '#64809b', fontSize: '0.7rem', fontWeight: 700,
                  textTransform: 'uppercase', letterSpacing: '0.08em', marginBottom: 6,
                }}>
                  Civica Tax Agency
                </div>
                <h1 style={{ color: '#1e3a5f', margin: '0 0 8px 0', fontSize: '1.4rem', letterSpacing: '-0.01em' }}>
                  Employee Portal
                </h1>
                <p style={{ color: '#64748b', fontSize: '0.85rem', marginBottom: '2rem' }}>
                  Secure Access for Staff Only
                </p>

                <SignInButton>
                  <button style={{
                    width: '100%', border: 'none', borderRadius: 999,
                    padding: '12px 24px', cursor: 'pointer',
                    background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
                    color: '#fff', fontSize: '0.9rem', fontWeight: 700,
                    boxShadow: '0 4px 14px rgba(30,58,95,0.3)',
                  }}>
                    Log In to Workspace
                  </button>
                </SignInButton>

                {config.curity.enabled && (
                  <>
                  <div style={{
                    display: 'flex', alignItems: 'center', gap: 10, margin: '16px 0',
                    color: '#94a3b8', fontSize: '0.72rem', textTransform: 'uppercase', letterSpacing: '0.08em',
                  }}>
                    <div style={{ flex: 1, height: 1, background: '#e5e7eb' }} />or<div style={{ flex: 1, height: 1, background: '#e5e7eb' }} />
                  </div>

                  <button
                    onClick={() => startCurityLogin()}
                    style={{
                      width: '100%', borderRadius: 999, padding: '11px 24px', cursor: 'pointer',
                      background: '#fff', border: '1.5px solid #1e3a5f',
                      color: '#1e3a5f', fontSize: '0.9rem', fontWeight: 700,
                    }}
                  >
                    Login to workspace via Curity
                  </button>

                  {curityLoginError && (
                    <div style={{
                      marginTop: 14, padding: '8px 10px', borderRadius: 8, textAlign: 'left',
                      background: '#fef2f2', border: '1px solid #fecaca', color: '#991b1b', fontSize: '0.75rem',
                    }}>
                      {curityLoginError}
                    </div>
                  )}
                  </>
                )}
              </div>
            </div>
          </SignedOut>
          <SignedIn><EmployeePortal /></SignedIn>
        </>
      } />
    </Routes>
  );
}

export default App;

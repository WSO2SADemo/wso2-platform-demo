import React from 'react';
import { useAsgardeo } from '@asgardeo/react';

export default function Navbar() {
  const { state, signOut, signIn, isSignedIn } = useAsgardeo();

  const authenticated = isSignedIn || state?.isAuthenticated;
  const displayUsername = state?.username || state?.email || 'Customer';

  return (
    <nav style={styles.nav}>
      <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
        <span style={{ fontSize: '1.6rem' }}>🏦</span>
        <span style={{ fontWeight: 700, fontSize: '1.3rem', color: 'var(--color-primary)', letterSpacing: '-0.02em' }}>
          City Bank
        </span>
      </div>

      <div>
        {authenticated ? (
          <div style={{ display: 'flex', alignItems: 'center', gap: '20px' }}>
            <span style={{ fontWeight: 600, color: 'var(--color-primary)' }}>
              {displayUsername}
            </span>
            <button onClick={() => signOut()} className="btn-secondary">
              Sign Out
            </button>
          </div>
        ) : (
          <button onClick={() => signIn()} className="btn-primary">
            Online Banking Login
          </button>
        )}
      </div>
    </nav>
  );
}

const styles = {
  nav: {
    display: 'flex',
    justifyContent: 'space-between',
    alignItems: 'center',
    padding: '1.25rem 3rem',
    background: 'var(--color-surface)',
    boxShadow: '0 2px 12px rgba(26, 60, 110, 0.08)',
    position: 'sticky',
    top: 0,
    zIndex: 100,
  },
};

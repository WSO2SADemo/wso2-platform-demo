import React from 'react';
import { Routes, Route } from 'react-router-dom';
import { SignedIn, SignedOut, SignInButton } from '@asgardeo/react';
import CustomerPortal from './pages/CustomerPortal';

const products = [
  { icon: '🏥', title: 'Health', highlight: 'From $120/mo' },
  { icon: '❤️', title: 'Life', highlight: 'From $50/mo' },
  { icon: '🚗', title: 'Auto', highlight: 'From $80/mo' },
  { icon: '🏠', title: 'Home', highlight: 'From $60/mo' },
];

function App() {
  return (
    <Routes>
      <Route path="/" element={
        <>
          <SignedOut>
            <div style={{
              minHeight: '100vh', width: '100%', display: 'flex',
              alignItems: 'center', justifyContent: 'center',
              background: 'linear-gradient(135deg, #f0fdf4 0%, #f6faf8 45%, #f5f6fa 100%)',
            }}>
              <div style={{
                width: '100%', maxWidth: 400, textAlign: 'center',
                background: '#fff', borderRadius: 16, border: '1px solid #e5f3ea',
                boxShadow: '0 24px 60px rgba(16,24,40,0.12)', padding: '40px 36px',
              }}>
                <div style={{
                  width: 56, height: 56, borderRadius: 14, margin: '0 auto 20px',
                  background: 'linear-gradient(135deg, #10b981, #064e3b)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  fontSize: '1.6rem', boxShadow: '0 4px 14px rgba(6,78,59,0.3)',
                }}>🛡️</div>
                <div style={{
                  color: '#6b8f80', fontSize: '0.7rem', fontWeight: 700,
                  textTransform: 'uppercase', letterSpacing: '0.08em', marginBottom: 6,
                }}>
                  SafeGuard Insurance
                </div>
                <h1 style={{ color: '#064e3b', margin: '0 0 8px 0', fontSize: '1.4rem', letterSpacing: '-0.01em' }}>
                  Customer Portal
                </h1>
                <p style={{ color: '#64748b', fontSize: '0.85rem', marginBottom: '1.5rem' }}>
                  Trusted coverage for every stage of life
                </p>

                <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8, marginBottom: '1.75rem' }}>
                  {products.map(p => (
                    <div key={p.title} style={{
                      background: '#f0fdf4', border: '1px solid #d1fae5', borderRadius: 10,
                      padding: '10px 8px',
                    }}>
                      <div style={{ fontSize: '1.3rem' }}>{p.icon}</div>
                      <div style={{ color: '#064e3b', fontWeight: 700, fontSize: '0.8rem' }}>{p.title}</div>
                      <div style={{ color: '#6b8f80', fontSize: '0.7rem' }}>{p.highlight}</div>
                    </div>
                  ))}
                </div>

                <SignInButton>
                  <button style={{
                    width: '100%', border: 'none', borderRadius: 999,
                    padding: '12px 24px', cursor: 'pointer',
                    background: 'linear-gradient(135deg, #10b981, #064e3b)',
                    color: '#fff', fontSize: '0.9rem', fontWeight: 700,
                    boxShadow: '0 4px 14px rgba(6,78,59,0.3)',
                  }}>
                    Log In to My Insurance
                  </button>
                </SignInButton>
              </div>
            </div>
          </SignedOut>
          <SignedIn><CustomerPortal /></SignedIn>
        </>
      } />
    </Routes>
  );
}

export default App;

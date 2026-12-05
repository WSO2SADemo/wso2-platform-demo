import React from 'react';
import { Routes, Route } from 'react-router-dom';
import { SignedIn, SignedOut, SignInButton } from '@asgardeo/react';
import CustomerPortal from './pages/CustomerPortal';

const products = [
  { icon: '🛍️', title: 'Orders', highlight: 'Your receipts, always at hand' },
  { icon: '↩️', title: 'Returns', highlight: 'Start one in seconds' },
  { icon: '💶', title: 'Refunds', highlight: '≤ €100 paid at once' },
  { icon: '🤖', title: 'Assistant', highlight: 'Shop and return by chat' },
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
              background: 'linear-gradient(135deg, #faf7f5 0%, #f7f4f2 45%, #f5f5f5 100%)',
            }}>
              <div style={{
                width: '100%', maxWidth: 400, textAlign: 'center',
                background: '#fff', borderRadius: 16, border: '1px solid #ececec',
                boxShadow: '0 24px 60px rgba(16,24,40,0.12)', padding: '40px 36px',
              }}>
                <div style={{
                  width: 56, height: 56, borderRadius: 14, margin: '0 auto 20px',
                  background: 'linear-gradient(135deg, #d6243a, #1c1c1c)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  fontSize: '1.6rem', boxShadow: '0 4px 14px rgba(28,28,28,0.3)',
                }}>🛍️</div>
                <div style={{
                  color: '#737373', fontSize: '0.7rem', fontWeight: 700,
                  textTransform: 'uppercase', letterSpacing: '0.08em', marginBottom: 6,
                }}>
                  Nordvik Studio
                </div>
                <h1 style={{ color: '#1c1c1c', margin: '0 0 8px 0', fontSize: '1.4rem', letterSpacing: '-0.01em' }}>
                  Customer Portal
                </h1>
                <p style={{ color: '#64748b', fontSize: '0.85rem', marginBottom: '1.5rem' }}>
                  Your style, simply sorted
                </p>

                <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8, marginBottom: '1.75rem' }}>
                  {products.map(p => (
                    <div key={p.title} style={{
                      background: '#faf7f5', border: '1px solid #f1e6e8', borderRadius: 10,
                      padding: '10px 8px',
                    }}>
                      <div style={{ fontSize: '1.3rem' }}>{p.icon}</div>
                      <div style={{ color: '#1c1c1c', fontWeight: 700, fontSize: '0.8rem' }}>{p.title}</div>
                      <div style={{ color: '#737373', fontSize: '0.7rem' }}>{p.highlight}</div>
                    </div>
                  ))}
                </div>

                <SignInButton>
                  <button style={{
                    width: '100%', border: 'none', borderRadius: 999,
                    padding: '12px 24px', cursor: 'pointer',
                    background: 'linear-gradient(135deg, #d6243a, #1c1c1c)',
                    color: '#fff', fontSize: '0.9rem', fontWeight: 700,
                    boxShadow: '0 4px 14px rgba(28,28,28,0.3)',
                  }}>
                    Log In to My Orders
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

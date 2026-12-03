import React from 'react';

export default function GuestHome() {
  const products = [
    { icon: '🏠', title: 'Home Loans', description: 'Competitive rates starting from 5.9% p.a. for your dream home.', highlight: 'From 5.9% p.a.' },
    { icon: '💰', title: 'Fixed Deposits', description: 'Guaranteed returns with flexible tenures from 3 months to 5 years.', highlight: 'Up to 8.5% p.a.' },
    { icon: '🚗', title: 'Auto Loans', description: 'Finance your new or used vehicle with fast approvals.', highlight: 'From 6.5% p.a.' },
    { icon: '💳', title: 'Personal Loans', description: 'Instant personal loans up to $50,000 with minimal documentation.', highlight: 'Up to $50,000' },
  ];

  return (
    <div style={{ padding: '2rem' }}>
      <div style={{ textAlign: 'center', marginBottom: '3rem' }}>
        <h1 style={{ fontSize: '2.5rem', color: 'var(--color-primary)', marginBottom: '0.5rem' }}>
          Welcome to City Bank
        </h1>
        <p style={{ color: 'var(--color-text-sub)', fontSize: '1.1rem' }}>
          Trusted banking for every milestone in life
        </p>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(240px, 1fr))', gap: '20px' }}>
        {products.map((p, i) => (
          <div key={i} className="card" style={{ textAlign: 'center' }}>
            <div style={{ fontSize: '2.5rem', marginBottom: '0.75rem' }}>{p.icon}</div>
            <h3 style={{ color: 'var(--color-primary)', margin: '0 0 0.5rem' }}>{p.title}</h3>
            <p style={{ color: 'var(--color-text-sub)', fontSize: '0.9rem', marginBottom: '1rem' }}>
              {p.description}
            </p>
            <span style={{
              background: '#dbeafe', color: '#1e40af',
              padding: '4px 12px', borderRadius: '20px', fontSize: '0.85rem', fontWeight: 600,
            }}>
              {p.highlight}
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}

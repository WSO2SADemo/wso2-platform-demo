import React, { useState } from 'react';
import GatewayToggle from './GatewayToggle.jsx';

// Groups with no items yet (Routing & Resilience until its first policy lands) are not rendered.
const NAV = [
  {
    group: 'Routing & Resilience',
    items: [
      { id: 'model-rollout', label: 'Model Weighted Round Robin', icon: '🚦' },
      // Hidden 2026-10-21 (user): time-based-model-routing doesn't start on this gateway version (requestModel
      // not supplied for App LLM proxies) — see use_cases/retail/TODO.md. Page kept in features/TimeRouting.jsx.
      // { id: 'time-routing', label: 'Time-Based Routing', icon: '🕘' },
    ],
  },
  {
    group: 'Cost & Performance',
    items: [
      { id: 'semantic-cache', label: 'Semantic Caching', icon: '💾' },
      { id: 'rate-limiting',  label: 'AI Rate Limiting', icon: '⚡' },
      { id: 'spend-limit',    label: 'LLM Spend Limit',  icon: '💰' },
      { id: 'prompt-compression', label: 'Prompt Compression', icon: '🗜️' },
    ],
  },
  {
    group: 'Safety',
    items: [
      { id: 'pii-masking',        label: 'PII Masking',      icon: '🕶️' },
      { id: 'prompt-injection',   label: 'Prompt Injection', icon: '🧨' },
      { id: 'azure-content-safety', label: 'Azure Content Safety', icon: '🔵' },
      { id: 'prompt-decorator',   label: 'Prompt Decorator', icon: '🎨' },
      { id: 'url-guardrail',      label: 'Link Check',       icon: '🔗' },
      { id: 'semantic-guardrail', label: 'Semantic Prompt',  icon: '🧠' },
      { id: 'content-length',     label: 'Content Length',   icon: '📏' },
    ],
  },
  {
    group: 'Prompt Management',
    items: [
      { id: 'prompt-template', label: 'Prompt Template', icon: '📋' },
    ],
  },
];

const ACCENT = '#ea580c';

export default function Sidebar({ activeTab, onTabChange, onSettings }) {
  const [collapsed, setCollapsed] = useState({});

  const toggle = (g) => setCollapsed(c => ({ ...c, [g]: !c[g] }));

  return (
    <div style={{
      width: 264, flexShrink: 0, background: '#fff',
      borderRight: '1px solid #eef0f3',
      display: 'flex', flexDirection: 'column',
      height: '100vh', overflowY: 'auto',
    }}>
      {/* Logo */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '20px 20px 16px' }}>
        <div style={{
          width: 34, height: 34, borderRadius: 9, flexShrink: 0,
          background: `linear-gradient(135deg, #fb923c, ${ACCENT})`,
          display: 'flex', alignItems: 'center', justifyContent: 'center',
          fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(234,88,12,0.28)',
        }}>🏥</div>
        <div>
          <div style={{ color: '#0f172a', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
            Nordvik Studio
          </div>
          <div style={{ color: '#94a3b8', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
            AI Gateway Demo
          </div>
        </div>
      </div>

      <div style={{ borderTop: '1px solid #eef0f3' }} />

      {/* Nav */}
      <div style={{ flex: 1, padding: '14px 12px' }}>
        {NAV.filter(({ items }) => items.length > 0).map(({ group, items }) => (
          <div key={group} style={{ marginBottom: 4 }}>
            <button
              onClick={() => toggle(group)}
              style={{
                width: '100%', background: 'none', border: 'none',
                display: 'flex', alignItems: 'center', justifyContent: 'space-between',
                padding: '8px 8px', cursor: 'pointer',
                color: '#94a3b8', fontSize: '0.68rem', fontWeight: 700,
                textTransform: 'uppercase', letterSpacing: '0.07em',
              }}
            >
              <span>{group}</span>
              <span style={{ fontSize: '0.6rem', color: '#cbd5e1' }}>{collapsed[group] ? '▸' : '▾'}</span>
            </button>
            {!collapsed[group] && items.map(({ id, label, icon }) => {
              const active = activeTab === id;
              return (
                <button
                  key={id}
                  onClick={() => onTabChange(id)}
                  style={{
                    width: '100%', border: 'none',
                    display: 'flex', alignItems: 'center', gap: 10,
                    padding: '9px 12px', margin: '1px 0', borderRadius: 8,
                    cursor: 'pointer', textAlign: 'left',
                    color: active ? ACCENT : '#475569',
                    fontSize: '0.85rem',
                    fontWeight: active ? 600 : 500,
                    background: active ? '#fff1e6' : 'transparent',
                  }}
                  onMouseEnter={e => { if (!active) e.currentTarget.style.background = '#f8fafc'; }}
                  onMouseLeave={e => { if (!active) e.currentTarget.style.background = 'transparent'; }}
                >
                  <span style={{ fontSize: '0.95rem' }}>{icon}</span>
                  {label}
                </button>
              );
            })}
          </div>
        ))}
      </div>

      {/* Settings */}
      <div style={{ borderTop: '1px solid #eef0f3', padding: '14px 16px' }}>
        <GatewayToggle />
        <button
          onClick={onSettings}
          style={{
            width: '100%', background: '#fff', border: '1px solid #e2e8f0',
            borderRadius: 8, padding: '9px 14px', cursor: 'pointer',
            color: '#475569', fontSize: '0.8rem', fontWeight: 600,
            display: 'flex', alignItems: 'center', gap: 8,
          }}
        >
          ⚙️ Configure Endpoints &amp; Key
        </button>
      </div>
    </div>
  );
}

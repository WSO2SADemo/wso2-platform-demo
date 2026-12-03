import React from 'react';
import { GATEWAYS, getGateway, setGateway } from '../gateway';

// Segmented switch: which gateway the portal's API calls go through (see ../gateway.js).
export default function GatewayToggle() {
  const current = getGateway();
  return (
    <div style={{ marginBottom: 12 }}>
      <div style={{
        fontSize: '0.66rem', fontWeight: 700, color: '#64809b', textTransform: 'uppercase',
        letterSpacing: '0.06em', marginBottom: 6, textAlign: 'center',
      }}>
        API gateway
      </div>
      <div role="radiogroup" aria-label="API gateway" style={{
        display: 'flex', background: '#f1f5f9', borderRadius: 999, padding: 3, gap: 3,
      }}>
        {Object.entries(GATEWAYS).map(([id, g]) => {
          const active = id === current;
          return (
            <button
              key={id}
              role="radio"
              aria-checked={active}
              title={`${g.label} (${g.host})`}
              onClick={() => { if (!active) setGateway(id); }}
              style={{
                flex: 1, border: 'none', borderRadius: 999, padding: '6px 8px', cursor: active ? 'default' : 'pointer',
                fontSize: '0.74rem', fontWeight: 700,
                background: active ? '#fff' : 'transparent',
                color: active ? '#0c4a6e' : '#64748b',
                boxShadow: active ? '0 1px 3px rgba(16,24,40,0.15)' : 'none',
              }}
            >
              {g.short}
            </button>
          );
        })}
      </div>
      <div style={{ fontSize: '0.64rem', color: '#94a3b8', textAlign: 'center', marginTop: 5 }}>
        {GATEWAYS[current].host}
      </div>
    </div>
  );
}

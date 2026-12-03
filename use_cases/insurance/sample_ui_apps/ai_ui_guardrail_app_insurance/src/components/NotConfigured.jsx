import React from 'react';
import { sendBtn } from '../features/PromptTemplate.jsx';

// Shared bits for guardrail pages whose policy needs an external service this demo does not have
// (only OpenAI is configured). Their policy is set up on the NOT-deployed AI Workspace proxy
// InsuranceDUMMYGuardrailProxy, and the page shows it with sending disabled.

export function NotConfiguredBadge() {
  return (
    <div style={{
      display: 'inline-block', marginBottom: 12, background: '#f1f5f9', border: '1px solid #cbd5e1', color: '#475569',
      borderRadius: 20, padding: '3px 12px', fontSize: '0.7rem', fontWeight: 700, letterSpacing: '0.05em',
    }}>NOT CONFIGURED · sending disabled</div>
  );
}

export function NotConfiguredNote({ children }) {
  return (
    <div style={{ background: '#fffbeb', border: '1px solid #fde68a', borderRadius: 10, padding: '12px 16px', marginBottom: 20, fontSize: '0.8rem', color: '#78350f', lineHeight: 1.6 }}>
      <b>Note:</b> {children}
    </div>
  );
}

export function DisabledSendButtons({ guardedLabel, reason }) {
  return (
    <div>
      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
        {['▶ Send AI Gw Request', guardedLabel, '⇄ Compare both'].map(label => (
          <button key={label} disabled title={reason} style={sendBtn(true, '#94a3b8')}>{label}</button>
        ))}
      </div>
      <div style={{ fontSize: '0.75rem', color: '#64748b', marginTop: 8 }}>🔒 {reason}</div>
    </div>
  );
}

export function PayloadPreview({ payload }) {
  return (
    <div style={{ marginBottom: 16 }}>
      <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>Auto-generated request payload:</div>
      <pre style={{
        background: '#1e293b', color: '#e2e8f0', borderRadius: 8,
        padding: '12px 14px', fontSize: '0.75rem', lineHeight: 1.6, overflowX: 'auto', margin: 0,
      }}>{JSON.stringify(payload, null, 2)}</pre>
    </div>
  );
}

export function PresetList({ presets, input, setInput, color, tint }) {
  return (
    <>
      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Example prompts:</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {presets.map((p, i) => (
          <button key={i} onClick={() => setInput(p.prompt)} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p.prompt ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p.prompt ? tint : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p.prompt ? 600 : 400,
          }}>
            {p.label}
          </button>
        ))}
      </div>
    </>
  );
}

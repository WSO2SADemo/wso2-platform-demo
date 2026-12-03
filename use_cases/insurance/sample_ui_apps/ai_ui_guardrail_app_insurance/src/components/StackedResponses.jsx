import React, { useEffect, useRef, useState } from 'react';

// Shared by the routing pages (Model Weighted Round Robin, Time-Based Routing, ...): every response stacked
// oldest -> newest, a "switched" marker whenever the answering model changes between routed calls, and an
// optional raw-JSON column.

// OpenAI answers with a dated snapshot (gpt-4.1-mini-2025-04-14) — map it back to the configured name.
export const baseModel = (m) => (m || '').replace(/-\d{4}-\d{2}-\d{2}$/, '');

// Gateway pricing table (configmap ai-gw-llm-pricing), USD per token [input, output].
export const PRICES = {
  'gpt-4o-mini': [0.15e-6, 0.60e-6],
  'gpt-4.1-mini': [0.40e-6, 1.60e-6],
  'gpt-4.1-nano': [0.10e-6, 0.40e-6],
  'gpt-4o': [2.50e-6, 10.00e-6],
};
export const costOf = (res) => {
  const p = PRICES[baseModel(res.data?.model)];
  const u = res.data?.usage;
  return p && u ? u.prompt_tokens * p[0] + u.completion_tokens * p[1] : 0;
};

// endpoint: 'plain' (no routing) or 'routed'
export const toEntry = (res, endpoint) => ({
  endpoint,
  status: res.status, elapsed: res.elapsed,
  model: res.ok ? baseModel(res.data?.model) : null,
  snapshot: res.data?.model,
  cost: res.ok ? costOf(res) : 0,
  raw: res.data,
  text: res.ok ? res.data?.choices?.[0]?.message?.content
    : (res.data?.message?.actionReason || res.data?.message || res.data?.error || JSON.stringify(res.data)),
});

const chip = { fontSize: '0.7rem', padding: '3px 10px', borderRadius: 10, cursor: 'pointer', border: '1px solid #e2e8f0', background: '#fff', color: '#64748b' };

export default function StackedResponses({ history, onClear, loading, progressText, requestedModel, colorOf, accent, routedLabel, plainLabel }) {
  const [showRaw, setShowRaw] = useState(false);
  const bottomRef = useRef(null);
  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' }); }, [history.length]);
  if (history.length === 0) return null;

  return (
    <div style={{ marginTop: 24 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
        <div style={{ fontSize: '0.72rem', fontWeight: 700, color: '#64748b', textTransform: 'uppercase', letterSpacing: '0.06em' }}>
          Responses · requested {requestedModel} every time
        </div>
        <div style={{ display: 'flex', gap: 6 }}>
          <button onClick={() => setShowRaw(v => !v)} style={{
            ...chip, fontWeight: 600,
            border: `1px solid ${showRaw ? '#1e293b' : '#e2e8f0'}`, background: showRaw ? '#1e293b' : '#fff', color: showRaw ? '#e2e8f0' : '#64748b',
          }}>{'{ }'} Raw JSON {showRaw ? 'on' : 'off'}</button>
          <button onClick={onClear} style={chip}>Clear responses</button>
        </div>
      </div>
      {history.map((h, i) => {
        const c = h.model ? (h.endpoint === 'plain' ? '#f97316' : colorOf(h.model)) : '#dc2626';
        const prev = history.slice(0, i).reverse().find(x => x.endpoint === 'routed' && x.model);
        const switched = h.endpoint === 'routed' && h.model && prev && prev.model !== h.model;
        return (
          <div key={i}>
            {switched && (
              <div style={{ textAlign: 'center', fontSize: '0.7rem', fontWeight: 700, color: c || accent, margin: '2px 0 6px' }}>
                ↔ switched {prev.model} → {h.model}
              </div>
            )}
            <div style={{
              display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'flex-start', padding: '10px 12px', marginBottom: 8, borderRadius: 10,
              border: '1px solid #eef0f3', borderLeft: `4px solid ${c}`, background: '#fff',
            }}>
              <span style={{ fontSize: '0.72rem', color: '#94a3b8', fontWeight: 700, minWidth: 26 }}>#{i + 1}</span>
              <div style={{ flex: '1 1 280px', minWidth: 0 }}>
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'center', marginBottom: 4 }}>
                  <span style={{ fontSize: '0.68rem', padding: '2px 8px', borderRadius: 10, fontWeight: 700, color: '#fff', background: c }}>
                    {h.model || `HTTP ${h.status}`}
                  </span>
                  <span style={{ fontSize: '0.68rem', color: '#64748b' }}>
                    {h.endpoint === 'plain' ? plainLabel : routedLabel} · {h.elapsed} ms{h.model ? ` · $${h.cost.toFixed(6)}` : ''}
                  </span>
                  {h.snapshot && <span style={{ fontSize: '0.66rem', color: '#94a3b8' }}>{h.snapshot}</span>}
                </div>
                <div style={{ fontSize: '0.8rem', color: '#1e293b', lineHeight: 1.5, whiteSpace: 'pre-wrap' }}>{String(h.text ?? '')}</div>
              </div>
              {showRaw && (
                <pre style={{
                  flex: '1 1 320px', minWidth: 0, margin: 0, maxHeight: 260, overflow: 'auto',
                  background: '#1e293b', color: '#e2e8f0', borderRadius: 8, padding: '10px 12px',
                  fontSize: '0.68rem', lineHeight: 1.5, whiteSpace: 'pre-wrap', wordBreak: 'break-all',
                }}>{JSON.stringify(h.raw, null, 2)}</pre>
              )}
            </div>
          </div>
        );
      })}
      {loading && <div style={{ fontSize: '0.75rem', color: '#64748b', padding: '6px 12px' }}>{progressText || 'Sending…'}</div>}
      <div ref={bottomRef} />
    </div>
  );
}

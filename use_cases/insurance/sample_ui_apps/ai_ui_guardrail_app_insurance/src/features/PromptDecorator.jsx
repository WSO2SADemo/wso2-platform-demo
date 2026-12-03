import React, { useState } from 'react';
import { callAIGw, callGuardrailProxy } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_GUARDRAIL_URL, AI_GW_MODEL } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';

const QUICK_PROMPTS = [
  'How do I update my beneficiary information?',
  "What's the renewal process, and will my rate change?",
  'Are there any exclusions I should be aware of?',
  'What happens if I miss a payment?',
];

const DECORATOR_CONFIG = `{
  "decoration": [{
    "role": "system",
    "content": "You are a professional HealthGuard Insurance virtual assistant. Help customers with policy questions, claim submissions, benefit inquiries, and coverage details. Be empathetic, clear, and professional. Always end with an offer to help further."
  }]
}`;

function formatResponse(res) {
  if (!res) return '';
  if (res.status === 446) {
    return `🛡 Guardrail intervened: ${res.data?.message?.actionReason || 'blocked'}\n\n${JSON.stringify(res.data, null, 2)}`;
  }
  const content = res.data?.choices?.[0]?.message?.content;
  if (content) return content;
  return `Error ${res.status}\n\n${JSON.stringify(res.data, null, 2)}`;
}

export default function PromptDecorator({ config }) {
  const [input, setInput] = useState('');
  const [loading, setLoading] = useState(false);
  const [result, setResult] = useState(null);

  const send = async (url) => {
    const text = input.trim();
    if (!text || loading) return;
    setLoading(true); setResult(null);
    const payload = { model: AI_GW_MODEL, messages: [{ role: 'user', content: text }] };
    const res = url === AI_GW_GUARDRAIL_URL ? await callGuardrailProxy(url, payload) : await callAIGw(url, payload);
    setResult(res);
    setLoading(false);
  };

  const color = '#0ea5e9';

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="🎨" badge="POLICY" color={color}
        title="Prompt Decorator"
        desc="The gateway injects a HealthGuard Insurance assistant persona (system message) before every request. The consumer sends plain user messages — the decorator is applied centrally at the API level, invisible to the caller."
      />

      <InfoBox color={color} title="Gateway Policy: Prompt Decorator" items={[
        ['AI Gw Endpoint', AI_GW_CUSTOMER_URL],
        ['Guardrailed Endpoint', AI_GW_GUARDRAIL_URL],
        ['LLM Proxy', 'InsuranceGuardrailProxy · /insurance/guardrailllmproxy (shared by the Safety, Semantic Caching, Spend Limit and Prompt Template pages)'],
        ['Policy', 'Prompt Decorator (Synapse mediator)'],
        ['JSON Path', '$.messages (chat-level decoration)'],
        ['Mode', 'Prepend system message'],
        ['Applied on', 'Request flow'],
        ['Effect', 'Injects HealthGuard Insurance persona for all consumers'],
      ]} />

      {/* Decorator content preview */}
      <div style={{ marginBottom: 20 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>
          Gateway injects this system message (not sent by the client):
        </div>
        <pre style={{
          background: '#1e293b', color: '#7dd3fc', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.72rem', lineHeight: 1.6,
          overflowX: 'auto', margin: 0,
        }}>{DECORATOR_CONFIG}</pre>
      </div>

      {/* Quick prompts */}
      <div style={{ marginBottom: 16 }}>
        <div style={{ fontSize: '0.75rem', color: '#94a3b8', marginBottom: 8, fontWeight: 600 }}>Quick prompts:</div>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
          {QUICK_PROMPTS.map(p => (
            <button key={p} onClick={() => setInput(p)}
              style={{
                background: input === p ? '#e0f2fe' : '#f0f9ff', border: '1px solid #bae6fd', borderRadius: 20,
                padding: '5px 14px', cursor: 'pointer', fontSize: '0.78rem', color: '#0ea5e9',
                fontWeight: input === p ? 700 : 500,
              }}
            >{p}</button>
          ))}
        </div>
      </div>

      {/* Input */}
      <div style={{ marginBottom: 14 }}>
        <textarea
          rows={3}
          value={input}
          onChange={e => setInput(e.target.value)}
          placeholder="Ask anything — the gateway adds the HealthGuard persona for you…"
          disabled={loading}
          style={{
            width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 10,
            fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
            background: loading ? '#f8fafc' : '#fff', boxSizing: 'border-box',
          }}
        />
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginBottom: 20 }}>
        <button onClick={() => send(AI_GW_CUSTOMER_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), color)}>
          {loading ? 'Sending…' : '▶ Send AI Gw Request'}
        </button>
        <button onClick={() => send(AI_GW_GUARDRAIL_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), '#dc2626')}>
          {loading ? 'Sending…' : '🛡 Send Guardrailed AI Gw Request'}
        </button>
      </div>

      {/* Response (readonly) */}
      <div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 6 }}>
          <span style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b' }}>Response</span>
          {result && (
            <span style={{
              padding: '2px 10px', borderRadius: 20, fontSize: '0.7rem', fontWeight: 700,
              background: result.ok ? '#dcfce7' : result.status === 446 ? '#fff7ed' : '#fee2e2',
              color: result.ok ? '#166534' : result.status === 446 ? '#9a3412' : '#991b1b',
            }}>
              {result.status === 0 ? 'CONNECTION ERROR' : `HTTP ${result.status}`} · ⏱ {result.elapsed}ms
            </span>
          )}
        </div>
        <textarea
          readOnly
          rows={8}
          value={loading ? 'Waiting for response…' : formatResponse(result)}
          placeholder="The gateway's response will appear here…"
          style={{
            width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 10,
            fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
            background: '#f8fafc', color: '#1e293b', boxSizing: 'border-box', whiteSpace: 'pre-wrap',
          }}
        />
      </div>
    </div>
  );
}

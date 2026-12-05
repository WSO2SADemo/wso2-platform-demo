import React, { useState, useEffect } from 'react';
import { callAIGw, callGuardrailProxy } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_GUARDRAIL_URL, AI_GW_MODEL } from '../config.js';
import ResponsePanel from '../components/ResponsePanel.jsx';

// ─── Shared helpers (exported for other features) ─────────────────────────────

export function FeatureHeader({ icon, badge, color, title, desc }) {
  return (
    <div style={{ marginBottom: 24 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 10 }}>
        <span style={{ fontSize: '1.5rem' }}>{icon}</span>
        <span style={{ background: color + '17', color, padding: '3px 11px', borderRadius: 20, fontSize: '0.68rem', fontWeight: 700, letterSpacing: '0.06em' }}>{badge}</span>
      </div>
      <h2 style={{ margin: '0 0 8px', color: '#171310', fontWeight: 700, fontSize: '1.45rem', letterSpacing: '-0.01em' }}>{title}</h2>
      <p style={{ margin: 0, color: '#64748b', lineHeight: 1.7, fontSize: '0.9rem', maxWidth: 640 }}>{desc}</p>
    </div>
  );
}

export function InfoBox({ color, title, items }) {
  return (
    <div style={{ background: '#fff', border: '1px solid #eef0f3', borderRadius: 12, padding: '16px 18px', marginBottom: 24, boxShadow: '0 1px 2px rgba(16,24,40,0.04)' }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 7, fontSize: '0.72rem', fontWeight: 700, color, textTransform: 'uppercase', letterSpacing: '0.06em', marginBottom: 12 }}>
        <span style={{ width: 6, height: 6, borderRadius: '50%', background: color, display: 'inline-block' }} />
        {title}
      </div>
      {items.map(([k, v]) => (
        <div key={k} style={{ display: 'flex', gap: 8, marginBottom: 6 }}>
          <span style={{ fontSize: '0.72rem', color: '#94a3b8', minWidth: 120, paddingTop: 1 }}>{k}</span>
          <span style={{ fontSize: '0.78rem', color: '#334155', wordBreak: 'break-all' }}>{v}</span>
        </div>
      ))}
    </div>
  );
}

export const pageStyle = {
  padding: '36px 40px', maxWidth: 880, margin: '24px auto',
  background: '#fff', borderRadius: 16, border: '1px solid #eef0f3',
  boxShadow: '0 1px 3px rgba(16,24,40,0.04), 0 6px 20px rgba(16,24,40,0.04)',
};
export const labelStyle = { display: 'block', fontSize: '0.78rem', color: '#475569', fontWeight: 600, marginBottom: 5 };
export const inputStyle = {
  width: '100%', padding: '9px 12px', border: '1px solid #e2e8f0',
  borderRadius: 8, fontSize: '0.85rem', color: '#0f172a', outline: 'none', boxSizing: 'border-box',
};
export const warnStyle = { marginTop: 8, fontSize: '0.75rem', color: '#c9a227' };
export const sendBtn = (disabled, color) => ({
  background: disabled ? '#e2e8f0' : color,
  color: disabled ? '#94a3b8' : '#fff', border: 'none', borderRadius: 999,
  padding: '11px 24px', cursor: disabled ? 'not-allowed' : 'pointer',
  fontSize: '0.85rem', fontWeight: 700,
  boxShadow: disabled ? 'none' : `0 2px 8px ${color}40`,
});

// ─── Gateway templates config ─────────────────────────────────────────────────

const TEMPLATES = [
  {
    id: 'template1',
    name: 'Return Intake',
    icon: '🧾',
    gatewayPrompt: 'You are a Nordvik Studio returns specialist. A customer wants to return an item. Details: [[messageContent]]. Acknowledge professionally, say which document is needed (a photo of the damage, the packing slip, or none) and give an estimated timeline.',
    fields: [
      {
        key: 'messageContent',
        label: 'What is wrong with the item',
        type: 'textarea',
        placeholder: 'e.g. The wool coat from order NV-1057 arrived with a torn seam',
        defaultValue: 'The wool coat from order NV-1057 arrived with a torn seam',
      },
    ],
  },
  {
    id: 'template2',
    name: 'Style & Fit Advisor',
    icon: '🧮',
    gatewayPrompt: 'You are a Nordvik Studio style and fit advisor. A customer asks: [[messageContent]]. Answer clearly covering size, fit, fabric and care, and next steps.',
    fields: [
      {
        key: 'messageContent',
        label: 'Customer Question',
        type: 'textarea',
        placeholder: 'e.g. I am between M and L — which size should I take in the wool coat?',
        defaultValue: 'I am between M and L — which size should I take in the wool coat?',
      },
    ],
  },
];

// ─── Component ────────────────────────────────────────────────────────────────

function defaultFields(tmpl) {
  return Object.fromEntries(tmpl.fields.map(f => [f.key, f.defaultValue || '']));
}

function buildTemplateUri(tmpl, fields) {
  const params = new URLSearchParams();
  tmpl.fields.forEach(f => { if (fields[f.key]) params.set(f.key, fields[f.key]); });
  return `template://${tmpl.id}?${params.toString()}`;
}

const MODELS = ['mistral-small-latest', 'mistral-medium', 'open-mistral-7b'];

function buildPayload(model, templateUri) {
  return {
    model,
    messages: [{ role: 'user', content: templateUri }],
  };
}

export default function PromptTemplate({ config }) {
  const [activeIdx, setActiveIdx] = useState(0);
  const [fields, setFields] = useState(defaultFields(TEMPLATES[0]));
  const [model, setModel] = useState(MODELS[0]);
  const [loading, setLoading] = useState(false);
  const [result, setResult] = useState(null);

  const tmpl = TEMPLATES[activeIdx];
  const templateUri = buildTemplateUri(tmpl, fields);
  // AI_GW_MODEL, not the local Mistral "model" selector above — both ai-gw
  // proxies this panel sends to route to an OpenAI provider.
  const payload = buildPayload(AI_GW_MODEL, templateUri);
  const payloadStr = JSON.stringify(payload, null, 2);

  useEffect(() => {
    setFields(defaultFields(TEMPLATES[activeIdx]));
    setResult(null);
  }, [activeIdx]);

  const setField = (k, v) => setFields(f => ({ ...f, [k]: v }));

  const send = async (url) => {
    setLoading(true); setResult(null);
    // AI_GW_GUARDRAIL_URL is jwt-auth-secured (PlatformRetailGuardrailChatAPI);
    // every other AI Gw URL here is still the unauthenticated relay.
    const res = url === AI_GW_GUARDRAIL_URL ? await callGuardrailProxy(url, payload) : await callAIGw(url, payload);
    setResult(res);
    setLoading(false);
  };

  const color = '#0ea5e9';

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="📋" badge="POLICY" color={color}
        title="Prompt Template"
        desc="The gateway intercepts requests using a template:// URI and replaces it with a full, structured prompt before forwarding to the AI model. Templates are managed centrally in APIM — consumers only send a template name and parameter values."
      />

      <InfoBox color={color} title="Gateway Policy: Prompt Template" items={[
        ['AI Gw Endpoint', AI_GW_CUSTOMER_URL],
        ['Guardrailed Endpoint', AI_GW_GUARDRAIL_URL],
        ['LLM Proxy', 'RetailGuardrailProxy · /retail/guardrailllmproxy (shared by the Safety, Semantic Caching, Spend Limit and Prompt Template pages)'],
        ['Policy', 'Prompt Template (Synapse mediator)'],
        ['Trigger', 'content starts with template://'],
        ['Substitution', '[[placeholder]] → query param value'],
        ['Applied on', 'Request flow'],
      ]} />

      {/* Gateway templates config display */}
      <div style={{ marginBottom: 24 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>
          Templates configured in APIM gateway:
        </div>
        <pre style={{
          background: '#1e293b', color: '#7dd3fc', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.72rem', lineHeight: 1.6,
          overflowX: 'auto', margin: 0,
        }}>{JSON.stringify(TEMPLATES.map(t => ({ name: t.id, prompt: t.gatewayPrompt })), null, 2)}</pre>
      </div>

      {/* Template selector */}
      <div style={{ display: 'flex', gap: 10, marginBottom: 20 }}>
        {TEMPLATES.map((t, i) => (
          <button key={t.id} onClick={() => setActiveIdx(i)} style={{
            padding: '9px 20px', borderRadius: 8, cursor: 'pointer', fontWeight: 600, fontSize: '0.85rem',
            border: i === activeIdx ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: i === activeIdx ? '#f0f9ff' : '#fff',
            color: i === activeIdx ? color : '#64748b',
          }}>
            {t.icon} {t.name}
          </button>
        ))}
      </div>

      {/* Fields — Model on its own row, all template fields stacked below */}
      <div style={{ display: 'flex', flexDirection: 'column', gap: 14, marginBottom: 20 }}>
        <div style={{ maxWidth: 220 }}>
          <label style={labelStyle}>Model</label>
          <select value={model} onChange={e => setModel(e.target.value)}
            style={{ ...inputStyle, cursor: 'pointer' }}>
            {MODELS.map(m => <option key={m} value={m}>{m}</option>)}
          </select>
        </div>
        {tmpl.fields.map(f => (
          <div key={f.key}>
            <label style={labelStyle}>{f.label}</label>
            {f.type === 'select' ? (
              <select value={fields[f.key] || ''} onChange={e => setField(f.key, e.target.value)}
                style={{ ...inputStyle, cursor: 'pointer' }}>
                {f.options.map(o => <option key={o} value={o}>{o}</option>)}
              </select>
            ) : (
              <textarea
                rows={3}
                value={fields[f.key] || ''}
                onChange={e => setField(f.key, e.target.value)}
                placeholder={f.placeholder}
                style={{ ...inputStyle, resize: 'vertical', fontFamily: 'inherit' }}
              />
            )}
          </div>
        ))}
      </div>

      {/* Auto-generated payload preview */}
      <div style={{ marginBottom: 20 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>
          Auto-generated request payload:
        </div>
        <pre style={{
          background: '#1e293b', color: '#e2e8f0', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.75rem', lineHeight: 1.6,
          overflowX: 'auto', margin: 0,
        }}>
          {payloadStr}
        </pre>
        <div style={{ marginTop: 6, fontSize: '0.7rem', color: '#94a3b8' }}>
          ↑ The gateway replaces <code style={{ color: '#7dd3fc' }}>template://{tmpl.id}?…</code> with the full prompt before forwarding to the AI model
        </div>
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
        <button onClick={() => send(AI_GW_CUSTOMER_URL)} disabled={loading} style={sendBtn(loading, color)}>
          {loading ? 'Sending…' : '▶ Send AI Gw Request'}
        </button>
        <button onClick={() => send(AI_GW_GUARDRAIL_URL)} disabled={loading} style={sendBtn(loading, '#dc2626')}>
          {loading ? 'Sending…' : '🛡 Send Guardrailed AI Gw Request'}
        </button>
      </div>

      <ResponsePanel result={result} loading={loading} />
    </div>
  );
}

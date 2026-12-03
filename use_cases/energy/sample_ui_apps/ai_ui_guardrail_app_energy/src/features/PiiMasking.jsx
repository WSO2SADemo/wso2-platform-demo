import React, { useState } from 'react';
import { callAIGw, callGuardrailProxy } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_GUARDRAIL_URL, AI_GW_MODEL } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import ResponsePanel from '../components/ResponsePanel.jsx';

// Same patterns as pii-masking-regex v1.0.4 on the gateway (its DefaultEmailRegex /
// DefaultPhoneRegex / DefaultSSNRegex, Go RE2 -> JS), plus the custom CUPS entity configured
// on EnergyGuardrailProxy. Used ONLY for the "what the LLM receives" preview below; the real
// masking happens in the gateway. Note: the built-in PHONE pattern is US-format only and SSN rejects
// 000/666/9xx area numbers, so the presets use values those patterns actually match.
const ENTITIES = [
  ['EMAIL', /\b[a-z0-9.!#$%&'*+/=?^_{|}~-]+@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])\b/gi],
  ['PHONE', /(?:\+?1[-.\s]?)?(?:\([2-9][0-9]{2}\)|[2-9][0-9]{2})[-.\s]?[2-9][0-9]{2}[-.\s]?[0-9]{4}\b/g],
  ['SSN', /(?:00[1-9]|0[1-9][0-9]|[1-5][0-9]{2}|6(?:[0-57-9][0-9]|6[0-57-9])|[7-8][0-9]{2})[- ]?(?:0[1-9]|[1-9][0-9])[- ]?(?:000[1-9]|00[1-9][0-9]|0[1-9][0-9]{2}|[1-9][0-9]{3})\b/g],
  ['CUPS', /ES[0-9]{16}[A-Z]{2}/g],
];

function previewMask(text) {
  const found = [];
  let counter = 0;
  let masked = text;
  for (const [entity, re] of ENTITIES) {
    masked = masked.replace(re, (match) => {
      const placeholder = `[${entity}_${(counter++).toString(16).padStart(4, '0')}]`;
      found.push([entity, match, placeholder]);
      return placeholder;
    });
  }
  return { masked, found };
}

const PRESETS = [
  {
    label: '📧 Email domain — only answerable if the LLM sees the email',
    prompt: 'Hi, I am Jane Doe and my email is jane.doe@demo.choreolabs.com. Which company domain is my email address registered under? Answer with just the domain.',
  },
  {
    label: '📞 Phone area code — which city?',
    prompt: 'Please call me back at (415) 555-0132 about my bill. Which US city is my phone number\'s area code from?',
  },
  {
    label: '🪪 SSN last four digits',
    prompt: 'My SSN is 123-45-6789. For verification, what are the last four digits of my SSN? Reply with the digits only.',
  },
  {
    label: '🔌 Supply point CUPS (custom entity)',
    prompt: 'My Solara Energía supply point CUPS is ES0021000012345678SA. What are the last two letters of my CUPS code?',
  },
  {
    label: '↩️ Restore — LLM writes placeholders, customer sees real values',
    prompt: 'My email is jane.doe@demo.choreolabs.com and my phone is (415) 555-0132. Write a one-sentence confirmation that we will email the refund form to my email address and call my phone number.',
  },
  {
    label: '✅ No PII — identical behaviour',
    prompt: 'What documents do I need to request a refund for an estimated bill?',
  },
];

const color = '#7c3aed';

export default function PiiMasking() {
  const [input, setInput] = useState(PRESETS[0].prompt);
  const [results, setResults] = useState({ plain: null, masked: null });
  const [loading, setLoading] = useState({ plain: false, masked: false });

  const payload = { model: AI_GW_MODEL, messages: [{ role: 'user', content: input }] };
  const { masked, found } = previewMask(input);

  const send = async (which) => {
    setLoading(l => ({ ...l, [which]: true }));
    setResults(r => ({ ...r, [which]: null }));
    const res = which === 'plain' ? await callAIGw(AI_GW_CUSTOMER_URL, payload) : await callGuardrailProxy(AI_GW_GUARDRAIL_URL, payload);
    setResults(r => ({ ...r, [which]: res }));
    setLoading(l => ({ ...l, [which]: false }));
  };
  const sendBoth = () => { send('plain'); send('masked'); };
  const busy = loading.plain || loading.masked || !input.trim();

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="🕶️" badge="SAFETY" color={color}
        title="PII Masking"
        desc="The gateway finds personal data (emails, phone numbers, SSNs, Solara Energía CUPS supply-point codes) in the prompt and swaps each value for a placeholder such as [EMAIL_0000] before the request leaves for the LLM provider. When the answer comes back, the gateway puts the real values back in place of any placeholders, so the customer gets a natural reply while OpenAI never sees the personal data."
      />

      <InfoBox color={color} title="Gateway Policy: PII Masking (Regex)" items={[
        ['AI Gw Endpoint', AI_GW_CUSTOMER_URL],
        ['Guardrailed Endpoint', AI_GW_GUARDRAIL_URL],
        ['LLM Proxy', 'EnergyGuardrailProxy · /energy/guardrailllmproxy (shared by the Safety, Semantic Caching, Spend Limit and Prompt Template pages)'],
        ['Policy', 'pii-masking-regex v1 (1.0.4)'],
        ['Chain position', 'After prompt-template, BEFORE semantic-cache — the cache and its embedding call only ever see placeholders, so one customer\'s PII can never be served from cache to another'],
        ['Built-in entities', 'EMAIL, PHONE (US format), SSN'],
        ['Custom entity', 'CUPS = ES[0-9]{16}[A-Z]{2}'],
        ['JSON Path', '$.messages[-1].content (latest user message only)'],
        ['Mode', 'Mask & restore (Redact PII = off): placeholders on the way in, real values back on the way out'],
        ['Applied on', 'Request (mask) + Response (restore)'],
      ]} />

      <div style={{ background: '#f5f3ff', border: '1px solid #ddd6fe', borderRadius: 10, padding: '12px 16px', marginBottom: 20, fontSize: '0.8rem', color: '#4c1d95', lineHeight: 1.6 }}>
        <b>How to read the result:</b> send the same prompt to both endpoints. The plain proxy can answer questions
        <i> about</i> the personal data (the email's domain, the phone's city). Behind PII masking the LLM only ever saw
        a placeholder, so it can't, yet the "Restore" preset still shows the customer their real email and phone number.
      </div>

      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Try these examples:</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {PRESETS.map((p, i) => (
          <button key={i} onClick={() => { setInput(p.prompt); setResults({ plain: null, masked: null }); }} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p.prompt ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p.prompt ? '#f5f3ff' : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p.prompt ? 600 : 400,
          }}>
            {p.label}
          </button>
        ))}
      </div>

      <textarea
        rows={4}
        value={input}
        onChange={e => { setInput(e.target.value); setResults({ plain: null, masked: null }); }}
        placeholder="Type a prompt containing an email, US phone number, SSN or ES… CUPS code…"
        style={{
          width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
          fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
          marginBottom: 10, boxSizing: 'border-box',
        }}
      />

      {/* What the LLM receives */}
      <div style={{ background: '#1e293b', borderRadius: 8, padding: '10px 14px', marginBottom: 14 }}>
        <div style={{ fontSize: '0.68rem', color: '#64748b', textTransform: 'uppercase', letterSpacing: '0.06em', marginBottom: 6 }}>
          What the LLM receives behind PII masking (browser preview, same patterns as the gateway)
        </div>
        <div style={{ fontSize: '0.8rem', color: '#e2e8f0', fontFamily: 'monospace', whiteSpace: 'pre-wrap', marginBottom: found.length ? 8 : 0 }}>
          {masked}
        </div>
        {found.length === 0 && (
          <div style={{ fontSize: '0.75rem', color: '#94a3b8' }}>No PII detected: the prompt is forwarded unchanged.</div>
        )}
        {found.map(([entity, value, placeholder], i) => (
          <div key={i} style={{ fontSize: '0.75rem', color: '#c4b5fd', fontFamily: 'monospace', marginBottom: 2 }}>
            {placeholder} ← {entity}: {value}
          </div>
        ))}
        {found.length > 0 && (
          <div style={{ fontSize: '0.68rem', color: '#64748b', marginTop: 6 }}>
            The gateway's placeholder numbering can differ from this preview.
          </div>
        )}
      </div>

      <div style={{ marginBottom: 16 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>
          Auto-generated request payload:
        </div>
        <pre style={{
          background: '#1e293b', color: '#e2e8f0', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.75rem', lineHeight: 1.6,
          overflowX: 'auto', margin: 0,
        }}>{JSON.stringify(payload, null, 2)}</pre>
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
        <button onClick={() => send('plain')} disabled={busy} style={sendBtn(busy, '#f97316')}>
          {loading.plain ? 'Sending…' : '▶ Send AI Gw Request'}
        </button>
        <button onClick={() => send('masked')} disabled={busy} style={sendBtn(busy, color)}>
          {loading.masked ? 'Masking…' : '🛡 Send Guardrailed AI Gw Request'}
        </button>
        <button onClick={sendBoth} disabled={busy} style={sendBtn(busy, '#0f172a')}>
          ⇄ Compare both
        </button>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 20 }}>
        {[['plain', 'Without policy (customer proxy)'], ['masked', 'Guardrailed (PII masking)']].map(([k, title]) =>
          (results[k] || loading[k]) && (
            <div key={k}>
              <div style={{ marginTop: 24, fontSize: '0.72rem', fontWeight: 700, color: k === 'masked' ? color : '#f97316', textTransform: 'uppercase', letterSpacing: '0.06em' }}>
                {title}
              </div>
              <ResponsePanel result={results[k]} loading={loading[k]} />
            </div>
          ))}
      </div>
    </div>
  );
}

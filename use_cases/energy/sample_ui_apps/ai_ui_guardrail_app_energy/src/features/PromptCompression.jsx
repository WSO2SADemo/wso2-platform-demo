import React, { useState } from 'react';
import { callAIGw } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_MODEL, aiGwLabUrl } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import ResponsePanel from '../components/ResponsePanel.jsx';

// EnergyGuardrailProxy3 (energy-guardrail-proxy-3), created by
// use_cases/energy/scripts/32-create-prompt-compression-proxy-in-ai-gw.sh. Dedicated because
// compression only matters on long prompts: EnergyGuardrailProxy's content-length guardrail caps
// prompts at 500 bytes, and EnergyGuardrailProxy2's 100 prompt-token/min limit is spent by one.
const COMPRESSION_URL = aiGwLabUrl('compression');

const INPUT_USD_PER_TOKEN = 0.15 / 1e6;   // gpt-4o-mini, gateway pricing table
const usd = (v) => `$${v.toFixed(7)}`;

const TARIFF_DOC = 'Solara Energía Customer Handbook, section 9 (Refunds and billing disputes). A refund is always for one bill and can never be more than the amount of that bill, and only one refund request per bill can be pending at a time. Requests must be made within 12 months of the bill date. Refunds of 50 euros or less on a valid bill are approved and paid automatically, without a human review and without supporting documents, normally within 3 working days. Refunds above 50 euros are reviewed by a Billing Reviewer, who may approve, reject or ask for a supporting document: a photo of the meter for an estimated reading, a bank statement for a double charge, or the contract confirmation for a wrong tariff. After approval, Billing Finance releases the payment. If a requested document is not sent in time, or the payment is not released in time, the request expires and a new one can be submitted.';
const DOC_QUESTION = 'Question: my estimated bill was 64 euros too high and I have no photo of the meter yet; will my refund be paid automatically?';

const PRESETS = [
  {
    label: '⚡ Long billing question (whole prompt compressed)',
    prompt: "My October electricity bill came to far more than usual, and when I looked at it closely I saw that it used an estimated meter reading of 652 kWh, although my household normally uses about 280 kWh a month. I checked the meter myself on 3 November and it shows 10900 kWh. I am on the Fixed Price 24h tariff at 0.139 euros per kWh plus the fixed monthly charge of 12.50 euros. On top of that my bank statement shows two direct debits from Solara Energía in the same week, so I think the bill may also have been charged twice. Could you please explain how much I was overcharged because of the estimate, including VAT, whether the double charge is a separate refund, which documents I should prepare, such as a meter photo or the bank statement, and how long each refund usually takes to arrive?",
  },
  {
    label: '📄 Handbook section + question (whole prompt compressed)',
    prompt: `${TARIFF_DOC} ${DOC_QUESTION}`,
  },
  {
    label: '🏷️ Handbook section + question (selective: only the tagged document is compressed)',
    prompt: `<APIP-COMPRESS>${TARIFF_DOC}</APIP-COMPRESS> ${DOC_QUESTION}`,
  },
  {
    label: '✅ Short question (≤ ~50 tokens, passed through untouched)',
    prompt: 'What is a CUPS code?',
  },
];

const color = '#2563eb';

export default function PromptCompression() {
  const [input, setInput] = useState(PRESETS[0].prompt);
  const [results, setResults] = useState({ plain: null, compressed: null });
  const [loading, setLoading] = useState({ plain: false, compressed: false });

  const payload = { model: AI_GW_MODEL, messages: [{ role: 'user', content: input }] };
  const estTokens = Math.floor(input.length / 4);   // the policy's own estimate: len(text) // 4

  const send = async (which) => {
    setLoading(l => ({ ...l, [which]: true }));
    setResults(r => ({ ...r, [which]: null }));
    const res = await callAIGw(which === 'plain' ? AI_GW_CUSTOMER_URL : COMPRESSION_URL, payload);
    setResults(r => ({ ...r, [which]: res }));
    setLoading(l => ({ ...l, [which]: false }));
  };
  const busy = loading.plain || loading.compressed || !input.trim();

  const pt = (k) => results[k]?.data?.usage?.prompt_tokens;
  const both = pt('plain') && pt('compressed');
  const saved = both ? pt('plain') - pt('compressed') : 0;

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="🗜️" badge="COST" color={color}
        title="Prompt Compression"
        desc="Long prompts (pasted documents, chat history, detailed billing complaints) are expensive and slow. The gateway trims low-information words from the prompt just before it goes to the LLM, typically cutting input tokens by a third, while keeping the facts the model needs. Short prompts pass through untouched, and with selective tags only the part you mark is compressed."
      />

      <InfoBox color={color} title="Gateway Policy: Prompt Compressor" items={[
        ['AI Gw Endpoint', AI_GW_CUSTOMER_URL],
        ['Compressed Endpoint', COMPRESSION_URL],
        ['LLM Proxy', 'EnergyGuardrailProxy3 · /energy/guardrailllmproxy3 (dedicated: the shared proxies cap prompt size / prompt tokens)'],
        ['Policy', 'prompt-compressor v0 (0.9.0) + llm-cost'],
        ['JSON Path', '$.messages[-1].content (latest user message; the default $.messages[0] would hit a system prompt)'],
        ['Rules', '≤ 50 estimated tokens → untouched · longer → keep 50% (estimate = characters ÷ 4)'],
        ['Selective', 'Text inside <APIP-COMPRESS>…</APIP-COMPRESS> is compressed, the rest kept verbatim; tags are removed before the LLM'],
        ['Method', 'Statistical word filtering (no extra LLM call, adds only milliseconds)'],
      ]} />

      <div style={{ background: '#eff6ff', border: '1px solid #bfdbfe', borderRadius: 10, padding: '12px 16px', marginBottom: 20, fontSize: '0.8rem', color: '#1e3a8a', lineHeight: 1.6 }}>
        <b>How to read the result:</b> click <b>Compare both</b>. OpenAI reports how many input tokens it actually received;
        the compressed side should be around a third lower while the answer still covers the same facts. The gateway does not
        return the compressed text itself, so the token count is the proof.
      </div>

      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Try these examples:</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {PRESETS.map((p, i) => (
          <button key={i} onClick={() => { setInput(p.prompt); setResults({ plain: null, compressed: null }); }} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p.prompt ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p.prompt ? '#eff6ff' : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p.prompt ? 600 : 400,
          }}>
            {p.label}
          </button>
        ))}
      </div>

      <textarea
        rows={7}
        value={input}
        onChange={e => { setInput(e.target.value); setResults({ plain: null, compressed: null }); }}
        style={{
          width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
          fontSize: '0.82rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
          marginBottom: 6, boxSizing: 'border-box',
        }}
      />
      <div style={{ fontSize: '0.72rem', color: '#64748b', marginBottom: 16 }}>
        {input.length} characters ≈ {estTokens} estimated tokens → {estTokens <= 50 ? 'below the threshold: forwarded untouched' : 'will be compressed to about half'}
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
        <button onClick={() => send('plain')} disabled={busy} style={sendBtn(busy, '#f97316')}>
          {loading.plain ? 'Sending…' : '▶ Send AI Gw Request'}
        </button>
        <button onClick={() => send('compressed')} disabled={busy} style={sendBtn(busy, color)}>
          {loading.compressed ? 'Compressing…' : '🗜️ Send Compressed AI Gw Request'}
        </button>
        <button onClick={() => { send('plain'); send('compressed'); }} disabled={busy} style={sendBtn(busy, '#0f172a')}>
          ⇄ Compare both
        </button>
      </div>

      {both && (
        <div style={{ marginTop: 20, background: '#f0fdf4', border: '1px solid #bbf7d0', borderRadius: 10, padding: '12px 16px' }}>
          <div style={{ fontSize: '0.78rem', color: '#166534', fontWeight: 700, marginBottom: 8 }}>🗜️ Input tokens received by OpenAI</div>
          {[['Without compression', pt('plain'), '#f97316'], ['With compression', pt('compressed'), color]].map(([label, v, c]) => (
            <div key={label} style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 4 }}>
              <span style={{ fontSize: '0.72rem', color: '#64748b', width: 140 }}>{label}</span>
              <div style={{ height: 14, borderRadius: 7, background: c, width: `${Math.max((v / pt('plain')) * 260, 8)}px` }} />
              <span style={{ fontSize: '0.75rem', fontWeight: 700, color: '#0f172a' }}>{v} tokens · {usd(v * INPUT_USD_PER_TOKEN)}</span>
            </div>
          ))}
          <div style={{ fontSize: '0.78rem', color: '#166534', marginTop: 6 }}>
            {saved > 0
              ? <>Saved <b>{saved} tokens ({Math.round((saved / pt('plain')) * 100)}%)</b> on this request. At a million requests like it, that is about <b>${(saved * INPUT_USD_PER_TOKEN * 1e6).toFixed(0)}</b> in input cost.</>
              : <>No difference: the prompt was below the compression threshold and went through untouched.</>}
          </div>
        </div>
      )}

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 20 }}>
        {[['plain', 'Without compression (customer proxy)'], ['compressed', 'With prompt compression']].map(([k, title]) =>
          (results[k] || loading[k]) && (
            <div key={k}>
              <div style={{ marginTop: 24, fontSize: '0.72rem', fontWeight: 700, color: k === 'compressed' ? color : '#f97316', textTransform: 'uppercase', letterSpacing: '0.06em' }}>
                {title}{pt(k) ? ` · ${pt(k)} input tokens` : ''}
              </div>
              <ResponsePanel result={results[k]} loading={loading[k]} />
            </div>
          ))}
      </div>
    </div>
  );
}

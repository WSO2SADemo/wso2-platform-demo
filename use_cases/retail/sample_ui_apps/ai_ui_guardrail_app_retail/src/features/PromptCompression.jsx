import React, { useState } from 'react';
import { callAIGw } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_MODEL, aiGwLabUrl } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import ResponsePanel from '../components/ResponsePanel.jsx';

// RetailGuardrailProxy3 (retail-guardrail-proxy-3), created by
// use_cases/retail/scripts/32-create-prompt-compression-proxy-in-ai-gw.sh. Dedicated because
// compression only matters on long prompts: RetailGuardrailProxy's content-length guardrail caps
// prompts at 500 bytes, and RetailGuardrailProxy2's 100 prompt-token/min limit is spent by one.
const COMPRESSION_URL = aiGwLabUrl('compression');

const INPUT_USD_PER_TOKEN = 0.15 / 1e6;   // gpt-4o-mini, gateway pricing table
const usd = (v) => `$${v.toFixed(7)}`;

const GUIDE_DOC = 'Nordvik Studio Customer Care Guide, section 7 (Refunds). A return is always for one item of one of your own orders; the order number is the receipt, and the amount can never be more than the price paid for that item. Each item can be returned once. There is no return period in days. Refunds of 100 euros or less are approved and paid automatically to the original payment, without a human review and without documents, normally within minutes. Refunds above 100 euros are reviewed by a Returns Agent, who may approve, reject or ask for a document: a photo of the damage for a damaged item, the packing slip for a wrong item, or a photo of the item when it is not as described. After approval, Store Finance releases the payment. If a requested document is not sent in time, or the payment is not released in time, the request expires and a new one can be submitted.';
const DOC_QUESTION = 'Question: my 129 euro rain jacket leaks at the seams and I threw the packing slip away; will my refund be paid automatically?';

const PRESETS = [
  {
    label: '🧾 Long customer question (whole prompt compressed)',
    prompt: "When my online order NV-1057 arrived last week I was really looking forward to the camel Wool Blend Coat, but when I unpacked it I found a torn seam of about six centimetres on the left shoulder, and one of the horn buttons was loose in the bag. In the same order I also bought a pair of Slim Jeans in size 32 which are too tight around the waist, and a Merino Scarf whose grey is a lot darker than on the product photo. I paid with my credit card. Could you please explain how I return all three items, whether SwiftParcel Logistics can collect them in one pickup, whether I need to send photos or the packing slip, which of the refunds would be paid automatically and which would be reviewed, and how long each refund usually takes to arrive?",
  },
  {
    label: '📄 Guide section + question (whole prompt compressed)',
    prompt: `${GUIDE_DOC} ${DOC_QUESTION}`,
  },
  {
    label: '🏷️ Guide section + question (selective: only the tagged document is compressed)',
    prompt: `<APIP-COMPRESS>${GUIDE_DOC}</APIP-COMPRESS> ${DOC_QUESTION}`,
  },
  {
    label: '✅ Short question (≤ ~50 tokens, passed through untouched)',
    prompt: 'What is a member ID?',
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
        desc="Long prompts (pasted documents, chat history, detailed retail questions) are expensive and slow. The gateway trims low-information words from the prompt just before it goes to the LLM, typically cutting input tokens by a third, while keeping the facts the model needs. Short prompts pass through untouched, and with selective tags only the part you mark is compressed."
      />

      <InfoBox color={color} title="Gateway Policy: Prompt Compressor" items={[
        ['AI Gw Endpoint', AI_GW_CUSTOMER_URL],
        ['Compressed Endpoint', COMPRESSION_URL],
        ['LLM Proxy', 'RetailGuardrailProxy3 · /retail/guardrailllmproxy3 (dedicated: the shared proxies cap prompt size / prompt tokens)'],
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

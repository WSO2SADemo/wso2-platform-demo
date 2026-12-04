import React, { useEffect, useState } from 'react';
import { callAIGw, callGuardrailProxy } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_GUARDRAIL_URL, AI_GW_MODEL } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import ResponsePanel from '../components/ResponsePanel.jsx';

// On the shared RetailGuardrailProxy, placed before llm-cost (array order [spend limit, llm-cost]:
// response policies run in reverse, so llm-cost prices the call first). Only calls that reach OpenAI
// SPEND budget (guardrail 422s and cache hits cost $0), but once it is spent the budget CHECK refuses
// every request on the proxy — rate-limit policies run before all body-inspecting ones (cache,
// guardrails) whatever their array position (verified live 2026-10-21) — so the other Safety pages
// get 429 until enough budget has refilled (about 2 minutes).
const SPEND_LIMIT_URL = AI_GW_GUARDRAIL_URL;

// Must match the llm-cost-based-ratelimit budget configured on the proxy.
const BUDGET_USD = 0.001;
const BUDGET_WINDOW = '5m';
const WINDOW_MS = 5 * 60 * 1000;
// The gateway's llm-cost-based-ratelimit uses GCRA (its default algorithm): the budget is not reset every window,
// it refills continuously at BUDGET_USD per WINDOW_MS. A request is refused while the outstanding spend is at or
// above the budget. Verified 2026-10-22: with $0.001/1m, ~$0.0005 answers sent 20-30 s apart never tripped it.
const REFILL_USD_PER_MS = BUDGET_USD / WINDOW_MS;

// gpt-4o-mini prices from the gateway's own pricing table (configmap ai-gw-llm-pricing,
// model_prices.json) — the same numbers llm-cost uses to compute x-llm-cost.
const INPUT_USD_PER_TOKEN = 0.15 / 1e6;
const OUTPUT_USD_PER_TOKEN = 0.60 / 1e6;
const callCost = (usage) => usage
  ? (usage.prompt_tokens || 0) * INPUT_USD_PER_TOKEN + (usage.completion_tokens || 0) * OUTPUT_USD_PER_TOKEN
  : 0;
const usd = (v) => `$${v.toFixed(6)}`;

// Four distinct long-answer prompts (~$0.0005 each), picked by hand. Resending the SAME one within
// 60 s is a semantic-cache hit on this proxy: fast, $0, never counted against the budget.
const PRESETS = [
  { label: '🏠 Home-office deduction guide', prompt: 'Write a detailed, step-by-step guide for an employee who works from home: which home-office costs count, how to work out the share of rent and energy, equipment and internet, what happens if the employer reimburses part of it, which receipts to keep, and common mistakes.' },
  { label: '👪 Family deductions guide', prompt: 'Write a detailed guide to the deductions a family with two young children can claim: childcare, education, medical expenses and pension contributions, with rates, caps and a worked yearly example.' },
  { label: '🧮 Reading a retail assessment', prompt: 'Write a detailed explanation of every line on an income retail assessment: gross income, the retail bands, deductions, retail due, retail withheld and paid, the balance, due date and what to do if you disagree, with a worked example.' },
  { label: '📅 Year-end retail checklist', prompt: 'Write a detailed year-end checklist for a self-employed person: records to keep, deductions to check, estimated payments, filing and payment deadlines, penalties for late filing and how a payment plan works.' },
];

// A cache hit's body carries the ORIGINAL call's usage, and the gateway's x-cache-status header does
// not survive the chat-API path, so hits are told apart by latency: fresh answers take seconds (long
// ones 9-11 s), hits return in well under this.
const CACHE_HIT_MAX_MS = 1500;
const isCacheHit = (res) => res.ok && res.elapsed < CACHE_HIT_MAX_MS;

const color = '#0d9488';

export default function SpendLimit() {
  const [input, setInput] = useState(PRESETS[0].prompt);
  const [loading, setLoading] = useState(false);
  const [result, setResult] = useState(null);
  const [log, setLog] = useState([]);       // guarded calls only: { ts, status, cost, cached }
  const [, setTick] = useState(0);          // re-render every second so the bar drains like the gateway's budget
  useEffect(() => { const t = setInterval(() => setTick(x => x + 1), 1000); return () => clearInterval(t); }, []);

  const payload = { model: AI_GW_MODEL, messages: [{ role: 'user', content: input }] };

  // Spend the gateway has counted in the current window (approximation: the window starts with
  // the first guarded call after the previous one expired).
  const now = Date.now();
  // Outstanding spend, GCRA-style: each paid call adds its cost; it drains at REFILL_USD_PER_MS.
  let spent = 0, last = null;
  for (const l of log) {
    if (last !== null) spent = Math.max(0, spent - (l.ts - last) * REFILL_USD_PER_MS);
    spent += l.cost; last = l.ts;
  }
  if (last !== null) spent = Math.max(0, spent - (now - last) * REFILL_USD_PER_MS);
  const secsToRecover = spent >= BUDGET_USD ? Math.ceil((spent - BUDGET_USD) / REFILL_USD_PER_MS / 1000) + 1 : 0;
  const pct = Math.min((spent / BUDGET_USD) * 100, 100);

  const send = async (url) => {
    setLoading(true); setResult(null);
    const res = url === SPEND_LIMIT_URL ? await callGuardrailProxy(url, payload) : await callAIGw(url, payload);
    setResult(res); setLoading(false);
    if (url === SPEND_LIMIT_URL) {
      const ts = Date.now();
      const cached = isCacheHit(res);
      setLog(l => [...l, { ts, status: res.status, cached, cost: res.ok && !cached ? callCost(res.data?.usage) : 0 }]);
    }
  };

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="💰" badge="COST" color={color}
        title="LLM Spend Limit"
        desc="The gateway prices every completion from the token usage the provider reports (llm-cost) and keeps a running dollar total per proxy. Once the budget is spent, further requests get HTTP 429 without reaching OpenAI until it has refilled, so a runaway agent or a traffic spike can't run up the bill. Send three different long-answer prompts to watch the budget run out; resend one you already sent to see a free cache hit."
      />

      <InfoBox color={color} title="Gateway Policy: LLM Cost Based Rate Limit" items={[
        ['AI Gw Endpoint (no budget)', AI_GW_CUSTOMER_URL],
        ['Budgeted Endpoint', SPEND_LIMIT_URL],
        ['LLM Proxy', 'RetailGuardrailProxy · /retail/guardrailllmproxy (shared by the Safety, Semantic Caching, Spend Limit and Prompt Template pages)'],
        ['Policies', 'llm-cost-based-ratelimit v1 + llm-cost v1 (llm-cost computes each call\'s USD cost, the rate limit sums it)'],
        ['Chain position', 'Before llm-cost (llm-cost prices each call first). Guardrail blocks (422) and cache hits never spend budget, but once it is spent every request on the proxy gets 429'],
        ['Budget', `${usd(BUDGET_USD)} per ${BUDGET_WINDOW} (demo-sized; real deployments use e.g. $10/hour + $100/day)`],
        ['Counter', 'One shared counter for all callers (consumerBased = false)'],
        ['Pricing', 'gpt-4o-mini: $0.15 / 1M input tokens · $0.60 / 1M output tokens (gateway pricing table)'],
        ['Refill', `Continuous, ${usd(BUDGET_USD / 5)} per minute (GCRA: no hard reset; a spent budget recovers in about 2 minutes)`],
        ['Response on Limit', 'HTTP 429 Too Many Requests until enough budget has refilled'],
      ]} />

      <div style={{ background: '#fffbeb', border: '1px solid #fde68a', borderRadius: 10, padding: '12px 16px', marginBottom: 20, fontSize: '0.8rem', color: '#78350f', lineHeight: 1.6 }}>
        <b>Note:</b> a call's cost is only known once its answer is back, so the gateway lets requests through while
        any budget remains and charges afterwards. The call that crosses the line still succeeds (the total overshoots
        slightly); the <i>next</i> one gets the 429. Resending the <i>same</i> prompt within 60 s is a semantic-cache hit:
        answered in under a second, $0, and it never touches the budget. Pick a different prompt to spend. While the budget is spent, the gateway refuses everything on this
        proxy (even cache hits and guardrail checks), so the other Safety pages get 429 too, until it has refilled (about 2 minutes).
      </div>

      {/* Budget meter */}
      <div style={{ border: '1px solid #eef0f3', borderRadius: 12, padding: '14px 16px', marginBottom: 20 }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '0.78rem', color: '#475569', marginBottom: 8 }}>
          <span><b>Budget in use</b> (estimated from token usage, refilling at {usd(BUDGET_USD / 5)}/min){secsToRecover > 0 ? ` · blocked, back in ~${secsToRecover}s` : ''}</span>
          <span style={{ fontWeight: 700, color: pct >= 100 ? '#dc2626' : color }}>{usd(spent)} / {usd(BUDGET_USD)}</span>
        </div>
        <div style={{ height: 10, borderRadius: 5, background: '#f1f5f9', overflow: 'hidden' }}>
          <div style={{ width: `${pct}%`, height: '100%', background: pct >= 100 ? '#dc2626' : color, transition: 'width .3s' }} />
        </div>
        {log.length > 0 && (
          <div style={{ marginTop: 10, display: 'flex', flexWrap: 'wrap', gap: 6 }}>
            {log.slice(-12).map((l, i) => (
              <span key={i} style={{
                fontSize: '0.7rem', padding: '2px 8px', borderRadius: 12, fontWeight: 600,
                background: l.status === 429 ? '#fee2e2' : l.status === 200 ? '#ccfbf1' : '#f1f5f9',
                color: l.status === 429 ? '#991b1b' : l.status === 200 ? '#115e59' : '#475569',
              }}>
                {l.status === 200 ? (l.cached ? '⚡ cache $0' : usd(l.cost)) : l.status}
              </span>
            ))}
            <button onClick={() => setLog([])} style={{
              fontSize: '0.7rem', padding: '2px 10px', borderRadius: 12, border: '1px solid #e2e8f0', background: '#fff', cursor: 'pointer', color: '#64748b',
            }}>Clear</button>
          </div>
        )}
      </div>

      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Long-answer prompts (~$0.0005 each):</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {PRESETS.map((p, i) => (
          <button key={i} onClick={() => { setInput(p.prompt); setResult(null); }} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p.prompt ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p.prompt ? '#f0fdfa' : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p.prompt ? 600 : 400,
          }}>
            {p.label}
          </button>
        ))}
      </div>

      <textarea
        rows={3}
        value={input}
        onChange={e => { setInput(e.target.value); setResult(null); }}
        style={{
          width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
          fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
          marginBottom: 10, boxSizing: 'border-box',
        }}
      />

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
        <button onClick={() => send(AI_GW_CUSTOMER_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), '#f97316')}>
          {loading ? 'Sending…' : '▶ Send AI Gw Request (no budget)'}
        </button>
        <button onClick={() => send(SPEND_LIMIT_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), color)}>
          {loading ? 'Sending…' : '💰 Send Budgeted AI Gw Request'}
        </button>
      </div>

      <ResponsePanel result={result} loading={loading} />
      {result?.ok && (
        <div style={{ fontSize: '0.75rem', color: '#64748b', marginTop: 8 }}>
          {isCacheHit(result)
            ? <>⚡ Answered from the semantic cache in {result.elapsed} ms: no OpenAI call, <b>$0</b>, not counted against the budget.</>
            : <>This call: {result.data?.usage?.prompt_tokens} input + {result.data?.usage?.completion_tokens} output tokens ≈ <b>{usd(callCost(result.data?.usage))}</b></>}
        </div>
      )}
    </div>
  );
}

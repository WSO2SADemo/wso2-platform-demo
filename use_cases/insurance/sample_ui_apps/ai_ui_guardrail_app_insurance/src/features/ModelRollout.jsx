import React, { useState } from 'react';
import { callAIGw } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_MODEL, aiGwLabUrl } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import StackedResponses, { baseModel, costOf, toEntry } from '../components/StackedResponses.jsx';

// InsuranceGuardrailProxy4 (insurance-guardrail-proxy-4) via insurance_ai_gw_relay /lab/rollout.
// Dedicated: model-weighted-round-robin rewrites `model` on every request, which would silently change
// the model under the Safety pages (and semantic-cache would hide it), and the routing policies conflict
// with each other.
const ROLLOUT_URL = aiGwLabUrl('rollout');

// Must match the policy configured on the proxy.
const TARGETS = [
  { model: 'gpt-4o-mini', weight: 4, role: 'current (stable)', color: '#64748b' },
  { model: 'gpt-4.1-mini', weight: 1, role: 'new (canary)', color: '#7c3aed' },
];
const TOTAL_WEIGHT = TARGETS.reduce((s, t) => s + t.weight, 0);

const PRESETS = [
  'In two sentences, what does a health insurance deductible mean?',
  'In two sentences, how do I add my spouse to my HealthGuard policy?',
  'In two sentences, what is covered under emergency care?',
];

const color = '#7c3aed';

export default function ModelRollout() {
  const [input, setInput] = useState(PRESETS[0]);
  const [loading, setLoading] = useState(false);
  const [progress, setProgress] = useState(null);   // { done, total } during a burst
  const [log, setLog] = useState([]);               // rollout calls: { model, status, cost }
  // Every response (both endpoints), oldest first, stacked at the bottom of the page so model switches are visible.
  const [history, setHistory] = useState([]);

  const payload = { model: AI_GW_MODEL, max_tokens: 80, messages: [{ role: 'user', content: input }] };

  const sendOnce = async (url) => {
    const res = await callAIGw(url, payload);
    setHistory(h => [...h, toEntry(res, url === ROLLOUT_URL ? 'routed' : 'plain')]);
    if (url === ROLLOUT_URL) {
      setLog(l => [...l, { model: res.ok ? baseModel(res.data?.model) : null, status: res.status, cost: res.ok ? costOf(res) : 0 }]);
    }
    return res;
  };

  const send = async (url) => {
    setLoading(true);
    await sendOnce(url);
    setLoading(false);
  };

  // Sequential, so the weighted round-robin's order (4 x current, 1 x canary, ...) is visible.
  const burst = async (n) => {
    setLoading(true);
    for (let i = 0; i < n; i++) {
      setProgress({ done: i, total: n });
      const res = await sendOnce(ROLLOUT_URL);
      if (!res.ok) break;
    }
    setProgress(null); setLoading(false);
  };

  const ok = log.filter(l => l.model);
  const counts = Object.fromEntries(TARGETS.map(t => [t.model, ok.filter(l => l.model === t.model).length]));

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="🚦" badge="ROUTING" color={color}
        title="Model Weighted Round Robin"
        desc="Split traffic across models by weight, for example to roll out a new model gradually without touching any application. The gateway serves the models in a fixed weighted rotation (here 4 × gpt-4o-mini, then 1 × gpt-4.1-mini, repeating, i.e. 80% / 20%) and overwrites the model field of every request with its pick; the model the app asks for is ignored. Raise the share or roll back by changing one weight at the gateway. If a model starts failing (429 or 5xx), the gateway pauses it for 30 seconds and the rotation skips it."
      />

      <InfoBox color={color} title="Gateway Policy: Model Weighted Round Robin" items={[
        ['AI Gw Endpoint (no rollout)', AI_GW_CUSTOMER_URL],
        ['Rollout Endpoint', ROLLOUT_URL],
        ['LLM Proxy', 'InsuranceGuardrailProxy4 · /insurance/guardrailllmproxy4 (dedicated: it rewrites the model of every request)'],
        ['Policy', 'model-weighted-round-robin v1 (1.1.1) + llm-cost'],
        ['Targets', 'gpt-4o-mini weight 4 (80%, current) · gpt-4.1-mini weight 1 (20%, canary)'],
        ['Requested model', `${AI_GW_MODEL}: required by the OpenAI API format, but ignored; the gateway overwrites $.model with its pick`],
        ['Rotation', 'Fixed weighted sequence 4o-mini ×4, 4.1-mini ×1, repeated; one shared position for all callers, so a burst can start anywhere in it'],
        ['Failed-model pause', '30 s after a 429/5xx from that model (suspendDuration). The failing request itself is not retried.'],
        ['Pricing', 'gpt-4o-mini $0.15 / $0.60 · gpt-4.1-mini $0.40 / $1.60 per 1M input / output tokens'],
      ]} />

      {/* Distribution */}
      <div style={{ border: '1px solid #eef0f3', borderRadius: 12, padding: '14px 16px', marginBottom: 20 }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '0.78rem', color: '#475569', marginBottom: 10 }}>
          <b>Which model answered (rollout endpoint)</b>
          <span>{ok.length} answered{log.length > ok.length ? ` · ${log.length - ok.length} failed` : ''}</span>
        </div>
        {TARGETS.map(t => {
          const n = counts[t.model];
          const pct = ok.length ? Math.round((n / ok.length) * 100) : 0;
          return (
            <div key={t.model} style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 6 }}>
              <span style={{ fontSize: '0.75rem', color: '#334155', width: 190 }}>
                <b>{t.model}</b> <span style={{ color: '#94a3b8' }}>{t.role}</span>
              </span>
              <div style={{ flex: 1, height: 14, borderRadius: 7, background: '#f1f5f9', position: 'relative', overflow: 'hidden' }}>
                <div style={{ width: `${pct}%`, height: '100%', background: t.color, transition: 'width .3s' }} />
                <div title="target" style={{ position: 'absolute', top: 0, bottom: 0, left: `${(t.weight / TOTAL_WEIGHT) * 100}%`, width: 2, background: '#0f172a' }} />
              </div>
              <span style={{ fontSize: '0.75rem', color: '#0f172a', width: 120, textAlign: 'right' }}>
                {n} · {pct}% <span style={{ color: '#94a3b8' }}>(target {Math.round((t.weight / TOTAL_WEIGHT) * 100)}%)</span>
              </span>
            </div>
          );
        })}
        {log.length > 0 && (
          <div style={{ marginTop: 10, display: 'flex', flexWrap: 'wrap', gap: 5, alignItems: 'center' }}>
            {log.map((l, i) => {
              const t = TARGETS.find(x => x.model === l.model);
              return (
                <span key={i} title={l.model ? `${l.model} · $${l.cost.toFixed(6)}` : `HTTP ${l.status}`} style={{
                  fontSize: '0.68rem', padding: '2px 7px', borderRadius: 10, fontWeight: 600, color: '#fff',
                  background: t ? t.color : '#dc2626',
                }}>{l.model ? (l.model === 'gpt-4o-mini' ? '4o-mini' : '4.1-mini') : l.status}</span>
              );
            })}
            <button onClick={() => setLog([])} style={{
              fontSize: '0.68rem', padding: '2px 10px', borderRadius: 10, border: '1px solid #e2e8f0', background: '#fff', cursor: 'pointer', color: '#64748b',
            }}>Clear</button>
          </div>
        )}
        {ok.length > 0 && (
          <div style={{ fontSize: '0.72rem', color: '#64748b', marginTop: 8 }}>
            Cost so far: {TARGETS.map(t => `${t.model} $${ok.filter(l => l.model === t.model).reduce((s, l) => s + l.cost, 0).toFixed(6)}`).join(' · ')}
          </div>
        )}
      </div>

      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Example prompts:</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {PRESETS.map((p, i) => (
          <button key={i} onClick={() => setInput(p)} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p ? '#f5f3ff' : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p ? 600 : 400,
          }}>{p}</button>
        ))}
      </div>

      <textarea rows={2} value={input} onChange={e => setInput(e.target.value)} style={{
        width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
        fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit', marginBottom: 10, boxSizing: 'border-box',
      }} />

      <div style={{ marginBottom: 16 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>
          Auto-generated request payload (note the requested model):
        </div>
        <pre style={{
          background: '#1e293b', color: '#e2e8f0', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.75rem', lineHeight: 1.6, overflowX: 'auto', margin: 0,
        }}>{JSON.stringify(payload, null, 2)}</pre>
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', alignItems: 'center' }}>
        <button onClick={() => send(AI_GW_CUSTOMER_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), '#f97316')}>
          ▶ Send AI Gw Request
        </button>
        <button onClick={() => send(ROLLOUT_URL)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), color)}>
          🚦 Send Rollout Request
        </button>
        <button onClick={() => burst(10)} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), '#0f172a')}>
          {progress ? `Sending ${progress.done + 1}/${progress.total}…` : '🔁 Send 10 Rollout Requests'}
        </button>
      </div>

      <StackedResponses history={history} onClear={() => setHistory([])} loading={loading}
        progressText={progress ? `Sending ${progress.done + 1} of ${progress.total}…` : null}
        requestedModel={AI_GW_MODEL} accent={color} routedLabel="rollout" plainLabel="AI Gw (no rollout)"
        colorOf={(m) => TARGETS.find(t => t.model === m)?.color || '#64748b'} />
      {history.some(h => h.status === 404) && (
        <div style={{ fontSize: '0.78rem', color: '#991b1b', marginTop: 8 }}>
          The relay has no "rollout" proxy registered (credentials.json openAI.insurnce_app_guardrail4_llm_proxy + script 20).
        </div>
      )}
    </div>
  );
}

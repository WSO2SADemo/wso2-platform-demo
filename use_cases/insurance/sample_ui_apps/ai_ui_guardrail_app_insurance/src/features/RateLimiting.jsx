import React, { useRef, useState } from 'react';
import { callAIGw } from '../api.js';
import { AI_GW_CUSTOMER_URL, AI_GW_SEMANTIC_GUARD_URL, AI_GW_MODEL } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';

// The throttled proxy (InsuranceGuardrailProxy2 = insurance-semantic-guard-proxy) also runs
// semantic-prompt-guard, so every prompt here must be close enough (>= 0.65) to its allowed phrases or
// it is blocked with 422 before it can count towards the limit. First four verified live 2026-10-21,
// last two 2026-11-12 (~16-18 prompt tokens each); the previous set (beneficiary, renewal, exclusions,
// missed payment) scored 0.28-0.39 and was blocked.
// Measured 2026-11-12: answers run ~300-420 completion tokens, so the 1000 TOTAL-token/min limit is the
// one that bites — 3 sends succeed and the 4th within the minute gets 429 (the 100 prompt-token/min
// limit would only trip around the 6th).
const PROMPTS = [
  'How do I submit a claim for a dental procedure?',
  'What documents do I need for a hospital claim?',
  'Can you explain my deductible for specialist visits?',
  'Help me understand my policy coverage for prescriptions',
  'What is covered under my health insurance plan for physiotherapy?',
  'Explain my out-of-pocket costs for an emergency room visit',
];

// ≈ 1 token per 4 characters — a common rough heuristic, not a real tokenizer.
function estimateTokens(text) {
  return Math.max(0, Math.ceil(text.trim().length / 4));
}

function formatResponse(res) {
  if (!res) return '';
  if (res.status === 446) {
    return `🛡 Guardrail intervened: ${res.data?.message?.actionReason || 'blocked'}\n\n${JSON.stringify(res.data, null, 2)}`;
  }
  const content = res.data?.choices?.[0]?.message?.content;
  if (content) return content;
  return `Error ${res.status}\n\n${JSON.stringify(res.data, null, 2)}`;
}

export default function RateLimiting({ config }) {
  const [input, setInput] = useState(PROMPTS[0]);
  const [requests, setRequests] = useState([]);
  const [loading, setLoading] = useState(false);
  // Total/Successful freeze the instant a 429 hits and stay frozen through
  // the whole streak — only a 200 updates them (adding on top of the frozen
  // values, never resetting). Rate Limited counts the current streak's 429s
  // (increments on every one) and drops back to 0 the moment a 200 arrives.
  // Total Tokens freezes the same way *except* the 200 that breaks a streak
  // replaces it with just that request's own token count instead of adding
  // to the frozen value — normal 200-to-200 accumulation still adds.
  // promptTokens = approximate cumulative prompt tokens (≈ 1 token / 4 chars of each successfully sent
  // prompt), following the same freeze/reset rule as Total Tokens.
  const [stats, setStats] = useState({ total: 0, success: 0, limited: 0, tokens: 0, promptTokens: 0 });
  const wasLimitedRef = useRef(false);

  const color = '#f59e0b';
  const tokenEstimate = estimateTokens(input);

  const addResult = (r, endpointLabel, promptText) => {
    const isLimited = r.status === 429;
    const wasLimited = wasLimitedRef.current;
    wasLimitedRef.current = isLimited;

    setStats(prev => {
      if (isLimited) return { ...prev, limited: prev.limited + 1 };
      const newTokens = r.data?.usage?.total_tokens || 0;
      const newPromptTokens = r.ok ? estimateTokens(promptText) : 0;
      return {
        total: prev.total + 1,
        success: prev.success + (r.ok ? 1 : 0),
        limited: 0,
        tokens: wasLimited ? newTokens : prev.tokens + newTokens,
        promptTokens: wasLimited ? newPromptTokens : prev.promptTokens + newPromptTokens,
      };
    });

    setRequests(prev => [...prev, { ...r, prompt: promptText, endpointLabel, ts: Date.now() }]);
  };

  const send = async (url, endpointLabel) => {
    if (loading || !input.trim()) return;
    setLoading(true);
    const payload = { model: AI_GW_MODEL, messages: [{ role: 'user', content: input }] };
    const res = await callAIGw(url, payload);
    addResult(res, endpointLabel, input);
    // Advance to the next example prompt, just for variety: the throttled proxy has no semantic cache
    // (that lives on InsuranceGuardrailProxy), so repeats count against the quota too.
    const idx = PROMPTS.indexOf(input);
    if (idx !== -1) setInput(PROMPTS[(idx + 1) % PROMPTS.length]);
    setLoading(false);
  };

  const { total: totalCount, success: successCount, limited: limitHits, tokens: totalTokens, promptTokens: cumulativePromptTokens } = stats;
  const lastResult = requests.length > 0 ? requests[requests.length - 1] : null;

  return (
    <div style={pageStyle}>
      <FeatureHeader
        icon="⚡" badge="RATE LIMIT" color={color}
        title="AI Rate Limiting"
        desc="The AI Gateway caps how many LLM tokens a proxy may consume per minute, counted from the token usage OpenAI reports. Once the quota is spent, every further request gets 429 until the window resets, protecting the model budget. Each example prompt costs about 16 prompt tokens, but its answer adds another 300-400, so the 1000 total-token/minute budget is spent after three sends and the fourth within a minute is throttled."
      />

      <InfoBox color={color} title="Gateway Policy: Token Based Rate Limit (InsuranceGuardrailProxy2)" items={[
        ['Guardrailed Endpoint', AI_GW_SEMANTIC_GUARD_URL],
        ['AI Gw Endpoint (no throttling)', AI_GW_CUSTOMER_URL],
        ['LLM Proxy', 'InsuranceGuardrailProxy2 · /insurance/guardrailllmproxy2 (shared by the Semantic Prompt and AI Rate Limiting pages)'],
        ['Policy Type', 'token-based-ratelimit — one shared counter for all callers'],
        ['Limits', '100 prompt tokens / min + 1000 total tokens / min'],
        ['Per Request', '≈ 16 prompt tokens (no decorator system prompt on this proxy) + ~300-400 completion tokens, so the total-token limit trips first (4th send within a minute)'],
        ['Semantic Prompt Guard', 'Runs on this proxy too: off-topic prompts get 422 and use no quota — but once the quota is spent, every prompt (on- or off-topic) gets 429'],
        ['Response on Limit', 'HTTP 429 Too Many Requests'],
      ]} />

      {/* Quick prompts */}
      <div style={{ marginBottom: 14 }}>
        <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Try these examples:</div>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
          {PROMPTS.map((p, i) => (
            <button key={i} onClick={() => setInput(p)} style={{
              padding: '6px 14px', borderRadius: 20, cursor: 'pointer', fontSize: '0.78rem',
              border: input === p ? `2px solid ${color}` : '1px solid #e2e8f0',
              background: input === p ? '#fffbeb' : '#fff',
              color: input === p ? '#92400e' : '#64748b', fontWeight: input === p ? 600 : 400,
            }}>{p}</button>
          ))}
        </div>
      </div>

      <textarea
        rows={3}
        value={input}
        onChange={e => setInput(e.target.value)}
        placeholder="Enter a prompt to send repeatedly and exhaust the quota…"
        style={{
          width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
          fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
          marginBottom: 10, boxSizing: 'border-box',
        }}
      />

      {/* Approx. token count box */}
      <div style={{
        background: '#fffbeb', border: '1px solid #fde68a', borderRadius: 8,
        padding: '10px 14px', marginBottom: 20, display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap',
      }}>
        <span style={{ fontSize: '0.75rem', color: '#92400e', fontWeight: 700 }}>🪙 Approx. prompt tokens:</span>
        <span style={{ fontSize: '0.9rem', color: '#92400e', fontWeight: 800 }}>{tokenEstimate}</span>
        <span style={{ fontSize: '0.7rem', color: '#b45309' }}>(≈ 1 token / 4 characters — actual usage is returned by the gateway per request, shown in the log below)</span>
        <span style={{ marginLeft: 'auto', fontSize: '0.75rem', color: '#92400e', fontWeight: 700 }}>Σ Approx. cumulative prompt tokens:</span>
        <span style={{ fontSize: '0.9rem', color: '#92400e', fontWeight: 800 }}>{cumulativePromptTokens}</span>
      </div>

      {/* Stats — always visible; frozen through a streak of consecutive 429s
          until either the first 429 (which does count) or the next 200
          (which always counts and resets the streak). */}
      <div style={{ display: 'flex', gap: 12, marginBottom: 20, flexWrap: 'wrap' }}>
        {[
          ['Total Requests', totalCount, '#0f172a'],
          ['✅ Successful', successCount, '#10b981'],
          ['🚫 Rate Limited', limitHits, '#ef4444'],
          ['Σ ≈ Prompt Tokens', cumulativePromptTokens, '#d97706'],
          ['🪙 Total Tokens', totalTokens, '#8b5cf6'],
        ].map(([label, val, c]) => (
          <div key={label} style={{
            background: '#fff', border: '1px solid #e2e8f0', borderRadius: 10,
            padding: '12px 20px', textAlign: 'center', minWidth: 110,
          }}>
            <div style={{ fontSize: '1.5rem', fontWeight: 800, color: c }}>{val}</div>
            <div style={{ fontSize: '0.72rem', color: '#94a3b8', marginTop: 2 }}>{label}</div>
          </div>
        ))}
      </div>

      {/* Request log — always visible; shows every request sent, including
          429s suppressed from the panels above. */}
      <div style={{ border: '1px solid #e2e8f0', borderRadius: 10, overflow: 'hidden', marginBottom: 20 }}>
        <div style={{ background: '#f8fafc', padding: '8px 14px', borderBottom: '1px solid #e2e8f0', fontSize: '0.72rem', fontWeight: 700, color: '#64748b', textTransform: 'uppercase', letterSpacing: '0.06em' }}>
          Request Log
        </div>
        {requests.length === 0 ? (
          <div style={{ padding: '18px 14px', fontSize: '0.8rem', color: '#94a3b8', textAlign: 'center' }}>
            No requests sent yet.
          </div>
        ) : (
          <div style={{ maxHeight: 380, overflowY: 'auto' }}>
            {[...requests].reverse().map((r, i) => (
              <div key={i} style={{
                display: 'flex', alignItems: 'center', gap: 12, padding: '10px 14px',
                borderBottom: '1px solid #f1f5f9', background: r.status === 429 ? '#fffbeb' : '#fff',
              }}>
                <span style={{
                  padding: '2px 10px', borderRadius: 20, fontSize: '0.72rem', fontWeight: 700, flexShrink: 0,
                  background: r.ok ? '#dcfce7' : r.status === 429 ? '#fef9c3' : '#fee2e2',
                  color: r.ok ? '#166534' : r.status === 429 ? '#92400e' : '#991b1b',
                }}>
                  {r.status === 429 ? '429 LIMITED' : r.ok ? `${r.status} OK` : `${r.status} ERR`}
                </span>
                <span style={{
                  padding: '2px 10px', borderRadius: 20, fontSize: '0.68rem', fontWeight: 700, flexShrink: 0,
                  background: r.endpointLabel === 'Guardrailed' ? '#fee2e2' : '#e0f2fe',
                  color: r.endpointLabel === 'Guardrailed' ? '#991b1b' : '#075985',
                }}>
                  {r.endpointLabel === 'Guardrailed' ? '🛡 Guardrailed' : 'AI Gw'}
                </span>
                <span style={{ fontSize: '0.75rem', color: '#64748b', flexShrink: 0 }}>⏱ {r.elapsed}ms</span>
                {r.data?.usage?.total_tokens && (
                  <span style={{ fontSize: '0.72rem', color: '#8b5cf6', flexShrink: 0 }}>🪙 {r.data.usage.total_tokens} tok</span>
                )}
                <span style={{ fontSize: '0.78rem', color: '#475569', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                  {r.prompt}
                </span>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* Response — latest request's result, readonly */}
      <div style={{ marginBottom: 20 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 6 }}>
          <span style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b' }}>Response</span>
          {lastResult && (
            <span style={{
              padding: '2px 10px', borderRadius: 20, fontSize: '0.7rem', fontWeight: 700,
              background: lastResult.ok ? '#dcfce7' : lastResult.status === 429 ? '#fef9c3' : '#fee2e2',
              color: lastResult.ok ? '#166534' : lastResult.status === 429 ? '#92400e' : '#991b1b',
            }}>
              {lastResult.status === 0 ? 'CONNECTION ERROR' : `HTTP ${lastResult.status}`} · ⏱ {lastResult.elapsed}ms
            </span>
          )}
        </div>
        <textarea
          readOnly
          rows={8}
          value={loading ? 'Waiting for response…' : formatResponse(lastResult)}
          placeholder="The gateway's response will appear here…"
          style={{
            width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 10,
            fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit',
            background: '#f8fafc', color: '#1e293b', boxSizing: 'border-box', whiteSpace: 'pre-wrap',
          }}
        />
      </div>

      {/* Controls */}
      <div style={{ display: 'flex', gap: 12, alignItems: 'center', marginBottom: 20, flexWrap: 'wrap' }}>
        <button onClick={() => send(AI_GW_CUSTOMER_URL, 'AI Gw')} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), color)}>
          {loading ? 'Sending…' : '▶ Send AI Gw Request (no throttling)'}
        </button>
        <button onClick={() => send(AI_GW_SEMANTIC_GUARD_URL, 'Guardrailed')} disabled={loading || !input.trim()} style={sendBtn(loading || !input.trim(), '#dc2626')}>
          {loading ? 'Sending…' : '🛡 Send Guardrailed AI Gw Request (throttled)'}
        </button>
        {requests.length > 0 && (
          <button onClick={() => { setRequests([]); setStats({ total: 0, success: 0, limited: 0, tokens: 0, promptTokens: 0 }); wasLimitedRef.current = false; }} style={{
            padding: '10px 16px', border: '1px solid #e2e8f0', borderRadius: 8, background: '#fff',
            cursor: 'pointer', fontSize: '0.82rem', color: '#64748b',
          }}>Clear</button>
        )}
      </div>
    </div>
  );
}

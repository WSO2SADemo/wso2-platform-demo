import React, { useEffect, useState } from 'react';
import { AI_GW_CUSTOMER_URL, AI_GW_MODEL, aiGwLabUrl } from '../config.js';
import { FeatureHeader, InfoBox, pageStyle, sendBtn } from './PromptTemplate.jsx';
import { NotConfiguredBadge, NotConfiguredNote, DisabledSendButtons } from '../components/NotConfigured.jsx';

// InsuranceGuardrailProxy5 (insuranceguardrailproxy5) via insurance_ai_gw_relay /lab/timerouting.
// Dedicated: time-based-model-routing rewrites `model` on every request.
// SENDING DISABLED (2026-10-21, user): on our 1.2.1 controller the policy never receives its `requestModel`
// system parameter (not filled from the provider template for App LLM proxies, and rejected as a normal param),
// so the proxy's policy chain doesn't build (HTTP 500). See use_cases/insurance/TODO.md. The clock/timeline are
// computed in the browser.
const TIME_ROUTING_URL = aiGwLabUrl('timerouting');

// Must match the time-based-model-routing policy on the proxy (edit both together).
const TIMEZONE = 'Asia/Colombo';
const SCHEDULES = [
  { name: 'business-hours', days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'], from: '09:00', to: '18:00', model: 'gpt-4o' },
];
const FALLBACK = 'gpt-4.1-nano';

// Models used ONLY on this page (gpt-4o-mini is what every page requests; gpt-4.1-mini is the round-robin canary).
const MODEL_COLORS = { 'gpt-4o': '#b45309', 'gpt-4.1-nano': '#0891b2', 'gpt-4o-mini': '#64748b' };
const colorOf = (m) => MODEL_COLORS[m] || '#64748b';

const toMin = (hhmm) => { const [h, m] = hhmm.split(':').map(Number); return h * 60 + m; };

// Current day/time in the policy's timezone, and the window the gateway should pick (from inclusive, to exclusive).
function nowInZone() {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: TIMEZONE, weekday: 'short', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date()).map(p => [p.type, p.value]));
  return { day: parts.weekday, hhmm: `${parts.hour}:${parts.minute}`, minutes: Number(parts.hour) * 60 + Number(parts.minute), seconds: parts.second };
}
function activeWindow({ day, minutes }) {
  return SCHEDULES.find(s => s.days.includes(day) && minutes >= toMin(s.from) && minutes < toMin(s.to)) || null;
}

const PRESETS = [
  'In two sentences, what does my HealthGuard plan cover for emergency care?',
  'In two sentences, how do I request a replacement insurance card?',
];

const color = '#0891b2';

export default function TimeRouting() {
  const [input, setInput] = useState(PRESETS[0]);
  const [now, setNow] = useState(nowInZone());
  useEffect(() => { const t = setInterval(() => setNow(nowInZone()), 1000); return () => clearInterval(t); }, []);

  const win = activeWindow(now);
  const expected = win ? win.model : FALLBACK;
  const payload = { model: AI_GW_MODEL, max_tokens: 80, messages: [{ role: 'user', content: input }] };

  return (
    <div style={pageStyle}>
      <NotConfiguredBadge />
      <FeatureHeader
        icon="🕘" badge="ROUTING" color={color}
        title="Time-Based Model Routing"
        desc="Pick the model by the clock, without changing any application. During business hours, when customers are waiting, requests go to the premium gpt-4o; evenings, nights and weekends fall back to the cheapest gpt-4.1-nano. The app keeps asking for the same model; the gateway overwrites it according to the schedule in its own timezone."
      />

      <InfoBox color={color} title="Gateway Policy: Time-Based Model Routing" items={[
        ['AI Gw Endpoint (no routing)', AI_GW_CUSTOMER_URL],
        ['Time-Routed Endpoint', TIME_ROUTING_URL],
        ['LLM Proxy', 'InsuranceGuardrailProxy5 · /insurance/guardrailllmproxy5 (dedicated: it rewrites the model of every request)'],
        ['Policy', 'time-based-model-routing v0 (0.9.1) + llm-cost'],
        ['Timezone', TIMEZONE],
        ['Schedule', SCHEDULES.map(s => `${s.name}: ${s.days[0]}–${s.days[s.days.length - 1]} ${s.from}–${s.to} → ${s.model}`).join(' · ')],
        ['Fallback', `${FALLBACK} (any time outside the schedule: evenings, nights, weekends)`],
        ['Window bounds', '"from" inclusive, "to" exclusive (18:00:00 is already outside 09:00–18:00)'],
        ['Requested model', `${AI_GW_MODEL}: ignored; the gateway overwrites $.model`],
        ['Pricing', 'gpt-4o $2.50 / $10.00 · gpt-4.1-nano $0.10 / $0.40 per 1M input / output tokens (25× apart)'],
      ]} />

      {/* Live clock + 24h timeline */}
      <div style={{ border: '1px solid #eef0f3', borderRadius: 12, padding: '14px 16px', marginBottom: 20 }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8, marginBottom: 10 }}>
          <div style={{ fontSize: '0.85rem', color: '#0f172a' }}>
            🕘 Now in {TIMEZONE}: <b>{now.day} {now.hhmm}</b><span style={{ color: '#94a3b8' }}>:{now.seconds}</span>
          </div>
          <div style={{ fontSize: '0.85rem' }}>
            {win ? <>Window <b>{win.name}</b></> : <>Outside the schedule → <b>fallback</b></>} → expect{' '}
            <span style={{ padding: '2px 8px', borderRadius: 10, color: '#fff', fontWeight: 700, background: colorOf(expected) }}>{expected}</span>
          </div>
        </div>
        <div style={{ position: 'relative', height: 26, borderRadius: 6, background: colorOf(FALLBACK) + '33', overflow: 'hidden' }}>
          {SCHEDULES.filter(s => s.days.includes(now.day)).map(s => (
            <div key={s.name} title={`${s.from}–${s.to} → ${s.model}`} style={{
              position: 'absolute', top: 0, bottom: 0, left: `${(toMin(s.from) / 1440) * 100}%`, width: `${((toMin(s.to) - toMin(s.from)) / 1440) * 100}%`,
              background: colorOf(s.model), color: '#fff', fontSize: '0.66rem', fontWeight: 700, display: 'flex', alignItems: 'center', justifyContent: 'center',
            }}>{s.model}</div>
          ))}
          <div title="now" style={{ position: 'absolute', top: 0, bottom: 0, left: `${(now.minutes / 1440) * 100}%`, width: 3, background: '#0f172a' }} />
        </div>
        <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '0.62rem', color: '#94a3b8', marginTop: 3 }}>
          {['00:00', '06:00', '12:00', '18:00', '24:00'].map(t => <span key={t}>{t}</span>)}
        </div>
        <div style={{ fontSize: '0.7rem', color: '#64748b', marginTop: 6 }}>
          Today ({now.day}): {SCHEDULES.some(s => s.days.includes(now.day)) ? '' : 'no schedule (weekend) → '}shaded = {FALLBACK} (fallback). The black line is now.
        </div>
      </div>

      <div style={{ fontSize: '0.75rem', color: '#94a3b8', fontWeight: 700, marginBottom: 8 }}>Example prompts:</div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 14 }}>
        {PRESETS.map((p, i) => (
          <button key={i} onClick={() => setInput(p)} style={{
            textAlign: 'left', padding: '8px 14px', borderRadius: 8, cursor: 'pointer',
            border: input === p ? `2px solid ${color}` : '2px solid #e2e8f0',
            background: input === p ? '#ecfeff' : '#fff',
            color: '#334155', fontSize: '0.82rem', fontWeight: input === p ? 600 : 400,
          }}>{p}</button>
        ))}
      </div>
      <textarea rows={2} value={input} onChange={e => setInput(e.target.value)} style={{
        width: '100%', padding: '10px 14px', border: '1px solid #e2e8f0', borderRadius: 8,
        fontSize: '0.85rem', resize: 'vertical', outline: 'none', fontFamily: 'inherit', marginBottom: 10, boxSizing: 'border-box',
      }} />

      <div style={{ marginBottom: 16 }}>
        <div style={{ fontSize: '0.75rem', fontWeight: 700, color: '#64748b', marginBottom: 6 }}>Auto-generated request payload (note the requested model):</div>
        <pre style={{
          background: '#1e293b', color: '#e2e8f0', borderRadius: 8,
          padding: '12px 14px', fontSize: '0.75rem', lineHeight: 1.6, overflowX: 'auto', margin: 0,
        }}>{JSON.stringify(payload, null, 2)}</pre>
      </div>

      <NotConfiguredNote>
        the time-based routing policy is configured on InsuranceGuardrailProxy5 in AI Workspace, but this gateway
        version does not pass it the request's model location (<code>requestModel</code>) for App LLM proxies, so the
        proxy is not serving traffic yet and sending is disabled. The clock and timeline above show which model the
        gateway would pick right now.
      </NotConfiguredNote>
      <DisabledSendButtons guardedLabel="🕘 Send Time-Routed Request"
        reason="Disabled: the time-based routing policy does not start on this gateway version yet (requestModel not supplied)." />
    </div>
  );
}

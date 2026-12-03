import React, { useCallback, useEffect, useRef, useState } from 'react';
import config from '../config';

// "Claims (Agent)" — the same durable runtime as Claims (Standard), but the claim is handled by
// `claimsAgent`, a durable AI agent (ballerina/workflow DurableAgent, LLM via the AI Gateway).
// The agent decides the steps: it may ask you questions (answer in the chat), escalate to a
// Claims Adjuster (ICP), and pay — every payment needs a Finance approval in ICP.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];
const STATUS = {
  SUBMITTED: { bg: '#e0f2fe', color: '#075985', label: 'Submitted' },
  ASSESSING: { bg: '#e0f2fe', color: '#075985', label: 'Assessing' },
  NEEDS_INFO: { bg: '#ffedd5', color: '#9a3412', label: 'Needs your answer' },
  NEEDS_DOCUMENTS: { bg: '#ffedd5', color: '#9a3412', label: 'Document needed' },
  ESCALATED: { bg: '#fef3c7', color: '#92400e', label: 'With an adjuster' },
  AWAITING_PAYOUT: { bg: '#ede9fe', color: '#5b21b6', label: 'Awaiting payout' },
  PAID: { bg: '#dcfce7', color: '#166534', label: 'Paid' },
  REJECTED: { bg: '#fee2e2', color: '#991b1b', label: 'Rejected' },
  EXPIRED: { bg: '#f1f5f9', color: '#475569', label: 'Expired' },
};
const st = (s) => STATUS[s] || { bg: '#f1f5f9', color: '#475569', label: s };
const WAITING_ON = {
  SUBMITTED: 'The agent is starting…',
  ASSESSING: 'The agent is assessing your claim…',
  NEEDS_INFO: 'The agent is waiting for your answer — reply below.',
  NEEDS_DOCUMENTS: 'The agent needs a supporting document (invoice or receipt) — upload it below.',
  ESCALATED: 'The agent escalated your claim to a Claims Adjuster (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — the agent is waiting for Finance to approve the payment (ICP).',
};
const money = (n) => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(n);
const time = (iso) => (iso ? new Date(iso).toLocaleTimeString() : '');

export default function ClaimsAgent({ accessToken }) {
  const [claims, setClaims] = useState(null);
  const [selectedId, setSelectedId] = useState(null);
  const [detail, setDetail] = useState(null);
  const [error, setError] = useState(null);
  const [form, setForm] = useState({ claimType: 'MEDICAL', amount: '', description: '' });
  const [submitting, setSubmitting] = useState(false);
  const [draft, setDraft] = useState('');
  const [sending, setSending] = useState(false);
  const [sendNote, setSendNote] = useState('');
  const [upload, setUpload] = useState({ file: null, note: '' });
  const [uploading, setUploading] = useState(false);
  const [now, setNow] = useState(Date.now());
  const bottomRef = useRef(null);

  const api = useCallback(async (path, options = {}) => {
    const res = await fetch(`${config.claimsApiBase}${path}`, {
      ...options,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${accessToken}`, ...config.userTokenHeaders(accessToken), ...(options.headers || {}) },
    });
    const body = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(body.message || `HTTP ${res.status}`);
    return body;
  }, [accessToken]);

  const loadClaims = useCallback(async () => {
    try { setClaims((await api('/claims')).filter((c) => c.flow === 'AI')); setError(null); } catch (e) { setError(`Could not load claims: ${e.message}`); }
  }, [api]);
  const loadDetail = useCallback(async (id) => {
    try { setDetail(await api(`/claims/${id}`)); } catch (e) { setError(`Could not load claim: ${e.message}`); }
  }, [api]);

  useEffect(() => { if (accessToken) loadClaims(); }, [accessToken, loadClaims]);
  useEffect(() => { if (selectedId) loadDetail(selectedId); else setDetail(null); setSendNote(''); }, [selectedId, loadDetail]);
  const anyActive = (claims || []).some((c) => !TERMINAL.includes(c.status));
  useEffect(() => {
    if (!accessToken || !anyActive) return undefined;
    const t = setInterval(() => { loadClaims(); if (selectedId) loadDetail(selectedId); }, 4000);
    return () => clearInterval(t);
  }, [accessToken, anyActive, selectedId, loadClaims, loadDetail]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  // One conversation: the agent's status notes (events) + the chat messages, in time order.
  const conversation = detail ? [
    ...detail.events.map((e) => ({ kind: 'event', who: e.actor === 'Claims AI agent' ? 'agent' : (e.status === 'SUBMITTED' ? 'customer' : 'system'), status: e.status, text: e.message, at: e.createdAt })),
    ...detail.messages.map((m) => ({ kind: 'chat', who: m.role === 'customer' ? 'customer' : 'agent', pending: m.role === 'pending', text: m.text, at: m.createdAt })),
  ].sort((a, b) => new Date(a.at) - new Date(b.at)) : [];
  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' }); }, [conversation.length]);

  const submit = async (e) => {
    e.preventDefault();
    setSubmitting(true);
    try {
      const res = await api('/claims/ai', {
        method: 'POST',
        body: JSON.stringify({ claimType: form.claimType, amount: Number(form.amount), description: form.description }),
      });
      setForm({ claimType: 'MEDICAL', amount: '', description: '' });
      await loadClaims();
      setSelectedId(res.claimId);
    } catch (err) { setError(`Submit failed: ${err.message}`); }
    setSubmitting(false);
  };

  // Send always reaches this handler (the button is only disabled while a message is in flight) and reports
  // its outcome next to the input — a failed send used to show only in the banner at the top of the page.
  const send = async () => {
    const text = draft.trim();
    console.info('[claims-agent] Send', { claimId: detail?.claimId, chars: text.length, sending });
    if (!text) { setSendNote('Type your answer first.'); return; }
    if (sending) return;
    setSending(true);
    setSendNote('Sending…');
    setDraft('');
    try {
      await api(`/claims/${detail.claimId}/messages`, { method: 'POST', body: JSON.stringify({ message: text }), signal: AbortSignal.timeout(20000) });
      setSendNote('Sent ✓ — the agent replies here in a few seconds.');
    } catch (err) {
      console.error('[claims-agent] Send failed', err);
      setSendNote(`Not sent: ${err.message}`);
      setDraft(text);
    }
    try { await loadDetail(detail.claimId); } finally { setSending(false); }
  };

  const readAsBase64 = (file) => new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(String(r.result).split(',')[1] || '');
    r.onerror = reject;
    r.readAsDataURL(file);
  });

  // Same document step as Claims (Standard): a real file, or a sample invoice built from the claim.
  const sendDocument = async (useSample) => {
    setUploading(true);
    try {
      let payload;
      if (useSample) {
        const text = `INVOICE #INV-${Math.floor(Math.random() * 90000) + 10000}\nPatient: ${detail.claimId}\nService: ${detail.description}\nAmount due: ${money(detail.amount)}\nDate: ${new Date().toLocaleDateString()}\n(Sample document generated by the SafeGuard demo portal)`;
        payload = { fileName: 'invoice.txt', contentType: 'text/plain', note: upload.note || 'Invoice for my claim', content: btoa(unescape(encodeURIComponent(text))) };
      } else {
        if (!upload.file) throw new Error('Choose a file first');
        if (upload.file.size > 200 * 1024) throw new Error('Demo limit: 200 KB');
        payload = { fileName: upload.file.name, contentType: upload.file.type || 'application/octet-stream', note: upload.note, content: await readAsBase64(upload.file) };
      }
      await api(`/claims/${detail.claimId}/documents`, { method: 'POST', body: JSON.stringify(payload) });
      setUpload({ file: null, note: '' });
      setTimeout(() => loadDetail(detail.claimId), 1500);
    } catch (err) { setError(`Upload failed: ${err.message}`); }
    setUploading(false);
  };

  const deadline = (() => {
    if (!detail || detail.status !== 'AWAITING_PAYOUT') return null;
    const ev = [...detail.events].reverse().find((x) => x.status === 'AWAITING_PAYOUT');
    return ev ? new Date(ev.createdAt).getTime() + (config.claimsPayoutTimeoutMinutes || 5) * 60000 : null;
  })();
  const remaining = deadline ? Math.max(0, deadline - now) : null;

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #d1fae5', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: st(s).bg, color: st(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#064e3b' }}>Claims <span style={{ fontWeight: 400, color: '#6b8f80' }}>· AI Agent</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          A durable AI agent handles your claim: it checks your policy, asks you if something is missing, escalates unusual or
          large claims to a human adjuster, and pays approved ones once Finance signs off. It keeps its place through restarts and waits.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      <form onSubmit={submit} style={card}>
        <h3 style={{ marginTop: 0, color: '#064e3b' }}>New claim for the agent</h3>
        <div style={{ display: 'grid', gridTemplateColumns: '160px 160px 1fr auto', gap: 12, alignItems: 'end' }}>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Type
            <select value={form.claimType} onChange={(e) => setForm({ ...form, claimType: e.target.value })} style={{ ...input, marginTop: 4 }}>
              {['MEDICAL', 'HOSPITAL', 'DENTAL', 'PHARMACY', 'OTHER'].map((t) => <option key={t}>{t}</option>)}
            </select>
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Amount (USD)
            <input type="number" min="1" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. 300" />
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Describe what happened
            <input required value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="Try something vague, e.g. 'doctor visit'" />
          </label>
          <button type="submit" disabled={submitting || !accessToken} className="btn-primary" style={{ padding: '10px 20px', whiteSpace: 'nowrap' }}>
            {submitting ? 'Submitting…' : '🤖 Ask the agent'}
          </button>
        </div>
      </form>

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 360px) 1fr', gap: 20, alignItems: 'start' }}>
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #d1fae5', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#064e3b' }}>Agent-handled claims</strong>
            <button onClick={loadClaims} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#059669', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {claims === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {claims && claims.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No agent claims yet.</div>}
          {(claims || []).map((c) => (
            <div key={c.claimId} onClick={() => setSelectedId(c.claimId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #f0fdf4', cursor: 'pointer', background: selectedId === c.claimId ? '#ecfdf5' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#064e3b', fontWeight: 600 }}>{c.claimId}</span>
                <span style={badge(c.status)}>{st(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>{c.claimType} · <strong>{money(c.amount)}</strong> · {c.description}</div>
            </div>
          ))}
        </div>

        <div style={{ ...card, display: 'flex', flexDirection: 'column', minHeight: 420 }}>
          {!detail && <div style={{ color: '#64748b' }}>Select a claim to see your conversation with the agent.</div>}
          {detail && (
            <>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                <div>
                  <div style={{ fontFamily: 'monospace', color: '#064e3b', fontWeight: 700 }}>{detail.claimId}</div>
                  <div style={{ fontSize: '0.85rem', color: '#64748b' }}>{detail.claimType} · {money(detail.amount)}{detail.policyNumber ? ` · Policy ${detail.policyNumber}` : ''}</div>
                </div>
                <span style={{ ...badge(detail.status), fontSize: '0.85rem', padding: '5px 14px' }}>{st(detail.status).label}</span>
              </div>

              {!TERMINAL.includes(detail.status) && (
                <div style={{ background: '#f8fafc', border: '1px solid #e2e8f0', borderRadius: 10, padding: '0.6rem 0.9rem', fontSize: '0.85rem', color: '#334155', marginBottom: 12 }}>
                  ⏳ {WAITING_ON[detail.status] || 'The agent is working…'}
                  {remaining !== null && (
                    <strong style={{ marginLeft: 8, color: remaining < 60000 ? '#b91c1c' : '#5b21b6' }}>
                      Expires in {Math.floor(remaining / 60000)}:{String(Math.floor((remaining % 60000) / 1000)).padStart(2, '0')}
                    </strong>
                  )}
                  {(detail.status === 'ESCALATED' || detail.status === 'AWAITING_PAYOUT') && (
                    <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#059669' }}>Open ICP ↗</a>
                  )}
                </div>
              )}

              {/* Conversation */}
              <div style={{ flex: 1, overflowY: 'auto', maxHeight: 460, padding: '4px 2px' }}>
                {conversation.map((m, i) => {
                  const mine = m.who === 'customer';
                  return (
                    <div key={i} style={{ display: 'flex', justifyContent: mine ? 'flex-end' : 'flex-start', marginBottom: 10 }}>
                      <div style={{
                        maxWidth: '78%', padding: '0.6rem 0.85rem', borderRadius: 12, fontSize: '0.88rem',
                        background: mine ? '#059669' : (m.kind === 'event' ? '#f8fafc' : '#ecfdf5'),
                        color: mine ? '#fff' : '#1e293b', border: mine ? 'none' : '1px solid #e2e8f0',
                      }}>
                        {!mine && <div style={{ fontSize: '0.7rem', color: '#64748b', marginBottom: 3 }}>
                          {m.who === 'agent' ? '🤖 Claims agent' : 'System'} · {time(m.at)}
                          {m.kind === 'event' && <span style={{ ...badge(m.status), marginLeft: 6, fontSize: '0.65rem', padding: '1px 7px' }}>{st(m.status).label}</span>}
                        </div>}
                        {m.pending ? <em style={{ color: '#64748b' }}>Agent will reply when it's free…</em> : m.text}
                        {mine && <div style={{ fontSize: '0.68rem', opacity: 0.8, marginTop: 3, textAlign: 'right' }}>{time(m.at)}</div>}
                      </div>
                    </div>
                  );
                })}
                <div ref={bottomRef} />
              </div>

              {/* Prominent when the agent asked for a document; otherwise a smaller "attach" box on any open
                  claim, so the customer can always unblock an agent that is waiting for a document silently. */}
              {!TERMINAL.includes(detail.status) && (
                <div style={detail.status === 'NEEDS_DOCUMENTS'
                  ? { border: '2px dashed #fdba74', background: '#fff7ed', borderRadius: 12, padding: '0.9rem 1.1rem', marginTop: 10 }
                  : { border: '1px dashed #cbd5e1', background: '#f8fafc', borderRadius: 12, padding: '0.6rem 0.9rem', marginTop: 10, fontSize: '0.9rem' }}>
                  <strong style={{ color: detail.status === 'NEEDS_DOCUMENTS' ? '#9a3412' : '#475569' }}>
                    {detail.status === 'NEEDS_DOCUMENTS' ? '📎 Upload a supporting document' : '📎 Attach a document (optional)'}
                  </strong>
                  <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10, marginTop: 8 }}>
                    <input type="file" onChange={(e) => setUpload({ ...upload, file: e.target.files[0] || null })} style={{ fontSize: '0.85rem' }} />
                    <input placeholder="Note for the agent (optional)" value={upload.note} onChange={(e) => setUpload({ ...upload, note: e.target.value })} style={input} />
                  </div>
                  <div style={{ display: 'flex', gap: 10, marginTop: 10 }}>
                    <button className="btn-primary" disabled={uploading || !upload.file} onClick={() => sendDocument(false)}>{uploading ? 'Sending…' : 'Upload file'}</button>
                    <button className="btn-secondary" disabled={uploading} onClick={() => sendDocument(true)}>Use a sample invoice</button>
                  </div>
                </div>
              )}
              {detail.documents.length > 0 && (
                <div style={{ marginTop: 10, fontSize: '0.82rem', color: '#334155' }}>
                  <strong>Documents:</strong> {detail.documents.map((d) => `📄 ${d.fileName}${d.note ? ` (${d.note})` : ''}`).join(', ')}
                </div>
              )}

              {!TERMINAL.includes(detail.status) ? (
                <>
                <div style={{ display: 'flex', gap: 8, marginTop: 10 }}>
                  <input value={draft} onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') send(); }}
                    placeholder={detail.status === 'NEEDS_INFO' ? 'Answer the agent…' : 'Message the agent…'} style={input} disabled={sending} />
                  <button className="btn-primary" onClick={send} disabled={sending} style={{ whiteSpace: 'nowrap' }}>
                    {sending ? 'Agent thinking…' : 'Send'}
                  </button>
                </div>
                {sendNote && <div style={{ fontSize: '0.8rem', marginTop: 6, color: sendNote.startsWith('Not sent') ? '#b91c1c' : '#475569' }}>{sendNote}</div>}
                </>
              ) : (
                <div style={{ marginTop: 10, background: st(detail.status).bg, color: st(detail.status).color, borderRadius: 10, padding: '0.6rem 0.9rem', fontWeight: 600, fontSize: '0.88rem' }}>
                  {detail.statusMessage}
                </div>
              )}
            </>
          )}
        </div>
      </div>
    </div>
  );
}

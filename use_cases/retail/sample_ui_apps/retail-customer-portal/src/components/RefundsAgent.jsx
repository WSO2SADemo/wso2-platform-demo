import React, { useCallback, useEffect, useRef, useState } from 'react';
import config from '../config';

// "Refunds (Agent)" — the same durable runtime as Refunds (Standard), but the refund is handled by
// `refundsAgent`, a durable AI agent (ballerina/workflow DurableAgent, LLM via the AI Gateway proxy
// retail-refunds-agent-llmproxy). The agent decides the steps: it may ask how much your expenses were
// (answer in the chat), pays refunds up to the automatic limit itself, and for larger ones asks for a
// document, escalates to a Retail Officer (ICP) and pays only after a Revenue Finance approval in ICP.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];
const STATUS = {
  SUBMITTED: { bg: '#e0f2fe', color: '#075985', label: 'Submitted' },
  ASSESSING: { bg: '#e0f2fe', color: '#075985', label: 'Assessing' },
  NEEDS_INFO: { bg: '#ffedd5', color: '#9a3412', label: 'Needs your answer' },
  NEEDS_DOCUMENTS: { bg: '#ffedd5', color: '#9a3412', label: 'Document needed' },
  ESCALATED: { bg: '#fef3c7', color: '#92400e', label: 'With a reviewer' },
  AWAITING_PAYOUT: { bg: '#ede9fe', color: '#5b21b6', label: 'Awaiting payment' },
  PAID: { bg: '#dcfce7', color: '#166534', label: 'Paid' },
  REJECTED: { bg: '#fee2e2', color: '#991b1b', label: 'Rejected' },
  EXPIRED: { bg: '#f1f5f9', color: '#475569', label: 'Expired' },
};
const st = (s) => STATUS[s] || { bg: '#f1f5f9', color: '#475569', label: s };
const WAITING_ON = {
  SUBMITTED: 'The agent is starting…',
  ASSESSING: 'The agent is checking your return…',
  NEEDS_INFO: 'The agent is waiting for your answer — reply below.',
  NEEDS_DOCUMENTS: 'The agent needs a supporting document (receipts, payment proof or bank statement) — upload it below.',
  ESCALATED: 'The agent sent your refund to a Retail Officer (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — paying now (above the automatic limit, Revenue Finance approves the payment in ICP).',
};
const money = (n) => new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(n);
const REFUND_TYPES = {
  MISSED_DEDUCTION: 'Missed deduction',
  OVERPAYMENT: 'Paid too much',
  DUPLICATE_PAYMENT: 'Payment taken twice',
  OTHER: 'Other reason',
};
const EMPTY_FORM = { returnId: '', refundType: 'MISSED_DEDUCTION', amount: '', reason: '' };
const time = (iso) => (iso ? new Date(iso).toLocaleTimeString() : '');

export default function RefundsAgent({ accessToken, returns }) {
  const [refunds, setRefunds] = useState(null);
  const [selectedId, setSelectedId] = useState(null);
  const [detail, setDetail] = useState(null);
  const [error, setError] = useState(null);
  const [form, setForm] = useState(EMPTY_FORM);
  const [submitting, setSubmitting] = useState(false);
  const [draft, setDraft] = useState('');
  const [sending, setSending] = useState(false);
  const [sendNote, setSendNote] = useState('');
  const [upload, setUpload] = useState({ file: null, note: '' });
  const [uploading, setUploading] = useState(false);
  const [now, setNow] = useState(Date.now());
  const bottomRef = useRef(null);

  const api = useCallback(async (path, options = {}) => {
    const res = await fetch(`${config.refundsApiBase}${path}`, {
      ...options,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${accessToken}`, ...config.userTokenHeaders(accessToken), ...(options.headers || {}) },
    });
    const body = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(body.message || `HTTP ${res.status}`);
    return body;
  }, [accessToken]);

  const loadRefunds = useCallback(async () => {
    try { setRefunds((await api('/refunds')).filter((c) => c.flow === 'AI')); setError(null); } catch (e) { setError(`Could not load refunds: ${e.message}`); }
  }, [api]);
  const loadDetail = useCallback(async (id) => {
    try { setDetail(await api(`/refunds/${id}`)); } catch (e) { setError(`Could not load refund: ${e.message}`); }
  }, [api]);

  useEffect(() => { if (accessToken) loadRefunds(); }, [accessToken, loadRefunds]);
  useEffect(() => { if (selectedId) loadDetail(selectedId); else setDetail(null); setSendNote(''); }, [selectedId, loadDetail]);
  const anyActive = (refunds || []).some((c) => !TERMINAL.includes(c.status));
  useEffect(() => {
    if (!accessToken || !anyActive) return undefined;
    const t = setInterval(() => { loadRefunds(); if (selectedId) loadDetail(selectedId); }, 4000);
    return () => clearInterval(t);
  }, [accessToken, anyActive, selectedId, loadRefunds, loadDetail]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  // One conversation: the agent's status notes (events) + the chat messages, in time order.
  const conversation = detail ? [
    ...detail.events.map((e) => ({ kind: 'event', who: e.actor === 'Refunds AI agent' ? 'agent' : (e.status === 'SUBMITTED' ? 'customer' : 'system'), status: e.status, text: e.message, at: e.createdAt })),
    ...detail.messages.map((m) => ({ kind: 'chat', who: m.role === 'customer' ? 'customer' : 'agent', pending: m.role === 'pending', text: m.text, at: m.createdAt })),
  ].sort((a, b) => new Date(a.at) - new Date(b.at)) : [];
  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' }); }, [conversation.length]);

  const submit = async (e) => {
    e.preventDefault();
    setSubmitting(true);
    try {
      const res = await api('/refunds/ai', {
        method: 'POST',
        body: JSON.stringify({ returnId: form.returnId, refundType: form.refundType, amount: Number(form.amount), reason: form.reason }),
      });
      setForm(EMPTY_FORM);
      await loadRefunds();
      setSelectedId(res.refundId);
    } catch (err) { setError(`Submit failed: ${err.message}`); }
    setSubmitting(false);
  };

  // Send always reaches this handler (the button is only disabled while a message is in flight) and reports
  // its outcome next to the input — a failed send used to show only in the banner at the top of the page.
  const send = async () => {
    const text = draft.trim();
    console.info('[refunds-agent] Send', { refundId: detail?.refundId, chars: text.length, sending });
    if (!text) { setSendNote('Type your answer first.'); return; }
    if (sending) return;
    setSending(true);
    setSendNote('Sending…');
    setDraft('');
    try {
      await api(`/refunds/${detail.refundId}/messages`, { method: 'POST', body: JSON.stringify({ message: text }), signal: AbortSignal.timeout(20000) });
      setSendNote('Sent ✓ — the agent replies here in a few seconds.');
    } catch (err) {
      console.error('[refunds-agent] Send failed', err);
      setSendNote(`Not sent: ${err.message}`);
      setDraft(text);
    }
    try { await loadDetail(detail.refundId); } finally { setSending(false); }
  };

  const readAsBase64 = (file) => new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(String(r.result).split(',')[1] || '');
    r.onerror = reject;
    r.readAsDataURL(file);
  });

  // Same document step as Refunds (Standard): a real file, or a sample document built from the refund.
  const sendDocument = async (useSample) => {
    setUploading(true);
    try {
      let payload;
      if (useSample) {
        // Receipts: the expenses the retailpayer named in the reason or the chat (e.g. "€8,000 of home-office costs") —
        // a receipt shows the expenses, not the refund; the workflow's amount check accepts either.
        const said = [detail.reason, ...detail.messages.filter((m) => m.role === 'customer').map((m) => m.text)]
          .flatMap((t) => (t.match(/€\s?[0-9][0-9.,]*|[0-9][0-9.,]*\s?(€|EUR)/g) || []))
          .map((m) => Number(m.replace(/[^0-9.,]/g, '').replace(/,(?=\d{3}\b)/g, '').replace(',', '.')))
          .filter((v) => v && v !== Number(detail.amount)).pop();
        const body = detail.refundType === 'MISSED_DEDUCTION'
          ? `RECEIPTS AND INVOICES\nReturn ${detail.returnId}, collected ${new Date().toLocaleDateString()}\nTotal of the eligible expenses: ${money(said || detail.amount)}`
          : detail.refundType === 'DUPLICATE_PAYMENT'
            ? `BANK STATEMENT EXTRACT\nDebit CIVICA RETAIL AGENCY ${detail.returnId}: ${money(detail.amount)}\nDebit CIVICA RETAIL AGENCY ${detail.returnId}: ${money(detail.amount)}`
            : detail.refundType === 'OVERPAYMENT'
              ? `PAYMENT CONFIRMATION\nReturn ${detail.returnId}\nTransfer to Nordvik Studio, paid in excess of the assessment: ${money(detail.amount)}`
              : `SUPPORTING LETTER\nReturn ${detail.returnId}\nAmount in question: ${money(detail.amount)}`;
        const text = `${body}\n(Sample document generated by the Nordvik Studio demo portal)`;
        payload = { fileName: detail.refundType === 'MISSED_DEDUCTION' ? 'receipts.txt' : 'supporting-document.txt', contentType: 'text/plain', note: upload.note || 'Supporting document for my refund', content: btoa(unescape(encodeURIComponent(text))) };
      } else {
        if (!upload.file) throw new Error('Choose a file first');
        if (upload.file.size > 200 * 1024) throw new Error('Demo limit: 200 KB');
        payload = { fileName: upload.file.name, contentType: upload.file.type || 'application/octet-stream', note: upload.note, content: await readAsBase64(upload.file) };
      }
      await api(`/refunds/${detail.refundId}/documents`, { method: 'POST', body: JSON.stringify(payload) });
      setUpload({ file: null, note: '' });
      setTimeout(() => loadDetail(detail.refundId), 1500);
    } catch (err) { setError(`Upload failed: ${err.message}`); }
    setUploading(false);
  };

  const deadline = (() => {
    if (!detail || detail.status !== 'AWAITING_PAYOUT') return null;
    const ev = [...detail.events].reverse().find((x) => x.status === 'AWAITING_PAYOUT');
    return ev ? new Date(ev.createdAt).getTime() + (config.refundsPayoutTimeoutMinutes || 5) * 60000 : null;
  })();
  const remaining = deadline ? Math.max(0, deadline - now) : null;

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #e0f2fe', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: st(s).bg, color: st(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#1e3a5f' }}>Refunds <span style={{ fontWeight: 400, color: '#64809b' }}>· AI Agent</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          A durable AI agent handles your refund: it checks the return, asks how much your expenses were if that is missing, pays refunds up to
          {' '}{money(config.refundsAutoApproveLimit || 500)} straight away, and for larger ones asks for the receipts, escalates to a Retail Officer
          and pays once Revenue Finance signs off. It keeps its place through restarts and waits.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      <form onSubmit={submit} style={card}>
        <h3 style={{ marginTop: 0, color: '#1e3a5f' }}>New refund for the agent</h3>
        <div style={{ display: 'grid', gridTemplateColumns: '220px 200px 130px 1fr auto', gap: 12, alignItems: 'end' }}>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Return
            <select required value={form.returnId} onChange={(e) => setForm({ ...form, returnId: e.target.value })} style={{ ...input, marginTop: 4 }}>
              <option value="">{returns ? 'Choose a return…' : 'Loading returns…'}</option>
              {(returns || []).map((b) => (
                <option key={b.returnId} value={b.returnId}>
                  {b.returnId} · {b.retailYear} · paid {money(b.retailPaidEur)} · {b.status.toLowerCase()}
                </option>
              ))}
            </select>
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Reason
            <select value={form.refundType} onChange={(e) => setForm({ ...form, refundType: e.target.value })} style={{ ...input, marginTop: 4 }}>
              {Object.entries(REFUND_TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Amount (EUR)
            <input type="number" min="0.01" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. 52.30" />
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Describe what happened
            <input required value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="Try it without the expenses, e.g. 'I forgot my home-office deduction'" />
          </label>
          <button type="submit" disabled={submitting || !accessToken} className="btn-primary" style={{ padding: '10px 20px', whiteSpace: 'nowrap' }}>
            {submitting ? 'Submitting…' : '🤖 Ask the agent'}
          </button>
        </div>
      </form>

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 360px) 1fr', gap: 20, alignItems: 'start' }}>
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #e0f2fe', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#1e3a5f' }}>Agent-handled refunds</strong>
            <button onClick={loadRefunds} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#0369a1', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {refunds === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {refunds && refunds.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No agent refunds yet.</div>}
          {(refunds || []).map((c) => (
            <div key={c.refundId} onClick={() => setSelectedId(c.refundId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #f0f9ff', cursor: 'pointer', background: selectedId === c.refundId ? '#f0f9ff' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#1e3a5f', fontWeight: 600 }}>{c.refundId}</span>
                <span style={badge(c.status)}>{st(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>{c.returnId} · <strong>{money(c.amount)}</strong> · {REFUND_TYPES[c.refundType] || c.refundType}</div>
            </div>
          ))}
        </div>

        <div style={{ ...card, display: 'flex', flexDirection: 'column', minHeight: 420 }}>
          {!detail && <div style={{ color: '#64748b' }}>Select a refund to see your conversation with the agent.</div>}
          {detail && (
            <>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                <div>
                  <div style={{ fontFamily: 'monospace', color: '#1e3a5f', fontWeight: 700 }}>{detail.refundId}</div>
                  <div style={{ fontSize: '0.85rem', color: '#64748b' }}>Return {detail.returnId} · {money(detail.amount)} · {REFUND_TYPES[detail.refundType] || detail.refundType}</div>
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
                    <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#0369a1' }}>Open ICP ↗</a>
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
                        background: mine ? '#0369a1' : (m.kind === 'event' ? '#f8fafc' : '#f0f9ff'),
                        color: mine ? '#fff' : '#1e293b', border: mine ? 'none' : '1px solid #e2e8f0',
                      }}>
                        {!mine && <div style={{ fontSize: '0.7rem', color: '#64748b', marginBottom: 3 }}>
                          {m.who === 'agent' ? '🤖 Refunds agent' : 'System'} · {time(m.at)}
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
                  refund, so the customer can always unblock an agent that is waiting for a document silently. */}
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
                    <button className="btn-secondary" disabled={uploading} onClick={() => sendDocument(true)}>Use a sample document</button>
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

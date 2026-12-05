import React, { useCallback, useEffect, useRef, useState } from 'react';
import config from '../config';
import { ReturnForm, REFUND_TYPES, SAMPLE_DOCS, itemName } from './RefundsWorkflow';

// "Returns (Agent)" — the same durable runtime as Returns (Standard), but the return refund is handled by
// `refundsAgent`, a durable AI agent (ballerina/workflow DurableAgent, LLM via the AI Gateway proxy
// retail-refunds-agent-llmproxy). The agent decides the steps: it may ask what exactly is wrong
// (answer in the chat), pays refunds up to the automatic limit itself, and for larger ones asks for a
// photo or the packing slip, escalates to a Returns Agent (ICP) and pays only after a Store Finance approval in ICP.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];
const STATUS = {
  SUBMITTED: { bg: '#f1e6e8', color: '#075985', label: 'Submitted' },
  ASSESSING: { bg: '#f1e6e8', color: '#075985', label: 'Assessing' },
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
  ASSESSING: 'The agent is checking your receipt…',
  NEEDS_INFO: 'The agent is waiting for your answer — reply below.',
  NEEDS_DOCUMENTS: 'The agent needs a photo or the packing slip — upload it below.',
  ESCALATED: 'The agent sent your return to a Returns Agent (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — paying now (above the automatic limit, Store Finance approves the payment in ICP).',
};
const money = (n) => new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(n);
const EMPTY_FORM = { orderId: '', sku: '', refundType: 'DAMAGED', amount: '', reason: '' };
const time = (iso) => (iso ? new Date(iso).toLocaleTimeString() : '');

export default function RefundsAgent({ accessToken, orders }) {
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
        body: JSON.stringify({ orderId: form.orderId.trim(), sku: form.sku.trim(), refundType: form.refundType, amount: Number(form.amount), reason: form.reason }),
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

  // Same document step as Returns (Standard): a real file, or a sample document built from the refund.
  const sendDocument = async (useSample) => {
    setUploading(true);
    try {
      let payload;
      if (useSample) {
        const sample = SAMPLE_DOCS[detail.refundType] || SAMPLE_DOCS.CHANGED_MIND;
        const text = `${sample.body({ ...detail, itemName: itemName(orders, detail.orderId, detail.sku) })}\n(Sample document generated by the Nordvik Studio demo portal)`;
        payload = { fileName: sample.file, contentType: 'text/plain', note: upload.note || sample.note, content: btoa(unescape(encodeURIComponent(text))) };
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

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #f1e6e8', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: st(s).bg, color: st(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#1c1c1c' }}>Returns <span style={{ fontWeight: 400, color: '#737373' }}>· AI Agent</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          A durable AI agent handles your return: it checks the receipt, asks what exactly is wrong if you don't say, pays refunds up to
          {' '}{money(config.refundsAutoApproveLimit || 100)} straight away, and for larger ones asks for a photo or the packing slip, escalates to a
          Returns Agent and pays once Store Finance signs off. It keeps its place through restarts and waits.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      <ReturnForm orders={orders} form={form} setForm={setForm} onSubmit={submit} submitting={submitting} disabled={!accessToken}
        title="New return for the agent" buttonLabel="🤖 Ask the agent" placeholder="Try it short, e.g. 'damaged' — the agent asks what is wrong" />

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 360px) 1fr', gap: 20, alignItems: 'start' }}>
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #f1e6e8', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#1c1c1c' }}>Agent-handled refunds</strong>
            <button onClick={loadRefunds} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#b81d31', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {refunds === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {refunds && refunds.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No agent refunds yet.</div>}
          {(refunds || []).map((c) => (
            <div key={c.refundId} onClick={() => setSelectedId(c.refundId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #faf7f5', cursor: 'pointer', background: selectedId === c.refundId ? '#faf7f5' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#1c1c1c', fontWeight: 600 }}>{c.refundId}</span>
                <span style={badge(c.status)}>{st(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>{c.orderId} · {itemName(orders, c.orderId, c.sku)} · <strong>{money(c.amount)}</strong> · {REFUND_TYPES[c.refundType] || c.refundType}</div>
            </div>
          ))}
        </div>

        <div style={{ ...card, display: 'flex', flexDirection: 'column', minHeight: 420 }}>
          {!detail && <div style={{ color: '#64748b' }}>Select a refund to see your conversation with the agent.</div>}
          {detail && (
            <>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                <div>
                  <div style={{ fontFamily: 'monospace', color: '#1c1c1c', fontWeight: 700 }}>{detail.refundId}</div>
                  <div style={{ fontSize: '0.85rem', color: '#64748b' }}>Order {detail.orderId} · {itemName(orders, detail.orderId, detail.sku)} · {money(detail.amount)} · {REFUND_TYPES[detail.refundType] || detail.refundType}</div>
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
                    <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#b81d31' }}>Open ICP ↗</a>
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
                        background: mine ? '#b81d31' : (m.kind === 'event' ? '#f8fafc' : '#faf7f5'),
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
                    {detail.status === 'NEEDS_DOCUMENTS' ? '📎 Upload the photo or packing slip' : '📎 Attach a document (optional)'}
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

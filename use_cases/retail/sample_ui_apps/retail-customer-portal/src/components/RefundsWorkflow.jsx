import React, { useCallback, useEffect, useState } from 'react';
import config from '../config';

// "Returns (Standard)" — durable return refunds on retail_refund_workflow (WSO2 Integrator 5.1
// ballerina/workflow on Temporal), via PlatformRetailRefundAPI on the Platform Gateway.
// The Returns Agent / Store Finance decisions happen in the ICP task inbox; this page only
// submits, uploads requested documents, and shows where the durable workflow currently is.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];

// "Use a sample document" — matches the document the Returns Agent asks for per return reason (text stand-ins, so the
// AI agent and the reviewer can read them): a photo of the damage / of the item, or the packing slip.
const eur = (n) => new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(n);
export const SAMPLE_DOCS = {
  DAMAGED: { file: 'damage-photo.txt', note: 'Photo of the damage', body: (d) => `Photo (demo stand-in) of ${d.itemName || d.sku} from order ${d.orderId}: ${d.reason}. The damage is clearly visible in the close-up.` },
  WRONG_ITEM: { file: 'packing-slip.txt', note: 'Packing slip', body: (d) => `Nordvik Studio packing slip\nOrder ${d.orderId}\n1 x ${d.itemName || d.sku} (${d.sku})  ${eur(d.amount)}\nPacked at the Nordvik online warehouse.` },
  NOT_AS_DESCRIBED: { file: 'item-photo.txt', note: 'Photo of the item', body: (d) => `Photo (demo stand-in) of ${d.itemName || d.sku} from order ${d.orderId} next to the product picture: ${d.reason}.` },
  CHANGED_MIND: { file: 'customer-note.txt', note: 'Note', body: (d) => `Customer note on order ${d.orderId}: ${d.reason}. The item is unworn with its labels attached.` },
};

const STATUS_STYLE = {
  SUBMITTED: { bg: '#f1e6e8', color: '#075985', label: 'Submitted' },
  RECEIPT_VALIDATED: { bg: '#f1e6e8', color: '#075985', label: 'Receipt validated' },
  PENDING_REVIEW: { bg: '#fef3c7', color: '#92400e', label: 'Returns Agent review' },
  NEEDS_DOCUMENTS: { bg: '#ffedd5', color: '#9a3412', label: 'Documents needed' },
  DOCUMENTS_SUBMITTED: { bg: '#fef3c7', color: '#92400e', label: 'Documents submitted' },
  PENDING_DOCUMENT_REVIEW: { bg: '#fef3c7', color: '#92400e', label: 'Document review' },
  AWAITING_PAYOUT: { bg: '#ede9fe', color: '#5b21b6', label: 'Awaiting payout' },
  PAID: { bg: '#dcfce7', color: '#166534', label: 'Paid' },
  REJECTED: { bg: '#fee2e2', color: '#991b1b', label: 'Rejected' },
  EXPIRED: { bg: '#f1f5f9', color: '#475569', label: 'Expired' },
};
const style = (s) => STATUS_STYLE[s] || { bg: '#f1f5f9', color: '#475569', label: s };

// The steps shown in the tracker, and which statuses mean a step is reached.
const STEPS = [
  { key: 'submit', label: 'Submitted', reached: () => true },
  { key: 'receipt', label: 'Receipt check', reached: (ev) => ev.has('RECEIPT_VALIDATED') },
  { key: 'review', label: 'Returns Agent review', reached: (ev) => ev.has('PENDING_REVIEW') || ev.has('AWAITING_PAYOUT') },
  { key: 'docs', label: 'Documents', reached: (ev) => ev.has('NEEDS_DOCUMENTS'), optional: true },
  { key: 'payout', label: 'Payment release', reached: (ev) => ev.has('AWAITING_PAYOUT') },
  { key: 'done', label: 'Outcome', reached: (ev) => TERMINAL.some((t) => ev.has(t)) },
];

const NEXT_ACTOR = {
  SUBMITTED: 'The workflow is checking your receipt…',
  RECEIPT_VALIDATED: 'The workflow is assessing your refund…',
  PENDING_REVIEW: 'Waiting for a Returns Agent (ICP task inbox).',
  NEEDS_DOCUMENTS: 'Waiting for you — the Returns Agent asked for a photo or the packing slip.',
  DOCUMENTS_SUBMITTED: 'Your document is on its way to the reviewer…',
  PENDING_DOCUMENT_REVIEW: 'Waiting for the Returns Agent to check your document (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — waiting for Store Finance to release the payment (ICP task inbox).',
};

const money = (n) => new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(n);
export const REFUND_TYPES = {
  DAMAGED: 'Damaged',
  WRONG_ITEM: 'Wrong item',
  NOT_AS_DESCRIBED: 'Not as described',
  CHANGED_MIND: 'Changed my mind',
};
const EMPTY_FORM = { orderId: '', sku: '', refundType: 'DAMAGED', amount: '', reason: '' };
// Item name for a sku on one of the customer's orders (falls back to the sku).
export const itemName = (orders, orderId, sku) =>
  (orders || []).find((o) => o.orderId === orderId)?.items.find((i) => i.sku === sku)?.name || sku;
const when = (iso) => (iso ? new Date(iso).toLocaleString() : '');

export default function RefundsWorkflow({ accessToken, orders }) {
  const [refunds, setRefunds] = useState(null);
  const [selectedId, setSelectedId] = useState(null);
  const [detail, setDetail] = useState(null);
  const [error, setError] = useState(null);
  const [form, setForm] = useState(EMPTY_FORM);
  const [submitting, setSubmitting] = useState(false);
  const [upload, setUpload] = useState({ file: null, note: '' });
  const [uploading, setUploading] = useState(false);
  const [now, setNow] = useState(Date.now());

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
    try {
      const list = await api('/refunds');
      setRefunds(list.filter((c) => c.flow !== 'AI'));
      setError(null);
    } catch (e) { setError(`Could not load refunds: ${e.message}`); }
  }, [api]);

  const loadDetail = useCallback(async (id) => {
    try { setDetail(await api(`/refunds/${id}`)); } catch (e) { setError(`Could not load refund: ${e.message}`); }
  }, [api]);

  useEffect(() => { if (accessToken) loadRefunds(); }, [accessToken, loadRefunds]);
  useEffect(() => { if (selectedId) loadDetail(selectedId); else setDetail(null); }, [selectedId, loadDetail]);

  // Poll while anything is still in flight — the workflow moves on its own (and from ICP).
  const anyActive = (refunds || []).some((c) => !TERMINAL.includes(c.status));
  useEffect(() => {
    if (!accessToken || !anyActive) return undefined;
    const t = setInterval(() => { loadRefunds(); if (selectedId) loadDetail(selectedId); }, 4000);
    return () => clearInterval(t);
  }, [accessToken, anyActive, selectedId, loadRefunds, loadDetail]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  const submit = async (e) => {
    e.preventDefault();
    setSubmitting(true);
    try {
      const res = await api('/refunds/standard', {
        method: 'POST',
        body: JSON.stringify({ orderId: form.orderId.trim(), sku: form.sku.trim(), refundType: form.refundType, amount: Number(form.amount), reason: form.reason }),
      });
      setForm(EMPTY_FORM);
      await loadRefunds();
      setSelectedId(res.refundId);
    } catch (err) { setError(`Submit failed: ${err.message}`); }
    setSubmitting(false);
  };

  const readAsBase64 = (file) => new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(String(r.result).split(',')[1] || '');
    r.onerror = reject;
    r.readAsDataURL(file);
  });

  const sendDocuments = async (useSample) => {
    setUploading(true);
    try {
      let payload;
      if (useSample) {
        const sample = SAMPLE_DOCS[detail.refundType] || SAMPLE_DOCS.CHANGED_MIND;
        const text = `Nordvik Studio demo document\nRefund: ${detail.refundId}\n${sample.body({ ...detail, itemName: itemName(orders, detail.orderId, detail.sku) })}\nThis is a dummy document for the durable workflow demo.`;
        payload = { fileName: sample.file, contentType: 'text/plain', note: upload.note || sample.note, content: btoa(unescape(encodeURIComponent(text))) };
      } else {
        if (!upload.file) throw new Error('Choose a file first');
        if (upload.file.size > 200 * 1024) throw new Error('Demo limit: 200 KB');
        payload = { fileName: upload.file.name, contentType: upload.file.type || 'application/octet-stream', note: upload.note, content: await readAsBase64(upload.file) };
      }
      await api(`/refunds/${detail.refundId}/documents`, { method: 'POST', body: JSON.stringify(payload) });
      setUpload({ file: null, note: '' });
      setTimeout(() => { loadDetail(detail.refundId); loadRefunds(); }, 1200);
    } catch (err) { setError(`Upload failed: ${err.message}`); }
    setUploading(false);
  };

  // Countdown for the payment release window (the workflow expires the refund when it runs out).
  const payoutDeadline = (() => {
    if (!detail || detail.status !== 'AWAITING_PAYOUT') return null;
    const ev = [...detail.events].reverse().find((x) => x.status === 'AWAITING_PAYOUT');
    if (!ev) return null;
    return new Date(ev.createdAt).getTime() + (config.refundsPayoutTimeoutMinutes || 5) * 60000;
  })();
  const remaining = payoutDeadline ? Math.max(0, payoutDeadline - now) : null;

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #f1e6e8', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: style(s).bg, color: style(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#1c1c1c' }}>Returns <span style={{ fontWeight: 400, color: '#737373' }}>· Standard</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          Each refund runs as a durable workflow — it survives restarts and waits for people for as long as it takes.
          Your order number is the receipt. Refunds up to {money(config.refundsAutoApproveLimit || 100)} are paid back automatically;
          larger ones go to a Returns Agent (who may ask for a photo or the packing slip), and Store Finance releases the payment
          within {config.refundsPayoutTimeoutMinutes || 5} minutes, or the refund expires.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      {/* New return refund */}
      <ReturnForm orders={orders} form={form} setForm={setForm} onSubmit={submit} submitting={submitting} disabled={!accessToken}
        title="Return an item" buttonLabel="Request refund" />

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 380px) 1fr', gap: 20, alignItems: 'start' }}>
        {/* My refunds */}
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #f1e6e8', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#1c1c1c' }}>My return refunds</strong>
            <button onClick={loadRefunds} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#b81d31', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {refunds === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {refunds && refunds.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No returns yet — start one above.</div>}
          {(refunds || []).map((c) => (
            <div key={c.refundId} onClick={() => setSelectedId(c.refundId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #faf7f5', cursor: 'pointer',
              background: selectedId === c.refundId ? '#faf7f5' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#1c1c1c', fontWeight: 600 }}>{c.refundId}</span>
                <span style={badge(c.status)}>{style(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>
                {c.orderId} · {itemName(orders, c.orderId, c.sku)} · <strong>{money(c.amount)}</strong> · {REFUND_TYPES[c.refundType] || c.refundType}
              </div>
            </div>
          ))}
        </div>

        {/* Refund detail */}
        <div style={card}>
          {!detail && <div style={{ color: '#64748b' }}>Select a return to follow its workflow.</div>}
          {detail && (() => {
            const seen = new Set(detail.events.map((e) => e.status));
            const terminal = TERMINAL.includes(detail.status);
            return (
              <>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <div>
                    <div style={{ fontFamily: 'monospace', color: '#1c1c1c', fontWeight: 700 }}>{detail.refundId}</div>
                    <div style={{ fontSize: '0.85rem', color: '#64748b' }}>
                      Order {detail.orderId} · {itemName(orders, detail.orderId, detail.sku)} · {money(detail.amount)} · {REFUND_TYPES[detail.refundType] || detail.refundType} · {detail.reason}
                    </div>
                  </div>
                  <span style={{ ...badge(detail.status), fontSize: '0.85rem', padding: '5px 14px' }}>{style(detail.status).label}</span>
                </div>

                {/* Step tracker */}
                <div style={{ display: 'flex', margin: '20px 0', gap: 4 }}>
                  {STEPS.filter((s) => !s.optional || seen.has('NEEDS_DOCUMENTS')).map((s) => {
                    const done = s.reached(seen);
                    const bad = s.key === 'done' && (detail.status === 'REJECTED' || detail.status === 'EXPIRED');
                    return (
                      <div key={s.key} style={{ flex: 1, textAlign: 'center' }}>
                        <div style={{ height: 6, borderRadius: 3, background: done ? (bad ? '#f87171' : '#d6243a') : '#e2e8f0' }} />
                        <div style={{ fontSize: '0.72rem', marginTop: 6, color: done ? '#1c1c1c' : '#94a3b8', fontWeight: done ? 700 : 500 }}>{s.label}</div>
                      </div>
                    );
                  })}
                </div>

                {/* Who acts next */}
                {!terminal && (
                  <div style={{ background: '#f8fafc', border: '1px solid #e2e8f0', borderRadius: 10, padding: '0.75rem 1rem', fontSize: '0.88rem', color: '#334155', marginBottom: 16 }}>
                    ⏳ {NEXT_ACTOR[detail.status] || 'In progress…'}
                    {remaining !== null && (
                      <strong style={{ marginLeft: 8, color: remaining < 60000 ? '#b91c1c' : '#5b21b6' }}>
                        Expires in {Math.floor(remaining / 60000)}:{String(Math.floor((remaining % 60000) / 1000)).padStart(2, '0')}
                      </strong>
                    )}
                    {detail.status !== 'NEEDS_DOCUMENTS' && (
                      <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#b81d31' }}>Open ICP task inbox ↗</a>
                    )}
                  </div>
                )}
                {terminal && (
                  <div style={{ background: style(detail.status).bg, color: style(detail.status).color, borderRadius: 10, padding: '0.75rem 1rem', fontSize: '0.9rem', marginBottom: 16, fontWeight: 600 }}>
                    {detail.statusMessage}
                  </div>
                )}

                {/* Documents requested */}
                {detail.status === 'NEEDS_DOCUMENTS' && (
                  <div style={{ border: '2px dashed #fdba74', background: '#fff7ed', borderRadius: 12, padding: '1rem 1.25rem', marginBottom: 16 }}>
                    <strong style={{ color: '#9a3412' }}>The Returns Agent needs a document</strong>
                    <div style={{ fontSize: '0.88rem', color: '#7c2d12', margin: '6px 0 12px' }}>{detail.statusMessage}</div>
                    <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10 }}>
                      <input type="file" onChange={(e) => setUpload({ ...upload, file: e.target.files[0] || null })} style={{ fontSize: '0.85rem' }} />
                      <input placeholder="Note for the Returns Agent (optional)" value={upload.note} onChange={(e) => setUpload({ ...upload, note: e.target.value })} style={input} />
                    </div>
                    <div style={{ display: 'flex', gap: 10, marginTop: 12 }}>
                      <button className="btn-primary" disabled={uploading || !upload.file} onClick={() => sendDocuments(false)}>
                        {uploading ? 'Sending…' : 'Upload file'}
                      </button>
                      <button className="btn-secondary" disabled={uploading} onClick={() => sendDocuments(true)}>
                        Use a sample document
                      </button>
                    </div>
                  </div>
                )}

                {detail.documents.length > 0 && (
                  <div style={{ marginBottom: 16, fontSize: '0.85rem', color: '#334155' }}>
                    <strong>Documents:</strong>{' '}
                    {detail.documents.map((d) => `📄 ${d.fileName}${d.note ? ` (${d.note})` : ''}`).join(', ')}
                  </div>
                )}

                {/* Timeline */}
                <div style={{ borderLeft: '2px solid #f1e6e8', marginLeft: 6, paddingLeft: 18 }}>
                  {detail.events.map((ev, i) => (
                    <div key={i} style={{ position: 'relative', paddingBottom: 14 }}>
                      <span style={{ position: 'absolute', left: -25, top: 3, width: 10, height: 10, borderRadius: '50%', background: style(ev.status).color }} />
                      <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                        <span style={badge(ev.status)}>{style(ev.status).label}</span>
                        <span style={{ fontSize: '0.75rem', color: '#94a3b8' }}>{when(ev.createdAt)} · {ev.actor}</span>
                      </div>
                      <div style={{ fontSize: '0.85rem', color: '#475569', marginTop: 3 }}>{ev.message}</div>
                    </div>
                  ))}
                </div>
              </>
            );
          })()}
        </div>
      </div>
    </div>
  );
}

// The return form, shared with "Returns (Agent)": order number (the receipt; your orders are suggested, any number can be
// typed — a stranger's order is rejected by the workflow), the item on it, the reason, the amount (default: price paid).
export function ReturnForm({ orders, form, setForm, onSubmit, submitting, disabled, title, buttonLabel, placeholder }) {
  const card = { background: '#fff', borderRadius: 14, border: '1px solid #f1e6e8', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const order = (orders || []).find((o) => o.orderId === form.orderId.trim());
  const pickItem = (sku) => {
    const it = order?.items.find((i) => i.sku === sku);
    setForm({ ...form, sku, amount: it ? String(it.priceEur) : form.amount });
  };
  return (
    <form onSubmit={onSubmit} style={card}>
      <h3 style={{ marginTop: 0, color: '#1c1c1c' }}>{title}</h3>
      <div style={{ display: 'grid', gridTemplateColumns: '150px 230px 170px 110px 1fr auto', gap: 12, alignItems: 'end' }}>
        <label style={{ fontSize: '0.8rem', color: '#475569' }}>Order number
          <input required list="nvk-orders" value={form.orderId} placeholder="NV-1042"
            onChange={(e) => setForm({ ...form, orderId: e.target.value, sku: '', amount: '' })} style={{ ...input, marginTop: 4 }} />
          <datalist id="nvk-orders">
            {(orders || []).map((o) => <option key={o.orderId} value={o.orderId}>{o.orderDate} · {o.channel === 'ONLINE' ? 'online' : o.store}</option>)}
          </datalist>
        </label>
        <label style={{ fontSize: '0.8rem', color: '#475569' }}>Item
          {order ? (
            <select required value={form.sku} onChange={(e) => pickItem(e.target.value)} style={{ ...input, marginTop: 4 }}>
              <option value="">Choose an item…</option>
              {order.items.map((i) => (
                <option key={i.sku} value={i.sku}>
                  {i.name} ({i.colour}, {i.size}) · {new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(i.priceEur)}{i.returnStatus !== 'NONE' ? ` · ${i.returnStatus.toLowerCase().replaceAll('_', ' ')}` : ''}
                </option>
              ))}
            </select>
          ) : (
            <input required value={form.sku} placeholder="Article number, e.g. SH-BOO-BLK" onChange={(e) => setForm({ ...form, sku: e.target.value })} style={{ ...input, marginTop: 4 }} />
          )}
        </label>
        <label style={{ fontSize: '0.8rem', color: '#475569' }}>Reason
          <select value={form.refundType} onChange={(e) => setForm({ ...form, refundType: e.target.value })} style={{ ...input, marginTop: 4 }}>
            {Object.entries(REFUND_TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label style={{ fontSize: '0.8rem', color: '#475569' }}>Amount (EUR)
          <input type="number" min="0.01" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="price paid" />
        </label>
        <label style={{ fontSize: '0.8rem', color: '#475569' }}>What happened
          <input required value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder={placeholder || 'e.g. The wool coat arrived with a torn seam'} />
        </label>
        <button type="submit" disabled={submitting || disabled} className="btn-primary" style={{ padding: '10px 20px', whiteSpace: 'nowrap' }}>
          {submitting ? 'Submitting…' : buttonLabel}
        </button>
      </div>
    </form>
  );
}

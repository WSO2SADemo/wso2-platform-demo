import React, { useCallback, useEffect, useState } from 'react';
import config from '../config';

// "Refunds (Standard)" — durable bill refunds on energy_refund_workflow (WSO2 Integrator 5.1
// ballerina/workflow on Temporal), via PlatformEnergyRefundAPI on the Platform Gateway.
// The Billing Reviewer / Billing Finance decisions happen in the ICP task inbox; this page only
// submits, uploads requested documents, and shows where the durable workflow currently is.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];

// "Use a sample document" — matches the document the reviewer asks for per refund type.
const SAMPLE_DOCS = {
  ESTIMATED_READING: { file: 'meter-photo-note.txt', note: 'Meter reading photo', body: (d) => `Meter photo taken today. Display shows: ${d.reason.match(/\d{3,}/)?.[0] || '10900'} kWh.` },
  DOUBLE_CHARGE: { file: 'bank-statement.txt', note: 'Bank statement', body: (d) => `Bank statement: two direct debits "SOLARA ENERGIA ${d.billId}" of ${new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(d.amount)} each.` },
  WRONG_TARIFF: { file: 'tariff-confirmation.txt', note: 'Tariff confirmation', body: () => 'Contract confirmation: tariff Night Saver (NIGHT-SAVER) agreed from the start of the period.' },
  OTHER: { file: 'supporting-note.txt', note: 'Supporting note', body: (d) => `Customer statement: ${d.reason}` },
};

const STATUS_STYLE = {
  SUBMITTED: { bg: '#e0f2fe', color: '#075985', label: 'Submitted' },
  BILL_VALIDATED: { bg: '#e0f2fe', color: '#075985', label: 'Bill validated' },
  PENDING_REVIEW: { bg: '#fef3c7', color: '#92400e', label: 'Billing review' },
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
  { key: 'bill', label: 'Bill check', reached: (ev) => ev.has('BILL_VALIDATED') },
  { key: 'review', label: 'Billing review', reached: (ev) => ev.has('PENDING_REVIEW') || ev.has('AWAITING_PAYOUT') },
  { key: 'docs', label: 'Documents', reached: (ev) => ev.has('NEEDS_DOCUMENTS'), optional: true },
  { key: 'payout', label: 'Payment release', reached: (ev) => ev.has('AWAITING_PAYOUT') },
  { key: 'done', label: 'Outcome', reached: (ev) => TERMINAL.some((t) => ev.has(t)) },
];

const NEXT_ACTOR = {
  SUBMITTED: 'The workflow is checking your bill…',
  BILL_VALIDATED: 'The workflow is assessing your refund…',
  PENDING_REVIEW: 'Waiting for a Billing Reviewer (ICP task inbox).',
  NEEDS_DOCUMENTS: 'Waiting for you — the reviewer asked for a supporting document.',
  DOCUMENTS_SUBMITTED: 'Your document is on its way to the reviewer…',
  PENDING_DOCUMENT_REVIEW: 'Waiting for the Billing Reviewer to check your document (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — waiting for Billing Finance to release the payment (ICP task inbox).',
};

const money = (n) => new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(n);
const REFUND_TYPES = {
  ESTIMATED_READING: 'Estimated reading too high',
  DOUBLE_CHARGE: 'Charged twice',
  WRONG_TARIFF: 'Wrong tariff',
  OTHER: 'Other billing error',
};
const EMPTY_FORM = { billId: '', refundType: 'ESTIMATED_READING', amount: '', reason: '' };
const when = (iso) => (iso ? new Date(iso).toLocaleString() : '');

export default function RefundsWorkflow({ accessToken, bills }) {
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
        body: JSON.stringify({ billId: form.billId, refundType: form.refundType, amount: Number(form.amount), reason: form.reason }),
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
        const sample = SAMPLE_DOCS[detail.refundType] || SAMPLE_DOCS.OTHER;
        const text = `Solara Energía demo document\nRefund: ${detail.refundId}\nBill: ${detail.billId}\n${sample.body(detail)}\nThis is a dummy document for the durable workflow demo.`;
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

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #e0f2fe', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: style(s).bg, color: style(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#0c4a6e' }}>Refunds <span style={{ fontWeight: 400, color: '#64809b' }}>· Standard</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          Each refund runs as a durable workflow — it survives restarts and waits for people for as long as it takes.
          Refunds up to {money(config.refundsAutoApproveLimit || 50)} on a valid bill are paid automatically; larger ones go to
          a Billing Reviewer, and Billing Finance releases the payment within {config.refundsPayoutTimeoutMinutes || 5} minutes,
          or the refund expires.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      {/* New refund */}
      <form onSubmit={submit} style={card}>
        <h3 style={{ marginTop: 0, color: '#0c4a6e' }}>New refund request</h3>
        <div style={{ display: 'grid', gridTemplateColumns: '220px 200px 130px 1fr auto', gap: 12, alignItems: 'end' }}>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Bill
            <select required value={form.billId} onChange={(e) => setForm({ ...form, billId: e.target.value })} style={{ ...input, marginTop: 4 }}>
              <option value="">{bills ? 'Choose a bill…' : 'Loading bills…'}</option>
              {(bills || []).map((b) => (
                <option key={b.billId} value={b.billId}>
                  {b.billId} · {money(b.amountEur)}{b.estimated ? ' · estimated' : ''}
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
            <input type="number" min="0.01" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. 42.10" />
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Details
            <input required value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. My meter shows 10900 kWh, the bill estimated much more" />
          </label>
          <button type="submit" disabled={submitting || !accessToken} className="btn-primary" style={{ padding: '10px 20px', whiteSpace: 'nowrap' }}>
            {submitting ? 'Submitting…' : 'Request refund'}
          </button>
        </div>
      </form>

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 380px) 1fr', gap: 20, alignItems: 'start' }}>
        {/* My refunds */}
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #e0f2fe', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#0c4a6e' }}>My refunds</strong>
            <button onClick={loadRefunds} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#0369a1', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {refunds === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {refunds && refunds.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No refunds yet — request one above.</div>}
          {(refunds || []).map((c) => (
            <div key={c.refundId} onClick={() => setSelectedId(c.refundId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #f0f9ff', cursor: 'pointer',
              background: selectedId === c.refundId ? '#f0f9ff' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#0c4a6e', fontWeight: 600 }}>{c.refundId}</span>
                <span style={badge(c.status)}>{style(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>
                {c.billId} · <strong>{money(c.amount)}</strong> · {REFUND_TYPES[c.refundType] || c.refundType}
              </div>
            </div>
          ))}
        </div>

        {/* Refund detail */}
        <div style={card}>
          {!detail && <div style={{ color: '#64748b' }}>Select a refund to follow its workflow.</div>}
          {detail && (() => {
            const seen = new Set(detail.events.map((e) => e.status));
            const terminal = TERMINAL.includes(detail.status);
            return (
              <>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <div>
                    <div style={{ fontFamily: 'monospace', color: '#0c4a6e', fontWeight: 700 }}>{detail.refundId}</div>
                    <div style={{ fontSize: '0.85rem', color: '#64748b' }}>
                      Bill {detail.billId} · {money(detail.amount)} · {REFUND_TYPES[detail.refundType] || detail.refundType} · {detail.reason}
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
                        <div style={{ height: 6, borderRadius: 3, background: done ? (bad ? '#f87171' : '#f59e0b') : '#e2e8f0' }} />
                        <div style={{ fontSize: '0.72rem', marginTop: 6, color: done ? '#0c4a6e' : '#94a3b8', fontWeight: done ? 700 : 500 }}>{s.label}</div>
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
                      <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#0369a1' }}>Open ICP task inbox ↗</a>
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
                    <strong style={{ color: '#9a3412' }}>The reviewer needs a supporting document</strong>
                    <div style={{ fontSize: '0.88rem', color: '#7c2d12', margin: '6px 0 12px' }}>{detail.statusMessage}</div>
                    <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10 }}>
                      <input type="file" onChange={(e) => setUpload({ ...upload, file: e.target.files[0] || null })} style={{ fontSize: '0.85rem' }} />
                      <input placeholder="Note for the reviewer (optional)" value={upload.note} onChange={(e) => setUpload({ ...upload, note: e.target.value })} style={input} />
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
                <div style={{ borderLeft: '2px solid #e0f2fe', marginLeft: 6, paddingLeft: 18 }}>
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

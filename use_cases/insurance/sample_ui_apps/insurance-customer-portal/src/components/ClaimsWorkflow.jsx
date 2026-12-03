import React, { useCallback, useEffect, useState } from 'react';
import config from '../config';

// "Claims (Standard)" — durable claims on insurance_claims_workflow (WSO2 Integrator 5.1
// ballerina/workflow on Temporal), via PlatformInsuranceClaimsAPI on the Platform Gateway.
// The adjuster / finance decisions happen in the ICP task inbox; this page only submits,
// uploads requested documents, and shows where the durable workflow currently is.

const TERMINAL = ['PAID', 'REJECTED', 'EXPIRED'];

const STATUS_STYLE = {
  SUBMITTED: { bg: '#e0f2fe', color: '#075985', label: 'Submitted' },
  POLICY_VALIDATED: { bg: '#e0f2fe', color: '#075985', label: 'Policy validated' },
  PENDING_REVIEW: { bg: '#fef3c7', color: '#92400e', label: 'Adjuster review' },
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
  { key: 'policy', label: 'Policy check', reached: (ev) => ev.has('POLICY_VALIDATED') },
  { key: 'review', label: 'Adjuster review', reached: (ev) => ev.has('PENDING_REVIEW') || ev.has('AWAITING_PAYOUT') },
  { key: 'docs', label: 'Documents', reached: (ev) => ev.has('NEEDS_DOCUMENTS'), optional: true },
  { key: 'payout', label: 'Payout release', reached: (ev) => ev.has('AWAITING_PAYOUT') },
  { key: 'done', label: 'Outcome', reached: (ev) => TERMINAL.some((t) => ev.has(t)) },
];

const NEXT_ACTOR = {
  SUBMITTED: 'The workflow is validating your policy…',
  POLICY_VALIDATED: 'The workflow is assessing your claim…',
  PENDING_REVIEW: 'Waiting for a Claims Adjuster to review it (ICP task inbox).',
  NEEDS_DOCUMENTS: 'Waiting for you — the adjuster asked for documents.',
  DOCUMENTS_SUBMITTED: 'Your documents are on their way to the adjuster…',
  PENDING_DOCUMENT_REVIEW: 'Waiting for the Claims Adjuster to review your documents (ICP task inbox).',
  AWAITING_PAYOUT: 'Approved — waiting for Finance to release the payout (ICP task inbox).',
};

const money = (n) => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(n);
const when = (iso) => (iso ? new Date(iso).toLocaleString() : '');

export default function ClaimsWorkflow({ accessToken }) {
  const [claims, setClaims] = useState(null);
  const [selectedId, setSelectedId] = useState(null);
  const [detail, setDetail] = useState(null);
  const [error, setError] = useState(null);
  const [form, setForm] = useState({ claimType: 'MEDICAL', amount: '', description: '' });
  const [submitting, setSubmitting] = useState(false);
  const [upload, setUpload] = useState({ file: null, note: '' });
  const [uploading, setUploading] = useState(false);
  const [now, setNow] = useState(Date.now());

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
    try {
      const list = await api('/claims');
      setClaims(list.filter((c) => c.flow !== 'AI'));
      setError(null);
    } catch (e) { setError(`Could not load claims: ${e.message}`); }
  }, [api]);

  const loadDetail = useCallback(async (id) => {
    try { setDetail(await api(`/claims/${id}`)); } catch (e) { setError(`Could not load claim: ${e.message}`); }
  }, [api]);

  useEffect(() => { if (accessToken) loadClaims(); }, [accessToken, loadClaims]);
  useEffect(() => { if (selectedId) loadDetail(selectedId); else setDetail(null); }, [selectedId, loadDetail]);

  // Poll while anything is still in flight — the workflow moves on its own (and from ICP).
  const anyActive = (claims || []).some((c) => !TERMINAL.includes(c.status));
  useEffect(() => {
    if (!accessToken || !anyActive) return undefined;
    const t = setInterval(() => { loadClaims(); if (selectedId) loadDetail(selectedId); }, 4000);
    return () => clearInterval(t);
  }, [accessToken, anyActive, selectedId, loadClaims, loadDetail]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  const submit = async (e) => {
    e.preventDefault();
    setSubmitting(true);
    try {
      const res = await api('/claims/standard', {
        method: 'POST',
        body: JSON.stringify({ claimType: form.claimType, amount: Number(form.amount), description: form.description }),
      });
      setForm({ claimType: 'MEDICAL', amount: '', description: '' });
      await loadClaims();
      setSelectedId(res.claimId);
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
        const text = `SafeGuard demo document\nClaim: ${detail.claimId}\nCity Hospital invoice #INV-${Math.floor(Math.random() * 90000) + 10000}\nAmount: ${money(detail.amount)}\nThis is a dummy document for the durable workflow demo.`;
        payload = { fileName: 'hospital-invoice.txt', contentType: 'text/plain', note: upload.note || 'Hospital invoice', content: btoa(text) };
      } else {
        if (!upload.file) throw new Error('Choose a file first');
        if (upload.file.size > 200 * 1024) throw new Error('Demo limit: 200 KB');
        payload = { fileName: upload.file.name, contentType: upload.file.type || 'application/octet-stream', note: upload.note, content: await readAsBase64(upload.file) };
      }
      await api(`/claims/${detail.claimId}/documents`, { method: 'POST', body: JSON.stringify(payload) });
      setUpload({ file: null, note: '' });
      setTimeout(() => { loadDetail(detail.claimId); loadClaims(); }, 1200);
    } catch (err) { setError(`Upload failed: ${err.message}`); }
    setUploading(false);
  };

  // Countdown for the payout release window (the workflow expires the claim when it runs out).
  const payoutDeadline = (() => {
    if (!detail || detail.status !== 'AWAITING_PAYOUT') return null;
    const ev = [...detail.events].reverse().find((x) => x.status === 'AWAITING_PAYOUT');
    if (!ev) return null;
    return new Date(ev.createdAt).getTime() + (config.claimsPayoutTimeoutMinutes || 5) * 60000;
  })();
  const remaining = payoutDeadline ? Math.max(0, payoutDeadline - now) : null;

  const card = { background: '#fff', borderRadius: 14, border: '1px solid #d1fae5', padding: '1.25rem 1.5rem', marginBottom: 20 };
  const input = { width: '100%', padding: '9px 12px', borderRadius: 8, border: '1px solid #cbd5e1', fontSize: '0.9rem', boxSizing: 'border-box' };
  const badge = (s) => ({ padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 700, background: style(s).bg, color: style(s).color, whiteSpace: 'nowrap' });

  return (
    <div>
      <div style={{ marginBottom: 16 }}>
        <h2 style={{ margin: 0, color: '#064e3b' }}>Claims <span style={{ fontWeight: 400, color: '#6b8f80' }}>· Standard</span></h2>
        <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
          Each claim runs as a durable workflow — it survives restarts and waits for people for as long as it takes.
          Claims up to {money(1000)} are approved automatically; larger ones go to a Claims Adjuster.
          Every payout is released by Finance within {config.claimsPayoutTimeoutMinutes || 5} minutes, or the claim expires.
        </p>
      </div>

      {error && (
        <div style={{ ...card, background: '#fef2f2', borderColor: '#fecaca', color: '#991b1b', padding: '0.75rem 1rem' }}>
          {error} <button onClick={() => setError(null)} style={{ float: 'right', border: 'none', background: 'none', cursor: 'pointer', color: '#991b1b' }}>✕</button>
        </div>
      )}

      {/* New claim */}
      <form onSubmit={submit} style={card}>
        <h3 style={{ marginTop: 0, color: '#064e3b' }}>New claim</h3>
        <div style={{ display: 'grid', gridTemplateColumns: '160px 160px 1fr auto', gap: 12, alignItems: 'end' }}>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Type
            <select value={form.claimType} onChange={(e) => setForm({ ...form, claimType: e.target.value })} style={{ ...input, marginTop: 4 }}>
              {['MEDICAL', 'HOSPITAL', 'DENTAL', 'PHARMACY', 'OTHER'].map((t) => <option key={t}>{t}</option>)}
            </select>
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Amount (USD)
            <input type="number" min="1" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. 4500" />
          </label>
          <label style={{ fontSize: '0.8rem', color: '#475569' }}>Description
            <input required value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} style={{ ...input, marginTop: 4 }} placeholder="e.g. Knee surgery at City Hospital" />
          </label>
          <button type="submit" disabled={submitting || !accessToken} className="btn-primary" style={{ padding: '10px 20px', whiteSpace: 'nowrap' }}>
            {submitting ? 'Submitting…' : 'Submit claim'}
          </button>
        </div>
      </form>

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(280px, 380px) 1fr', gap: 20, alignItems: 'start' }}>
        {/* My claims */}
        <div style={{ ...card, padding: 0, overflow: 'hidden' }}>
          <div style={{ padding: '1rem 1.25rem', borderBottom: '1px solid #d1fae5', display: 'flex', justifyContent: 'space-between' }}>
            <strong style={{ color: '#064e3b' }}>My claims</strong>
            <button onClick={loadClaims} style={{ border: 'none', background: 'none', cursor: 'pointer', color: '#059669', fontSize: '0.8rem' }}>↻ Refresh</button>
          </div>
          {claims === null && <div style={{ padding: 24, color: '#64748b' }}>Loading…</div>}
          {claims && claims.length === 0 && <div style={{ padding: 24, color: '#64748b' }}>No claims yet — submit one above.</div>}
          {(claims || []).map((c) => (
            <div key={c.claimId} onClick={() => setSelectedId(c.claimId)} style={{
              padding: '0.85rem 1.25rem', borderBottom: '1px solid #f0fdf4', cursor: 'pointer',
              background: selectedId === c.claimId ? '#ecfdf5' : '#fff',
            }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <span style={{ fontFamily: 'monospace', fontSize: '0.8rem', color: '#064e3b', fontWeight: 600 }}>{c.claimId}</span>
                <span style={badge(c.status)}>{style(c.status).label}</span>
              </div>
              <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: 4 }}>
                {c.claimType} · <strong>{money(c.amount)}</strong> · {c.description}
              </div>
            </div>
          ))}
        </div>

        {/* Claim detail */}
        <div style={card}>
          {!detail && <div style={{ color: '#64748b' }}>Select a claim to follow its workflow.</div>}
          {detail && (() => {
            const seen = new Set(detail.events.map((e) => e.status));
            const terminal = TERMINAL.includes(detail.status);
            return (
              <>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <div>
                    <div style={{ fontFamily: 'monospace', color: '#064e3b', fontWeight: 700 }}>{detail.claimId}</div>
                    <div style={{ fontSize: '0.85rem', color: '#64748b' }}>
                      {detail.claimType} · {money(detail.amount)} · {detail.description}{detail.policyNumber ? ` · Policy ${detail.policyNumber}` : ''}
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
                        <div style={{ height: 6, borderRadius: 3, background: done ? (bad ? '#f87171' : '#10b981') : '#e2e8f0' }} />
                        <div style={{ fontSize: '0.72rem', marginTop: 6, color: done ? '#064e3b' : '#94a3b8', fontWeight: done ? 700 : 500 }}>{s.label}</div>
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
                      <a href="https://icp.demo.choreolabs.com" target="_blank" rel="noreferrer" style={{ marginLeft: 10, fontSize: '0.8rem', color: '#059669' }}>Open ICP task inbox ↗</a>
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
                    <strong style={{ color: '#9a3412' }}>The adjuster needs documents</strong>
                    <div style={{ fontSize: '0.88rem', color: '#7c2d12', margin: '6px 0 12px' }}>{detail.statusMessage}</div>
                    <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10 }}>
                      <input type="file" onChange={(e) => setUpload({ ...upload, file: e.target.files[0] || null })} style={{ fontSize: '0.85rem' }} />
                      <input placeholder="Note for the adjuster (optional)" value={upload.note} onChange={(e) => setUpload({ ...upload, note: e.target.value })} style={input} />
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
                <div style={{ borderLeft: '2px solid #d1fae5', marginLeft: 6, paddingLeft: 18 }}>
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

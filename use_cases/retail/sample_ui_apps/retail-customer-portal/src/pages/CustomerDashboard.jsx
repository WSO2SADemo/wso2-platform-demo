import React, { useEffect, useState } from 'react';
import { useAsgardeo, User, SignOutButton } from '@asgardeo/react';
import OBOChatAgent from '../components/OBOChatAgent';
import TokenInfoPanel from '../components/TokenInfoPanel';
import RefundsWorkflow from '../components/RefundsWorkflow';
import RefundsAgent from '../components/RefundsAgent';
import GatewayToggle from '../components/GatewayToggle';
import config from '../config';

export default function CustomerDashboard() {
  const { getAccessToken, getDecodedIdToken, isSignedIn, isLoading } = useAsgardeo();

  const [accessToken, setAccessToken] = useState(null);
  const [oboToken, setOboToken] = useState(null);
  const [agentToken, setAgentToken] = useState(null);
  const [username, setUsername] = useState(null);
  const [retailpayer, setRetailpayer] = useState(null);
  const [retailpayerError, setRetailpayerError] = useState(null);
  const [returns, setReturns] = useState(null);
  const [assessments, setAssessments] = useState(null);
  const [refunds, setRefunds] = useState(null);
  const [deductions, setDeductions] = useState({});
  const [deadlines, setDeadlines] = useState([]);
  const [clients, setClients] = useState(null);
  // Left-nav section: 'retail' (retailpayer, returns, assessments) | 'refunds' (durable refund workflow) | 'refunds-agent'
  const [section, setSection] = useState(() => {
    try { return sessionStorage.getItem('retail_section') || 'retail'; } catch { return 'retail'; }
  });
  const go = (s) => { setSection(s); try { sessionStorage.setItem('retail_section', s); } catch { /* ignore */ } };

  // --- 1. AUTH & TOKEN LOGIC ---
  useEffect(() => {
    if (!isSignedIn || isLoading) return;

    (async () => {
      try {
        const token = await getAccessToken();
        const idToken = await getDecodedIdToken();

        // Fetch user profile claims from userinfo endpoint
        const userInfoRes = await fetch(`${config.isBaseUrl}/oauth2/userinfo`, {
          headers: { 'Authorization': `Bearer ${token}` }
        });
        const userInfo = await userInfoRes.json();

        // The mock backend (mock_retail_backend/data_mappings.bal) keys every retailpayer by email
        // (e.g. "sam@gmail.com") — NOT by "sub" (IS's opaque user id). This MUST resolve to a real
        // email or every /retail/customer/* lookup answers "No Nordvik Studio retailpayer record found",
        // even with a valid, correctly-scoped token. `sub` is a last-resort fallback only.
        const resolvedUsername = userInfo.email || idToken.email || userInfo.preferred_username || userInfo.username || idToken.username || idToken.sub || userInfo.sub || "Unknown User";
        sessionStorage.setItem('retail_username', resolvedUsername);
        setAccessToken(token);
        setUsername(resolvedUsername);
      } catch (error) {
        console.error('Error fetching token:', error);
      }
    })();
  }, [getAccessToken, isSignedIn, isLoading, getDecodedIdToken]);

  // --- 2. API CALLS (PlatformRetailCustomerAPI) ---
  useEffect(() => {
    if (!accessToken || !username) return;
    const headers = { 'accept': 'application/json', 'Content-Type': 'application/json', 'Authorization': `Bearer ${accessToken}` };
    const post = (path) => fetch(`${config.customerApiBase}/retail/customer/${path}`,
      { method: 'POST', headers, body: JSON.stringify({ username }) });

    (async () => {
      try {
        const [retailpayerRes, returnsRes, assessmentsRes, refundsRes, deductionsRes] = await Promise.all([
          post('retailpayer'), post('returns'), post('assessments'), post('refunds'),
          fetch(`${config.customerApiBase}/retail/customer/deductions`, { headers }),
        ]);
        if (retailpayerRes.ok) {
          const tp = await retailpayerRes.json();
          setRetailpayer(tp);
          const d = await fetch(`${config.customerApiBase}/retail/customer/deadlines?appliesTo=${tp.retailpayerType}`, { headers });
          if (d.ok) setDeadlines(await d.json());
          if (tp.organization) {
            const c = await post('partner/clients');
            setClients(c.ok ? await c.json() : []);
          }
        } else {
          setRetailpayerError((await retailpayerRes.json().catch(() => ({})))?.message || `HTTP ${retailpayerRes.status}`);
        }
        if (returnsRes.ok) setReturns(await returnsRes.json()); else setReturns([]);
        if (assessmentsRes.ok) setAssessments(await assessmentsRes.json()); else setAssessments([]);
        if (refundsRes.ok) setRefunds(await refundsRes.json()); else setRefunds([]);
        if (deductionsRes.ok) setDeductions(Object.fromEntries((await deductionsRes.json()).map((t) => [t.code, t])));
      } catch (error) {
        console.error('Failed to fetch retail data:', error);
      }
    })();
  }, [accessToken, username]);

  const formatMoney = (amount) =>
    new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(amount);

  const statusColor = (status) => ({
    ACTIVE: { bg: '#dcfce7', color: '#166534' },
    PAID: { bg: '#dcfce7', color: '#166534' },
    APPROVED: { bg: '#dcfce7', color: '#166534' },
    SETTLED: { bg: '#dcfce7', color: '#166534' },
    ASSESSED: { bg: '#dcfce7', color: '#166534' },
    REFUND_DUE: { bg: '#dcfce7', color: '#166534' },
    FILED: { bg: '#e0f2fe', color: '#075985' },
    AMENDED: { bg: '#e0f2fe', color: '#075985' },
    OPEN: { bg: '#e0f2fe', color: '#075985' },
    PENDING: { bg: '#e0f2fe', color: '#075985' },
    REQUESTED: { bg: '#e0f2fe', color: '#075985' },
    PENDING_REGISTRATION: { bg: '#e0f2fe', color: '#075985' },
    PAYMENT_PLAN: { bg: '#fef3c7', color: '#92400e' },
    UNDER_REVIEW: { bg: '#fef3c7', color: '#92400e' },
    DISPUTED: { bg: '#fef3c7', color: '#92400e' },
    UNDER_AUDIT: { bg: '#fef3c7', color: '#92400e' },
    OVERDUE: { bg: '#fee2e2', color: '#991b1b' },
    REJECTED: { bg: '#fee2e2', color: '#991b1b' },
    REVOKED: { bg: '#fee2e2', color: '#991b1b' },
  }[status] || { bg: '#f1f5f9', color: '#475569' });

  const pill = (status, label) => (
    <span style={{
      padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 'bold', whiteSpace: 'nowrap',
      background: statusColor(status).bg, color: statusColor(status).color,
    }}>{label || status.replace('_', ' ')}</span>
  );

  // Deadlines still ahead (and service notices), soonest first
  const today = new Date().toISOString().slice(0, 10);
  const upcoming = deadlines.filter((d) => d.dueDate >= today).sort((a, b) => (a.dueDate < b.dueDate ? -1 : 1));
  const banners = [upcoming.find((d) => d.kind !== 'NOTICE'), ...upcoming.filter((d) => d.kind === 'NOTICE')].filter(Boolean).slice(0, 2);
  const th = { padding: '14px 18px' };
  const td = { padding: '14px 18px' };

  return (
    <div style={{
      display: 'flex', height: '100vh', overflow: 'hidden',
      background: 'linear-gradient(135deg, #f0f9ff 0%, #f5f9fc 45%, #f5f6fa 100%)',
    }}>

      {/* Sidebar */}
      <div style={{
        width: 260, flexShrink: 0, background: '#fff',
        borderRight: '1px solid #e0eef7',
        display: 'flex', flexDirection: 'column',
        height: '100vh', overflowY: 'auto',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '20px 20px 16px' }}>
          <div style={{
            width: 34, height: 34, borderRadius: 9, flexShrink: 0,
            background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(30,58,95,0.28)',
          }}>🏛️</div>
          <div>
            <div style={{ color: '#1e3a5f', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
              Nordvik Studio
            </div>
            <div style={{ color: '#64809b', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
              Retailpayer Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #e0eef7' }} />

        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#64809b', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            My Account
          </div>
          {[
            { id: 'retail', icon: '📄', label: 'My Retail' },
            { id: 'refunds', icon: '⏳', label: 'Refunds (Standard)' },
            { id: 'refunds-agent', icon: '🤖', label: 'Refunds (Agent)' },
          ].map((item) => (
            <button key={item.id} onClick={() => go(item.id)} style={{
              width: '100%', display: 'flex', alignItems: 'center', gap: 10,
              padding: '9px 12px', margin: '1px 0', borderRadius: 8, border: 'none', cursor: 'pointer',
              textAlign: 'left', fontSize: '0.85rem', fontWeight: 600,
              color: section === item.id ? '#0369a1' : '#475569',
              background: section === item.id ? '#f0f9ff' : 'transparent',
            }}>
              <span style={{ fontSize: '0.95rem' }}>{item.icon}</span>
              {item.label}
            </button>
          ))}
        </div>

        <div style={{ borderTop: '1px solid #e0eef7', padding: '14px 16px' }}>
          <GatewayToggle />
          <SignOutButton
            style={{
              width: '100%', background: '#fff', border: '1px solid #fecdd3',
              borderRadius: 8, padding: '9px 14px', cursor: 'pointer',
              color: '#e11d48', fontSize: '0.8rem', fontWeight: 600,
              display: 'flex', alignItems: 'center', gap: 8, justifyContent: 'center',
            }}
          >
            ⏻ Log Out
          </SignOutButton>
        </div>
      </div>

      <div style={{ flex: 1, display: 'flex', flexDirection: 'column', height: '100vh', overflow: 'hidden' }}>
        {/* Top bar */}
        <div style={{
          background: 'rgba(245,250,253,0.85)', backdropFilter: 'blur(10px)',
          borderBottom: '1px solid #e0eef7',
          padding: '14px 36px',
          display: 'flex', alignItems: 'center', justifyContent: 'space-between',
          flexShrink: 0,
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <div style={{
              background: '#fff', border: '1px solid #e0f2fe', borderRadius: 10,
              padding: '5px 14px', fontSize: '0.7rem', color: '#64809b', fontWeight: 500,
            }}>
              Nordvik <span style={{ color: '#a5c8e4', margin: '0 4px' }}>/</span>
              <span style={{ color: '#1e3a5f', fontWeight: 700 }}>{section === 'refunds' ? 'Refunds (Standard)' : section === 'refunds-agent' ? 'Refunds (Agent)' : 'My Retail'}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#64809b' }}>
              WSO2 API Platform · Nordvik Studio Demo
            </span>
          </div>
          <User>
            {(user) => (
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                {retailpayer?.tin && (
                  <div title="Retailpayer identification number" style={{
                    background: '#fef9e7', border: '1px solid #f1dfa0', borderRadius: 20,
                    padding: '4px 14px', fontSize: '0.75rem', fontWeight: 600, color: '#7a5d0c', fontFamily: 'monospace',
                  }}>TIN {retailpayer.tin}</div>
                )}
                <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
                  {user.given_name || user.name?.givenName || user.username} {user.family_name || user.name?.familyName}
                </span>
                <div style={{
                  width: 30, height: 30, borderRadius: '50%',
                  background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  color: '#fff', fontWeight: 700, fontSize: '0.75rem',
                  boxShadow: '0 2px 6px rgba(30,58,95,0.3)',
                }}>{(user.given_name || user.name?.givenName || user.username || username || 'U').charAt(0).toUpperCase()}</div>
              </div>
            )}
          </User>
        </div>

        <div style={{ flex: 1, display: 'flex', minHeight: 0 }}>
          <div style={{ padding: '20px 0 20px 20px', overflowY: 'auto' }}>
            <TokenInfoPanel accessToken={accessToken} oboToken={oboToken} agentToken={agentToken} />
          </div>

          <div style={{ flex: 1, padding: '20px 40px 40px 20px', overflowY: 'auto', minWidth: 0 }}>
            {section === 'refunds' ? <RefundsWorkflow accessToken={accessToken} returns={returns} /> : section === 'refunds-agent' ? <RefundsAgent accessToken={accessToken} returns={returns} /> : (<>
            <div style={{ marginBottom: 16 }}>
              <h2 style={{ margin: 0, color: '#1e3a5f' }}>My Retail</h2>
              <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                Welcome back, <strong>{retailpayer?.fullName || username}</strong>
                {retailpayer && <> · TIN <span style={{ fontFamily: 'monospace' }}>{retailpayer.tin}</span></>}
              </p>
            </div>

            {/* Next deadline + service notices */}
            {banners.map((d) => (
              <div key={d.deadlineId} className="card" style={{
                marginBottom: 16, padding: '1rem 1.25rem',
                background: d.kind === 'NOTICE' ? '#fff7ed' : '#fef9e7', border: `1px solid ${d.kind === 'NOTICE' ? '#fed7aa' : '#f1dfa0'}`,
              }}>
                <strong style={{ color: d.kind === 'NOTICE' ? '#9a3412' : '#7a5d0c' }}>
                  {d.kind === 'NOTICE' ? '🛠️ Service notice' : '📅 Next deadline'}: {d.title} — {d.dueDate}
                </strong>
                <span style={{ color: d.kind === 'NOTICE' ? '#9a3412' : '#7a5d0c', fontSize: '0.85rem' }}>
                  {' '}— {d.description} <span style={{ fontFamily: 'monospace' }}>{d.deadlineId}</span>
                </span>
              </div>
            ))}

            {/* Retailpayer record */}
            {retailpayer ? (
              <div className="card" style={{ padding: '1.5rem', marginBottom: 24 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                  <h3 style={{ margin: 0, color: '#1e3a5f' }}>
                    {retailpayer.retailpayerType === 'BUSINESS' ? '🏢 Business retailpayer' : '👤 Individual retailpayer'}
                  </h3>
                  {pill(retailpayer.status)}
                </div>
                <p style={{ color: '#64748b', fontSize: '0.8rem', margin: '6px 0 14px' }}>
                  {retailpayer.address}, {retailpayer.postcode} {retailpayer.city}
                  {retailpayer.organization && <><br />Partner organization: <strong>{retailpayer.organization}</strong></>}
                </p>
                <div style={{ display: 'flex', gap: '0.75rem', flexWrap: 'wrap' }}>
                  {(retailpayer.authorisedAgents || []).length > 0 ? retailpayer.authorisedAgents.map((a) => (
                    <div key={a.partner} style={{ flex: 1, minWidth: 200, padding: '0.9rem', background: '#f5f7fa', borderRadius: 10, border: '1px solid #dde1e7' }}>
                      <div style={{ color: '#64748b', fontSize: '0.75rem', marginBottom: 4 }}>
                        {a.service === 'PAYROLL' ? 'Payroll provider' : 'Authorised retail agent'}
                      </div>
                      <div style={{ fontWeight: 700, color: '#1e3a5f' }}>{a.partner}</div>
                      <div style={{ fontSize: '0.72rem', color: '#64748b', marginTop: 4 }}>since {a.since} · {pill(a.status)}</div>
                    </div>
                  )) : (
                    <div style={{ color: '#64748b', fontSize: '0.82rem' }}>No retail agent or payroll provider authorised.</div>
                  )}
                </div>
              </div>
            ) : (
              <div className="card" style={{ marginBottom: 24, textAlign: 'center', padding: '3rem' }}>
                <p style={{ color: retailpayerError ? '#991b1b' : '#94a3b8', margin: 0 }}>
                  {retailpayerError || 'Loading your retailpayer record...'}
                </p>
              </div>
            )}

            {/* Returns */}
            <div style={{ marginBottom: 12 }}>
              <h2 style={{ margin: 0, color: '#1e3a5f' }}>Retail returns</h2>
              <p style={{ margin: '4px 0 0', color: '#64748b', fontSize: '0.82rem' }}>
                Forgot a deduction? Tell the assistant what you spent — it amends the return and works out your refund.
              </p>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {returns && returns.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f5f7fa' }}>
                    <tr style={{ textAlign: 'left', color: '#1e3a5f', fontSize: '0.85rem' }}>
                      <th style={th}>Return</th><th style={th}>Year</th><th style={th}>Gross income</th>
                      <th style={th}>Deductions</th><th style={th}>Retail due</th><th style={th}>Retail paid</th>
                      <th style={th}>Result</th><th style={th}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {returns.map((r) => (
                      <tr key={r.returnId} style={{ borderBottom: '1px solid #e8ecf1', fontSize: '0.88rem' }}>
                        <td style={{ ...td, fontFamily: 'monospace', color: '#1e3a5f', fontWeight: 600 }}>
                          {r.returnId}
                          {r.filedBy !== 'SELF' && <div style={{ fontFamily: 'inherit', fontSize: '0.72rem', color: '#64748b', fontWeight: 400 }}>filed by {r.filedBy}</div>}
                        </td>
                        <td style={td}>{r.retailYear}</td>
                        <td style={td}>{formatMoney(r.grossIncomeEur)}</td>
                        <td style={{ ...td, color: '#64748b', fontSize: '0.8rem' }}>
                          {r.deductions.length === 0 ? '—' : r.deductions.map((d) => (
                            <div key={d.code}>{deductions[d.code]?.name || d.code}: −{formatMoney(d.creditEur)}</div>
                          ))}
                        </td>
                        <td style={td}>{formatMoney(r.retailDueEur)}</td>
                        <td style={td}>{formatMoney(r.retailPaidEur)}</td>
                        <td style={{ ...td, fontWeight: 'bold', color: r.resultEur > 0 ? '#166534' : r.resultEur < 0 ? '#991b1b' : '#334155' }}>
                          {r.resultEur > 0 ? `${formatMoney(r.resultEur)} back` : r.resultEur < 0 ? `${formatMoney(-r.resultEur)} to pay` : '—'}
                        </td>
                        <td style={td}>{pill(r.status)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <div style={{ padding: 40, textAlign: 'center', color: '#64748b' }}>
                  {returns ? 'No returns yet.' : 'Loading returns...'}
                </div>
              )}
            </div>

            {/* Assessments */}
            <div style={{ marginBottom: 12 }}>
              <h2 style={{ margin: 0, color: '#1e3a5f' }}>Assessments</h2>
              <p style={{ margin: '4px 0 0', color: '#64748b', fontSize: '0.82rem' }}>
                Something to pay? Ask the assistant to set up a payment plan (2–12 monthly instalments).
              </p>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {assessments && assessments.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f5f7fa' }}>
                    <tr style={{ textAlign: 'left', color: '#1e3a5f', fontSize: '0.85rem' }}>
                      <th style={th}>Assessment</th><th style={th}>Year</th><th style={th}>What it says</th>
                      <th style={th}>Balance</th><th style={th}>Due</th><th style={th}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {assessments.map((a) => (
                      <tr key={a.assessmentId} style={{ borderBottom: '1px solid #e8ecf1', fontSize: '0.88rem' }}>
                        <td style={{ ...td, fontFamily: 'monospace', color: '#1e3a5f', fontWeight: 600 }}>
                          {a.assessmentId}
                          <div style={{ fontFamily: 'inherit', fontSize: '0.72rem', color: '#64748b', fontWeight: 400 }}>{a.kind.toLowerCase()}</div>
                        </td>
                        <td style={td}>{a.retailYear}</td>
                        <td style={{ ...td, color: '#64748b', fontSize: '0.82rem' }}>
                          {a.description}
                          {a.paymentPlan && <div style={{ marginTop: 4, color: '#92400e' }}>
                            Plan {a.paymentPlan.planId}: {a.paymentPlan.instalments} × {formatMoney(a.paymentPlan.monthlyEur)} from {a.paymentPlan.firstDueDate} ({a.paymentPlan.status.toLowerCase()})
                          </div>}
                        </td>
                        <td style={{ ...td, fontWeight: 'bold', color: a.balanceEur > 0 ? '#991b1b' : a.balanceEur < 0 ? '#166534' : '#334155' }}>
                          {a.balanceEur > 0 ? formatMoney(a.balanceEur) : a.balanceEur < 0 ? `${formatMoney(-a.balanceEur)} back` : '—'}
                        </td>
                        <td style={{ ...td, color: '#64748b' }}>{a.dueDate}</td>
                        <td style={td}>{pill(a.status)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <div style={{ padding: 32, textAlign: 'center', color: '#64748b' }}>
                  {assessments ? 'No assessments.' : 'Loading assessments...'}
                </div>
              )}
            </div>

            {/* Refund requests (backend record — created by the assistant or an employee) */}
            <div style={{ marginBottom: 12 }}>
              <h2 style={{ margin: 0, color: '#1e3a5f' }}>Refund requests</h2>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {refunds && refunds.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f5f7fa' }}>
                    <tr style={{ textAlign: 'left', color: '#1e3a5f', fontSize: '0.85rem' }}>
                      <th style={th}>Refund</th><th style={th}>Return</th><th style={th}>Amount</th>
                      <th style={th}>Reason</th><th style={th}>Submitted</th><th style={th}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {refunds.map((r) => (
                      <tr key={r.refundId} style={{ borderBottom: '1px solid #e8ecf1', fontSize: '0.88rem' }}>
                        <td style={{ ...td, fontFamily: 'monospace', color: '#1e3a5f', fontWeight: 600 }}>{r.refundId}</td>
                        <td style={{ ...td, fontFamily: 'monospace' }}>{r.returnId}</td>
                        <td style={{ ...td, fontWeight: 'bold' }}>{formatMoney(r.amountEur)}</td>
                        <td style={{ ...td, color: '#64748b' }}>{r.reason}</td>
                        <td style={{ ...td, color: '#64748b' }}>{r.submittedDate}</td>
                        <td style={td}>{pill(r.status)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <div style={{ padding: 32, textAlign: 'center', color: '#64748b' }}>
                  {refunds ? 'No refund requests.' : 'Loading refunds...'}
                </div>
              )}
            </div>

            {/* B2B partner users: their clients (SwiftParcel Logistics / Baltic Fashion Franchise); others: the deductions */}
            {clients ? (
              <div className="card" style={{ background: '#1e3a5f', color: 'white' }}>
                <h3 style={{ margin: '0 0 1rem', color: '#e8c95a' }}>{retailpayer?.organization} · clients</h3>
                <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))', gap: '1rem' }}>
                  {clients.map((c) => (
                    <div key={c.tin} style={{ padding: '1rem', background: 'rgba(255,255,255,0.1)', borderRadius: 10 }}>
                      <strong>{c.clientName}</strong>
                      <div style={{ fontSize: '0.8rem', opacity: 0.85, margin: '4px 0 8px' }}>
                        <span style={{ fontFamily: 'monospace' }}>{c.tin}</span> · {c.city}<br />
                        {c.service === 'PAYROLL' ? 'Payroll' : 'Retail agent'} since {c.since} · latest return {c.latestReturn}
                        {c.openBalanceEur > 0 && <><br />Open balance {formatMoney(c.openBalanceEur)}</>}
                      </div>
                      {pill(c.status)}
                    </div>
                  ))}
                  {clients.length === 0 && <div style={{ opacity: 0.85 }}>No clients have authorised your organization yet.</div>}
                </div>
              </div>
            ) : (
              <div className="card" style={{ border: '1px dashed #e8c95a' }}>
                <h3 style={{ color: '#1e3a5f', marginTop: 0 }}>Deductions you can claim</h3>
                <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '0.75rem' }}>
                  {Object.values(deductions).map((d) => (
                    <div key={d.code} style={{ padding: '0.75rem', background: '#f5f7fa', borderRadius: 10 }}>
                      <strong style={{ color: '#1e3a5f' }}>{d.name}</strong>
                      <div style={{ fontSize: '0.78rem', color: '#64748b', marginTop: 4 }}>
                        {d.ratePercent}% of the expenses off your retail, up to {formatMoney(d.maxCreditEur)}
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            )}
            </>)}
          </div>
        </div>
      </div>

      {/* AI Chat Agent (OBO — delegated return amendments, payment plans and refund requests) */}
      {/* Hidden (not unmounted — keeps the chat and its tokens) on the workflow pages: the chat is a separate demo, and its
          fixed button covered the agent conversation's Send button. */}
      <div style={{ display: section === 'refunds' || section === 'refunds-agent' ? 'none' : undefined }}>
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      </div>
    </div>
  );
}

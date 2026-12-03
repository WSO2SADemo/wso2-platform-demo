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
  const [account, setAccount] = useState(null);
  const [accountError, setAccountError] = useState(null);
  const [bills, setBills] = useState(null);
  const [readings, setReadings] = useState(null);
  const [refunds, setRefunds] = useState(null);
  const [tariffs, setTariffs] = useState({});
  // Left-nav section: 'energy' (account, bills, readings) | 'refunds' (durable refund workflow) | 'refunds-agent'
  const [section, setSection] = useState(() => {
    try { return sessionStorage.getItem('energy_section') || 'energy'; } catch { return 'energy'; }
  });
  const go = (s) => { setSection(s); try { sessionStorage.setItem('energy_section', s); } catch { /* ignore */ } };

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

        // The mock backend (mock_energy_backend/data_mappings.bal) keys every account by email
        // (e.g. "sam@gmail.com") — NOT by "sub" (IS's opaque user id). This MUST resolve to a real
        // email or every /energy/customer/* lookup answers "No Solara Energía account found",
        // even with a valid, correctly-scoped token. `sub` is a last-resort fallback only.
        const resolvedUsername = userInfo.email || idToken.email || userInfo.preferred_username || userInfo.username || idToken.username || idToken.sub || userInfo.sub || "Unknown User";
        sessionStorage.setItem('energy_username', resolvedUsername);
        setAccessToken(token);
        setUsername(resolvedUsername);
      } catch (error) {
        console.error('Error fetching token:', error);
      }
    })();
  }, [getAccessToken, isSignedIn, isLoading, getDecodedIdToken]);

  // --- 2. API CALLS (PlatformEnergyCustomerAPI) ---
  useEffect(() => {
    if (!accessToken || !username) return;
    const headers = { 'accept': 'application/json', 'Content-Type': 'application/json', 'Authorization': `Bearer ${accessToken}` };
    const post = (path) => fetch(`${config.customerApiBase}/energy/customer/${path}`,
      { method: 'POST', headers, body: JSON.stringify({ username }) });

    (async () => {
      try {
        const [accountRes, billsRes, readingsRes, refundsRes, tariffsRes] = await Promise.all([
          post('account'), post('bills'), post('readings'), post('refunds'),
          fetch(`${config.customerApiBase}/energy/customer/tariffs`, { headers }),
        ]);
        if (accountRes.ok) {
          const acc = await accountRes.json();
          setAccount(acc);
        } else {
          setAccountError((await accountRes.json().catch(() => ({})))?.message || `HTTP ${accountRes.status}`);
        }
        if (billsRes.ok) setBills(await billsRes.json()); else setBills([]);
        if (readingsRes.ok) setReadings(await readingsRes.json()); else setReadings([]);
        if (refundsRes.ok) setRefunds(await refundsRes.json()); else setRefunds([]);
        if (tariffsRes.ok) setTariffs(Object.fromEntries((await tariffsRes.json()).map((t) => [t.code, t])));
      } catch (error) {
        console.error('Failed to fetch energy data:', error);
      }
    })();
  }, [accessToken, username]);

  const formatMoney = (amount) =>
    new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(amount);

  const statusColor = (status) => ({
    ACTIVE: { bg: '#dcfce7', color: '#166534' },
    PAID: { bg: '#dcfce7', color: '#166534' },
    APPROVED: { bg: '#dcfce7', color: '#166534' },
    DUE: { bg: '#e0f2fe', color: '#075985' },
    PENDING: { bg: '#e0f2fe', color: '#075985' },
    PENDING_SWITCH: { bg: '#e0f2fe', color: '#075985' },
    ORDERED: { bg: '#e0f2fe', color: '#075985' },
    INSTALLED: { bg: '#fef3c7', color: '#92400e' },
    DISPUTED: { bg: '#fef3c7', color: '#92400e' },
    ESTIMATED: { bg: '#fef3c7', color: '#92400e' },
    OVERDUE: { bg: '#fee2e2', color: '#991b1b' },
    SUSPENDED: { bg: '#fee2e2', color: '#991b1b' },
    REJECTED: { bg: '#fee2e2', color: '#991b1b' },
  }[status] || { bg: '#f1f5f9', color: '#475569' });

  const pill = (status, label) => (
    <span style={{
      padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 'bold', whiteSpace: 'nowrap',
      background: statusColor(status).bg, color: statusColor(status).color,
    }}>{label || status}</span>
  );

  // Latest reading per supply point
  const latestReading = (cups) => (readings || []).filter((r) => r.cups === cups)
    .sort((a, b) => (a.date < b.date ? 1 : -1))[0];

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
            background: 'linear-gradient(135deg, #f59e0b, #0c4a6e)',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(12,74,110,0.28)',
          }}>☀️</div>
          <div>
            <div style={{ color: '#0c4a6e', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
              Solara Energía
            </div>
            <div style={{ color: '#64809b', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
              Customer Portal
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
            { id: 'energy', icon: '⚡', label: 'My Energy' },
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
              Solara <span style={{ color: '#a5c8e4', margin: '0 4px' }}>/</span>
              <span style={{ color: '#0c4a6e', fontWeight: 700 }}>{section === 'refunds' ? 'Refunds (Standard)' : section === 'refunds-agent' ? 'Refunds (Agent)' : 'My Energy'}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#64809b' }}>
              WSO2 API Platform · Solara Energía Demo
            </span>
          </div>
          <User>
            {(user) => (
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                {account?.socialBonus && (
                  <div title="Vulnerable-consumer discount on electricity" style={{
                    background: '#fef3c7', border: '1px solid #fde68a', borderRadius: 20,
                    padding: '4px 14px', fontSize: '0.75rem', fontWeight: 600, color: '#92400e',
                  }}>🤝 Bono social</div>
                )}
                <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
                  {user.given_name || user.name?.givenName || user.username} {user.family_name || user.name?.familyName}
                </span>
                <div style={{
                  width: 30, height: 30, borderRadius: '50%',
                  background: 'linear-gradient(135deg, #f59e0b, #0c4a6e)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  color: '#fff', fontWeight: 700, fontSize: '0.75rem',
                  boxShadow: '0 2px 6px rgba(12,74,110,0.3)',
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
            {section === 'refunds' ? <RefundsWorkflow accessToken={accessToken} bills={bills} /> : section === 'refunds-agent' ? <RefundsAgent accessToken={accessToken} bills={bills} /> : (<>
            <div style={{ marginBottom: 16 }}>
              <h2 style={{ margin: 0, color: '#0c4a6e' }}>My Energy</h2>
              <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                Welcome back, <strong>{account?.fullName || username}</strong>
                {account && <> · Customer <span style={{ fontFamily: 'monospace' }}>{account.customerId}</span></>}
              </p>
            </div>

            {/* Supply points */}
            {account ? (
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: '1rem', marginBottom: 24 }}>
                {account.supplyPoints.map((sp) => {
                  const t = tariffs[sp.tariffCode];
                  const r = latestReading(sp.cups);
                  return (
                    <div key={sp.cups} className="card" style={{ padding: '1.5rem', margin: 0 }}>
                      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                        <h3 style={{ margin: 0, color: '#0c4a6e' }}>
                          {sp.energyType === 'GAS' ? '🔥 Gas' : '⚡ Electricity'}
                        </h3>
                        {pill(sp.status)}
                      </div>
                      <p style={{ color: '#64748b', fontSize: '0.8rem', margin: '6px 0 14px' }}>
                        {sp.address}, {sp.postcode} {sp.city}<br />
                        CUPS <span style={{ fontFamily: 'monospace', color: '#0c4a6e' }}>{sp.cups}</span>
                      </p>
                      <div style={{ display: 'flex', gap: '0.75rem', flexWrap: 'wrap' }}>
                        <div style={{ flex: 1, minWidth: 120, padding: '0.9rem', background: '#f0f9ff', borderRadius: 10, border: '1px solid #e0f2fe' }}>
                          <div style={{ color: '#64809b', fontSize: '0.75rem', marginBottom: 4 }}>Tariff</div>
                          <div style={{ fontWeight: 700, color: '#0c4a6e' }}>{t?.name || sp.tariffCode}</div>
                          {t && <div style={{ fontSize: '0.72rem', color: '#64748b', marginTop: 2 }}>
                            €{t.energyPriceEur}/kWh{t.offPeakPriceEur !== t.energyPriceEur ? ` · off-peak €${t.offPeakPriceEur}` : ''}
                          </div>}
                        </div>
                        <div style={{ flex: 1, minWidth: 120, padding: '0.9rem', background: '#fffbeb', borderRadius: 10, border: '1px solid #fde68a' }}>
                          <div style={{ color: '#92400e', fontSize: '0.75rem', marginBottom: 4 }}>Last reading</div>
                          <div style={{ fontWeight: 700, color: '#78350f' }}>{r ? `${r.value} ${r.unit}` : '—'}</div>
                          {r && <div style={{ fontSize: '0.72rem', color: '#92400e', marginTop: 2 }}>{r.date} · {r.source.toLowerCase()}</div>}
                        </div>
                        {sp.energyType === 'ELECTRICITY' && (
                          <div style={{ flex: 1, minWidth: 100, padding: '0.9rem', background: '#f8fafc', borderRadius: 10, border: '1px solid #e2e8f0' }}>
                            <div style={{ color: '#64748b', fontSize: '0.75rem', marginBottom: 4 }}>Power</div>
                            <div style={{ fontWeight: 700, color: '#0f172a' }}>{sp.contractedPowerKw} kW</div>
                          </div>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            ) : (
              <div className="card" style={{ marginBottom: 24, textAlign: 'center', padding: '3rem' }}>
                <p style={{ color: accountError ? '#991b1b' : '#94a3b8', margin: 0 }}>
                  {accountError || 'Loading your account...'}
                </p>
              </div>
            )}

            {/* Bills */}
            <div style={{ marginBottom: 12 }}>
              <h2 style={{ margin: 0, color: '#0c4a6e' }}>Bills</h2>
              <p style={{ margin: '4px 0 0', color: '#64748b', fontSize: '0.82rem' }}>
                An estimated bill looks too high? Ask the assistant: give it your meter reading and it works out the refund.
              </p>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {bills && bills.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0f9ff' }}>
                    <tr style={{ textAlign: 'left', color: '#0c4a6e', fontSize: '0.85rem' }}>
                      <th style={th}>Bill</th><th style={th}>Supply</th><th style={th}>Period</th>
                      <th style={th}>Consumption</th><th style={th}>Amount</th><th style={th}>Due</th><th style={th}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {bills.map((b) => (
                      <tr key={b.billId} style={{ borderBottom: '1px solid #e0f2fe', fontSize: '0.88rem' }}>
                        <td style={{ ...td, fontFamily: 'monospace', color: '#0c4a6e', fontWeight: 600 }}>{b.billId}</td>
                        <td style={td}>{b.energyType === 'GAS' ? '🔥 Gas' : '⚡ Electricity'}</td>
                        <td style={{ ...td, color: '#64748b' }}>{b.periodStart} → {b.periodEnd}</td>
                        <td style={td}>
                          {b.consumptionKwh} kWh {b.estimated && <span style={{ marginLeft: 6 }}>{pill('ESTIMATED', 'estimated')}</span>}
                        </td>
                        <td style={{ ...td, fontWeight: 'bold' }}>{formatMoney(b.amountEur)}</td>
                        <td style={{ ...td, color: '#64748b' }}>{b.dueDate}</td>
                        <td style={td}>{pill(b.status)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <div style={{ padding: 40, textAlign: 'center', color: '#64748b' }}>
                  {bills ? 'No bills yet.' : 'Loading bills...'}
                </div>
              )}
            </div>

            {/* Refund requests (backend record — created by the assistant or an employee) */}
            <div style={{ marginBottom: 12 }}>
              <h2 style={{ margin: 0, color: '#0c4a6e' }}>Refund requests</h2>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {refunds && refunds.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0f9ff' }}>
                    <tr style={{ textAlign: 'left', color: '#0c4a6e', fontSize: '0.85rem' }}>
                      <th style={th}>Refund</th><th style={th}>Bill</th><th style={th}>Amount</th>
                      <th style={th}>Reason</th><th style={th}>Submitted</th><th style={th}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {refunds.map((r) => (
                      <tr key={r.refundId} style={{ borderBottom: '1px solid #e0f2fe', fontSize: '0.88rem' }}>
                        <td style={{ ...td, fontFamily: 'monospace', color: '#0c4a6e', fontWeight: 600 }}>{r.refundId}</td>
                        <td style={{ ...td, fontFamily: 'monospace' }}>{r.billId}</td>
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

            </>)}
          </div>
        </div>
      </div>

      {/* AI Chat Agent (OBO — delegated meter readings, tariff changes and refund requests) */}
      {/* Hidden (not unmounted — keeps the chat and its tokens) on the workflow pages: the chat is a separate demo, and its
          fixed button covered the agent conversation's Send button. */}
      <div style={{ display: section === 'refunds' || section === 'refunds-agent' ? 'none' : undefined }}>
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      </div>
    </div>
  );
}

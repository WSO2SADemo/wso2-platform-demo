import React, { useEffect, useState } from 'react';
import { useAsgardeo, User, SignOutButton } from '@asgardeo/react';
import OBOChatAgent from '../components/OBOChatAgent';
import TokenInfoPanel from '../components/TokenInfoPanel';
import ClaimsWorkflow from '../components/ClaimsWorkflow';
import ClaimsAgent from '../components/ClaimsAgent';
import GatewayToggle from '../components/GatewayToggle';
import config from '../config';

export default function CustomerDashboard() {
  const { getAccessToken, getDecodedIdToken, isSignedIn, isLoading } = useAsgardeo();

  const [hasPremiumCoverage, setHasPremiumCoverage] = useState(false);
  const [accessToken, setAccessToken] = useState(null);
  const [oboToken, setOboToken] = useState(null);
  const [agentToken, setAgentToken] = useState(null);
  const [username, setUsername] = useState(null);
  const [policyData, setPolicyData] = useState(null);
  const [claimsData, setClaimsData] = useState(null);
  // Left-nav section: 'insurance' (policy + legacy claims) | 'claims' (durable claims workflow)
  const [section, setSection] = useState(() => {
    try { return sessionStorage.getItem('insurance_section') || 'insurance'; } catch { return 'insurance'; }
  });
  const go = (s) => { setSection(s); try { sessionStorage.setItem('insurance_section', s); } catch { /* ignore */ } };

  // --- 1. AUTH & TOKEN LOGIC ---
  useEffect(() => {
    if (!isSignedIn || isLoading) return;

    (async () => {
      try {
        const token = await getAccessToken();
        const idToken = await getDecodedIdToken();

        const parsedAccess = parseJwt(token);
        const scopeString = parsedAccess?.scope || "";
        const scopeArray = scopeString.split(" ").filter(s => s);

        console.log('ID Token claims:', idToken);
        console.log('Access Token claims:', parseJwt(token));

        // Fetch user profile claims from userinfo endpoint
        const userInfoRes = await fetch(`${config.isBaseUrl}/oauth2/userinfo`, {
          headers: { 'Authorization': `Bearer ${token}` }
        });
        const userInfo = await userInfoRes.json();
        console.log('Userinfo claims:', userInfo);

        // The mock backend (mock_insurance_backend/data_mappings.bal) keys
        // policyDatabase/claimsDatabase by email (e.g. "sam@gmail.com"),
        // matching the users scripts/04-...sh provisions in Asgardeo — NOT
        // by "sub" (Asgardeo's opaque internal user id, e.g.
        // "b6bce6d7-3cda-41c8-91c0-a66354291d7d"). This MUST resolve to a
        // real email or every /insurance/customer/policy|claims lookup
        // 404s ("No policy found for username: <uuid>") even with a
        // perfectly valid, correctly-scoped token — hit this for real via
        // a HAR capture showing exactly that payload. `sub` is kept as a
        // last-resort fallback only, never picked ahead of a real email.
        const resolvedUsername = userInfo.email || idToken.email || userInfo.preferred_username || userInfo.username || idToken.username || idToken.sub || userInfo.sub || "Unknown User";
        sessionStorage.setItem('insurance_username', resolvedUsername);
        setAccessToken(token);
        setUsername(resolvedUsername);
        setHasPremiumCoverage(scopeArray.some(s => s === "ext_privileged" || s === "ext_privileged_api_scope" || s === "privilege_external_api_scope"));
      } catch (error) {
        console.error('Error fetching token:', error);
      }
    })();
  }, [getAccessToken, isSignedIn, isLoading, getDecodedIdToken]);

  // --- 2. API CALLS ---
  useEffect(() => {
    if (!accessToken || !username) return;

    const fetchInsuranceData = async () => {
      try {
        const [policyRes, claimsRes] = await Promise.all([
          fetch(`${config.customerApiBase}/insurance/customer/policy`, {
            method: 'POST',
            headers: {
              'accept': '*/*',
              'Content-Type': 'application/json',
              'Authorization': `Bearer ${accessToken}`
            },
            body: JSON.stringify({ username })
          }),
          fetch(`${config.customerApiBase}/insurance/customer/claims`, {
            method: 'POST',
            headers: {
              'accept': '*/*',
              'Content-Type': 'application/json',
              'Authorization': `Bearer ${accessToken}`
            },
            body: JSON.stringify({ username })
          })
        ]);

        if (policyRes.ok) setPolicyData(await policyRes.json());
        if (claimsRes.ok) setClaimsData(await claimsRes.json());
      } catch (error) {
        console.error('Failed to fetch insurance data:', error);
      }
    };

    fetchInsuranceData();
  }, [accessToken, username]);

  const parseJwt = (token) => {
    try {
      const base64Url = token.split('.')[1];
      const base64 = base64Url.replace(/-/g, '+').replace(/_/g, '/');
      const jsonPayload = decodeURIComponent(atob(base64).split('').map(c =>
        '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)
      ).join(''));
      return JSON.parse(jsonPayload);
    } catch (e) { return {}; }
  };

  const formatMoney = (amount) =>
    new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(amount);

  const statusColor = (status) => ({
    ACTIVE: { bg: '#dcfce7', color: '#166534' },
    EXPIRED: { bg: '#fee2e2', color: '#991b1b' },
    PENDING: { bg: '#e0f2fe', color: '#075985' },
    APPROVED: { bg: '#dcfce7', color: '#166534' },
    REJECTED: { bg: '#fee2e2', color: '#991b1b' },
  }[status] || { bg: '#f1f5f9', color: '#475569' });

  const tile = (bg, border) => ({ flex: 1, minWidth: 180, padding: '1.25rem', background: bg, borderRadius: 12, border: `1px solid ${border}` });

  return (
    <div style={{
      display: 'flex', height: '100vh', overflow: 'hidden',
      background: 'linear-gradient(135deg, #f0fdf4 0%, #f6faf8 45%, #f5f6fa 100%)',
    }}>

      {/* Sidebar */}
      <div style={{
        width: 260, flexShrink: 0, background: '#fff',
        borderRight: '1px solid #e5f3ea',
        display: 'flex', flexDirection: 'column',
        height: '100vh', overflowY: 'auto',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '20px 20px 16px' }}>
          <div style={{
            width: 34, height: 34, borderRadius: 9, flexShrink: 0,
            background: 'linear-gradient(135deg, #10b981, #064e3b)',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(6,78,59,0.28)',
          }}>🛡️</div>
          <div>
            <div style={{ color: '#064e3b', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
              SafeGuard Insurance
            </div>
            <div style={{ color: '#6b8f80', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
              Customer Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #e5f3ea' }} />

        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#6b8f80', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            My Account
          </div>
          {[
            { id: 'insurance', icon: '📋', label: 'My Insurance' },
            { id: 'claims', icon: '⏳', label: 'Claims (Standard)' },
            { id: 'claims-agent', icon: '🤖', label: 'Claims (Agent)' },
          ].map((item) => (
            <button key={item.id} onClick={() => go(item.id)} style={{
              width: '100%', display: 'flex', alignItems: 'center', gap: 10,
              padding: '9px 12px', margin: '1px 0', borderRadius: 8, border: 'none', cursor: 'pointer',
              textAlign: 'left', fontSize: '0.85rem', fontWeight: 600,
              color: section === item.id ? '#059669' : '#475569',
              background: section === item.id ? '#ecfdf5' : 'transparent',
            }}>
              <span style={{ fontSize: '0.95rem' }}>{item.icon}</span>
              {item.label}
            </button>
          ))}
        </div>

        <div style={{ borderTop: '1px solid #e5f3ea', padding: '14px 16px' }}>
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
          background: 'rgba(247,253,250,0.85)', backdropFilter: 'blur(10px)',
          borderBottom: '1px solid #e5f3ea',
          padding: '14px 36px',
          display: 'flex', alignItems: 'center', justifyContent: 'space-between',
          flexShrink: 0,
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <div style={{
              background: '#fff', border: '1px solid #d1fae5', borderRadius: 10,
              padding: '5px 14px', fontSize: '0.7rem', color: '#6b8f80', fontWeight: 500,
            }}>
              SafeGuard <span style={{ color: '#a7d9bf', margin: '0 4px' }}>/</span>
              <span style={{ color: '#064e3b', fontWeight: 700 }}>{section === 'claims' ? 'Claims (Standard)' : section === 'claims-agent' ? 'Claims (Agent)' : 'My Insurance'}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#6b8f80' }}>
              WSO2 API Platform · SafeGuard Insurance Demo
            </span>
          </div>
          <User>
            {(user) => (
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                {hasPremiumCoverage && (
                  <div style={{
                    background: '#dcfce7', border: '1px solid #bbf7d0', borderRadius: 20,
                    padding: '4px 14px', fontSize: '0.75rem', fontWeight: 600, color: '#166534',
                  }}>⭐ PREMIUM</div>
                )}
                <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
                  {user.given_name || user.name?.givenName || user.username} {user.family_name || user.name?.familyName}
                </span>
                <div style={{
                  width: 30, height: 30, borderRadius: '50%',
                  background: 'linear-gradient(135deg, #10b981, #064e3b)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  color: '#fff', fontWeight: 700, fontSize: '0.75rem',
                  boxShadow: '0 2px 6px rgba(6,78,59,0.3)',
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
            {section === 'claims' ? <ClaimsWorkflow accessToken={accessToken} /> : section === 'claims-agent' ? <ClaimsAgent accessToken={accessToken} /> : (<>
            <div style={{ marginBottom: 16 }}>
              <h2 style={{ margin: 0, color: '#064e3b' }}>My Insurance</h2>
              <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                Welcome back, <strong>{username}</strong>
              </p>
            </div>

            {/* Policy Card */}
            {policyData ? (
              <div className="card" style={{ marginBottom: 24, padding: '1.75rem' }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <h3 style={{ marginTop: 0, color: '#064e3b' }}>Active Policy</h3>
                  <span style={{
                    background: statusColor(policyData.status).bg,
                    color: statusColor(policyData.status).color,
                    padding: '4px 12px', borderRadius: 20, fontSize: '0.8rem', fontWeight: 'bold'
                  }}>{policyData.status}</span>
                </div>
                <p style={{ color: '#64748b', fontSize: '0.9rem', marginBottom: 20 }}>
                  Policy No: <span style={{ fontFamily: 'monospace', fontWeight: 'bold', color: '#064e3b' }}>{policyData.policyNumber}</span>
                  &nbsp;|&nbsp; Type: <strong>{policyData.policyType}</strong>
                </p>
                <div style={{ display: 'flex', gap: '1rem', flexWrap: 'wrap' }}>
                  <div style={tile('#f0fdf4', '#d1fae5')}>
                    <div style={{ color: '#6b8f80', fontSize: '0.85rem', marginBottom: 5 }}>Coverage Amount</div>
                    <div style={{ fontSize: '1.8rem', fontWeight: 'bold', color: '#064e3b' }}>{formatMoney(policyData.coverageAmount)}</div>
                  </div>
                  <div style={tile('#ecfdf5', '#a7f3d0')}>
                    <div style={{ color: '#065f46', fontSize: '0.85rem', marginBottom: 5 }}>Monthly Premium</div>
                    <div style={{ fontSize: '1.8rem', fontWeight: 'bold', color: '#065f46' }}>{formatMoney(policyData.premiumAmount)}</div>
                  </div>
                  <div style={tile('#f8fafc', '#e2e8f0')}>
                    <div style={{ color: '#64748b', fontSize: '0.85rem', marginBottom: 5 }}>Valid Until</div>
                    <div style={{ fontSize: '1.3rem', fontWeight: 'bold', color: '#0f172a' }}>{policyData.endDate}</div>
                  </div>
                </div>
              </div>
            ) : (
              <div className="card" style={{ marginBottom: 24, textAlign: 'center', padding: '3rem' }}>
                <p style={{ color: '#94a3b8', margin: 0 }}>Loading policy details...</p>
              </div>
            )}

            {/* Claims History */}
            <div style={{ marginBottom: 16 }}>
              <h2 style={{ margin: 0, color: '#064e3b' }}>Claims History</h2>
            </div>
            <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
              {claimsData && claimsData.length > 0 ? (
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0fdf4' }}>
                    <tr style={{ textAlign: 'left', color: '#064e3b', fontSize: '0.9rem' }}>
                      <th style={{ padding: '16px 20px' }}>Claim ID</th>
                      <th style={{ padding: '16px 20px' }}>Type</th>
                      <th style={{ padding: '16px 20px' }}>Amount</th>
                      <th style={{ padding: '16px 20px' }}>Description</th>
                      <th style={{ padding: '16px 20px' }}>Submitted</th>
                      <th style={{ padding: '16px 20px' }}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {claimsData.map((c, i) => (
                      <tr key={i} style={{ borderBottom: '1px solid #d1fae5' }}>
                        <td style={{ padding: '16px 20px', fontFamily: 'monospace', color: '#064e3b', fontWeight: 600 }}>{c.claimId}</td>
                        <td style={{ padding: '16px 20px', fontWeight: 600 }}>{c.claimType}</td>
                        <td style={{ padding: '16px 20px', fontWeight: 'bold' }}>{formatMoney(c.amount)}</td>
                        <td style={{ padding: '16px 20px', color: '#64748b' }}>{c.description}</td>
                        <td style={{ padding: '16px 20px', color: '#64748b' }}>{c.submittedDate}</td>
                        <td style={{ padding: '16px 20px' }}>
                          <span style={{
                            padding: '4px 12px', borderRadius: 20, fontSize: '0.8rem', fontWeight: 'bold',
                            background: statusColor(c.status).bg, color: statusColor(c.status).color,
                          }}>{c.status}</span>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <div style={{ padding: 40, textAlign: 'center', color: '#64748b' }}>
                  {claimsData ? 'No claims on record.' : 'Loading claims...'}
                </div>
              )}
            </div>

            {/* Premium Section */}
            {hasPremiumCoverage ? (
              <div className="card" style={{ background: '#064e3b', color: 'white' }}>
                <h3 style={{ margin: '0 0 1.5rem', color: '#6ee7b7' }}>Premium Member Benefits</h3>
                <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '1rem' }}>
                  {[
                    { icon: '👨‍⚕️', label: 'Dedicated Health Advisor' },
                    { icon: '🏨', label: 'Private Hospital Cover' },
                    { icon: '🌍', label: 'International Coverage' },
                    { icon: '💊', label: 'Extended Pharmacy Benefits' },
                  ].map((b, i) => (
                    <div key={i} style={{ padding: '1rem', background: 'rgba(255,255,255,0.1)', borderRadius: 10 }}>
                      <div style={{ fontSize: '1.5rem', marginBottom: '0.4rem' }}>{b.icon}</div>
                      <strong>{b.label}</strong>
                    </div>
                  ))}
                </div>
              </div>
            ) : (
              <div className="card" style={{ textAlign: 'center', border: '1px dashed #a7f3d0' }}>
                <h3 style={{ color: '#064e3b', marginTop: 0 }}>Upgrade to Premium</h3>
                <p style={{ color: '#64748b' }}>Unlock international coverage, a dedicated health advisor, and extended benefits.</p>
                <button className="btn-secondary">View Eligibility</button>
              </div>
            )}
            </>)}
          </div>
        </div>
      </div>

      {/* AI Chat Agent (OBO — delegated claim submission) */}
      {/* Hidden (not unmounted — keeps the chat and its tokens) on the workflow pages: the chat is a separate demo, and its
          fixed button covered the agent conversation's Send button. */}
      <div style={{ display: section === 'claims' || section === 'claims-agent' ? 'none' : undefined }}>
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      </div>
    </div>
  );
}

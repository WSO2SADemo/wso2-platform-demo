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
  const [member, setMember] = useState(null);
  const [memberError, setMemberError] = useState(null);
  const [orders, setOrders] = useState(null);
  const [returns, setReturns] = useState(null);
  const [products, setProducts] = useState([]);
  const [partnerRecords, setPartnerRecords] = useState(null);
  // Left-nav section: 'orders' | 'returns' (backend returns) | 'refunds' (durable workflow) | 'refunds-agent' (durable AI agent)
  const [section, setSection] = useState(() => {
    try { return sessionStorage.getItem('retail_section') || 'orders'; } catch { return 'orders'; }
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

        // The mock backend (mock_retail_backend/data_mappings.bal) keys every member by email
        // (e.g. "sam@gmail.com") — NOT by "sub" (IS's opaque user id). This MUST resolve to a real
        // email or every /retail/customer/* lookup answers "No Nordvik Studio member found",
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

  // --- 2. API CALLS (PlatformRetailCustomerAPI / RetailCustomerAPI) ---
  const loadData = React.useCallback(async () => {
    if (!accessToken || !username) return;
    const headers = { 'accept': 'application/json', 'Content-Type': 'application/json', 'Authorization': `Bearer ${accessToken}` };
    const post = (path) => fetch(`${config.customerApiBase}/retail/customer/${path}`,
      { method: 'POST', headers, body: JSON.stringify({ username }) });
    try {
      const [memberRes, ordersRes, returnsRes, productsRes] = await Promise.all([
        post('member'), post('orders'), post('returns'),
        fetch(`${config.customerApiBase}/retail/customer/products`, { headers }),
      ]);
      if (memberRes.ok) {
        const m = await memberRes.json();
        if (m.memberId) {
          setMember(m);
          if (m.organization) {
            const r = await post('partner/records');
            setPartnerRecords(r.ok ? await r.json() : []);
          }
        } else {
          setMemberError(m.message || 'No Nordvik Studio member found');
        }
      } else {
        setMemberError((await memberRes.json().catch(() => ({})))?.message || `HTTP ${memberRes.status}`);
      }
      const asList = async (res) => { if (!res.ok) return []; const j = await res.json(); return Array.isArray(j) ? j : []; };
      setOrders(await asList(ordersRes));
      setReturns(await asList(returnsRes));
      setProducts(await asList(productsRes));
    } catch (error) {
      console.error('Failed to fetch retail data:', error);
    }
  }, [accessToken, username]);

  useEffect(() => { loadData(); }, [loadData]);

  const formatMoney = (amount) =>
    new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(amount);

  const statusColor = (status) => ({
    ACTIVE: { bg: '#dcfce7', color: '#166534' },
    DELIVERED: { bg: '#dcfce7', color: '#166534' },
    COLLECTED: { bg: '#dcfce7', color: '#166534' },
    APPROVED: { bg: '#dcfce7', color: '#166534' },
    REFUNDED: { bg: '#dcfce7', color: '#166534' },
    PAID: { bg: '#dcfce7', color: '#166534' },
    PLACED: { bg: '#e0f2fe', color: '#075985' },
    PENDING: { bg: '#e0f2fe', color: '#075985' },
    PENDING_REGISTRATION: { bg: '#e0f2fe', color: '#075985' },
    RETURN_REQUESTED: { bg: '#fef3c7', color: '#92400e' },
    RETURNED: { bg: '#f1f5f9', color: '#475569' },
    RETURN_REJECTED: { bg: '#fee2e2', color: '#991b1b' },
    REJECTED: { bg: '#fee2e2', color: '#991b1b' },
  }[status] || { bg: '#f1f5f9', color: '#475569' });

  const pill = (status, label) => (
    <span style={{
      padding: '3px 10px', borderRadius: 20, fontSize: '0.75rem', fontWeight: 'bold', whiteSpace: 'nowrap',
      background: statusColor(status).bg, color: statusColor(status).color,
    }}>{label || status.replaceAll('_', ' ')}</span>
  );

  const reasonLabel = { DAMAGED: 'Damaged', WRONG_ITEM: 'Wrong item', NOT_AS_DESCRIBED: 'Not as described', CHANGED_MIND: 'Changed mind' };
  const th = { padding: '14px 18px' };
  const td = { padding: '14px 18px' };
  const sections = [
    { id: 'orders', icon: '🛍️', label: 'My Orders' },
    { id: 'returns', icon: '↩️', label: 'My Returns' },
    { id: 'refunds', icon: '⏳', label: 'Returns (Standard)' },
    { id: 'refunds-agent', icon: '🤖', label: 'Returns (Agent)' },
  ];
  const sectionLabel = sections.find((s) => s.id === section)?.label || 'My Orders';
  const inStock = (p) => Object.entries(p.stock || {}).filter(([, n]) => n > 0).map(([s]) => s);

  const ordersPage = (<>
    <div style={{ marginBottom: 16 }}>
      <h2 style={{ margin: 0, color: '#1c1c1c' }}>My Orders</h2>
      <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
        Welcome back, <strong>{member?.fullName || username}</strong>
        {member && <> · member <span style={{ fontFamily: 'monospace' }}>{member.memberId}</span> · {member.city}</>}
      </p>
    </div>

    {memberError && (
      <div className="card" style={{ marginBottom: 24, textAlign: 'center', padding: '2rem' }}>
        <p style={{ color: '#991b1b', margin: 0 }}>{memberError}</p>
      </div>
    )}
    {member?.status === 'PENDING_REGISTRATION' && (
      <div className="card" style={{ marginBottom: 16, padding: '1rem 1.25rem', background: '#fdecef', border: '1px solid #f6c2ca' }}>
        <strong style={{ color: '#9b1c2e' }}>Your account is being activated</strong>
        <span style={{ color: '#9b1c2e', fontSize: '0.85rem' }}> — new accounts are normally active within one working day.</span>
      </div>
    )}

    <p style={{ margin: '0 0 12px', color: '#64748b', fontSize: '0.82rem' }}>
      Your order number is your receipt. Something wrong with an item? Ask the assistant to return it — or use Returns (Standard).
    </p>
    {orders === null ? (
      <div className="card" style={{ padding: 40, textAlign: 'center', color: '#64748b', marginBottom: 24 }}>Loading orders...</div>
    ) : orders.length === 0 ? (
      <div className="card" style={{ padding: 40, textAlign: 'center', color: '#64748b', marginBottom: 24 }}>No orders yet.</div>
    ) : orders.map((o) => (
      <div key={o.orderId} className="card" style={{ padding: 0, overflow: 'hidden', marginBottom: 16 }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, padding: '14px 18px', background: '#f5f5f5' }}>
          <div>
            <span style={{ fontFamily: 'monospace', fontWeight: 700, color: '#1c1c1c' }}>{o.orderId}</span>
            <span style={{ color: '#64748b', fontSize: '0.82rem' }}> · {o.orderDate} · {o.channel === 'ONLINE' ? 'Online' : o.store}</span>
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
            <strong style={{ color: '#1c1c1c' }}>{formatMoney(o.totalEur)}</strong>
            {pill(o.status)}
          </div>
        </div>
        <table style={{ width: '100%', borderCollapse: 'collapse' }}>
          <tbody>
            {o.items.map((i) => (
              <tr key={i.sku} style={{ borderTop: '1px solid #e8ecf1', fontSize: '0.88rem' }}>
                <td style={td}><strong>{i.name}</strong><div style={{ color: '#64748b', fontSize: '0.75rem', fontFamily: 'monospace' }}>{i.sku}</div></td>
                <td style={{ ...td, color: '#64748b' }}>{i.colour} · {i.size}</td>
                <td style={{ ...td, fontWeight: 600 }}>{formatMoney(i.priceEur)}</td>
                <td style={{ ...td, textAlign: 'right' }}>{i.returnStatus === 'NONE' ? <span style={{ color: '#94a3b8', fontSize: '0.75rem' }}>—</span> : pill(i.returnStatus)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    ))}

    {/* B2B partner users: their organization's records (SwiftParcel pickups / Baltic franchise-store orders) */}
    {partnerRecords && (
      <div className="card" style={{ background: '#1c1c1c', color: 'white', marginTop: 24 }}>
        <h3 style={{ margin: '0 0 1rem', color: '#f28b98' }}>
          {member?.organization} · {partnerRecords[0]?.kind === 'FRANCHISE_ORDER' ? 'franchise store orders' : 'return pickups'}
        </h3>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(230px, 1fr))', gap: '1rem' }}>
          {partnerRecords.map((r) => (
            <div key={r.reference} style={{ padding: '1rem', background: 'rgba(255,255,255,0.1)', borderRadius: 10 }}>
              <strong style={{ fontFamily: 'monospace' }}>{r.reference}</strong>
              <div style={{ fontSize: '0.8rem', opacity: 0.85, margin: '4px 0 8px' }}>
                {r.customerName} · {r.city}<br />
                {r.items}<br />
                {formatMoney(r.amountEur)} · {r.date}
              </div>
              {pill(r.status)}
            </div>
          ))}
          {partnerRecords.length === 0 && <div style={{ opacity: 0.85 }}>Nothing for your organization yet.</div>}
        </div>
      </div>
    )}

    {/* Catalogue strip — buying happens through the assistant (OBO consent → placeOrder) */}
    {!partnerRecords && products.length > 0 && (
      <div className="card" style={{ border: '1px dashed #f28b98', marginTop: 24 }}>
        <h3 style={{ color: '#1c1c1c', marginTop: 0 }}>New in at Nordvik Studio</h3>
        <p style={{ color: '#64748b', fontSize: '0.82rem', marginTop: -6 }}>
          Ask the assistant: "Do you have the Linen Shirt in white, size M?" — then "buy it".
        </p>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(190px, 1fr))', gap: '0.75rem' }}>
          {products.map((p) => (
            <div key={p.sku} style={{ padding: '0.75rem', background: '#f5f5f5', borderRadius: 10 }}>
              <strong style={{ color: '#1c1c1c' }}>{p.name}</strong>
              <div style={{ fontSize: '0.78rem', color: '#64748b', marginTop: 2 }}>{p.colour} · {p.material}</div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginTop: 6, fontSize: '0.8rem' }}>
                <strong style={{ color: '#d6243a' }}>{formatMoney(p.priceEur)}</strong>
                <span style={{ color: '#64748b' }}>{inStock(p).length ? inStock(p).join(' ') : 'sold out'}</span>
              </div>
            </div>
          ))}
        </div>
      </div>
    )}
  </>);

  const returnsPage = (<>
    <div style={{ marginBottom: 12 }}>
      <h2 style={{ margin: 0, color: '#1c1c1c' }}>My Returns</h2>
      <p style={{ margin: '4px 0 0', color: '#64748b', fontSize: '0.82rem' }}>
        Returns started by you or the assistant. Online orders are collected by SwiftParcel Logistics; store purchases go back to any Nordvik store.
      </p>
    </div>
    <div className="card" style={{ padding: 0, overflow: 'auto', marginBottom: 24 }}>
      {returns && returns.length > 0 ? (
        <table style={{ width: '100%', borderCollapse: 'collapse' }}>
          <thead style={{ background: '#f5f5f5' }}>
            <tr style={{ textAlign: 'left', color: '#1c1c1c', fontSize: '0.85rem' }}>
              <th style={th}>Return</th><th style={th}>Order</th><th style={th}>Item</th><th style={th}>Reason</th>
              <th style={th}>Amount</th><th style={th}>Pickup</th><th style={th}>Status</th>
            </tr>
          </thead>
          <tbody>
            {returns.map((r) => (
              <tr key={r.returnId} style={{ borderBottom: '1px solid #e8ecf1', fontSize: '0.88rem' }}>
                <td style={{ ...td, fontFamily: 'monospace', color: '#1c1c1c', fontWeight: 600 }}>
                  {r.returnId}<div style={{ fontFamily: 'inherit', fontSize: '0.72rem', color: '#64748b', fontWeight: 400 }}>{r.submittedDate}</div>
                </td>
                <td style={{ ...td, fontFamily: 'monospace' }}>{r.orderId}</td>
                <td style={td}>{r.itemName}</td>
                <td style={{ ...td, color: '#64748b', fontSize: '0.82rem' }}>{reasonLabel[r.reason] || r.reason}<div>{r.description}</div></td>
                <td style={{ ...td, fontWeight: 'bold' }}>{formatMoney(r.amountEur)}</td>
                <td style={{ ...td, color: '#64748b', fontSize: '0.82rem' }}>{r.pickupBy}</td>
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
  </>);

  return (
    <div style={{
      display: 'flex', height: '100vh', overflow: 'hidden',
      background: 'linear-gradient(135deg, #faf7f5 0%, #f7f4f2 45%, #f5f5f5 100%)',
    }}>

      {/* Sidebar */}
      <div style={{
        width: 260, flexShrink: 0, background: '#fff',
        borderRight: '1px solid #ececec',
        display: 'flex', flexDirection: 'column',
        height: '100vh', overflowY: 'auto',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '20px 20px 16px' }}>
          <div style={{
            width: 34, height: 34, borderRadius: 9, flexShrink: 0,
            background: 'linear-gradient(135deg, #d6243a, #1c1c1c)',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(28,28,28,0.28)',
          }}>🛍️</div>
          <div>
            <div style={{ color: '#1c1c1c', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
              Nordvik Studio
            </div>
            <div style={{ color: '#737373', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
              Customer Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #ececec' }} />

        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#737373', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            My Account
          </div>
          {sections.map((item) => (
            <button key={item.id} onClick={() => { go(item.id); if (item.id === 'orders' || item.id === 'returns') loadData(); }} style={{
              width: '100%', display: 'flex', alignItems: 'center', gap: 10,
              padding: '9px 12px', margin: '1px 0', borderRadius: 8, border: 'none', cursor: 'pointer',
              textAlign: 'left', fontSize: '0.85rem', fontWeight: 600,
              color: section === item.id ? '#b81d31' : '#475569',
              background: section === item.id ? '#faf7f5' : 'transparent',
            }}>
              <span style={{ fontSize: '0.95rem' }}>{item.icon}</span>
              {item.label}
            </button>
          ))}
        </div>

        <div style={{ borderTop: '1px solid #ececec', padding: '14px 16px' }}>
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
          background: 'rgba(250,247,245,0.85)', backdropFilter: 'blur(10px)',
          borderBottom: '1px solid #ececec',
          padding: '14px 36px',
          display: 'flex', alignItems: 'center', justifyContent: 'space-between',
          flexShrink: 0,
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <div style={{
              background: '#fff', border: '1px solid #f1e6e8', borderRadius: 10,
              padding: '5px 14px', fontSize: '0.7rem', color: '#737373', fontWeight: 500,
            }}>
              Nordvik <span style={{ color: '#d4d4d4', margin: '0 4px' }}>/</span>
              <span style={{ color: '#1c1c1c', fontWeight: 700 }}>{sectionLabel}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#737373' }}>
              WSO2 API Platform · Nordvik Studio Demo
            </span>
          </div>
          <User>
            {(user) => (
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                {member?.memberId && (
                  <div title="Nordvik member ID" style={{
                    background: '#fdecef', border: '1px solid #f6c2ca', borderRadius: 20,
                    padding: '4px 14px', fontSize: '0.75rem', fontWeight: 600, color: '#9b1c2e', fontFamily: 'monospace',
                  }}>{member.memberId}</div>
                )}
                <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
                  {user.given_name || user.name?.givenName || user.username} {user.family_name || user.name?.familyName}
                </span>
                <div style={{
                  width: 30, height: 30, borderRadius: '50%',
                  background: 'linear-gradient(135deg, #d6243a, #1c1c1c)',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  color: '#fff', fontWeight: 700, fontSize: '0.75rem',
                  boxShadow: '0 2px 6px rgba(28,28,28,0.3)',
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
            {section === 'refunds' ? <RefundsWorkflow accessToken={accessToken} orders={orders} />
              : section === 'refunds-agent' ? <RefundsAgent accessToken={accessToken} orders={orders} />
              : section === 'returns' ? returnsPage : ordersPage}
          </div>
        </div>
      </div>

      {/* AI Chat Agent (OBO — delegated purchases and returns) */}
      {/* Hidden (not unmounted — keeps the chat and its tokens) on the workflow pages: the chat is a separate demo, and its
          fixed button covered the agent conversation's Send button. */}
      <div style={{ display: section === 'refunds' || section === 'refunds-agent' ? 'none' : undefined }}>
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      </div>
    </div>
  );
}

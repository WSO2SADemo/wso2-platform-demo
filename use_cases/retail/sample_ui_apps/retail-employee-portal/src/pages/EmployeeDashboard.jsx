import React, { useEffect, useState } from 'react';
import { useAsgardeo, User, SignOutButton } from '@asgardeo/react';
import OBOChatAgent from '../components/OBOChatAgent';
import TokenInfoPanel from '../components/TokenInfoPanel';
import config from '../config';
import { decodeJwt, curityLogout } from '../auth/curityAuth';
import GatewayToggle from '../components/GatewayToggle';
import IssueManagement from './IssueManagement';

// curitySession (optional): set when the user logged in via the "Login to workspace
// via Curity" button (auth/curityAuth.js). In that mode the Curity access token is
// used for every Platform Gateway call, user details come from Curity's ID token /
// userinfo, and the IS-only pieces (OBO chat agent: IS token exchange + consent) are hidden.
export default function EmployeeDashboard({ curitySession }) {
  const isCurity = !!curitySession;
  const { getAccessToken, getDecodedIdToken, isSignedIn, isLoading } = useAsgardeo();
  const curityUser = isCurity ? (decodeJwt(curitySession.idToken) || {}) : null;

  const [section, setSection] = useState("returns");   // sidebar: "returns" | "issues"
  const [issueAgent, setIssueAgent] = useState({ token: null, mcpUrl: "" });   // Issue management: the agent's GitHub MCP token
  const [searchTerm, setSearchTerm] = useState("");
  const [members, setMembers] = useState([]);
  const [returns, setReturns] = useState([]);
  const [listError, setListError] = useState("");

  const [hasPrivilegedAccess, setHasPrivilegedAccess] = useState(false);
  const [hasOrdinaryAccess, setHasOrdinaryAccess] = useState(false);
  const [isCheckingPermissions, setIsCheckingPermissions] = useState(true);

  const [accessToken, setAccessToken] = useState(null);
  const [oboToken, setOboToken] = useState(null);
  const [agentToken, setAgentToken] = useState(null);
  const [username, setUsername] = useState(null);

  // Modal state for a return status update: { id, label, owner, status, item, amount }
  const [showUpdateModal, setShowUpdateModal] = useState(false);
  const [updateTarget, setUpdateTarget] = useState(null);
  const [newStatus, setNewStatus] = useState("PENDING");

  // Result modal (success or error)
  const [showResultModal, setShowResultModal] = useState(false);
  const [resultIsError, setResultIsError] = useState(false);
  const [resultMessage, setResultMessage] = useState("");
  const [resultTitle, setResultTitle] = useState("");
  const [resultDetail, setResultDetail] = useState("");

  const parseJwt = (token) => {
    try {
      if (!token) return {};
      const base64Url = token.split('.')[1];
      const base64 = base64Url.replace(/-/g, '+').replace(/_/g, '/');
      const jsonPayload = decodeURIComponent(atob(base64).split('').map(c =>
        '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)
      ).join(''));
      return JSON.parse(jsonPayload);
    } catch (e) { return {}; }
  };

  const formatCurrency = (amount) =>
    new Intl.NumberFormat('en-IE', { style: 'currency', currency: 'EUR' }).format(amount);

  // Return statuses the mock backend accepts (mock_retail_backend/logic.bal updateReturn)
  const STATUSES = ['PENDING', 'APPROVED', 'REJECTED', 'REFUNDED'];
  const REASONS = { DAMAGED: 'Damaged', WRONG_ITEM: 'Wrong item', NOT_AS_DESCRIBED: 'Not as described', CHANGED_MIND: 'Changed mind' };

  // --- 1. AUTH & PERMISSION LOGIC ---
  useEffect(() => {
    if (!isCurity && (!isSignedIn || isLoading)) return;

    (async () => {
      try {
        const token = isCurity ? curitySession.accessToken : await getAccessToken();
        const idToken = isCurity ? (decodeJwt(curitySession.idToken) || {}) : await getDecodedIdToken();
        const parsedAccess = parseJwt(token);
        const scopeArray = (parsedAccess?.scope || "").split(" ");

        console.log(`[${isCurity ? 'Curity' : 'IS'}] ID Token claims:`, idToken);
        console.log('Access Token claims:', parsedAccess);
        console.log("Employee Scopes:", scopeArray);

        const userInfoRes = await fetch(isCurity ? config.curity.userinfoEndpoint : `${config.isBaseUrl}/oauth2/userinfo`, {
          headers: { 'Authorization': `Bearer ${token}` }
        });
        const userInfo = await userInfoRes.json();
        console.log('Userinfo claims:', userInfo);

        // See retail-customer-portal/CustomerDashboard.jsx for why email
        // must be preferred over `sub`/`username` — same backend, same
        // data_mappings.bal keying by email.
        const resolvedUsername = userInfo.email || idToken.email || userInfo.preferred_username || userInfo.username || idToken.username || idToken.sub || userInfo.sub || "Unknown User";
        sessionStorage.setItem('retail_username', resolvedUsername);
        setUsername(resolvedUsername);
        setAccessToken(token);
        // Current model's scopes (scripts/04-...sh): list_returns (employee
        // tier) and update_return (manager tier) — NOT "ordinary"/
        // "privileged", which were the old, retired two-tier model's scope
        // names and never actually granted by this tenant anymore. Left as
        // "ordinary"/"privileged" this dashboard 403'd Access Denied for
        // every real employee/manager login, silently, since the scope
        // check itself never threw — it just always evaluated false.
        const hasManagerAccess = scopeArray.some(s => s === "update_return");
        const hasEmployeeAccess = scopeArray.some(s => s === "list_returns");
        setHasOrdinaryAccess(hasEmployeeAccess || hasManagerAccess);
        setHasPrivilegedAccess(hasManagerAccess);

      } catch (error) {
        console.error('Error fetching permissions:', error);
        setHasOrdinaryAccess(false);
        setHasPrivilegedAccess(false);
      } finally {
        setIsCheckingPermissions(false);
      }
    })();
  }, [getAccessToken, isSignedIn, isLoading, getDecodedIdToken, isCurity, curitySession?.accessToken]);

  // Curity mode calls the Curity-protected internal API and lets the GATEWAY decide (the
  // order list is always requested, whatever the token's scopes), so a user
  // without list_returns sees the gateway's rejection rather than a portal-side block.
  const apiBase = isCurity ? config.curity.apiBase : config.agentApiBase;
  const tokenScopes = () => (parseJwt(accessToken)?.scope || "").split(" ").filter(Boolean);

  // --- 2. API CALLS: every customer's orders, and every return (PENDING first — allReturns in
  // mock_retail_backend/logic.bal). Polled every 5s so returns started by the customer
  // assistant show up without a manual refresh. ---
  const fetchAll = async () => {
    const get = (path) => fetch(`${apiBase}/retail/agent/${path}`, {
      method: 'GET', headers: { 'accept': '*/*', 'Authorization': `Bearer ${accessToken}` }
    });
    try {
      setListError("");
      const [o, r] = await Promise.all([get('orders'), get('returns')]);
      if (!o.ok) throw new Error(`HTTP ${o.status}`);
      setMembers(await o.json());
      if (r.ok) setReturns(await r.json());
    } catch (error) {
      console.error("Failed to fetch orders/returns:", error);
      // A gateway rejection (401/403) carries no CORS headers, so the browser
      // hides it and fetch throws a TypeError; an HTTP error surfaces as "HTTP nnn".
      setListError(error.message?.startsWith("HTTP")
        ? `The gateway returned ${error.message.replace("HTTP ", "")}.`
        : "The gateway rejected the request (the browser hides the status of a rejection, see the gateway log; JWT Auth answers 401).");
    }
  };
  useEffect(() => {
    if (!accessToken || (!isCurity && !hasOrdinaryAccess)) return;
    fetchAll();
    const intervalId = setInterval(fetchAll, 5000);
    return () => clearInterval(intervalId);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accessToken, hasOrdinaryAccess, isCurity, apiBase]);

  // One row per order item (with its customer)
  const itemRows = members.flatMap((m) => (m.orders || []).flatMap((o) => o.items.map((i) => ({
    ...i, orderId: o.orderId, orderDate: o.orderDate, channel: o.channel, store: o.store,
    username: m.username, fullName: m.fullName, memberId: m.memberId, city: m.city,
  }))));

  // --- 3. STATUS UPDATE LOGIC (returns — needs update_return, i.e. Store Finance) ---
  const initiateUpdate = (row) => {
    setResultTitle("");
    setResultDetail("");
    setUpdateTarget({ id: row.returnId, label: `Return ${row.returnId}`, owner: row.fullName, status: row.status,
      item: row.itemName, amount: row.amountEur });
    setNewStatus(row.status);
    setShowUpdateModal(true);
  };

  const confirmUpdate = async () => {
    if (!updateTarget) return;
    const t = updateTarget;
    const body = { returnId: t.id, status: newStatus };

    try {
      const response = await fetch(`${apiBase}/retail/agent/return/update`, {
        method: 'POST',
        headers: {
          'accept': '*/*',
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${accessToken}`
        },
        body: JSON.stringify(body)
      });

      const result = await response.json().catch(() => ({}));
      setShowUpdateModal(false);

      if (response.ok) {
        setReturns(returns.map((r) => (r.returnId === t.id ? { ...r, status: newStatus } : r)));
        fetchAll();
        setResultIsError(false);
        setResultMessage(result.message || `${t.label} updated to ${newStatus}.`);
      } else {
        setResultIsError(true);
        setResultMessage(result.message || result.description || `Error ${response.status}: Failed to update ${t.label}.`);
      }
      setShowResultModal(true);

    } catch (error) {
      console.error("Status update error:", error);
      setShowUpdateModal(false);
      setResultIsError(true);
      // platform-gw's jwt-auth rejects a token without update_return with an
      // ImmediateResponse 401 that skips the cors policy, so the browser
      // never sees that 401 — fetch just throws a TypeError, same as a real
      // network failure. Tell the two apart by the token's own scopes; the
      // detail line is reconstructed, the actual gateway body is
      // {"error":"Unauthorized","message":"Authentication failed"}.
      if (isCurity) {
        // Curity mode (DemoRetailInternalAPI): the rejecting gateway policy is
        // JWT Auth or, once attached, the OPA policy; the browser cannot tell which.
        setResultTitle("Update denied by the gateway");
        setResultMessage(`The Platform gateway rejected the update of ${t.label}.`);
        setResultDetail(`Token scopes [${tokenScopes().join(", ")}]. Rejected by a gateway policy (JWT Auth or OPA); see the gateway log or docker logs opa for the decision.`);
      } else if (!hasPrivilegedAccess) {
        const granted = (parseJwt(accessToken)?.scope || "").split(" ").filter(Boolean);
        setResultTitle("Access denied, login as Store Finance");
        setResultMessage("Updating a return status requires the Store Finance (manager) role.");
        setResultDetail(`Gateway: 401 Unauthorized — token scopes [${granted.join(", ")}] do not include required scope "update_return".`);
      } else {
        setResultMessage("Network error: Could not reach the gateway.");
      }
      setShowResultModal(true);
    }
  };

  const signOutStyle = {
    width: '100%', background: '#fff', border: '1px solid #fecdd3',
    borderRadius: 8, padding: '9px 14px', cursor: 'pointer',
    color: '#e11d48', fontSize: '0.8rem', fontWeight: 600,
    display: 'flex', alignItems: 'center', gap: 8, justifyContent: 'center',
  };

  const renderUserBadge = (user) => (
    <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
      {!isCheckingPermissions && (
        <div style={{
          background: hasPrivilegedAccess ? '#dcfce7' : hasOrdinaryAccess ? '#faf7f5' : '#fee2e2',
          border: `1px solid ${hasPrivilegedAccess ? '#bbf7d0' : hasOrdinaryAccess ? '#f1e6e8' : '#fecaca'}`,
          borderRadius: 20, padding: '4px 14px',
          fontSize: '0.75rem', fontWeight: 600,
          color: hasPrivilegedAccess ? '#166534' : hasOrdinaryAccess ? '#075985' : '#991b1b',
        }}>
          {hasPrivilegedAccess ? '✓ STORE FINANCE' : hasOrdinaryAccess ? '✓ RETURNS AGENT' : '⚠ RESTRICTED'}
        </div>
      )}
      <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
        {user.given_name || user.username || user.preferred_username} {user.family_name}
      </span>
      <div style={{
        width: 30, height: 30, borderRadius: '50%',
        background: 'linear-gradient(135deg, #d6243a, #1c1c1c)',
        display: 'flex', alignItems: 'center', justifyContent: 'center',
        color: '#fff', fontWeight: 700, fontSize: '0.75rem',
        boxShadow: '0 2px 6px rgba(28,28,28,0.3)',
      }}>{(user.given_name || user.username || user.preferred_username || 'U').charAt(0).toUpperCase()}</div>
    </div>
  );

  const getStatusStyle = (status) => ({
    APPROVED:         { background: '#dcfce7', color: '#166534' },
    REFUNDED:         { background: '#dcfce7', color: '#166534' },
    REJECTED:         { background: '#fee2e2', color: '#991b1b' },
    RETURN_REJECTED:  { background: '#fee2e2', color: '#991b1b' },
    RETURN_REQUESTED: { background: '#fef9c3', color: '#854d0e' },
    RETURNED:         { background: '#f1f5f9', color: '#475569' },
    PENDING:          { background: '#f1e6e8', color: '#075985' },
  }[status] || { background: '#f1f5f9', color: '#475569' });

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
        {/* Logo */}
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
              Employee Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #ececec' }} />

        {/* Nav */}
        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#737373', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            Workspace
          </div>
          {[{ id: 'returns', icon: '↩️', label: 'Orders & Returns' }, { id: 'issues', icon: '🐞', label: 'Issue management' }].map((item) => (
            <button key={item.id} onClick={() => setSection(item.id)} style={{
              width: '100%', display: 'flex', alignItems: 'center', gap: 10, border: 'none', cursor: 'pointer',
              padding: '9px 12px', margin: '1px 0', borderRadius: 8,
              textAlign: 'left', fontSize: '0.85rem', fontWeight: 600,
              color: section === item.id ? '#b81d31' : '#525252',
              background: section === item.id ? '#faf7f5' : 'transparent',
            }}>
              <span style={{ fontSize: '0.95rem' }}>{item.icon}</span>
              {item.label}
            </button>
          ))}
        </div>

        {/* Sign out */}
        <div style={{ borderTop: '1px solid #ececec', padding: '14px 16px' }}>
          <GatewayToggle />
          {isCurity && (
            <div style={{ fontSize: '0.68rem', color: '#737373', textAlign: 'center', marginBottom: 8 }}>
              Signed in via <strong style={{ color: '#1c1c1c' }}>Curity</strong>
            </div>
          )}
          {isCurity ? (
            <button onClick={() => curityLogout()} style={signOutStyle}>⏻ Log Out</button>
          ) : (
            <SignOutButton style={signOutStyle}>⏻ Log Out</SignOutButton>
          )}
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
              <span style={{ color: '#1c1c1c', fontWeight: 700 }}>{section === 'issues' ? 'Issue management' : <>Orders &amp; Returns</>}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#737373' }}>
              WSO2 API Platform · Nordvik Studio Demo
            </span>
          </div>
          {isCurity ? renderUserBadge(curityUser) : <User>{(user) => renderUserBadge(user)}</User>}
        </div>

        <div style={{ flex: 1, display: 'flex', minHeight: 0 }}>
          {/* Token Info Panel — left side, next to the nav sidebar (see
              retail-customer-portal's TokenInfoPanel.jsx for the pattern) */}
          <div style={{ padding: '20px 0 20px 20px' }}>
            <TokenInfoPanel accessToken={accessToken} oboToken={oboToken} isCurity={isCurity}
              agentToken={section === 'issues' ? issueAgent.token : agentToken}
              issueMode={section === 'issues'} issueMcpUrl={issueAgent.mcpUrl} />
          </div>

          {/* Main Content */}
          <div style={{ flex: 1, padding: '20px 40px 40px 20px', overflowY: 'auto' }}>

            {section === 'issues' ? (
              <IssueManagement accessToken={accessToken} onAgentToken={setIssueAgent} />
            ) : isCheckingPermissions ? (
              <div style={{ textAlign: 'center', marginTop: '100px', color: '#64748b' }}>Checking permissions...</div>
            ) : isCurity && listError ? (
              <div style={{ textAlign: 'center', marginTop: '100px', padding: '40px', background: '#fff1f2', borderRadius: '12px', border: '1px solid #fda4af' }}>
                <div style={{ fontSize: '3rem', marginBottom: '10px' }}>🚫</div>
                <h2 style={{ color: '#9f1239', margin: 0 }}>Order list denied by the gateway</h2>
                <p style={{ color: '#64748b', marginTop: '10px' }}>{listError}</p>
                <p style={{ color: '#64748b', marginTop: '6px', fontSize: '0.85rem' }}>
                  GET /retail/agent/orders requires scope <code>list_returns</code>. Token scopes: [{tokenScopes().join(", ")}]
                </p>
              </div>
            ) : (hasOrdinaryAccess || isCurity) ? (
              <div style={{ display: 'flex', flexDirection: 'column', gap: '24px', height: '100%' }}>

            {/* Top half: Returns (every return, PENDING first) — Store Finance changes the status */}
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '16px' }}>
                <div>
                  <h2 style={{ margin: 0, color: '#1c1c1c' }}>Returns</h2>
                  <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                    {isCurity
                      ? <>The internal API on the Platform gateway, called with your Curity token.</>
                      : <>Every return, pending ones first. Check the amount against the price paid on the order before approving.
                        Return refunds started in the portal's Returns (Standard / Agent) tabs are decided in the ICP task inbox.</>}
                  </p>
                </div>
                <input
                  type="text"
                  placeholder="🔍 Search customer, member id, order, return or item..."
                  onChange={(e) => setSearchTerm(e.target.value)}
                  style={{ width: '340px' }}
                />
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#faf7f5' }}>
                    <tr style={{ textAlign: 'left', color: '#1c1c1c', fontSize: '0.88rem' }}>
                      <th style={{ padding: '14px 18px' }}>Return</th><th style={{ padding: '14px 18px' }}>Customer</th><th style={{ padding: '14px 18px' }}>Order / item</th><th style={{ padding: '14px 18px' }}>Reason</th><th style={{ padding: '14px 18px' }}>Amount</th><th style={{ padding: '14px 18px' }}>Pickup</th><th style={{ padding: '14px 18px' }}>Status</th><th style={{ padding: '14px 18px', textAlign: 'right' }}>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {returns
                      .filter((r) => [r.fullName, r.username, r.memberId, r.orderId, r.returnId, r.itemName].some((v) => v?.toLowerCase().includes(searchTerm.toLowerCase())))
                      .map((r) => (
                        <tr key={r.returnId} style={{ borderBottom: '1px solid #f1e6e8', fontSize: '0.88rem' }}>
                          <td style={{ padding: '14px 18px', fontFamily: 'monospace', color: '#1c1c1c', fontWeight: '600' }}>
                            {r.returnId}
                            <div style={{ fontFamily: 'inherit', color: '#64748b', fontSize: '0.72rem', fontWeight: 400 }}>{r.submittedDate}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>
                            <div style={{ fontWeight: 600 }}>{r.fullName}</div>
                            <div style={{ color: '#64748b', fontSize: '0.78rem' }}><span style={{ fontFamily: 'monospace' }}>{r.memberId}</span> · {r.username}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>
                            <span style={{ fontFamily: 'monospace' }}>{r.orderId}</span>
                            <div style={{ color: '#64748b', fontSize: '0.78rem' }}>{r.itemName}</div>
                          </td>
                          <td style={{ padding: '14px 18px', color: '#64748b', fontSize: '0.8rem', maxWidth: 280 }}>
                            <strong>{REASONS[r.reason] || r.reason}</strong><div>{r.description}</div>
                          </td>
                          <td style={{ padding: '14px 18px', fontWeight: 'bold' }}>{formatCurrency(r.amountEur)}</td>
                          <td style={{ padding: '14px 18px', color: '#64748b', fontSize: '0.8rem' }}>{r.pickupBy}</td>
                          <td style={{ padding: '14px 18px' }}>
                            <span style={{
                              padding: '4px 12px', borderRadius: '20px', fontSize: '0.78rem', fontWeight: 'bold', whiteSpace: 'nowrap',
                              ...getStatusStyle(r.status)
                            }}>{r.status}</span>
                          </td>
                          <td style={{ padding: '14px 18px', textAlign: 'right' }}>
                            <button
                              onClick={() => initiateUpdate(r)}
                              style={{
                                background: '#1c1c1c', color: 'white', border: 'none',
                                padding: '7px 14px', borderRadius: '8px', cursor: 'pointer', fontWeight: '600', fontSize: '0.85rem'
                              }}
                            >
                              Update
                            </button>
                          </td>
                        </tr>
                      ))}
                  </tbody>
                </table>
                {returns.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No returns found.</div>
                )}
              </div>
            </div>

            {/* Bottom half: every customer's order items (read-only — the receipts) */}
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ marginBottom: '16px' }}>
                <h2 style={{ margin: 0, color: '#1c1c1c' }}>Customer Orders</h2>
                <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                  Every order line with the price paid and its return status — the receipts returns are checked against.
                </p>
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#faf7f5' }}>
                    <tr style={{ textAlign: 'left', color: '#1c1c1c', fontSize: '0.88rem' }}>
                      <th style={{ padding: '14px 18px' }}>Order</th><th style={{ padding: '14px 18px' }}>Customer</th><th style={{ padding: '14px 18px' }}>Item</th><th style={{ padding: '14px 18px' }}>Size</th><th style={{ padding: '14px 18px' }}>Price paid</th><th style={{ padding: '14px 18px' }}>Where</th><th style={{ padding: '14px 18px' }}>Return status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {itemRows
                      .filter((c) => [c.fullName, c.username, c.memberId, c.orderId, c.name, c.city].some((v) => v?.toLowerCase().includes(searchTerm.toLowerCase())))
                      .map((c) => (
                        <tr key={c.orderId + c.sku} style={{ borderBottom: '1px solid #f1e6e8', fontSize: '0.88rem' }}>
                          <td style={{ padding: '14px 18px', fontFamily: 'monospace', color: '#1c1c1c', fontWeight: '600' }}>
                            {c.orderId}
                            <div style={{ fontFamily: 'inherit', color: '#64748b', fontSize: '0.72rem', fontWeight: 400 }}>{c.orderDate}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>
                            <div style={{ fontWeight: 600 }}>{c.fullName}</div>
                            <div style={{ color: '#64748b', fontSize: '0.78rem' }}><span style={{ fontFamily: 'monospace' }}>{c.memberId}</span> · {c.city}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>{c.name}<div style={{ color: '#64748b', fontSize: '0.75rem' }}>{c.colour} · <span style={{ fontFamily: 'monospace' }}>{c.sku}</span></div></td>
                          <td style={{ padding: '14px 18px' }}>{c.size}</td>
                          <td style={{ padding: '14px 18px', fontWeight: 'bold' }}>{formatCurrency(c.priceEur)}</td>
                          <td style={{ padding: '14px 18px', color: '#64748b', fontSize: '0.8rem' }}>{c.channel === 'ONLINE' ? 'Online' : c.store}</td>
                          <td style={{ padding: '14px 18px' }}>
                            {c.returnStatus === 'NONE' ? <span style={{ color: '#94a3b8' }}>—</span> : (
                              <span style={{ padding: '4px 12px', borderRadius: '20px', fontSize: '0.75rem', fontWeight: 'bold', whiteSpace: 'nowrap', ...getStatusStyle(c.returnStatus) }}>
                                {c.returnStatus.replaceAll('_', ' ')}
                              </span>
                            )}
                          </td>
                        </tr>
                      ))}
                  </tbody>
                </table>
                {itemRows.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No orders found.</div>
                )}
              </div>
            </div>

          </div>
        ) : (
          <div style={{ textAlign: 'center', marginTop: '100px', padding: '40px', background: '#fff1f2', borderRadius: '12px', border: '1px solid #fda4af' }}>
            <div style={{ fontSize: '3rem', marginBottom: '10px' }}>🚫</div>
            <h2 style={{ color: '#9f1239', margin: 0 }}>Access Denied</h2>
            <p style={{ color: '#64748b', marginTop: '10px' }}>You do not have the required permissions to view this portal.</p>
          </div>
        )}
          </div>
        </div>
      </div>

      {/* AI Chat Agent (OBO — delegated return status updates). Needed
          here specifically for managers: nvk_manager_obo_role grants
          update_return to the same RetailAgentServiceApp audience the
          OBO exchange issues its token under (see
          scripts/asgardeo-authz-model.md) — but that's meaningless if
          there's no UI in this portal to ever trigger the consent flow.
          Rendered unconditionally (not gated on hasPrivilegedAccess) to
          match the customer portal's pattern; a non-manager employee can
          open it, but consenting won't grant update_return since they
          aren't in nvk_manager group — same as the customer portal
          showing this to every signed-in user regardless of role. */}
      {/* Hidden for Curity logins: the OBO flow is an IS token exchange + IS consent. */}
      {!isCurity && section === 'returns' && (
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      )}

      {/* MODAL: Update return status */}
      {showUpdateModal && updateTarget && (
        <div style={{
          position: 'fixed', top: 0, left: 0, right: 0, bottom: 0,
          backgroundColor: 'rgba(0,0,0,0.5)', zIndex: 1000,
          display: 'flex', justifyContent: 'center', alignItems: 'center', backdropFilter: 'blur(4px)'
        }}>
          <div style={{
            backgroundColor: 'white', padding: '30px', borderRadius: '16px', width: '420px',
            boxShadow: '0 20px 25px -5px rgba(0,0,0,0.1)'
          }}>
            <h3 style={{ color: '#1f2937', marginTop: 0 }}>Update Return Status</h3>
            <p style={{ color: '#6b7280', marginBottom: '20px' }}>
              <strong style={{ color: '#1c1c1c', fontFamily: 'monospace' }}>{updateTarget.label}</strong>
              {' '}— {updateTarget.owner}: {updateTarget.item}, <strong>{formatCurrency(updateTarget.amount)}</strong>
            </p>
            <label style={{ display: 'block', fontSize: '0.9rem', color: '#374151', marginBottom: '8px', fontWeight: '600' }}>
              New Status
            </label>
            <select
              value={newStatus}
              onChange={(e) => setNewStatus(e.target.value)}
              style={{
                width: '100%', padding: '10px 12px', borderRadius: '8px',
                border: '1px solid #d1d5db', fontSize: '0.95rem', marginBottom: '24px'
              }}
            >
              {STATUSES.map((st) => <option key={st} value={st}>{st}</option>)}
            </select>
            <div style={{ display: 'flex', gap: '12px', justifyContent: 'flex-end' }}>
              <button onClick={() => setShowUpdateModal(false)} style={{
                padding: '10px 20px', borderRadius: '8px', border: '1px solid #d1d5db',
                background: 'white', color: '#374151', cursor: 'pointer', fontWeight: '600'
              }}>Cancel</button>
              <button onClick={confirmUpdate} style={{
                padding: '10px 20px', borderRadius: '8px', border: 'none',
                background: '#1c1c1c', color: 'white', cursor: 'pointer', fontWeight: '600'
              }}>Confirm Update</button>
            </div>
          </div>
        </div>
      )}

      {/* MODAL: Result (Success or Error) */}
      {showResultModal && (
        <div style={{
          position: 'fixed', top: 0, left: 0, right: 0, bottom: 0,
          backgroundColor: 'rgba(0,0,0,0.5)', zIndex: 1000,
          display: 'flex', justifyContent: 'center', alignItems: 'center', backdropFilter: 'blur(4px)'
        }}>
          <div style={{
            backgroundColor: 'white', padding: '30px', borderRadius: '16px', width: '420px',
            textAlign: 'center', boxShadow: '0 20px 25px -5px rgba(0,0,0,0.1)',
            borderTop: `6px solid ${resultIsError ? '#dc2626' : '#16a34a'}`
          }}>
            <div style={{ fontSize: '3rem', marginBottom: '10px' }}>{resultIsError ? '❌' : '✅'}</div>
            <h3 style={{ color: resultIsError ? '#dc2626' : '#16a34a', marginTop: 0 }}>
              {resultTitle || (resultIsError ? 'Update Failed' : 'Update Successful')}
            </h3>
            <p style={{ color: '#4b5563', lineHeight: '1.5' }}>{resultMessage}</p>
            {resultDetail && (
              <p style={{
                color: '#991b1b', background: '#fef2f2', border: '1px solid #fecaca', borderRadius: '8px',
                padding: '10px', fontFamily: 'monospace', fontSize: '0.8rem', textAlign: 'left', wordBreak: 'break-word'
              }}>{resultDetail}</p>
            )}
            <button
              onClick={() => setShowResultModal(false)}
              style={{
                marginTop: '20px', padding: '10px 25px', borderRadius: '8px', border: 'none',
                background: resultIsError ? '#dc2626' : '#16a34a',
                color: 'white', cursor: 'pointer', fontWeight: '600', width: '100%', fontSize: '1rem'
              }}
            >
              Close
            </button>
          </div>
        </div>
      )}

    </div>
  );
}

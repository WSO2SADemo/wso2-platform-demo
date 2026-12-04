import React, { useEffect, useState } from 'react';
import { useAsgardeo, User, SignOutButton } from '@asgardeo/react';
import OBOChatAgent from '../components/OBOChatAgent';
import TokenInfoPanel from '../components/TokenInfoPanel';
import config from '../config';
import { decodeJwt, curityLogout } from '../auth/curityAuth';
import GatewayToggle from '../components/GatewayToggle';

// curitySession (optional): set when the user logged in via the "Login to workspace
// via Curity" button (auth/curityAuth.js). In that mode the Curity access token is
// used for every Platform Gateway call, user details come from Curity's ID token /
// userinfo, and the IS-only pieces (OBO chat agent: IS token exchange + consent) are hidden.
export default function EmployeeDashboard({ curitySession }) {
  const isCurity = !!curitySession;
  const { getAccessToken, getDecodedIdToken, isSignedIn, isLoading } = useAsgardeo();
  const curityUser = isCurity ? (decodeJwt(curitySession.idToken) || {}) : null;

  const [searchTerm, setSearchTerm] = useState("");
  const [retailpayers, setRetailpayers] = useState([]);
  const [refunds, setRefunds] = useState([]);
  const [listError, setListError] = useState("");

  const [hasPrivilegedAccess, setHasPrivilegedAccess] = useState(false);
  const [hasOrdinaryAccess, setHasOrdinaryAccess] = useState(false);
  const [isCheckingPermissions, setIsCheckingPermissions] = useState(true);

  const [accessToken, setAccessToken] = useState(null);
  const [oboToken, setOboToken] = useState(null);
  const [agentToken, setAgentToken] = useState(null);
  const [username, setUsername] = useState(null);

  // Modal state for a status update: { kind: 'assessment' | 'refund', id, label, owner, status }
  const [showUpdateModal, setShowUpdateModal] = useState(false);
  const [updateTarget, setUpdateTarget] = useState(null);
  const [newStatus, setNewStatus] = useState("ACTIVE");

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

  // Statuses the mock backend accepts (mock_retail_backend/logic.bal ASSESSMENT_STATUSES / REFUND_STATUSES)
  const STATUSES = {
    assessment: ['OPEN', 'OVERDUE', 'PAYMENT_PLAN', 'DISPUTED', 'REFUND_DUE', 'SETTLED'],
    refund: ['PENDING', 'APPROVED', 'REJECTED', 'PAID'],
  };
  const UPDATE_PATH = { assessment: 'assessment/update', refund: 'refund/update' };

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
        // Current model's scopes (scripts/04-...sh): list_assessments (employee
        // tier) and update_assessment (manager tier) — NOT "ordinary"/
        // "privileged", which were the old, retired two-tier model's scope
        // names and never actually granted by this tenant anymore. Left as
        // "ordinary"/"privileged" this dashboard 403'd Access Denied for
        // every real employee/manager login, silently, since the scope
        // check itself never threw — it just always evaluated false.
        const hasManagerAccess = scopeArray.some(s => s === "update_assessment");
        const hasEmployeeAccess = scopeArray.some(s => s === "list_assessments");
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

  // Curity mode calls DemoRetailInternalAPI and lets the GATEWAY decide (the
  // retailpayer list is always requested, whatever the token's scopes), so a user
  // without list_assessments sees the gateway's rejection rather than a portal-side block.
  const apiBase = isCurity ? config.curity.apiBase : config.agentApiBase;
  const tokenScopes = () => (parseJwt(accessToken)?.scope || "").split(" ").filter(Boolean);

  // --- 2. API CALL: Fetch retailpayers (every retailpayer with their returns and assessments) ---
  useEffect(() => {
    if (!accessToken || (!isCurity && !hasOrdinaryAccess)) return;

    const fetchRetailpayers = async () => {
      try {
        setListError("");
        const response = await fetch(`${apiBase}/retail/agent/retailpayers`, {
          method: 'GET',
          headers: { 'accept': '*/*', 'Authorization': `Bearer ${accessToken}` }
        });

        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        setRetailpayers(await response.json());
      } catch (error) {
        console.error("Failed to fetch retailpayers:", error);
        // A gateway rejection (401/403) carries no CORS headers, so the browser
        // hides it and fetch throws a TypeError; an HTTP error surfaces as "HTTP nnn".
        setListError(error.message?.startsWith("HTTP")
          ? `The gateway returned ${error.message.replace("HTTP ", "")}.`
          : "The gateway rejected the request (the browser hides the status of a rejection, see the gateway log; JWT Auth answers 401).");
      }
    };
    fetchRetailpayers();
  }, [accessToken, hasOrdinaryAccess, isCurity, apiBase]);

  // --- 2b. API CALL: Fetch refund requests (all statuses, PENDING first — see
  // allRefunds in mock_retail_backend/logic.bal). Polled every 5s so requests
  // created by the retailpayer assistant show up without a manual refresh.
  // Not in Curity mode: DemoRetailInternalAPI is only the retailpayer/assessment part. ---
  const fetchRefunds = async () => {
    try {
      const response = await fetch(`${config.agentApiBase}/retail/agent/refunds`, {
        method: 'GET',
        headers: { 'accept': '*/*', 'Authorization': `Bearer ${accessToken}` }
      });
      if (!response.ok) throw new Error(`API Error: ${response.status}`);
      setRefunds(await response.json());
    } catch (error) {
      console.error("Failed to fetch refunds:", error);
    }
  };
  useEffect(() => {
    if (!accessToken || !hasOrdinaryAccess || isCurity) return;
    fetchRefunds();
    const intervalId = setInterval(fetchRefunds, 5000);
    return () => clearInterval(intervalId);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accessToken, hasOrdinaryAccess, isCurity]);

  // One row per assessment (with its retailpayer)
  const assessmentRows = retailpayers.flatMap((t) => (t.assessments || []).map((a) => ({
    ...a, username: t.username, fullName: t.fullName, tin: t.tin, retailpayerType: t.retailpayerType,
    retailpayerStatus: t.status, city: t.city,
  })));

  // --- 3. STATUS UPDATE LOGIC (assessments and refunds — both need update_assessment) ---
  const initiateUpdate = (kind, row) => {
    setResultTitle("");
    setResultDetail("");
    setUpdateTarget(kind === 'assessment'
      ? { kind, id: row.assessmentId, label: `Assessment ${row.assessmentId}`, owner: row.fullName, status: row.status }
      : { kind, id: row.refundId, label: `Refund ${row.refundId}`, owner: row.fullName, status: row.status });
    setNewStatus(row.status);
    setShowUpdateModal(true);
  };

  const confirmUpdate = async () => {
    if (!updateTarget) return;
    const t = updateTarget;
    const body = t.kind === 'assessment' ? { assessmentId: t.id, status: newStatus } : { refundId: t.id, status: newStatus };

    try {
      const response = await fetch(`${t.kind === 'assessment' ? apiBase : config.agentApiBase}/retail/agent/${UPDATE_PATH[t.kind]}`, {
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
        if (t.kind === 'assessment') {
          setRetailpayers(retailpayers.map((tp) => ({
            ...tp, assessments: (tp.assessments || []).map((a) => (a.assessmentId === t.id ? { ...a, status: newStatus } : a)),
          })));
        } else {
          setRefunds(refunds.map((r) => (r.refundId === t.id ? { ...r, status: newStatus } : r)));
        }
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
      // platform-gw's jwt-auth rejects a token without update_assessment with an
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
        setResultTitle("Access denied, login as manager");
        setResultMessage(`Updating a ${t.kind} status requires the supervisor (manager) role.`);
        setResultDetail(`Gateway: 401 Unauthorized — token scopes [${granted.join(", ")}] do not include required scope "update_assessment".`);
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
          background: hasPrivilegedAccess ? '#dcfce7' : hasOrdinaryAccess ? '#f0f9ff' : '#fee2e2',
          border: `1px solid ${hasPrivilegedAccess ? '#bbf7d0' : hasOrdinaryAccess ? '#e0f2fe' : '#fecaca'}`,
          borderRadius: 20, padding: '4px 14px',
          fontSize: '0.75rem', fontWeight: 600,
          color: hasPrivilegedAccess ? '#166534' : hasOrdinaryAccess ? '#075985' : '#991b1b',
        }}>
          {hasPrivilegedAccess ? '✓ SUPERVISOR' : hasOrdinaryAccess ? '✓ AGENT' : '⚠ RESTRICTED'}
        </div>
      )}
      <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
        {user.given_name || user.username || user.preferred_username} {user.family_name}
      </span>
      <div style={{
        width: 30, height: 30, borderRadius: '50%',
        background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
        display: 'flex', alignItems: 'center', justifyContent: 'center',
        color: '#fff', fontWeight: 700, fontSize: '0.75rem',
        boxShadow: '0 2px 6px rgba(30,58,95,0.3)',
      }}>{(user.given_name || user.username || user.preferred_username || 'U').charAt(0).toUpperCase()}</div>
    </div>
  );

  const getStatusStyle = (status) => ({
    SETTLED:        { background: '#dcfce7', color: '#166534' },
    REFUND_DUE:     { background: '#dcfce7', color: '#166534' },
    APPROVED:       { background: '#dcfce7', color: '#166534' },
    PAID:           { background: '#dcfce7', color: '#166534' },
    OVERDUE:        { background: '#fee2e2', color: '#991b1b' },
    REJECTED:       { background: '#fee2e2', color: '#991b1b' },
    DISPUTED:       { background: '#fef9c3', color: '#854d0e' },
    PAYMENT_PLAN:   { background: '#fef9c3', color: '#854d0e' },
    OPEN:           { background: '#e0f2fe', color: '#075985' },
    PENDING:        { background: '#e0f2fe', color: '#075985' },
  }[status] || { background: '#f1f5f9', color: '#475569' });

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
        {/* Logo */}
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '20px 20px 16px' }}>
          <div style={{
            width: 34, height: 34, borderRadius: 9, flexShrink: 0,
            background: 'linear-gradient(135deg, #c9a227, #1e3a5f)',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: '1.05rem', boxShadow: '0 2px 6px rgba(30,58,95,0.28)',
          }}>☀️</div>
          <div>
            <div style={{ color: '#1e3a5f', fontWeight: 700, fontSize: '1rem', letterSpacing: '-0.01em', lineHeight: 1.2 }}>
              Nordvik Studio
            </div>
            <div style={{ color: '#64809b', fontSize: '0.68rem', marginTop: 1, letterSpacing: '0.06em', textTransform: 'uppercase' }}>
              Employee Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #e0eef7' }} />

        {/* Nav */}
        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#64809b', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            Workspace
          </div>
          <div style={{
            width: '100%', display: 'flex', alignItems: 'center', gap: 10,
            padding: '9px 12px', margin: '1px 0', borderRadius: 8,
            textAlign: 'left', color: '#0369a1', fontSize: '0.85rem', fontWeight: 600,
            background: '#f0f9ff',
          }}>
            <span style={{ fontSize: '0.95rem' }}>🏛️</span>
            Retailpayer Operations
          </div>
        </div>

        {/* Sign out */}
        <div style={{ borderTop: '1px solid #e0eef7', padding: '14px 16px' }}>
          <GatewayToggle />
          {isCurity && (
            <div style={{ fontSize: '0.68rem', color: '#64809b', textAlign: 'center', marginBottom: 8 }}>
              Signed in via <strong style={{ color: '#1e3a5f' }}>Curity</strong>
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
              <span style={{ color: '#1e3a5f', fontWeight: 700 }}>Retailpayer Operations</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#64809b' }}>
              WSO2 API Platform · Nordvik Studio Demo
            </span>
          </div>
          {isCurity ? renderUserBadge(curityUser) : <User>{(user) => renderUserBadge(user)}</User>}
        </div>

        <div style={{ flex: 1, display: 'flex', minHeight: 0 }}>
          {/* Token Info Panel — left side, next to the nav sidebar (see
              retail-customer-portal's TokenInfoPanel.jsx for the pattern) */}
          <div style={{ padding: '20px 0 20px 20px' }}>
            <TokenInfoPanel accessToken={accessToken} oboToken={oboToken} agentToken={agentToken} isCurity={isCurity} />
          </div>

          {/* Main Content */}
          <div style={{ flex: 1, padding: '20px 40px 40px 20px', overflowY: 'auto' }}>

            {isCheckingPermissions ? (
              <div style={{ textAlign: 'center', marginTop: '100px', color: '#64748b' }}>Checking permissions...</div>
            ) : isCurity && listError ? (
              <div style={{ textAlign: 'center', marginTop: '100px', padding: '40px', background: '#fff1f2', borderRadius: '12px', border: '1px solid #fda4af' }}>
                <div style={{ fontSize: '3rem', marginBottom: '10px' }}>🚫</div>
                <h2 style={{ color: '#9f1239', margin: 0 }}>Retailpayer list denied by the gateway</h2>
                <p style={{ color: '#64748b', marginTop: '10px' }}>{listError}</p>
                <p style={{ color: '#64748b', marginTop: '6px', fontSize: '0.85rem' }}>
                  GET /retail/agent/retailpayers requires scope <code>list_assessments</code>. Token scopes: [{tokenScopes().join(", ")}]
                </p>
              </div>
            ) : (hasOrdinaryAccess || isCurity) ? (
              <div style={{ display: 'flex', flexDirection: 'column', gap: '24px', height: '100%' }}>

            {/* Top half: Assessments (one row per assessment, with its retailpayer) */}
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '16px' }}>
                <div>
                  <h2 style={{ margin: 0, color: '#1e3a5f' }}>Retailpayer Assessments</h2>
                  <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                    {isCurity
                      ? <>DemoRetailInternalAPI on the Platform gateway, called with your Curity token.</>
                      : 'Every assessment notice with its retailpayer, balance and status. Supervisors can change the status.'}
                  </p>
                </div>
                <input
                  type="text"
                  placeholder="🔍 Search retailpayer, email, TIN or assessment..."
                  onChange={(e) => setSearchTerm(e.target.value)}
                  style={{ width: '320px' }}
                />
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0f9ff' }}>
                    <tr style={{ textAlign: 'left', color: '#1e3a5f', fontSize: '0.88rem' }}>
                      <th style={{ padding: '14px 18px' }}>Assessment</th>
                      <th style={{ padding: '14px 18px' }}>Retailpayer</th>
                      <th style={{ padding: '14px 18px' }}>Year</th>
                      <th style={{ padding: '14px 18px' }}>What it says</th>
                      <th style={{ padding: '14px 18px' }}>Balance</th>
                      <th style={{ padding: '14px 18px' }}>Due</th>
                      <th style={{ padding: '14px 18px' }}>Status</th>
                      <th style={{ padding: '14px 18px', textAlign: 'right' }}>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {assessmentRows
                      .filter((c) => [c.fullName, c.username, c.tin, c.assessmentId, c.city].some((v) => v?.toLowerCase().includes(searchTerm.toLowerCase())))
                      .map((c) => (
                        <tr key={c.assessmentId + c.username} style={{ borderBottom: '1px solid #e0f2fe', fontSize: '0.88rem' }}>
                          <td style={{ padding: '14px 18px', fontFamily: 'monospace', color: '#1e3a5f', fontWeight: '600' }}>
                            {c.assessmentId}
                            <div style={{ fontFamily: 'inherit', color: '#64748b', fontSize: '0.72rem', fontWeight: 400 }}>{c.kind.toLowerCase()} · {c.returnId}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>
                            <div style={{ fontWeight: 600 }}>{c.fullName}{c.retailpayerStatus === 'UNDER_AUDIT' && <span title="Under audit" style={{ marginLeft: 6 }}>🔎</span>}</div>
                            <div style={{ color: '#64748b', fontSize: '0.78rem' }}><span style={{ fontFamily: 'monospace' }}>{c.tin}</span> · {c.username}{c.retailpayerType === 'BUSINESS' ? ' · business' : ''}</div>
                          </td>
                          <td style={{ padding: '14px 18px' }}>{c.retailYear}</td>
                          <td style={{ padding: '14px 18px', color: '#64748b', fontSize: '0.8rem', maxWidth: 320 }}>{c.description}</td>
                          <td style={{ padding: '14px 18px', fontWeight: 'bold', color: c.balanceEur > 0 ? '#991b1b' : c.balanceEur < 0 ? '#166534' : '#334155' }}>
                            {c.balanceEur > 0 ? formatCurrency(c.balanceEur) : c.balanceEur < 0 ? `${formatCurrency(-c.balanceEur)} back` : '—'}
                          </td>
                          <td style={{ padding: '14px 18px', color: '#64748b' }}>{c.dueDate}</td>
                          <td style={{ padding: '14px 18px' }}>
                            <span style={{
                              padding: '4px 12px', borderRadius: '20px', fontSize: '0.78rem', fontWeight: 'bold', whiteSpace: 'nowrap',
                              ...getStatusStyle(c.status)
                            }}>{c.status}</span>
                          </td>
                          <td style={{ padding: '14px 18px', textAlign: 'right' }}>
                            <button
                              onClick={() => initiateUpdate('assessment', c)}
                              style={{
                                background: '#1e3a5f', color: 'white', border: 'none',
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
                {assessmentRows.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No assessments found.</div>
                )}
              </div>
            </div>

            {/* Bottom half: Refund requests (allRefunds — every request, PENDING sorted first).
                Hidden in Curity mode: DemoRetailInternalAPI is only the retailpayer/assessment part. */}
            {!isCurity && (
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ marginBottom: '16px' }}>
                <h2 style={{ margin: 0, color: '#1e3a5f' }}>Refund Requests</h2>
                <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                  Retail refund requests from all retailpayers — pending ones first. Check the amount against what the return
                  says is owed back (and refunds already approved or paid on it) before approving.
                </p>
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0f9ff' }}>
                    <tr style={{ textAlign: 'left', color: '#1e3a5f', fontSize: '0.88rem' }}>
                      <th style={{ padding: '14px 18px' }}>Refund</th>
                      <th style={{ padding: '14px 18px' }}>Retailpayer</th>
                      <th style={{ padding: '14px 18px' }}>Return</th>
                      <th style={{ padding: '14px 18px' }}>Amount</th>
                      <th style={{ padding: '14px 18px' }}>Reason</th>
                      <th style={{ padding: '14px 18px' }}>Submitted</th>
                      <th style={{ padding: '14px 18px' }}>Status</th>
                      <th style={{ padding: '14px 18px', textAlign: 'right' }}>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {refunds.map((r) => (
                      <tr key={r.refundId} style={{ borderBottom: '1px solid #e0f2fe', fontSize: '0.88rem' }}>
                        <td style={{ padding: '14px 18px', fontFamily: 'monospace', color: '#1e3a5f', fontWeight: '600' }}>{r.refundId}</td>
                        <td style={{ padding: '14px 18px' }}>
                          <div style={{ fontWeight: 600 }}>{r.fullName}</div>
                          <div style={{ color: '#64748b', fontSize: '0.78rem' }}>{r.username}</div>
                        </td>
                        <td style={{ padding: '14px 18px', fontFamily: 'monospace' }}>{r.returnId}<div style={{ fontFamily: 'inherit', color: '#64748b', fontSize: '0.72rem' }}>{r.retailYear}</div></td>
                        <td style={{ padding: '14px 18px', fontWeight: 'bold' }}>{formatCurrency(r.amountEur)}</td>
                        <td style={{ padding: '14px 18px', color: '#64748b' }}>{r.reason}</td>
                        <td style={{ padding: '14px 18px', color: '#64748b' }}>{r.submittedDate}</td>
                        <td style={{ padding: '14px 18px' }}>
                          <span style={{
                            padding: '4px 12px', borderRadius: '20px', fontSize: '0.78rem', fontWeight: 'bold',
                            ...getStatusStyle(r.status)
                          }}>{r.status}</span>
                        </td>
                        <td style={{ padding: '14px 18px', textAlign: 'right' }}>
                          <button
                            onClick={() => initiateUpdate('refund', r)}
                            style={{
                              background: '#1e3a5f', color: 'white', border: 'none',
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
                {refunds.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No refund requests.</div>
                )}
              </div>
            </div>
            )}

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

      {/* AI Chat Agent (OBO — delegated assessment/refund status updates). Needed
          here specifically for managers: nvk_manager_obo_role grants
          update_assessment to the same RetailAgentServiceApp audience the
          OBO exchange issues its token under (see
          scripts/asgardeo-authz-model.md) — but that's meaningless if
          there's no UI in this portal to ever trigger the consent flow.
          Rendered unconditionally (not gated on hasPrivilegedAccess) to
          match the customer portal's pattern; a non-manager employee can
          open it, but consenting won't grant update_assessment since they
          aren't in nvk_manager group — same as the customer portal
          showing this to every signed-in user regardless of role. */}
      {/* Hidden for Curity logins: the OBO flow is an IS token exchange + IS consent. */}
      {!isCurity && (
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      )}

      {/* MODAL: Update assessment / refund status */}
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
            <h3 style={{ color: '#1f2937', marginTop: 0 }}>Update {updateTarget.kind === 'assessment' ? 'Assessment' : 'Refund'} Status</h3>
            <p style={{ color: '#6b7280', marginBottom: '20px' }}>
              <strong style={{ color: '#1e3a5f', fontFamily: 'monospace' }}>{updateTarget.label}</strong>
              {' '}— Retailpayer: <strong>{updateTarget.owner}</strong>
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
              {STATUSES[updateTarget.kind].map((st) => <option key={st} value={st}>{st}</option>)}
            </select>
            <div style={{ display: 'flex', gap: '12px', justifyContent: 'flex-end' }}>
              <button onClick={() => setShowUpdateModal(false)} style={{
                padding: '10px 20px', borderRadius: '8px', border: '1px solid #d1d5db',
                background: 'white', color: '#374151', cursor: 'pointer', fontWeight: '600'
              }}>Cancel</button>
              <button onClick={confirmUpdate} style={{
                padding: '10px 20px', borderRadius: '8px', border: 'none',
                background: '#1e3a5f', color: 'white', cursor: 'pointer', fontWeight: '600'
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

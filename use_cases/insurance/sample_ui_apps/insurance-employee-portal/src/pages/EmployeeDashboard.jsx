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
  const [policies, setPolicies] = useState([]);
  const [claims, setClaims] = useState([]);
  const [listError, setListError] = useState("");

  const [hasPrivilegedAccess, setHasPrivilegedAccess] = useState(false);
  const [hasOrdinaryAccess, setHasOrdinaryAccess] = useState(false);
  const [isCheckingPermissions, setIsCheckingPermissions] = useState(true);

  const [accessToken, setAccessToken] = useState(null);
  const [oboToken, setOboToken] = useState(null);
  const [agentToken, setAgentToken] = useState(null);
  const [username, setUsername] = useState(null);

  // Modal state for policy update
  const [showUpdateModal, setShowUpdateModal] = useState(false);
  const [policyToUpdate, setPolicyToUpdate] = useState(null);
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
    new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(amount);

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

        // See insurance-customer-portal/CustomerDashboard.jsx for why email
        // must be preferred over `sub`/`username` — same backend, same
        // data_mappings.bal keying by email.
        const resolvedUsername = userInfo.email || idToken.email || userInfo.preferred_username || userInfo.username || idToken.username || idToken.sub || userInfo.sub || "Unknown User";
        sessionStorage.setItem('insurance_username', resolvedUsername);
        setUsername(resolvedUsername);
        setAccessToken(token);
        // Current model's scopes (scripts/04-...sh): list_policies (employee
        // tier) and update_policy (manager tier) — NOT "ordinary"/
        // "privileged", which were the old, retired two-tier model's scope
        // names and never actually granted by this tenant anymore. Left as
        // "ordinary"/"privileged" this dashboard 403'd Access Denied for
        // every real employee/manager login, silently, since the scope
        // check itself never threw — it just always evaluated false.
        const hasManagerAccess = scopeArray.some(s => s === "update_policy");
        const hasEmployeeAccess = scopeArray.some(s => s === "list_policies");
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

  // Curity mode calls DemoInsuranceInternalAPI and lets the GATEWAY decide (the
  // policy list is always requested, whatever the token's scopes), so a user
  // without list_policies sees the gateway's rejection rather than a portal-side block.
  const apiBase = isCurity ? config.curity.apiBase : config.agentApiBase;
  const tokenScopes = () => (parseJwt(accessToken)?.scope || "").split(" ").filter(Boolean);

  // --- 2. API CALL: Fetch Policies ---
  useEffect(() => {
    if (!accessToken || (!isCurity && !hasOrdinaryAccess)) return;

    const fetchPolicies = async () => {
      try {
        console.log("Fetching policies...");
        setListError("");
        const response = await fetch(`${apiBase}/insurance/agent/policies`, {
          method: 'GET',
          headers: { 'accept': '*/*', 'Authorization': `Bearer ${accessToken}` }
        });

        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        const data = await response.json();
        setPolicies(data);
      } catch (error) {
        console.error("Failed to fetch policies:", error);
        // A gateway rejection (401/403) carries no CORS headers, so the browser
        // hides it and fetch throws a TypeError; an HTTP error surfaces as "HTTP nnn".
        setListError(error.message?.startsWith("HTTP")
          ? `The gateway returned ${error.message.replace("HTTP ", "")}.`
          : "The gateway rejected the request (the browser hides the status of a rejection, see the gateway log; JWT Auth answers 401).");
      }
    };
    fetchPolicies();
  }, [accessToken, hasOrdinaryAccess, isCurity, apiBase]);

  // --- 2b. API CALL: Fetch Claims (all statuses, PENDING first — see
  // getAllClaims in mock_insurance_backend/main.bal). Polled every 5s so
  // newly submitted/updated claims show up without a manual refresh.
  // Not in Curity mode: DemoInsuranceInternalAPI has no /claims resource. ---
  useEffect(() => {
    if (!accessToken || !hasOrdinaryAccess || isCurity) return;

    const fetchClaims = async () => {
      try {
        console.log("Fetching claims...");
        const response = await fetch(`${config.agentApiBase}/insurance/agent/claims`, {
          method: 'GET',
          headers: { 'accept': '*/*', 'Authorization': `Bearer ${accessToken}` }
        });

        if (!response.ok) throw new Error(`API Error: ${response.status}`);
        const data = await response.json();
        setClaims(data);
      } catch (error) {
        console.error("Failed to fetch claims:", error);
      }
    };
    fetchClaims();
    const intervalId = setInterval(fetchClaims, 5000);
    return () => clearInterval(intervalId);
  }, [accessToken, hasOrdinaryAccess, isCurity]);

  // --- 3. POLICY UPDATE LOGIC ---
  const initiateUpdate = (policy) => {
    setResultTitle("");
    setResultDetail("");
    setPolicyToUpdate(policy);
    setNewStatus(policy.status);
    setShowUpdateModal(true);
  };

  const confirmUpdate = async () => {
    if (!policyToUpdate) return;

    try {
      const response = await fetch(`${apiBase}/insurance/agent/policy/update`, {
        method: 'POST',
        headers: {
          'accept': '*/*',
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${accessToken}`
        },
        body: JSON.stringify({ policyNumber: policyToUpdate.policyNumber, status: newStatus })
      });

      const result = await response.json().catch(() => ({}));
      setShowUpdateModal(false);

      if (response.ok) {
        setPolicies(policies.map(p =>
          p.policyNumber === policyToUpdate.policyNumber ? { ...p, status: newStatus } : p
        ));
        setResultIsError(false);
        setResultMessage(result.message || `Policy ${policyToUpdate.policyNumber} updated to ${newStatus}.`);
      } else {
        setResultIsError(true);
        setResultMessage(result.message || result.description || `Error ${response.status}: Failed to update policy.`);
      }
      setShowResultModal(true);

    } catch (error) {
      console.error("Policy update error:", error);
      setShowUpdateModal(false);
      setResultIsError(true);
      // platform-gw's jwt-auth rejects a token without update_policy with an
      // ImmediateResponse 401 that skips the cors policy, so the browser
      // never sees that 401 — fetch just throws a TypeError, same as a real
      // network failure. Tell the two apart by the token's own scopes; the
      // detail line is reconstructed, the actual gateway body is
      // {"error":"Unauthorized","message":"Authentication failed"}.
      if (isCurity) {
        // Curity mode (DemoInsuranceInternalAPI): the rejecting gateway policy is
        // JWT Auth or, once attached, the OPA policy; the browser cannot tell which.
        setResultTitle("Update denied by the gateway");
        setResultMessage(`The Platform gateway rejected the update of ${policyToUpdate.policyNumber}.`);
        setResultDetail(`Token scopes [${tokenScopes().join(", ")}]. Rejected by a gateway policy (JWT Auth or OPA); see the gateway log or docker logs opa for the decision.`);
      } else if (!hasPrivilegedAccess) {
        const granted = (parseJwt(accessToken)?.scope || "").split(" ").filter(Boolean);
        setResultTitle("Access denied, login as manager");
        setResultMessage("Updating a policy status requires the manager role.");
        setResultDetail(`Gateway: 401 Unauthorized — token scopes [${granted.join(", ")}] do not include required scope "update_policy".`);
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
          background: hasPrivilegedAccess ? '#dcfce7' : hasOrdinaryAccess ? '#f0fdf4' : '#fee2e2',
          border: `1px solid ${hasPrivilegedAccess ? '#bbf7d0' : hasOrdinaryAccess ? '#d1fae5' : '#fecaca'}`,
          borderRadius: 20, padding: '4px 14px',
          fontSize: '0.75rem', fontWeight: 600,
          color: hasPrivilegedAccess ? '#166534' : hasOrdinaryAccess ? '#065f46' : '#991b1b',
        }}>
          {hasPrivilegedAccess ? '✓ MANAGER' : hasOrdinaryAccess ? '✓ OFFICER' : '⚠ RESTRICTED'}
        </div>
      )}
      <span style={{ fontSize: '0.8rem', color: '#334155', fontWeight: 600 }}>
        {user.given_name || user.username || user.preferred_username} {user.family_name}
      </span>
      <div style={{
        width: 30, height: 30, borderRadius: '50%',
        background: 'linear-gradient(135deg, #10b981, #064e3b)',
        display: 'flex', alignItems: 'center', justifyContent: 'center',
        color: '#fff', fontWeight: 700, fontSize: '0.75rem',
        boxShadow: '0 2px 6px rgba(6,78,59,0.3)',
      }}>{(user.given_name || user.username || user.preferred_username || 'U').charAt(0).toUpperCase()}</div>
    </div>
  );

  const getStatusStyle = (status) => ({
    ACTIVE:    { background: '#dcfce7', color: '#166534' },
    EXPIRED:   { background: '#fee2e2', color: '#991b1b' },
    SUSPENDED: { background: '#fef9c3', color: '#854d0e' },
    PENDING:   { background: '#e0f2fe', color: '#075985' },
  }[status] || { background: '#f1f5f9', color: '#475569' });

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
        {/* Logo */}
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
              Employee Portal
            </div>
          </div>
        </div>

        <div style={{ borderTop: '1px solid #e5f3ea' }} />

        {/* Nav */}
        <div style={{ flex: 1, padding: '14px 12px' }}>
          <div style={{
            padding: '8px 8px', color: '#6b8f80', fontSize: '0.68rem', fontWeight: 700,
            textTransform: 'uppercase', letterSpacing: '0.07em',
          }}>
            Workspace
          </div>
          <div style={{
            width: '100%', display: 'flex', alignItems: 'center', gap: 10,
            padding: '9px 12px', margin: '1px 0', borderRadius: 8,
            textAlign: 'left', color: '#059669', fontSize: '0.85rem', fontWeight: 600,
            background: '#ecfdf5',
          }}>
            <span style={{ fontSize: '0.95rem' }}>📋</span>
            Policies Dashboard
          </div>
        </div>

        {/* Sign out */}
        <div style={{ borderTop: '1px solid #e5f3ea', padding: '14px 16px' }}>
          <GatewayToggle />
          {isCurity && (
            <div style={{ fontSize: '0.68rem', color: '#6b8f80', textAlign: 'center', marginBottom: 8 }}>
              Signed in via <strong style={{ color: '#064e3b' }}>Curity</strong>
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
              <span style={{ color: '#064e3b', fontWeight: 700 }}>Policies Dashboard</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#6b8f80' }}>
              WSO2 API Platform · SafeGuard Insurance Demo
            </span>
          </div>
          {isCurity ? renderUserBadge(curityUser) : <User>{(user) => renderUserBadge(user)}</User>}
        </div>

        <div style={{ flex: 1, display: 'flex', minHeight: 0 }}>
          {/* Token Info Panel — left side, next to the nav sidebar (see
              insurance-customer-portal's TokenInfoPanel.jsx for the pattern) */}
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
                <h2 style={{ color: '#9f1239', margin: 0 }}>Policies denied by the gateway</h2>
                <p style={{ color: '#64748b', marginTop: '10px' }}>{listError}</p>
                <p style={{ color: '#64748b', marginTop: '6px', fontSize: '0.85rem' }}>
                  GET /insurance/agent/policies requires scope <code>list_policies</code>. Token scopes: [{tokenScopes().join(", ")}]
                </p>
              </div>
            ) : (hasOrdinaryAccess || isCurity) ? (
              <div style={{ display: 'flex', flexDirection: 'column', gap: '24px', height: '100%' }}>

            {/* Top half: Policies Overview */}
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '16px' }}>
                <div>
                  <h2 style={{ margin: 0, color: '#064e3b' }}>Policies Overview</h2>
                  <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                    {isCurity
                      ? <>DemoInsuranceInternalAPI on the Platform gateway, called with your Curity token.</>
                      : 'You can view and update policy statuses.'}
                  </p>
                </div>
                <input
                  type="text"
                  placeholder="🔍 Search policies..."
                  onChange={(e) => setSearchTerm(e.target.value)}
                  style={{ width: '300px' }}
                />
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0fdf4' }}>
                    <tr style={{ textAlign: 'left', color: '#064e3b', fontSize: '0.9rem' }}>
                      <th style={{ padding: '16px 20px' }}>Policy Number</th>
                      <th style={{ padding: '16px 20px' }}>Policyholder</th>
                      <th style={{ padding: '16px 20px' }}>Type</th>
                      <th style={{ padding: '16px 20px' }}>Coverage</th>
                      <th style={{ padding: '16px 20px' }}>Premium</th>
                      <th style={{ padding: '16px 20px' }}>Valid Until</th>
                      <th style={{ padding: '16px 20px' }}>Status</th>
                      <th style={{ padding: '16px 20px', textAlign: 'right' }}>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {policies
                      .filter(p =>
                        p.username?.toLowerCase().includes(searchTerm.toLowerCase()) ||
                        p.policyNumber?.toLowerCase().includes(searchTerm.toLowerCase())
                      )
                      .map(p => (
                        <tr key={p.policyNumber} style={{ borderBottom: '1px solid #d1fae5' }}>
                          <td style={{ padding: '16px 20px', fontFamily: 'monospace', color: '#064e3b', fontWeight: '600' }}>{p.policyNumber}</td>
                          <td style={{ padding: '16px 20px', fontWeight: '600' }}>{p.username}</td>
                          <td style={{ padding: '16px 20px', color: '#64748b' }}>{p.policyType}</td>
                          <td style={{ padding: '16px 20px', fontWeight: 'bold' }}>{formatCurrency(p.coverageAmount)}</td>
                          <td style={{ padding: '16px 20px' }}>{formatCurrency(p.premiumAmount)}/mo</td>
                          <td style={{ padding: '16px 20px', color: '#64748b' }}>{p.endDate}</td>
                          <td style={{ padding: '16px 20px' }}>
                            <span style={{
                              padding: '4px 12px', borderRadius: '20px', fontSize: '0.8rem', fontWeight: 'bold',
                              ...getStatusStyle(p.status)
                            }}>{p.status}</span>
                          </td>
                          <td style={{ padding: '16px 20px', textAlign: 'right' }}>
                            <button
                              onClick={() => initiateUpdate(p)}
                              style={{
                                background: '#064e3b', color: 'white', border: 'none',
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
                {policies.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No policies found.</div>
                )}
              </div>
            </div>

            {/* Bottom half: Claim Status (getAllClaims — every claim, any
                status, PENDING sorted first). Hidden in Curity mode:
                DemoInsuranceInternalAPI has no /claims resource. */}
            {!isCurity && (
            <div style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
              <div style={{ marginBottom: '16px' }}>
                <h2 style={{ margin: 0, color: '#064e3b' }}>Claim Status</h2>
                <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
                  All claims across all policyholders — claims awaiting review listed first.
                </p>
              </div>

              <div className="card" style={{ padding: '0', overflow: 'auto', flex: 1 }}>
                <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                  <thead style={{ background: '#f0fdf4' }}>
                    <tr style={{ textAlign: 'left', color: '#064e3b', fontSize: '0.9rem' }}>
                      <th style={{ padding: '16px 20px' }}>Claim ID</th>
                      <th style={{ padding: '16px 20px' }}>Policyholder</th>
                      <th style={{ padding: '16px 20px' }}>Type</th>
                      <th style={{ padding: '16px 20px' }}>Amount</th>
                      <th style={{ padding: '16px 20px' }}>Description</th>
                      <th style={{ padding: '16px 20px' }}>Submitted</th>
                      <th style={{ padding: '16px 20px' }}>Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {claims.map(c => (
                      <tr key={c.claimId} style={{ borderBottom: '1px solid #d1fae5' }}>
                        <td style={{ padding: '16px 20px', fontFamily: 'monospace', color: '#064e3b', fontWeight: '600' }}>{c.claimId}</td>
                        <td style={{ padding: '16px 20px', fontWeight: '600' }}>{c.username}</td>
                        <td style={{ padding: '16px 20px', color: '#64748b' }}>{c.claimType}</td>
                        <td style={{ padding: '16px 20px', fontWeight: 'bold' }}>{formatCurrency(c.amount)}</td>
                        <td style={{ padding: '16px 20px', color: '#64748b' }}>{c.description}</td>
                        <td style={{ padding: '16px 20px', color: '#64748b' }}>{c.submittedDate}</td>
                        <td style={{ padding: '16px 20px' }}>
                          <span style={{
                            padding: '4px 12px', borderRadius: '20px', fontSize: '0.8rem', fontWeight: 'bold',
                            ...getStatusStyle(c.status)
                          }}>{c.status}</span>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                {claims.length === 0 && (
                  <div style={{ padding: '40px', textAlign: 'center', color: '#64748b' }}>No claims found.</div>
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

      {/* AI Chat Agent (OBO — delegated policy status updates). Needed
          here specifically for managers: insu_manager_obo_role grants
          update_policy to the same InsuranceAgentServiceApp audience the
          OBO exchange issues its token under (see
          scripts/asgardeo-authz-model.md) — but that's meaningless if
          there's no UI in this portal to ever trigger the consent flow.
          Rendered unconditionally (not gated on hasPrivilegedAccess) to
          match the customer portal's pattern; a non-manager employee can
          open it, but consenting won't grant update_policy since they
          aren't in insu_manager group — same as the customer portal
          showing this to every signed-in user regardless of role. */}
      {/* Hidden for Curity logins: the OBO flow is an IS token exchange + IS consent. */}
      {!isCurity && (
        <OBOChatAgent accessToken={accessToken} username={username} onOboToken={setOboToken} onAgentToken={setAgentToken} />
      )}

      {/* MODAL: Update Policy Status */}
      {showUpdateModal && policyToUpdate && (
        <div style={{
          position: 'fixed', top: 0, left: 0, right: 0, bottom: 0,
          backgroundColor: 'rgba(0,0,0,0.5)', zIndex: 1000,
          display: 'flex', justifyContent: 'center', alignItems: 'center', backdropFilter: 'blur(4px)'
        }}>
          <div style={{
            backgroundColor: 'white', padding: '30px', borderRadius: '16px', width: '420px',
            boxShadow: '0 20px 25px -5px rgba(0,0,0,0.1)'
          }}>
            <h3 style={{ color: '#1f2937', marginTop: 0 }}>Update Policy Status</h3>
            <p style={{ color: '#6b7280', marginBottom: '20px' }}>
              Policy <strong style={{ color: '#064e3b', fontFamily: 'monospace' }}>{policyToUpdate.policyNumber}</strong>
              {' '}— Policyholder: <strong>{policyToUpdate.username}</strong>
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
              <option value="ACTIVE">ACTIVE</option>
              <option value="SUSPENDED">SUSPENDED</option>
              <option value="EXPIRED">EXPIRED</option>
              <option value="PENDING">PENDING</option>
            </select>
            <div style={{ display: 'flex', gap: '12px', justifyContent: 'flex-end' }}>
              <button onClick={() => setShowUpdateModal(false)} style={{
                padding: '10px 20px', borderRadius: '8px', border: '1px solid #d1d5db',
                background: 'white', color: '#374151', cursor: 'pointer', fontWeight: '600'
              }}>Cancel</button>
              <button onClick={confirmUpdate} style={{
                padding: '10px 20px', borderRadius: '8px', border: 'none',
                background: '#064e3b', color: 'white', cursor: 'pointer', fontWeight: '600'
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

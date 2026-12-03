import React, { useEffect, useState } from 'react';
import { useAsgardeo, SignedIn, User } from '@asgardeo/react';
import TokenInfoPanel from '../components/TokenInfoPanel';
import config from '../config';

const parseJwt = (token) => {
  try {
    const base64Url = token.split('.')[1];
    const base64 = base64Url.replace(/-/g, '+').replace(/_/g, '/');
    const jsonPayload = decodeURIComponent(
      atob(base64).split('').map(c => '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)).join('')
    );
    return JSON.parse(jsonPayload);
  } catch { return {}; }
};

const formatMoney = (amount) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(amount ?? 0);

const statusBadge = (status) => {
  const map = {
    ACTIVE:    { bg: '#dcfce7', color: '#166534' },
    INACTIVE:  { bg: '#fee2e2', color: '#991b1b' },
    COMPLETED: { bg: '#dcfce7', color: '#166534' },
    PENDING:   { bg: '#fef9c3', color: '#92400e' },
    APPROVED:  { bg: '#dcfce7', color: '#166534' },
    REJECTED:  { bg: '#fee2e2', color: '#991b1b' },
  };
  const s = map[status] || { bg: '#f1f5f9', color: '#475569' };
  return (
    <span style={{
      background: s.bg, color: s.color,
      padding: '3px 12px', borderRadius: '20px', fontSize: '0.78rem', fontWeight: 700,
    }}>
      {status}
    </span>
  );
};

function apiPost(path, body, token) {
  return fetch(`${config.customerApiBase}${path}`, {
    method: 'POST',
    headers: {
      'accept': '*/*',
      'Content-Type': 'application/json',
      'Authorization': `Bearer ${token}`,
    },
    body: JSON.stringify(body),
  });
}

export default function CustomerDashboard() {
  const { getAccessToken, getDecodedIdToken, isSignedIn, isLoading } = useAsgardeo();

  const [accessToken, setAccessToken] = useState(null);
  const [username, setUsername] = useState(null);
  const [isPremier, setIsPremier] = useState(false);

  const [accountData, setAccountData] = useState(null);
  const [transactions, setTransactions] = useState(null);
  const [contactInfo, setContactInfo] = useState(null);

  // Transfer form
  const [transfer, setTransfer] = useState({ fromAccount: 'savings', toAccount: 'current', amount: '' });
  const [transferMsg, setTransferMsg] = useState(null);
  const [transferLoading, setTransferLoading] = useState(false);

  // Contact edit form
  const [editContact, setEditContact] = useState(false);
  const [contactForm, setContactForm] = useState({ email: '', phone: '', address: '' });
  const [contactMsg, setContactMsg] = useState(null);

  // Loan form
  const [showLoan, setShowLoan] = useState(false);
  const [loan, setLoan] = useState({ loanType: 'PERSONAL', amount: '', termMonths: '12', purpose: '' });
  const [loanResult, setLoanResult] = useState(null);
  const [loanLoading, setLoanLoading] = useState(false);

  // --- 1. Auth ---
  useEffect(() => {
    if (!isSignedIn || isLoading) return;
    (async () => {
      try {
        const token = await getAccessToken();
        const idToken = await getDecodedIdToken();

        const parsedAccess = parseJwt(token);
        const scopes = (parsedAccess?.scope || '').split(' ').filter(Boolean);

        const userInfoRes = await fetch(`${config.isBaseUrl}/oauth2/userinfo`, {
          headers: { Authorization: `Bearer ${token}` },
        });
        const userInfo = await userInfoRes.json();

        const resolvedUsername =
          userInfo.username || userInfo.preferred_username || userInfo.sub ||
          idToken.username || idToken.sub || 'Unknown';

        setAccessToken(token);
        setUsername(resolvedUsername);
        setIsPremier(scopes.includes('view_premier_facilities'));
      } catch (err) {
        console.error('Auth error:', err);
      }
    })();
  }, [isSignedIn, isLoading, getAccessToken, getDecodedIdToken]);

  // --- 2. Fetch account, transactions, contact ---
  const fetchAccount = async () => {
    const res = await apiPost('/account', { username }, accessToken);
    if (res.ok) setAccountData(await res.json());
  };

  const fetchTransactions = async () => {
    const res = await apiPost('/transactions', { username }, accessToken);
    if (res.ok) setTransactions(await res.json());
  };

  const fetchContact = async () => {
    const res = await apiPost('/contact', { username }, accessToken);
    if (res.ok) {
      const data = await res.json();
      setContactInfo(data);
      setContactForm({ email: data.email || '', phone: data.phone || '', address: data.address || '' });
    }
  };

  useEffect(() => {
    if (!accessToken || !username || username === 'Unknown') return;
    fetchAccount();
    fetchTransactions();
    fetchContact();
  }, [accessToken, username]);

  // --- 3. Transfer ---
  const handleTransfer = async (e) => {
    e.preventDefault();
    setTransferLoading(true);
    setTransferMsg(null);
    try {
      const res = await apiPost('/transfer', {
        username,
        fromAccount: transfer.fromAccount,
        toAccount: transfer.toAccount,
        amount: parseFloat(transfer.amount),
      }, accessToken);
      const data = await res.json();
      setTransferMsg({ ok: res.ok, text: data.message });
      if (res.ok) {
        setTransfer(t => ({ ...t, amount: '' }));
        await fetchAccount();
        await fetchTransactions();
      }
    } catch {
      setTransferMsg({ ok: false, text: 'Request failed. Please try again.' });
    }
    setTransferLoading(false);
  };

  // --- 4. Contact update ---
  const handleContactSave = async (e) => {
    e.preventDefault();
    setContactMsg(null);
    try {
      const res = await apiPost('/contact/update', { username, ...contactForm }, accessToken);
      const data = await res.json();
      setContactMsg({ ok: res.ok, text: data.message });
      if (res.ok) {
        setEditContact(false);
        await fetchContact();
      }
    } catch {
      setContactMsg({ ok: false, text: 'Update failed. Please try again.' });
    }
  };

  // --- 5. Loan apply ---
  const handleLoanApply = async (e) => {
    e.preventDefault();
    setLoanLoading(true);
    setLoanResult(null);
    try {
      const res = await apiPost('/loan/apply', {
        username,
        loanType: loan.loanType,
        amount: parseFloat(loan.amount),
        termMonths: parseInt(loan.termMonths),
        purpose: loan.purpose,
      }, accessToken);
      const data = await res.json();
      setLoanResult({ ok: res.ok, data });
    } catch {
      setLoanResult({ ok: false, data: { message: 'Application failed. Please try again.' } });
    }
    setLoanLoading(false);
  };

  return (
    <div style={{ display: 'flex', gap: '24px', alignItems: 'flex-start', padding: '2rem 2rem 2rem 0' }}>
      <TokenInfoPanel accessToken={accessToken} />

      <div style={{ flex: 1, minWidth: 0 }}>

        {/* Header */}
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '2rem' }}>
          <div>
            <h1 style={{ margin: 0, color: 'var(--color-primary)' }}>My Dashboard</h1>
            <SignedIn>
              <User>
                {(user) => (
                  <p style={{ color: 'var(--color-text-sub)', marginTop: '5px' }}>
                    Welcome back, <strong>{user.name?.givenName || username}</strong>
                  </p>
                )}
              </User>
            </SignedIn>
          </div>
          {isPremier && (
            <div style={{
              background: 'linear-gradient(135deg, #fbbf24 0%, #d97706 100%)',
              color: 'white', padding: '8px 18px', borderRadius: '50px', fontWeight: 700,
              boxShadow: '0 4px 12px rgba(251,191,36,0.4)',
            }}>
              👑 Premier Member
            </div>
          )}
        </div>

        {/* Account Overview */}
        {accountData ? (
          <div className="card" style={{ marginBottom: '1.5rem' }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '6px' }}>
              <h3 style={{ margin: 0, color: 'var(--color-primary)' }}>Account Overview</h3>
              {statusBadge(accountData.status)}
            </div>
            <p style={{ color: '#64748b', fontSize: '0.9rem', marginBottom: '1.25rem' }}>
              Account No: <span style={{ fontFamily: 'monospace', fontWeight: 700 }}>{accountData.accountNumber}</span>
            </p>
            <div style={{ display: 'flex', gap: '1.25rem', flexWrap: 'wrap' }}>
              <div style={{ flex: 1, padding: '1.25rem', background: '#eff6ff', borderRadius: '10px', border: '1px solid #bfdbfe' }}>
                <div style={{ color: '#1e40af', fontSize: '0.85rem', marginBottom: '4px' }}>Savings Balance</div>
                <div style={{ fontSize: '1.9rem', fontWeight: 700, color: '#1a3c6e' }}>
                  {formatMoney(accountData.savingsBalance)}
                </div>
              </div>
              <div style={{ flex: 1, padding: '1.25rem', background: '#f0fdf4', borderRadius: '10px', border: '1px solid #bbf7d0' }}>
                <div style={{ color: '#166534', fontSize: '0.85rem', marginBottom: '4px' }}>Current Account</div>
                <div style={{ fontSize: '1.9rem', fontWeight: 700, color: '#166534' }}>
                  {formatMoney(accountData.currentAccountBalance)}
                </div>
              </div>
            </div>
          </div>
        ) : (
          <div className="card" style={{ marginBottom: '1.5rem', textAlign: 'center', padding: '2.5rem' }}>
            <p style={{ color: '#94a3b8' }}>Loading account details…</p>
          </div>
        )}

        {/* Transfer Funds */}
        <div className="card" style={{ marginBottom: '1.5rem' }}>
          <h3 style={{ margin: '0 0 1.25rem', color: 'var(--color-primary)' }}>Transfer Funds</h3>
          <form onSubmit={handleTransfer}>
            <div style={{ display: 'flex', gap: '1rem', flexWrap: 'wrap', marginBottom: '1rem' }}>
              <div className="form-group" style={{ flex: 1 }}>
                <label>From</label>
                <select value={transfer.fromAccount} onChange={e => setTransfer(t => ({ ...t, fromAccount: e.target.value }))}>
                  <option value="savings">Savings Account</option>
                  <option value="current">Current Account</option>
                </select>
              </div>
              <div className="form-group" style={{ flex: 1 }}>
                <label>To</label>
                <select value={transfer.toAccount} onChange={e => setTransfer(t => ({ ...t, toAccount: e.target.value }))}>
                  <option value="current">Current Account</option>
                  <option value="savings">Savings Account</option>
                </select>
              </div>
              <div className="form-group" style={{ flex: 1 }}>
                <label>Amount ($)</label>
                <input
                  type="number" min="0.01" step="0.01" placeholder="0.00"
                  value={transfer.amount}
                  onChange={e => setTransfer(t => ({ ...t, amount: e.target.value }))}
                  required
                />
              </div>
            </div>
            <button type="submit" className="btn-primary" disabled={transferLoading || !accountData}>
              {transferLoading ? 'Processing…' : 'Transfer Now'}
            </button>
          </form>
          {transferMsg && (
            <div style={{
              marginTop: '1rem', padding: '10px 14px', borderRadius: '8px',
              background: transferMsg.ok ? '#dcfce7' : '#fee2e2',
              color: transferMsg.ok ? '#166534' : '#991b1b',
              fontSize: '0.9rem', fontWeight: 600,
            }}>
              {transferMsg.ok ? '✓' : '✗'} {transferMsg.text}
            </div>
          )}
        </div>

        {/* Transaction History */}
        <div className="card" style={{ marginBottom: '1.5rem' }}>
          <h3 style={{ margin: '0 0 1.25rem', color: 'var(--color-primary)' }}>Transaction History</h3>
          {transactions && transactions.length > 0 ? (
            <div style={{ display: 'flex', flexDirection: 'column', gap: '10px' }}>
              {transactions.map((tx, i) => (
                <div key={i} style={{
                  display: 'flex', justifyContent: 'space-between', alignItems: 'center',
                  padding: '0.9rem 1.1rem', background: '#f8fafc', borderRadius: '8px',
                  border: '1px solid #e2e8f0',
                }}>
                  <div>
                    <div style={{ fontWeight: 600, color: '#0f172a', fontSize: '0.95rem' }}>{tx.transactionType}</div>
                    <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: '2px' }}>
                      {tx.transactionId} &nbsp;·&nbsp;
                      {tx.fromAccount} → {tx.toAccount} &nbsp;·&nbsp;
                      {tx.timestamp?.substring(0, 19).replace('T', ' ')}
                    </div>
                  </div>
                  <div style={{ textAlign: 'right' }}>
                    <div style={{ fontWeight: 700, fontSize: '1rem', color: 'var(--color-primary)', marginBottom: '4px' }}>
                      {formatMoney(tx.amount)}
                    </div>
                    {statusBadge(tx.status)}
                  </div>
                </div>
              ))}
            </div>
          ) : (
            <p style={{ color: '#94a3b8', textAlign: 'center', padding: '1rem 0' }}>
              {transactions ? 'No transactions yet.' : 'Loading transactions…'}
            </p>
          )}
        </div>

        {/* Contact Information */}
        <div className="card" style={{ marginBottom: '1.5rem' }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '1.25rem' }}>
            <h3 style={{ margin: 0, color: 'var(--color-primary)' }}>Contact Information</h3>
            {!editContact && (
              <button className="btn-secondary" onClick={() => { setEditContact(true); setContactMsg(null); }}>
                Edit
              </button>
            )}
          </div>

          {editContact ? (
            <form onSubmit={handleContactSave}>
              <div style={{ display: 'flex', gap: '1rem', flexWrap: 'wrap' }}>
                <div className="form-group" style={{ flex: 1 }}>
                  <label>Email</label>
                  <input type="email" value={contactForm.email} onChange={e => setContactForm(c => ({ ...c, email: e.target.value }))} />
                </div>
                <div className="form-group" style={{ flex: 1 }}>
                  <label>Phone</label>
                  <input type="text" value={contactForm.phone} onChange={e => setContactForm(c => ({ ...c, phone: e.target.value }))} />
                </div>
              </div>
              <div className="form-group">
                <label>Address</label>
                <input type="text" value={contactForm.address} onChange={e => setContactForm(c => ({ ...c, address: e.target.value }))} />
              </div>
              <div style={{ display: 'flex', gap: '10px' }}>
                <button type="submit" className="btn-primary">Save Changes</button>
                <button type="button" className="btn-secondary" onClick={() => { setEditContact(false); setContactMsg(null); }}>Cancel</button>
              </div>
              {contactMsg && (
                <div style={{
                  marginTop: '1rem', padding: '10px 14px', borderRadius: '8px',
                  background: contactMsg.ok ? '#dcfce7' : '#fee2e2',
                  color: contactMsg.ok ? '#166534' : '#991b1b',
                  fontSize: '0.9rem', fontWeight: 600,
                }}>
                  {contactMsg.ok ? '✓' : '✗'} {contactMsg.text}
                </div>
              )}
            </form>
          ) : contactInfo ? (
            <div style={{ display: 'flex', gap: '2rem', flexWrap: 'wrap' }}>
              {[
                { label: 'Email', value: contactInfo.email || '—', icon: '✉️' },
                { label: 'Phone', value: contactInfo.phone || '—', icon: '📱' },
                { label: 'Address', value: contactInfo.address || '—', icon: '📍' },
              ].map((item, i) => (
                <div key={i} style={{ flex: 1, minWidth: '140px' }}>
                  <div style={{ fontSize: '0.8rem', color: '#94a3b8', marginBottom: '4px' }}>
                    {item.icon} {item.label}
                  </div>
                  <div style={{ fontWeight: 600, color: '#0f172a' }}>{item.value}</div>
                </div>
              ))}
            </div>
          ) : (
            <p style={{ color: '#94a3b8' }}>Loading contact info…</p>
          )}
        </div>

        {/* Loan Application */}
        <div className="card" style={{ marginBottom: '1.5rem' }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '1.25rem' }}>
            <h3 style={{ margin: 0, color: 'var(--color-primary)' }}>Loan Application</h3>
            <button className="btn-secondary" onClick={() => { setShowLoan(l => !l); setLoanResult(null); }}>
              {showLoan ? 'Hide' : 'Apply for Loan'}
            </button>
          </div>

          {showLoan && (
            <form onSubmit={handleLoanApply}>
              <div style={{ display: 'flex', gap: '1rem', flexWrap: 'wrap' }}>
                <div className="form-group" style={{ flex: 1 }}>
                  <label>Loan Type</label>
                  <select value={loan.loanType} onChange={e => setLoan(l => ({ ...l, loanType: e.target.value }))}>
                    <option value="PERSONAL">Personal</option>
                    <option value="HOME">Home</option>
                    <option value="AUTO">Auto</option>
                  </select>
                </div>
                <div className="form-group" style={{ flex: 1 }}>
                  <label>Amount ($)</label>
                  <input type="number" min="100" step="100" placeholder="10000"
                    value={loan.amount} onChange={e => setLoan(l => ({ ...l, amount: e.target.value }))} required />
                </div>
                <div className="form-group" style={{ flex: 1 }}>
                  <label>Term (Months)</label>
                  <input type="number" min="3" max="360" placeholder="12"
                    value={loan.termMonths} onChange={e => setLoan(l => ({ ...l, termMonths: e.target.value }))} required />
                </div>
              </div>
              <div className="form-group">
                <label>Purpose</label>
                <input type="text" placeholder="Describe the purpose of your loan"
                  value={loan.purpose} onChange={e => setLoan(l => ({ ...l, purpose: e.target.value }))} required />
              </div>
              <button type="submit" className="btn-primary" disabled={loanLoading}>
                {loanLoading ? 'Submitting…' : 'Submit Application'}
              </button>
            </form>
          )}

          {loanResult && (
            <div style={{
              marginTop: '1.25rem', padding: '1.25rem', borderRadius: '10px',
              background: loanResult.data.status === 'APPROVED' ? '#dcfce7'
                : loanResult.data.status === 'REJECTED' ? '#fee2e2' : '#fef9c3',
              border: `1px solid ${loanResult.data.status === 'APPROVED' ? '#86efac'
                : loanResult.data.status === 'REJECTED' ? '#fca5a5' : '#fde68a'}`,
            }}>
              <div style={{ fontWeight: 700, marginBottom: '4px' }}>
                {loanResult.data.status === 'APPROVED' ? '🎉' : loanResult.data.status === 'REJECTED' ? '❌' : '⏳'}
                {' '}{loanResult.data.status}
              </div>
              <div style={{ fontSize: '0.9rem' }}>{loanResult.data.message}</div>
              {loanResult.data.applicationId && (
                <div style={{ fontSize: '0.8rem', color: '#64748b', marginTop: '6px' }}>
                  Application ID: <span style={{ fontFamily: 'monospace', fontWeight: 600 }}>{loanResult.data.applicationId}</span>
                </div>
              )}
            </div>
          )}
        </div>

        {/* Premier Benefits */}
        {isPremier ? (
          <div className="card" style={{ background: '#1a3c6e', color: 'white', border: '1px solid #254d8c' }}>
            <h3 style={{ margin: '0 0 1.25rem', color: '#fbbf24' }}>Premier Exclusive Benefits</h3>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: '1rem' }}>
              {[
                { icon: '🤵', label: 'Private Wealth Manager' },
                { icon: '✈️', label: 'Airport Lounge Access' },
                { icon: '💱', label: 'Zero FX Fees' },
                { icon: '🏦', label: 'Priority Banking' },
              ].map((b, i) => (
                <div key={i} style={{ padding: '1rem', background: 'rgba(255,255,255,0.1)', borderRadius: '10px' }}>
                  <div style={{ fontSize: '1.5rem', marginBottom: '0.4rem' }}>{b.icon}</div>
                  <strong style={{ fontSize: '0.9rem' }}>{b.label}</strong>
                </div>
              ))}
            </div>
          </div>
        ) : (
          <div className="card" style={{ textAlign: 'center', border: '1px dashed #cbd5e1' }}>
            <h3 style={{ color: 'var(--color-primary)' }}>Upgrade to Premier</h3>
            <p style={{ color: '#64748b' }}>Unlock a private wealth manager, zero FX fees, airport lounges, and priority banking.</p>
            <button className="btn-secondary">View Eligibility</button>
          </div>
        )}

      </div>
    </div>
  );
}

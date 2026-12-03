import React, { useState, useMemo } from 'react';
import config from '../config';

function decodeJwt(token) {
  try {
    const payload = token.split('.')[1];
    const json = atob(payload.replace(/-/g, '+').replace(/_/g, '/'));
    return JSON.parse(decodeURIComponent(
      json.split('').map(c => '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)).join('')
    ));
  } catch {
    return null;
  }
}

function truncate(token, len = 48) {
  if (!token) return null;
  return token.length > len ? token.substring(0, len) + '…' : token;
}

function ClaimRow({ label, value }) {
  return (
    <div style={{ display: 'flex', gap: '8px', marginBottom: '5px', alignItems: 'flex-start' }}>
      <span style={{ fontSize: '0.72rem', color: '#94a3b8', fontFamily: 'monospace', flexShrink: 0, paddingTop: '1px', minWidth: '80px' }}>
        {label}
      </span>
      <span style={{ fontSize: '0.75rem', color: '#e2e8f0', fontFamily: 'monospace', wordBreak: 'break-all', lineHeight: 1.5 }}>
        {String(value)}
      </span>
    </div>
  );
}

const KEY_CLAIMS = ['sub', 'username', 'scope', 'iss', 'iat', 'exp', 'client_id'];

export default function TokenInfoPanel({ accessToken }) {
  const [copied, setCopied] = useState(false);
  const [decodedOpen, setDecodedOpen] = useState(false);

  const decoded = useMemo(() => accessToken ? decodeJwt(accessToken) : null, [accessToken]);

  const copy = () => {
    navigator.clipboard.writeText(accessToken);
    setCopied(true);
    setTimeout(() => setCopied(false), 1500);
  };

  return (
    <div style={{
      width: '360px',
      flexShrink: 0,
      position: 'sticky',
      top: '20px',
      alignSelf: 'flex-start',
      display: 'flex',
      flexDirection: 'column',
      gap: '10px',
      maxHeight: 'calc(100vh - 60px)',
      overflowY: 'auto',
    }}>
      <div style={{
        fontWeight: 700, fontSize: '0.82rem', color: '#64748b',
        textTransform: 'uppercase', letterSpacing: '0.07em',
        paddingBottom: '6px', borderBottom: '1px solid #e2e8f0',
      }}>
        🔍 Token Inspector
      </div>

      <div style={{
        background: '#f0f4f8',
        border: '1px solid #cbd5e1',
        borderRadius: '10px',
        padding: '14px 16px',
      }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: '8px', marginBottom: '10px' }}>
          <span style={{ fontSize: '1.2rem' }}>🔗</span>
          <div>
            <div style={{ fontWeight: 700, fontSize: '0.9rem', color: '#1a3c6e', lineHeight: 1.2 }}>Direct API Calls</div>
            <div style={{ fontSize: '0.75rem', color: '#94a3b8' }}>Account, Transfer & Transactions</div>
          </div>
        </div>

        <div style={{ marginBottom: '10px' }}>
          <div style={{ fontSize: '0.7rem', color: '#94a3b8', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: '4px' }}>Gateway URL</div>
          <div style={{
            fontSize: '0.75rem', color: '#334155', fontFamily: 'monospace',
            background: 'rgba(0,0,0,0.04)', padding: '6px 8px', borderRadius: '5px',
            wordBreak: 'break-all', lineHeight: 1.6,
          }}>
            {config.customerApiBase}
          </div>
        </div>

        <div>
          <div style={{ fontSize: '0.7rem', color: '#94a3b8', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: '4px' }}>Token</div>
          <div style={{ fontSize: '0.8rem', fontWeight: 700, color: '#1a3c6e', marginBottom: '4px' }}>User Access Token</div>
          {accessToken ? (
            <>
              <div style={{ display: 'flex', alignItems: 'flex-start', gap: '6px', marginBottom: '8px' }}>
                <div style={{
                  flex: 1, fontSize: '0.72rem', color: '#475569', fontFamily: 'monospace',
                  background: 'rgba(0,0,0,0.04)', padding: '6px 8px', borderRadius: '5px',
                  wordBreak: 'break-all', lineHeight: 1.6,
                }}>
                  {truncate(accessToken) || '—'}
                </div>
                <button
                  onClick={copy}
                  style={{
                    flexShrink: 0, background: '#1a3c6e', color: '#fff', border: 'none',
                    borderRadius: '5px', padding: '5px 10px', cursor: 'pointer',
                    fontSize: '0.72rem', fontWeight: 600, marginTop: '2px',
                  }}
                >
                  {copied ? '✓' : 'Copy'}
                </button>
              </div>

              <button
                onClick={() => setDecodedOpen(o => !o)}
                style={{
                  width: '100%', background: 'transparent', border: '1px solid #cbd5e1',
                  borderRadius: '6px', padding: '5px 10px', cursor: 'pointer',
                  fontSize: '0.75rem', color: '#1a3c6e', fontWeight: 600,
                  display: 'flex', justifyContent: 'space-between', alignItems: 'center',
                }}
              >
                <span>Decoded Claims</span>
                <span>{decodedOpen ? '▲' : '▼'}</span>
              </button>

              {decodedOpen && decoded && (
                <div style={{
                  marginTop: '8px', background: '#1e293b', borderRadius: '8px', padding: '12px 14px',
                }}>
                  {KEY_CLAIMS.filter(k => decoded[k] !== undefined).map(k => (
                    <ClaimRow key={k} label={k} value={
                      k === 'iat' || k === 'exp'
                        ? `${decoded[k]} (${new Date(decoded[k] * 1000).toLocaleTimeString()})`
                        : typeof decoded[k] === 'object' ? JSON.stringify(decoded[k]) : decoded[k]
                    } />
                  ))}
                  {Object.keys(decoded).filter(k => !KEY_CLAIMS.includes(k)).map(k => (
                    <ClaimRow key={k} label={k} value={
                      typeof decoded[k] === 'object' ? JSON.stringify(decoded[k]) : decoded[k]
                    } />
                  ))}
                </div>
              )}
            </>
          ) : (
            <div style={{
              fontSize: '0.78rem', color: '#94a3b8', fontStyle: 'italic',
              background: 'rgba(0,0,0,0.03)', padding: '6px 8px', borderRadius: '5px',
            }}>
              Waiting for authentication…
            </div>
          )}
        </div>
      </div>
    </div>
  );
}

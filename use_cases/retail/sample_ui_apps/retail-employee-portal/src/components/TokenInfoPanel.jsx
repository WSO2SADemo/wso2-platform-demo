import React, { useState } from 'react';
import config from '../config';

function decodeJwt(token) {
  try {
    const payload = token.split('.')[1];
    const json = atob(payload.replace(/-/g, '+').replace(/_/g, '/'));
    return JSON.parse(decodeURIComponent(
      json.split('').map(c => '%' + ('00' + c.charCodeAt(0).toString(16)).slice(-2)).join('')
    ));
  } catch { return null; }
}

function truncate(token, len = 48) {
  if (!token) return '';
  return token.length > len ? `${token.slice(0, len)}…` : token;
}

const KEY_CLAIMS = ['sub', 'username', 'scope', 'roles', 'iss', 'iat', 'exp', 'act', 'client_id'];

function formatClaimValue(value) {
  if (value && typeof value === 'object') {
    return Object.entries(value).map(([k, v]) => `${k}: ${v}`).join(', ');
  }
  return String(value);
}

function ClaimRow({ label, value }) {
  return (
    <div style={{ display: 'flex', gap: '8px', fontSize: '0.78rem', padding: '3px 0', borderBottom: '1px solid #f1f5f9' }}>
      <div style={{ flexShrink: 0, width: '90px', color: '#64748b', fontFamily: 'monospace' }}>{label}</div>
      <div style={{ color: '#0d0d0d', wordBreak: 'break-all', fontFamily: 'monospace' }}>{formatClaimValue(value)}</div>
    </div>
  );
}

// isCurity: logged in via Curity (auth/curityAuth.js) — only the direct-call section
// applies; the agent/OBO sections are IS-specific and are hidden.
// issueMode (Issue management page): the agent section shows the is740 token retail_issue_agent sends to the AI
// Gateway's GitHub MCP proxy (copy it into the API Portal's MCP playground); no OBO section there.
export default function TokenInfoPanel({ accessToken, oboToken, agentToken, isCurity = false, issueMode = false, issueMcpUrl = '' }) {
  const [copied, setCopied] = useState(null);
  const [decodedOpen, setDecodedOpen] = useState({});

  const copy = (key, value) => {
    if (!value) return;
    navigator.clipboard.writeText(value);
    setCopied(key);
    setTimeout(() => setCopied(null), 1500);
  };

  const toggleDecoded = (key) => {
    setDecodedOpen(prev => ({ ...prev, [key]: !prev[key] }));
  };

  const sections = [
    {
      key: 'direct',
      icon: '👤',
      title: 'Direct API Calls',
      subtitle: issueMode ? 'Issue API (issues, commits, chat)' : 'Customer orders & returns data',
      url: issueMode ? config.issueApiBase : (isCurity ? config.curity.apiBase : config.agentApiBase),
      tokenLabel: isCurity ? 'User Access Token (issued by Curity)' : 'User Access Token',
      tokenValue: accessToken,
      decoded: accessToken ? decodeJwt(accessToken) : null,
      color: '#1c1c1c',
      bg: '#faf7f5',
      border: '#bae6fd',
    },
    {
      key: 'agent',
      icon: '🤖',
      title: "Agent's Own Identity",
      subtitle: issueMode ? 'Issue agent → GitHub MCP proxy on the AI Gateway' : 'actor_token · own listAllOrders/getAllReturns calls',
      url: issueMode ? issueMcpUrl : config.mcpServerUrl,
      tokenLabel: issueMode ? 'GitHub MCP Token (copy for the API Portal MCP playground)' : 'Agent Credential Token',
      tokenValue: agentToken,
      tokenDesc: issueMode ? 'is740 client credentials · Backend · refreshed after each chat' : 'IS client credentials · Backend',
      decoded: agentToken ? decodeJwt(agentToken) : null,
      color: '#7c3aed',
      bg: '#faf5ff',
      border: '#ddd6fe',
    },
    {
      key: 'obo',
      icon: '🔐',
      title: 'OBO Agent',
      subtitle: 'Delegated updateReturnStatus calls',
      url: config.mcpServerUrl,
      tokenLabel: 'OBO Delegated Token',
      tokenValue: oboToken,
      tokenDesc: 'IS token exchange · Manager-consented',
      decoded: oboToken ? decodeJwt(oboToken) : null,
      color: '#7c3aed',
      bg: '#faf5ff',
      border: '#ddd6fe',
    },
  ].filter(section => (!isCurity || section.key === 'direct') && !(issueMode && section.key === 'obo'));

  return (
    <div style={{
      width: '380px', flexShrink: 0, position: 'sticky', top: '20px',
      alignSelf: 'flex-start', display: 'flex', flexDirection: 'column',
      gap: '10px', maxHeight: 'calc(100vh - 60px)', overflowY: 'auto',
    }}>
      {sections.map(section => (
        <div key={section.key} className="card" style={{
          padding: '14px', background: section.bg, border: `1px solid ${section.border}`,
        }}>
          <div style={{ display: 'flex', alignItems: 'flex-start', gap: '8px', marginBottom: '8px' }}>
            <span style={{ fontSize: '1.1rem' }}>{section.icon}</span>
            <div>
              <div style={{ fontWeight: 700, fontSize: '0.9rem', color: section.color }}>{section.title}</div>
              <div style={{ fontSize: '0.72rem', color: '#64748b' }}>{section.subtitle}</div>
            </div>
          </div>

          <div style={{
            fontSize: '0.7rem', color: '#64748b', fontFamily: 'monospace',
            wordBreak: 'break-all', marginBottom: '8px', padding: '4px 6px',
            background: 'rgba(255,255,255,0.6)', borderRadius: '4px',
          }}>
            {section.url}
          </div>

          {section.tokenValue ? (
            <>
              <div style={{ fontSize: '0.72rem', color: '#64748b', marginBottom: '2px' }}>{section.tokenLabel}</div>
              <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                <div style={{
                  flex: 1, fontSize: '0.72rem', fontFamily: 'monospace', color: '#0d0d0d',
                  background: '#fff', padding: '5px 8px', borderRadius: '6px',
                  border: '1px solid #e2e8f0', wordBreak: 'break-all',
                }}>
                  {truncate(section.tokenValue)}
                </div>
                <button
                  onClick={() => copy(section.key, section.tokenValue)}
                  style={{
                    flexShrink: 0, fontSize: '0.7rem', padding: '5px 8px', borderRadius: '6px',
                    border: '1px solid #e2e8f0', background: '#fff', cursor: 'pointer', color: section.color,
                  }}
                >
                  {copied === section.key ? '✓' : 'Copy'}
                </button>
              </div>

              {section.decoded && (
                <div style={{ marginTop: '8px' }}>
                  <button
                    onClick={() => toggleDecoded(section.key)}
                    style={{
                      fontSize: '0.72rem', color: section.color, background: 'none', border: 'none',
                      cursor: 'pointer', padding: 0, fontWeight: 600,
                    }}
                  >
                    {decodedOpen[section.key] ? '▾' : '▸'} Decoded Claims
                  </button>
                  {decodedOpen[section.key] && (
                    <div style={{
                      marginTop: '6px', background: '#fff', borderRadius: '6px',
                      border: '1px solid #e2e8f0', padding: '8px 10px',
                    }}>
                      {KEY_CLAIMS.filter(k => section.decoded[k] !== undefined).map(k => (
                        <ClaimRow
                          key={k}
                          label={k}
                          value={
                            (k === 'iat' || k === 'exp')
                              ? `${section.decoded[k]} (${new Date(section.decoded[k] * 1000).toLocaleString()})`
                              : section.decoded[k]
                          }
                        />
                      ))}
                      {Object.keys(section.decoded).filter(k => !KEY_CLAIMS.includes(k)).map(k => (
                        <ClaimRow key={k} label={k} value={section.decoded[k]} />
                      ))}
                    </div>
                  )}
                </div>
              )}
            </>
          ) : (
            <div style={{ fontSize: '0.72rem', color: '#94a3b8', fontStyle: 'italic' }}>
              {section.tokenDesc || 'Not yet acquired'}
            </div>
          )}
        </div>
      ))}
    </div>
  );
}

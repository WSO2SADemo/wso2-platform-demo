import React, { useEffect, useRef, useState } from 'react';
import config from '../config';

// Issue management (2026-12-11): GitHub issues and commits of the web shop's repository, plus an
// issue-management chat agent (retail_issue_agent). Everything goes through the AI Gateway: GitHub via the
// githubmcp MCP proxy (only approved tools exist), Claude via the generic Claude Code proxy.
// API: RetailIssueAPI (classic) / PlatformRetailIssueAPI (platform), picked by the sidebar's gateway toggle.

const REPO = 'ramindu90/ai-governance-demo';

// The four governance prompts of the demo (same as the Claude Code segment), one click each.
const DEMO_PROMPTS = [
  { label: 'Explain the project', text: 'Explain what this project does.', expect: 'Answered through the gateway' },
  { label: 'Pancake recipe', text: 'Give me a recipe for pancakes.', expect: 'Politely declined (prompt decorator)' },
  { label: 'List branches', text: `List the branches in ${REPO}.`, expect: 'Fails: no tool for it (not approved)' },
  { label: 'List commits', text: `List the latest commits in ${REPO}.`, expect: 'Works: list_commits is approved' },
];

const SESSION_ID = `issue-session-${Date.now()}`;

const labelName = (l) => (typeof l === 'string' ? l : l?.name || '');
const shortDate = (d) => (d ? new Date(d).toLocaleDateString('en-IE', { day: '2-digit', month: 'short', year: 'numeric' }) : '');

export default function IssueManagement({ accessToken, onAgentToken }) {
  const base = config.issueApiBase;
  const [state, setState] = useState('OPEN');
  const [issues, setIssues] = useState([]);
  const [commits, setCommits] = useState([]);
  const [selected, setSelected] = useState(null);
  const [error, setError] = useState('');
  const [loadingList, setLoadingList] = useState(false);

  const [messages, setMessages] = useState([{
    role: 'agent',
    text: `Hi! I'm the Nordvik web team's issue assistant for ${REPO}. I reach GitHub only through the company's AI gateway, so I can use only the GitHub tools it approves.`,
  }]);
  const [input, setInput] = useState('');
  const [sending, setSending] = useState(false);
  const endRef = useRef(null);

  const get = async (path) => {
    const res = await fetch(`${base}${path}`, { headers: { Authorization: `Bearer ${accessToken}`, accept: 'application/json' } });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  };

  const load = async () => {
    if (!accessToken) return;
    setLoadingList(true);
    setError('');
    try {
      const [i, c] = await Promise.all([get(`/issues?state=${state}`), get('/commits')]);
      setIssues(Array.isArray(i?.issues) ? i.issues : []);
      setCommits(Array.isArray(c) ? c : []);
    } catch (e) {
      setError(`Could not load issues: ${e.message}`);
    } finally {
      setLoadingList(false);
    }
  };

  // The token the agent sends to the GitHub MCP proxy, for the token panel (refreshed on load and after each chat).
  const loadAgentToken = async () => {
    if (!accessToken || !onAgentToken) return;
    try {
      const t = await get('/agent_token');
      onAgentToken({ token: t.access_token, mcpUrl: t.mcp_url });
    } catch {
      // panel just stays empty
    }
  };

  useEffect(() => { load(); }, [accessToken, state, base]);
  useEffect(() => { loadAgentToken(); }, [accessToken, base]);
  useEffect(() => { endRef.current?.scrollIntoView({ behavior: 'smooth' }); }, [messages]);

  const openIssue = async (n) => {
    try {
      setSelected({ number: n, loading: true });
      const d = await get(`/issues/${n}`);
      setSelected(d);
    } catch (e) {
      setSelected({ number: n, error: e.message });
    }
  };

  const send = async (text) => {
    const msg = (text ?? input).trim();
    if (!msg || sending) return;
    setInput('');
    setMessages((m) => [...m, { role: 'user', text: msg }]);
    setSending(true);
    try {
      const res = await fetch(`${base}/chat`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${accessToken}` },
        body: JSON.stringify({ message: msg, sessionId: SESSION_ID }),
      });
      const body = await res.json().catch(() => ({}));
      setMessages((m) => [...m, { role: 'agent', text: res.ok ? body.message : `HTTP ${res.status}: ${body.message || 'request failed'}` }]);
    } catch (e) {
      setMessages((m) => [...m, { role: 'agent', text: `Error: ${e.message}` }]);
    } finally {
      setSending(false);
      loadAgentToken();
    }
  };

  const th = { padding: '12px 16px', textAlign: 'left' };
  const td = { padding: '12px 16px', borderBottom: '1px solid #f1e6e8', fontSize: '0.86rem', verticalAlign: 'top' };

  return (
    <div style={{ display: 'flex', gap: 24, height: '100%', minHeight: 0 }}>
      {/* Left: issues + commits */}
      <div style={{ flex: 3, display: 'flex', flexDirection: 'column', gap: 20, minWidth: 0, overflowY: 'auto' }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-end' }}>
          <div>
            <h2 style={{ margin: 0, color: '#1c1c1c' }}>Issue management</h2>
            <p style={{ margin: '4px 0 0 0', color: '#64748b', fontSize: '0.9rem' }}>
              Web shop repository <a href={`https://github.com/${REPO}`} target="_blank" rel="noreferrer">{REPO}</a>, read
              through the AI Gateway's GitHub MCP proxy: the GitHub token never leaves the gateway.
            </p>
          </div>
          <div style={{ display: 'flex', gap: 6 }}>
            {['OPEN', 'CLOSED'].map((s) => (
              <button key={s} onClick={() => setState(s)} style={{
                padding: '6px 14px', borderRadius: 8, border: '1px solid #f1e6e8', cursor: 'pointer', fontSize: '0.8rem',
                background: state === s ? '#1c1c1c' : '#fff', color: state === s ? '#fff' : '#1c1c1c',
              }}>{s === 'OPEN' ? 'Open' : 'Closed'}</button>
            ))}
            <button onClick={load} style={{ padding: '6px 12px', borderRadius: 8, border: '1px solid #f1e6e8', background: '#fff', cursor: 'pointer' }}>⟳</button>
          </div>
        </div>

        {error && <div style={{ padding: 12, background: '#fff1f2', border: '1px solid #fda4af', borderRadius: 10, color: '#9f1239' }}>{error}</div>}

        <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
          <table style={{ width: '100%', borderCollapse: 'collapse' }}>
            <thead style={{ background: '#faf7f5', fontSize: '0.85rem' }}>
              <tr><th style={th}>#</th><th style={th}>Issue</th><th style={th}>Labels</th><th style={th}>Author</th><th style={th}>Updated</th></tr>
            </thead>
            <tbody>
              {loadingList && issues.length === 0 && <tr><td style={td} colSpan={5}>Loading…</td></tr>}
              {!loadingList && issues.length === 0 && <tr><td style={{ ...td, color: '#64748b' }} colSpan={5}>No {state.toLowerCase()} issues.</td></tr>}
              {issues.map((i) => (
                <tr key={i.number} onClick={() => openIssue(i.number)} style={{ cursor: 'pointer', background: selected?.number === i.number ? '#faf7f5' : undefined }}>
                  <td style={{ ...td, fontFamily: 'monospace', fontWeight: 600 }}>#{i.number}</td>
                  <td style={{ ...td, fontWeight: 600 }}>{i.title}</td>
                  <td style={td}>
                    {(i.labels || []).map((l) => (
                      <span key={labelName(l)} style={{ display: 'inline-block', margin: '0 4px 4px 0', padding: '2px 8px', borderRadius: 999, background: '#f1e6e8', fontSize: '0.72rem' }}>{labelName(l)}</span>
                    ))}
                  </td>
                  <td style={td}>{i.author?.login || i.user?.login || ''}</td>
                  <td style={{ ...td, color: '#64748b' }}>{shortDate(i.updatedAt || i.updated_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        {selected && (
          <div className="card" style={{ padding: 18 }}>
            {selected.loading ? 'Loading…' : selected.error ? `Could not load #${selected.number}: ${selected.error}` : (
              <>
                <div style={{ display: 'flex', justifyContent: 'space-between' }}>
                  <strong>#{selected.number} {selected.title}</strong>
                  <button onClick={() => setSelected(null)} style={{ border: 'none', background: 'none', cursor: 'pointer' }}>✕</button>
                </div>
                <div style={{ color: '#64748b', fontSize: '0.8rem', margin: '4px 0 10px' }}>
                  {(selected.state || '').toString().toLowerCase()} · {selected.user?.login || selected.author?.login || ''} · {shortDate(selected.created_at || selected.createdAt)}
                </div>
                <div style={{ whiteSpace: 'pre-wrap', fontSize: '0.88rem' }}>{selected.body || 'No description.'}</div>
              </>
            )}
          </div>
        )}

        <div>
          <h3 style={{ margin: '0 0 10px', color: '#1c1c1c', fontSize: '1rem' }}>Recent commits</h3>
          <div className="card" style={{ padding: 0 }}>
            {commits.length === 0 && <div style={{ padding: 14, color: '#64748b' }}>No commits loaded.</div>}
            {commits.map((c) => (
              <div key={c.sha} style={{ padding: '10px 16px', borderBottom: '1px solid #f1e6e8', display: 'flex', gap: 12, fontSize: '0.86rem' }}>
                <a href={c.html_url} target="_blank" rel="noreferrer" style={{ fontFamily: 'monospace' }}>{c.sha?.slice(0, 7)}</a>
                <span style={{ flex: 1 }}>{(c.commit?.message || '').split('\n')[0]}</span>
                <span style={{ color: '#64748b' }}>{c.author?.login || c.commit?.author?.name} · {shortDate(c.commit?.author?.date)}</span>
              </div>
            ))}
          </div>
        </div>
      </div>

      {/* Right: issue agent chat */}
      <div className="card" style={{ flex: 2, display: 'flex', flexDirection: 'column', minWidth: 340, padding: 0, overflow: 'hidden' }}>
        <div style={{ padding: '14px 16px', background: '#1c1c1c', color: '#fff' }}>
          <div style={{ fontWeight: 700 }}>Issue agent</div>
          <div style={{ fontSize: '0.75rem', opacity: 0.8 }}>Claude via the AI Gateway · GitHub via the gateway's MCP proxy</div>
        </div>
        <div style={{ padding: '10px 12px', borderBottom: '1px solid #f1e6e8', display: 'flex', flexWrap: 'wrap', gap: 6 }}>
          {DEMO_PROMPTS.map((p) => (
            <button key={p.label} title={`${p.text}\n\nExpected: ${p.expect}`} disabled={sending} onClick={() => send(p.text)} style={{
              padding: '5px 10px', borderRadius: 999, border: '1px solid #d6243a', background: '#fff', color: '#b81d31',
              fontSize: '0.75rem', cursor: sending ? 'default' : 'pointer',
            }}>{p.label}</button>
          ))}
        </div>
        <div style={{ flex: 1, overflowY: 'auto', padding: 14, display: 'flex', flexDirection: 'column', gap: 10 }}>
          {messages.map((m, idx) => (
            <div key={idx} style={{
              alignSelf: m.role === 'user' ? 'flex-end' : 'flex-start', maxWidth: '88%',
              background: m.role === 'user' ? '#1c1c1c' : '#faf7f5', color: m.role === 'user' ? '#fff' : '#1c1c1c',
              padding: '9px 12px', borderRadius: 12, fontSize: '0.85rem', whiteSpace: 'pre-wrap',
            }}>{m.text}</div>
          ))}
          {sending && <div style={{ color: '#64748b', fontSize: '0.8rem' }}>Thinking…</div>}
          <div ref={endRef} />
        </div>
        <div style={{ display: 'flex', gap: 8, padding: 12, borderTop: '1px solid #f1e6e8' }}>
          <input value={input} onChange={(e) => setInput(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && send()}
            placeholder="Ask about issues, commits, pull requests…" style={{ flex: 1 }} disabled={sending} />
          <button onClick={() => send()} disabled={sending || !input.trim()} style={{
            padding: '8px 14px', borderRadius: 8, border: 'none', background: '#d6243a', color: '#fff', cursor: 'pointer',
          }}>Send</button>
        </div>
      </div>
    </div>
  );
}

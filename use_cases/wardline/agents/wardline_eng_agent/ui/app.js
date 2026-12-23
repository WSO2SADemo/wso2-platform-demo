// The sample UI. It only talks to the agent's HTTP API (../agent/main.py): /info, /chat, /tokens, /reset.
// The agent's port comes from /config.js, which serve.py writes from config.env.
const API = `${location.protocol}//${location.hostname}:${window.AGENT_PORT || 8000}`;

let sessionId = crypto.randomUUID();
let samples = [];
let messages = [];
const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const linkify = (s) => esc(s).replace(/https:\/\/[^\s)\]]+/g, (u) => `<a href="${u}" target="_blank" rel="noreferrer">${u}</a>`);
const b64json = (p) => { try { const b = p.replace(/-/g, '+').replace(/_/g, '/'); return JSON.parse(decodeURIComponent(escape(atob(b + '='.repeat((4 - b.length % 4) % 4))))); } catch { return null; } };

async function api(path, body) {
  const r = await fetch(API + path, body === undefined ? {} : {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(d.detail || `HTTP ${r.status}`);
  return d;
}

// Left panel: what Agent Manager gives the agent
async function loadInfo() {
  try {
    const i = await api('/info');
    document.title = i.name; $('name').textContent = i.name; $('mark').textContent = (i.name || 'A')[0];
    $('chat-title').textContent = i.name;
    $('chat-sub').textContent = i.repo ? `Works on the GitHub repository ${i.repo}.` : 'Answers with the tools of its MCP server.';
    samples = i.samples || [];
    $('wiring').innerHTML = [
      ['LLM', `<code>${esc(i.llm_url)}</code><br><span class="muted">model ${esc(i.model)}, key in header API-Key</span>`],
      ['MCP', `<code>${esc(i.mcp_url)}</code><br><span class="muted">Agent ID security</span>`],
      ['Agent ID', `client <code>${esc(i.client_id)}</code><br><span class="muted">token from <code>${esc(i.token_endpoint)}</code>; asks for <code>${esc(i.requested_scopes)}</code></span>`],
      ['Traces', i.tracing ? `Agent Manager → your agent (<code>${esc(i.agent_id)}</code>) → Traces` : '<span class="muted">off (no OTEL_API_KEY)</span>'],
    ].map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join('');
    render();
  } catch (e) {
    $('wiring').innerHTML = `<dt>Error</dt><dd>Cannot reach the agent at <code>${esc(API)}</code>: ${esc(e.message)}</dd>`;
  }
}

async function loadToken(fresh) {
  try {
    const t = await api(`/tokens${fresh ? '?fresh=true' : ''}`);
    const scopes = (t.scope || '').split(' ').filter(Boolean);
    $('scopes').innerHTML = scopes.length ? scopes.map((s) => `<span class="scope">${esc(s)}</span>`).join('')
      : '<span class="scope none">no scopes: no role assigned</span>';
    const [h, p] = (t.agent_jwt || '').split('.');
    $('jwt').innerHTML = `<span class="h">${esc(h)}</span>.<span class="p">${esc(p)}</span>.<span class="s">signature hidden</span>`;
    $('claims').textContent = JSON.stringify({ header: b64json(h), payload: b64json(p) }, null, 2);
  } catch (e) {
    $('scopes').innerHTML = `<span class="scope none">token request failed: ${esc(e.message)}</span>`;
  }
}

// Chat
function render(list = messages) {
  const box = $('messages');
  if (!list.length) {
    box.innerHTML = `<div class="samples">${samples.map((s) => `<button class="sample">${esc(s)}</button>`).join('')}</div>`;
    box.querySelectorAll('.sample').forEach((b) => { b.onclick = () => send(b.textContent); });
    return;
  }
  box.innerHTML = list.map((m) => `<div class="msg ${m.role}"><div class="bubble ${m.typing ? 'typing' : ''}">${linkify(m.text)}</div>${
    m.trace?.length ? `<div class="chips">${m.trace.map((t) => {
      const cls = t.status === 'ok' ? '' : t.status.startsWith('refused') ? 'deny' : 'warn';
      return `<span class="chip ${cls}" title="${esc(t.status)}${t.detail ? ' · ' + esc(t.detail) : ''}">${esc(t.tool)}<small>${esc(t.status === 'ok' ? (t.detail || t.identity) : t.status)}</small></span>`;
    }).join('')}</div>` : ''}</div>`).join('');
  box.scrollTop = box.scrollHeight;
}

async function send(text) {
  const msg = (text ?? $('input').value).trim();
  if (!msg) return;
  $('input').value = ''; $('send').disabled = true;
  messages.push({ role: 'user', text: msg });
  render([...messages, { role: 'assistant', text: 'Working…', typing: true }]);
  try {
    const d = await api('/chat', { message: msg, sessionId });
    messages.push({ role: 'assistant', text: d.message, trace: d.trace });
  } catch (e) {
    messages.push({ role: 'assistant', text: `⚠ ${e.message}` });
  }
  $('send').disabled = false; render(); loadToken(false);
}

$('composer').onsubmit = (e) => { e.preventDefault(); send(); };
$('reset').onclick = async () => { await api('/reset', { sessionId }).catch(() => {}); sessionId = crypto.randomUUID(); messages = []; render(); };
$('refresh').onclick = () => loadToken(true);
loadInfo(); loadToken(false);

#!/bin/bash
# start.sh — start the Python agent and its UI on this machine, then open http://localhost:3000
#
# The agent is "externally hosted": it runs here, while its LLM, its MCP server, its identity (Agent ID) and its traces
# are in WSO2 Agent Manager. All settings are in config.env (copy config.example.env and fill it in).
#
#   ./start.sh                          start both; Ctrl-C stops both
#   ./start.sh --from-credentials [f]   demo owner only: write config.env from the repository's credentials.json
#                                       (agentManagerCredentials.wardline_eng_agent, filled by
#                                       use_cases/wardline/scripts/40-setup-agent-manager-github-agent.sh)
#
# Needs Python 3.10–3.13. Both servers listen on 127.0.0.1 only: there is no login.
set -euo pipefail
cd "$(dirname "$0")"
HERE="$PWD"
CONFIG="${AGENT_CONFIG:-$HERE/config.env}"

info() { echo "[INFO]  $*"; }
ok()   { echo "[OK]    $*"; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

# Python 3.10–3.13 (Traceloop 0.62.4, the version Agent Manager's own instrumentation uses, stops at 3.13)
PY=""
for p in python3.13 python3.12 python3.11 python3.10 python3; do
  command -v "$p" >/dev/null || continue
  "$p" -c 'import sys; sys.exit(not ((3, 10) <= sys.version_info[:2] <= (3, 13)))' 2>/dev/null && { PY=$p; break; }
done
[[ -n "$PY" ]] || fail "needs Python 3.10–3.13 (macOS: brew install python@3.12)"

# ─── demo owner: config.env from credentials.json ────────────────────────────
if [[ "${1:-}" == --from-credentials ]]; then
  CRED="${2:-$HERE/../../../../credentials.json}"
  [[ -f "$CRED" ]] || fail "no $CRED"
  [[ -f "$CONFIG" ]] && fail "$CONFIG exists: remove it first"
  "$PY" - "$CRED" config.example.env "$CONFIG" <<'EOF'
import json, sys
cred, template, out = sys.argv[1:]
c = json.load(open(cred)).get("agentManagerCredentials", {}).get("wardline_eng_agent") or {}
if not c.get("LLM_URL"):
    sys.exit("[ERROR] agentManagerCredentials.wardline_eng_agent is empty: run scripts/40-setup-agent-manager-github-agent.sh")
names = {"OTEL_ENDPOINT": "AMP_OTEL_ENDPOINT", "OTEL_API_KEY": "AMP_AGENT_API_KEY"}
lines = []
for line in open(template).read().splitlines():
    key = line.split("=", 1)[0] if "=" in line and not line.startswith("#") else None
    src = names.get(key, key)
    if key and c.get(src):
        lines.append(f'{key}="' + str(c[src]).replace("\\", "\\\\").replace('"', '\\"') + '"')
    elif key == "CA_FILE":
        lines.append("CA_FILE=../../../../EKS_cluster/ca/k8demo-root-ca.crt")
    else:
        lines.append(line)
open(out, "w").write("\n".join(lines) + "\n")
EOF
  chmod 600 "$CONFIG"
  ok "wrote $CONFIG from $CRED"
  exit 0
fi

# ─── settings ────────────────────────────────────────────────────────────────
if [[ ! -f "$CONFIG" ]]; then
  cp config.example.env "$CONFIG"; chmod 600 "$CONFIG"
  fail "created config.env from config.example.env: fill it in with your agent's values from Agent Manager, then run ./start.sh again"
fi
SETTINGS=$("$PY" agent/config.py "$CONFIG") || exit 1
eval "$SETTINGS"   # AGENT_PORT UI_PORT CA_FILE HOSTS (validated, quoted by config.py)
info "settings from $CONFIG"

[[ -z "$CA_FILE" || -f "$CA_FILE" ]] || warn "CA_FILE $CA_FILE not found: HTTPS to Agent Manager will fail if it uses a private CA"
for h in $HOSTS; do
  "$PY" -c 'import socket, sys; socket.gethostbyname(sys.argv[1])' "$h" 2>/dev/null \
    || fail "$h does not resolve: add the Agent Manager lines to /etc/hosts (ask the demo owner)"
done
for port in "$AGENT_PORT" "$UI_PORT"; do
  "$PY" -c 'import socket, sys; s = socket.socket(); s.bind(("127.0.0.1", int(sys.argv[1])))' "$port" 2>/dev/null \
    || fail "port $port is in use: stop what uses it, or set AGENT_PORT / UI_PORT in config.env"
done

# ─── virtualenv (once, and again when requirements.txt changes) ──────────────
VENV="${VENV:-$HERE/.venv}"
if [[ ! -x "$VENV/bin/python" ]]; then
  info "creating $VENV with $PY"
  "$PY" -m venv "$VENV"
fi
if [[ ! -f "$VENV/.req" ]] || ! cmp -s agent/requirements.txt "$VENV/.req"; then
  info "installing Python packages (first run takes a minute)"
  "$VENV/bin/pip" install -q --disable-pip-version-check -r agent/requirements.txt
  cp agent/requirements.txt "$VENV/.req"
fi

# ─── start both; Ctrl-C stops both ───────────────────────────────────────────
PIDS=()
cleanup() { trap - INT TERM EXIT; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null; echo; info "stopped"; }
trap cleanup INT TERM EXIT

(cd agent && AGENT_CONFIG="$CONFIG" exec "$VENV/bin/uvicorn" main:app --host 127.0.0.1 --port "$AGENT_PORT") &
PIDS+=($!)
for _ in $(seq 60); do
  kill -0 "${PIDS[0]}" 2>/dev/null || fail "the agent did not start: see its log above"
  curl -fsS "http://127.0.0.1:$AGENT_PORT/health" >/dev/null 2>&1 && break
  sleep 0.5
done
ok "agent → http://localhost:$AGENT_PORT   (API: /info /chat /tokens /reset)"

"$PY" ui/serve.py "$UI_PORT" "$AGENT_PORT" &
PIDS+=($!)
ok "UI    → http://localhost:$UI_PORT   (Ctrl-C stops both)"
wait -n 2>/dev/null || wait

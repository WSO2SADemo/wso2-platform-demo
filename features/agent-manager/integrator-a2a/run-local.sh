#!/usr/bin/env bash
# Run the scenario on this machine, no Agent Manager: pack MCP server (:8084), specialist A2A agent (:9099),
# concierge chat agent (:8000). OpenAI is called directly with credentials.json -> openAI.wso2openAIKey.
#
#   ./run-local.sh <retail|insurance|energy|tax>   start (stops a previous run first)
#   ./run-local.sh stop                            stop everything this script started
#
# MCP server: ~/WSO2Integrator/ipaas/<scenario mcpServer.devantFolder>/target/bin/*.jar (build it there with
# `bal build` if missing), or set MCP_URL to use another one (e.g. the Devant URL + MCP_API_KEY/MCP_API_KEY_HEADER).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
RUN="$HERE/.run"
IPAAS="${IPAAS_DIR:-$HOME/WSO2Integrator/ipaas}"
mkdir -p "$RUN"

stop() {
  for p in concierge specialist mcp backend; do
    if [[ -f "$RUN/$p.pid" ]]; then kill "$(cat "$RUN/$p.pid")" 2>/dev/null || true; rm -f "$RUN/$p.pid"; fi
  done
  # bal run forks a java child; make sure nothing is left on the ports
  for port in 8000 8082 8083 8084 9099; do
    pid=$(lsof -tiTCP:$port -sTCP:LISTEN 2>/dev/null || true); [[ -n "$pid" ]] && kill $pid 2>/dev/null || true
  done
  echo "stopped"
}

# start_bg <name> <dir> <cmd...>: detached, all I/O to .run/<name>.log, pid in .run/<name>.pid
start_bg() {
  local name="$1" dir="$2"; shift 2
  ( cd "$dir" && exec nohup "$@" </dev/null >"$RUN/$name.log" 2>&1 ) </dev/null >/dev/null 2>&1 &
  echo $! > "$RUN/$name.pid"
}

[[ "${1:-}" == "" ]] && { echo "usage: $0 <scenario>|stop"; exit 1; }
[[ "$1" == "stop" ]] && { stop; exit 0; }
SCENARIO="$1"
[[ -f "$HERE/scenarios/$SCENARIO.json" ]] || { echo "unknown scenario $SCENARIO (see scenarios/)"; exit 1; }
stop >/dev/null

OPENAI_API_KEY="$(python3 -c "import json;print(json.load(open('$REPO/credentials.json'))['openAI']['wso2openAIKey'])")"
export OPENAI_API_KEY SCENARIO
python3 "$HERE/scripts/gen-scenarios.py" >/dev/null

# 1. MCP server (+ its REST backend when the scenario names one: insurancemcp calls insuranceservice :8082/:8083)
if [[ -z "${MCP_URL:-}" ]]; then
  folder=$(python3 -c "import json;print(json.load(open('$HERE/scenarios/$SCENARIO.json'))['mcpServer']['devantFolder'])")
  backend=$(python3 -c "import json;print(json.load(open('$HERE/scenarios/$SCENARIO.json'))['mcpServer'].get('backendFolder',''))")
  if [[ -n "$backend" ]]; then
    bjar=$(ls "$IPAAS/$backend"/target/bin/*.jar 2>/dev/null | head -1 || true)
    [[ -n "$bjar" ]] || { echo "no backend jar in $IPAAS/$backend/target/bin (run 'bal build' there)"; exit 1; }
    # run outside the package folder: its Config.toml holds keys the REST services don't use (unused-config error)
    start_bg backend "$RUN" bal run "$bjar"
  fi
  jar=$(ls "$IPAAS/$folder"/target/bin/*.jar 2>/dev/null | head -1 || true)
  [[ -n "$jar" ]] || { echo "no MCP jar in $IPAAS/$folder/target/bin (run 'bal build' there, or set MCP_URL)"; exit 1; }
  start_bg mcp "$IPAAS/$folder" bal run "$jar"
  export MCP_URL=http://localhost:8084/mcp MCP_AUTH=none
  for _ in $(seq 1 30); do
    curl -s -o /dev/null -w '%{http_code}' -X POST "$MCP_URL" -H 'content-type: application/json' \
      -H 'accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | grep -q 200 && break
    sleep 2
  done
fi
echo "MCP: $MCP_URL"

# 2. Specialist (Python A2A)
if [[ ! -x "$HERE/.venv/bin/python" ]]; then
  PY=$(command -v python3.12 || command -v python3.11 || command -v python3)
  "$PY" -m venv "$HERE/.venv"
  "$HERE/.venv/bin/pip" install -q -r "$HERE/specialist-agent/requirements.txt"
fi
start_bg specialist "$HERE/specialist-agent" "$HERE/.venv/bin/python" main.py

# 3. Concierge (WSO2 Integrator / Ballerina 2201.13.x, same as the Agent Manager buildpack)
BAL_DIST=$(sed -n 's/^distribution = "\(.*\)"/\1/p' "$HERE/concierge-agent/Ballerina.toml")
PREV_DIST=$(bal version | sed -n 's/^Ballerina \([0-9.]*\).*/\1/p')
bal dist use "$BAL_DIST" >/dev/null
(cd "$HERE/concierge-agent" && bal build >/dev/null 2>&1) || { bal dist use "$PREV_DIST" >/dev/null; echo "concierge build failed: cd concierge-agent && bal build"; exit 1; }
export SPECIALIST_A2A_URL=http://localhost:9099
start_bg concierge "$HERE/concierge-agent" bal run target/bin/concierge_agent.jar
for _ in $(seq 1 30); do curl -s -m 2 localhost:8000/health >/dev/null && curl -s -m 2 localhost:9099/health >/dev/null && break; sleep 2; done
bal dist use "$PREV_DIST" >/dev/null

echo "concierge: $(curl -s localhost:8000/health)"
echo "specialist: $(curl -s localhost:9099/health)"
echo "logs: $RUN/{mcp,specialist,concierge}.log   chat: curl localhost:8000/chat -d '{\"session_id\":\"s1\",\"message\":\"...\"}' -H 'content-type: application/json'"

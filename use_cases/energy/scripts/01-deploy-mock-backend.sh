#!/bin/bash
set -e
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/render-local-config.py" energy --quiet   # fresh clone: gitignored Config.toml/config-maps/secrets from *.tmpl + credentials.json
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/sync-google-demo-user.py" energy   # demoUsers.googleUser -> backend config (Google-login demo data)

# ========================================
# STEP 1: Deploy the energy mock backend (incl. its MCP server)
#
# Builds + deploys use_cases/energy/mock_energy_backend (calls its own
# arm64-deploy.sh — bal build, a local-image shortcut if no Docker Hub login
# is configured on this machine, the ConfigMap, generated K8s Deployment +
# HPA, and a Service exposing ports 8082 (Customer API), 8083 (Internal/
# Agent API), and 8084 (MCP server, path /mcp — see mcp_server.bal)), then
# validates the MCP server is proxy-able (REST call to APIM's own
# validate-mcp-server endpoint) and lists its tools (and warns if they differ from api_portal/customer-employee-mcp-tools.json).
#
# Split out of the original combined script
# (01-deploy-mock-backend-mcp-and-publish-apis-and-proxymcp.sh) so
# "deploy the backend" and "publish it through APIM AIO" are two
# independent, separately re-runnable steps — see
# 02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh for the latter.
#
# Prerequisites: ballerina (`bal`) on PATH, kubectl configured against the
# target cluster.
#
# Idempotent — safe to re-run.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

BACKEND_DIR="$USECASE_DIR/mock_energy_backend"
MCP_URL="http://energy-backend-svc.ballerina.svc.cluster.local:8084"

echo "================================================"
echo "  Energy use case — Step 1: mock backend"
echo "================================================"

echo ""
echo "--- Building and deploying energy_backend ---"
bash "$BACKEND_DIR/arm64-deploy.sh"

echo ""
echo "--- Validating the MCP server is proxy-able via APIM (REST call, not the UI) ---"
echo "URL: ${MCP_URL}  (no /mcp suffix — APIM's validator appends its own; giving"
echo "it .../8084/mcp would make it probe .../8084/mcp/mcp and 404)"
# The rollout finishes when the pod is Ready, which can be a few seconds before the Ballerina MCP listener
# accepts connections ("Connection refused" on a fresh deploy, hit 2026-11-19) — retry for up to ~2 min.
for attempt in $(seq 1 24); do
  MCP_VALIDATE_RESP=$(curl -sk -X POST "https://aio.demo.choreolabs.com/api/am/publisher/v4/mcp-servers/validate-mcp-server" \
    -u admin:admin \
    -H "Content-Type: application/json" \
    -d "{\"url\": \"${MCP_URL}\", \"securityInfo\": {\"isSecure\": false}}")
  echo "$MCP_VALIDATE_RESP" | grep -q '"isValid":true' && break
  echo "  MCP server not reachable yet (attempt $attempt/24) — retrying in 5s"; sleep 5
done

echo "$MCP_VALIDATE_RESP" | MCP_TOOLS_FILE="$USECASE_DIR/api_portal/customer-employee-mcp-tools.json" python3 -c "
import sys, json, os
d = json.load(sys.stdin)
if not d.get('isValid'):
    print('MCP validation FAILED:', d.get('errorMessage'))
    sys.exit(1)
tools = json.loads(d['content'])['tools']
print(f'MCP validation OK — {len(tools)} tools discovered:')
for t in tools:
    print(f'  - {t[\"name\"]}: {t[\"description\"][:80]}')
# 02.1/02.2/27 publish the tools from api_portal/customer-employee-mcp-tools.json — it must match the server
want = {t['name'] for t in json.load(open(os.environ['MCP_TOOLS_FILE']))['tools']}
have = {t['name'] for t in tools}
if want != have:
    print('[WARN] api_portal/customer-employee-mcp-tools.json is out of date vs the MCP server — only in the file:',
          sorted(want - have), '/ only on the server:', sorted(have - want), '— regenerate it from tools/list')
"

echo ""
echo "================================================"
echo "  Done."
echo "  Customer API backend: http://energy-backend-svc.ballerina.svc.cluster.local:8082"
echo "  Internal/Agent API backend: http://energy-backend-svc.ballerina.svc.cluster.local:8083"
echo "  MCP server backend: ${MCP_URL}"
echo ""
echo "  Next: 02.1-create-publish-and-deploy-apis-and-mcp-in-aio-gw.sh"
echo "  to publish EnergyCustomerAPI/EnergyInternalAPI and the"
echo "  energymcp MCP proxy into APIM AIO."
echo "================================================"

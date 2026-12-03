#!/usr/bin/env bash
# configure-icp-integration.sh
#
# Registers a Ballerina project as a monitored runtime in the Integration
# Control Plane (ICP) — creates the ICP project/integration (if they don't
# already exist), generates a runtime secret, and wires the
# wso2/icp.runtime.bridge module into the project's main.bal, Ballerina.toml,
# and Config.toml (+ optionally a config-map-*.yaml used for k8s deployment).
#
# Generic across use cases — not tied to any specific integration. Written
# after doing this by hand for use_cases/insurance/integration/
# insurance_customer_agent and insurance_internal_agent; see
# [[project_icp_deployment.md]] in memory / docs/README_apim_deployment_with_selfhosted_gw.md's
# Step 6 section for that worked example.
#
# Talks to ICP's GraphQL API directly (createProject / createComponent /
# createOrgSecret mutations) rather than the console UI — createOrgSecret
# returns the same one-time secret the console's "Add Runtime -> Generate
# Secret" button produces, it's just not documented as scriptable. Requires
# ICP to already be deployed and reachable (scripts/deployment/06-deploy-icp.sh)
# with the default admin/admin login still valid (or ICP.adminUser/
# adminPassword overridden in credentials.json).
#
# Idempotent — safe to re-run: project/component/secret are looked up in
# credentials.json's "ICP" block first (and, for project/component, also
# looked up live in ICP by name/handler if not yet cached) before creating
# anything new. The one deliberate exception is the secret itself: ICP never
# returns it again after creation (createOrgSecret is one-time-displayed,
# same as the console), so once credentials.json has one cached for an
# integration, this script reuses it rather than silently rotating it (a
# rotation would break whatever runtime is already using the old one). To
# force a fresh secret, revoke the old one from the ICP console (or via
# revokeOrgSecret) and delete that integration's "secret" field from
# credentials.json's ICP block before re-running.
#
# Usage:
#   ./configure-icp-integration.sh <bal-project-dir> <icp-project-handler> \
#       <icp-project-display-name> <icp-integration-name> \
#       [icp-environment=dev] [config-map-yaml-path] [runtime-name]
#
# Example (what was run for the insurance use case):
#   ./configure-icp-integration.sh \
#     ../../use_cases/insurance/integration/insurance_customer_agent \
#     insurance "Insurance" insurance-customer-agent dev \
#     ../../use_cases/insurance/integration/insurance_customer_agent/config-map-insurance_customer_agent.yaml
#
# ICP 2.1.0 (2026-10-18): list queries (environments/projects/components/runtimes)
# return a page — results are under `items`. Mutations are unchanged from 2.0.0.
#
# ICP_DISPLAY_TYPE (env, optional): integration type shown in ICP, set on create only —
# ballerinaWorkflow = "Workflow" (durable workflows + human tasks; enables the integration-level
# Workflows view), ballerinaService (ICP's default for BI), scheduledTask, ballerinaEventHandler.
#
# Requires: curl, python3, ICP reachable at credentials.json's ICP.baseUrl
# (defaults to https://icp.demo.choreolabs.com).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ $# -ge 4 ]] || fail "Usage: $0 <bal-project-dir> <icp-project-handler> <icp-project-display-name> <icp-integration-name> [icp-environment=dev] [config-map-yaml-path] [runtime-name]"

BAL_PROJECT_DIR="$(cd "$1" && pwd)"
ICP_PROJECT_HANDLER="$2"
ICP_PROJECT_NAME="$3"
ICP_INTEGRATION_NAME="$4"
ICP_ENVIRONMENT="${5:-dev}"
CONFIG_MAP_YAML="${6:-}"
RUNTIME_NAME="${7:-${ICP_INTEGRATION_NAME}-1}"

MAIN_BAL="$BAL_PROJECT_DIR/main.bal"
BALLERINA_TOML="$BAL_PROJECT_DIR/Ballerina.toml"
CONFIG_TOML="$BAL_PROJECT_DIR/Config.toml"

# A use-case pack's Config.toml/config-map are gitignored: on a fresh clone create them from the pack's *.tmpl first
_abs_dir=$(cd "$BAL_PROJECT_DIR" 2>/dev/null && pwd || true)
if [[ "$_abs_dir" =~ /use_cases/([^/]+)/ ]]; then
  _root="${_abs_dir%%/use_cases/*}"
  [[ -f "$_root/scripts/usecase/render-local-config.py" ]] && python3 "$_root/scripts/usecase/render-local-config.py" "${BASH_REMATCH[1]}" --quiet
fi

[[ -f "$MAIN_BAL" ]] || fail "main.bal not found under $BAL_PROJECT_DIR"
[[ -f "$BALLERINA_TOML" ]] || fail "Ballerina.toml not found under $BAL_PROJECT_DIR"
[[ -f "$CONFIG_TOML" ]] || fail "Config.toml not found under $BAL_PROJECT_DIR"
[[ -z "$CONFIG_MAP_YAML" || -f "$CONFIG_MAP_YAML" ]] || fail "config-map yaml not found: $CONFIG_MAP_YAML"

[[ -f "$CREDENTIALS_FILE" ]] || echo '{}' > "$CREDENTIALS_FILE"

read_json() {
  # read_json <dotted.path> [default]
  python3 -c "
import json, sys
path = '$CREDENTIALS_FILE'
try:
    d = json.load(open(path))
except Exception:
    d = {}
node = d
for key in '$1'.split('.'):
    node = node.get(key, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')
"
}

ICP_BASE_URL=$(read_json "ICP.baseUrl")
[[ -n "$ICP_BASE_URL" ]] || ICP_BASE_URL="https://icp.demo.choreolabs.com"
ICP_ADMIN_USER=$(read_json "ICP.adminUser")
[[ -n "$ICP_ADMIN_USER" ]] || ICP_ADMIN_USER="admin"
ICP_ADMIN_PASSWORD=$(read_json "ICP.adminPassword")
[[ -n "$ICP_ADMIN_PASSWORD" ]] || ICP_ADMIN_PASSWORD="admin"
ICP_ORG_ID=$(read_json "ICP.orgId")
[[ -n "$ICP_ORG_ID" ]] || ICP_ORG_ID="1"
ICP_ORG_HANDLER=$(read_json "ICP.orgHandler")
[[ -n "$ICP_ORG_HANDLER" ]] || ICP_ORG_HANDLER="default"

echo "================================================"
echo "  Configure ICP integration: $ICP_INTEGRATION_NAME"
echo "  Project: $ICP_PROJECT_NAME ($ICP_PROJECT_HANDLER) / env: $ICP_ENVIRONMENT"
echo "  Bal project: $BAL_PROJECT_DIR"
echo "================================================"

# ─── Phase 0: login ───────────────────────────────────────────────────────────
# Offline mode (2026-11-19): when ICP is not reachable (e.g. icp-deployment scaled to 0) but
# credentials.json already caches this integration's project id, component id and runtime secret, skip
# Phases 1-5 and only (re)write the bridge config (Phases 6-8). The runtime then simply retries its
# heartbeat until ICP is back. Without a complete cache, ICP is still required.
log "Phase 0: Logging in to ICP at $ICP_BASE_URL"
LOGIN_RESP=$(curl -sk --max-time 10 -X POST "$ICP_BASE_URL/auth/login" -H "Content-Type: application/json" \
  -d "{\"username\":\"$ICP_ADMIN_USER\",\"password\":\"$ICP_ADMIN_PASSWORD\"}")
TOKEN=$(python3 -c "import json,sys
try: print(json.loads(sys.argv[1]).get('token',''))
except Exception: print('')" "$LOGIN_RESP")
ICP_OFFLINE=0; ENV_ID="(cached)"
if [[ -z "$TOKEN" ]]; then
  PROJECT_ID=$(read_json "ICP.projects.${ICP_PROJECT_HANDLER}.id")
  COMPONENT_ID=$(read_json "ICP.integrations.${ICP_INTEGRATION_NAME}.id")
  SECRET=$(read_json "ICP.integrations.${ICP_INTEGRATION_NAME}.secret")
  [[ -n "$PROJECT_ID" && -n "$COMPONENT_ID" && -n "$SECRET" ]] \
    || fail "ICP login failed and credentials.json has no complete cache for '$ICP_INTEGRATION_NAME'. Response: $LOGIN_RESP"
  ICP_OFFLINE=1
  warn "ICP not reachable — using the cached project/integration/secret from credentials.json (offline mode)"
else
  ok "Logged in to ICP as $ICP_ADMIN_USER"
fi

gql() {
  # gql <json-request-body>
  local resp
  resp=$(curl -sk "$ICP_BASE_URL/graphql" -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -d "$1")
  if python3 -c "import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d.get('errors') else 1)" "$resp" 2>/dev/null; then
    fail "GraphQL call failed: $resp"
  fi
  echo "$resp"
}

if [[ "$ICP_OFFLINE" != 1 ]]; then
# ─── Phase 1: environment ────────────────────────────────────────────────────
log "Phase 1: Resolving environment '$ICP_ENVIRONMENT'"
ENV_RESP=$(gql '{"query":"query { environments { items { id handler } } }"}')
ENV_ID=$(python3 -c "
import json,sys
envs = json.loads(sys.argv[1])['data']['environments']['items']
print(next((e['id'] for e in envs if e['handler'] == '$ICP_ENVIRONMENT'), ''))
" "$ENV_RESP")
[[ -n "$ENV_ID" ]] || fail "Environment '$ICP_ENVIRONMENT' not found in ICP. Built-ins are 'dev'/'prod' — create custom ones from the ICP console first (Environments -> + Create)."
ok "Environment '$ICP_ENVIRONMENT' -> $ENV_ID"

# ─── Phase 2: project (create if missing) ────────────────────────────────────
log "Phase 2: Resolving ICP project '$ICP_PROJECT_HANDLER'"
CACHED_PROJECT_ID=$(read_json "ICP.projects.${ICP_PROJECT_HANDLER}.id")
PROJECT_ID="$CACHED_PROJECT_ID"
if [[ -z "$PROJECT_ID" ]]; then
  PROJ_RESP=$(gql "{\"query\":\"query { projects(orgId: $ICP_ORG_ID) { items { id handler } } }\"}")
  PROJECT_ID=$(python3 -c "
import json,sys
projs = json.loads(sys.argv[1])['data']['projects']['items']
print(next((p['id'] for p in projs if p['handler'] == '$ICP_PROJECT_HANDLER'), ''))
" "$PROJ_RESP")
fi
if [[ -z "$PROJECT_ID" ]]; then
  CREATE_RESP=$(gql "{\"query\":\"mutation(\$p: ProjectInput!) { createProject(project: \$p) { id } }\",\"variables\":{\"p\":{\"orgId\":$ICP_ORG_ID,\"orgHandler\":\"$ICP_ORG_HANDLER\",\"name\":\"$ICP_PROJECT_NAME\",\"projectHandler\":\"$ICP_PROJECT_HANDLER\"}}}")
  PROJECT_ID=$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['data']['createProject']['id'])" "$CREATE_RESP")
  ok "Created ICP project '$ICP_PROJECT_NAME' ($ICP_PROJECT_HANDLER) -> $PROJECT_ID"
else
  warn "ICP project '$ICP_PROJECT_HANDLER' already exists -> $PROJECT_ID (not recreating)"
fi

# ─── Phase 3: component/integration (create if missing) ─────────────────────
log "Phase 3: Resolving ICP integration '$ICP_INTEGRATION_NAME'"
CACHED_COMPONENT_ID=$(read_json "ICP.integrations.${ICP_INTEGRATION_NAME}.id")
COMPONENT_ID="$CACHED_COMPONENT_ID"
if [[ -z "$COMPONENT_ID" ]]; then
  COMP_RESP=$(gql "{\"query\":\"query(\$org: String!, \$proj: String!) { components(orgHandler: \$org, projectId: \$proj) { items { id name } } }\",\"variables\":{\"org\":\"$ICP_ORG_HANDLER\",\"proj\":\"$PROJECT_ID\"}}")
  COMPONENT_ID=$(python3 -c "
import json,sys
comps = json.loads(sys.argv[1])['data']['components']['items']
print(next((c['id'] for c in comps if c['name'] == '$ICP_INTEGRATION_NAME'), ''))
" "$COMP_RESP")
fi
if [[ -z "$COMPONENT_ID" ]]; then
  CREATE_RESP=$(gql "{\"query\":\"mutation(\$c: ComponentInput!) { createComponent(component: \$c) { id } }\",\"variables\":{\"c\":{\"projectId\":\"$PROJECT_ID\",\"name\":\"$ICP_INTEGRATION_NAME\",\"componentType\":\"BI\",\"orgId\":$ICP_ORG_ID,\"orgHandler\":\"$ICP_ORG_HANDLER\"${ICP_DISPLAY_TYPE:+,\"displayType\":\"$ICP_DISPLAY_TYPE\"}}}}")
  COMPONENT_ID=$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['data']['createComponent']['id'])" "$CREATE_RESP")
  ok "Created ICP integration '$ICP_INTEGRATION_NAME' -> $COMPONENT_ID"
else
  warn "ICP integration '$ICP_INTEGRATION_NAME' already exists -> $COMPONENT_ID (not recreating)"
fi

# ─── Phase 4: runtime secret (generate once, then reuse) ────────────────────
log "Phase 4: Resolving runtime secret"
SECRET=$(read_json "ICP.integrations.${ICP_INTEGRATION_NAME}.secret")
if [[ -n "$SECRET" ]]; then
  warn "Reusing cached secret from credentials.json (ICP never returns an existing secret's value — delete ICP.integrations.${ICP_INTEGRATION_NAME}.secret there and revoke it in the ICP console first if you need a fresh one)"
else
  SECRET_RESP=$(gql "{\"query\":\"mutation { createOrgSecret(environmentId: \\\"$ENV_ID\\\", componentId: \\\"$COMPONENT_ID\\\") }\"}")
  SECRET=$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['data']['createOrgSecret'])" "$SECRET_RESP")
  [[ -n "$SECRET" ]] || fail "createOrgSecret returned an empty secret"
  ok "Generated a new runtime secret"
fi

# ─── Phase 5: save state to credentials.json ─────────────────────────────────
log "Phase 5: Saving ICP state to credentials.json"
python3 -c "
import json
path = '$CREDENTIALS_FILE'
with open(path) as f:
    d = json.load(f)
icp = d.setdefault('ICP', {})
icp.setdefault('baseUrl', '$ICP_BASE_URL')
icp.setdefault('adminUser', '$ICP_ADMIN_USER')
icp.setdefault('adminPassword', '$ICP_ADMIN_PASSWORD')
icp.setdefault('orgId', '$ICP_ORG_ID')
icp.setdefault('orgHandler', '$ICP_ORG_HANDLER')
projects = icp.setdefault('projects', {})
projects['$ICP_PROJECT_HANDLER'] = {'id': '''$PROJECT_ID''', 'name': '$ICP_PROJECT_NAME'}
integrations = icp.setdefault('integrations', {})
integrations['$ICP_INTEGRATION_NAME'] = {
    'id': '''$COMPONENT_ID''',
    'projectHandler': '$ICP_PROJECT_HANDLER',
    'environment': '$ICP_ENVIRONMENT',
    'runtime': '$RUNTIME_NAME',
    'secret': '''$SECRET''',
}
with open(path, 'w') as f:
    json.dump(d, f, indent=2)
    f.write('\n')
"
ok "Saved ICP.projects.${ICP_PROJECT_HANDLER} and ICP.integrations.${ICP_INTEGRATION_NAME} to credentials.json"

fi

# ─── Phase 6: wire main.bal ───────────────────────────────────────────────────
log "Phase 6: Ensuring main.bal imports wso2/icp.runtime.bridge"
if grep -q "wso2/icp\.runtime\.bridge" "$MAIN_BAL"; then
  warn "main.bal already imports icp.runtime.bridge — skipping"
else
  python3 -c "
path = '$MAIN_BAL'
with open(path) as f:
    lines = f.readlines()
last_import = 0
for i, line in enumerate(lines):
    if line.startswith('import '):
        last_import = i
lines.insert(last_import + 1, 'import wso2/icp.runtime.bridge as _;\n')
with open(path, 'w') as f:
    f.writelines(lines)
"
  ok "Added 'import wso2/icp.runtime.bridge as _;' to main.bal"
fi

# ─── Phase 7: wire Ballerina.toml ─────────────────────────────────────────────
log "Phase 7: Ensuring Ballerina.toml has remoteManagement=true"
if grep -q "^remoteManagement\s*=\s*true" "$BALLERINA_TOML"; then
  warn "Ballerina.toml already has remoteManagement=true — skipping"
else
  python3 -c "
path = '$BALLERINA_TOML'
with open(path) as f:
    content = f.read()
if '[build-options]' in content:
    content = content.replace('[build-options]', '[build-options]\nremoteManagement=true', 1)
else:
    content += '\n[build-options]\nremoteManagement=true\n'
with open(path, 'w') as f:
    f.write(content)
"
  ok "Added remoteManagement=true to Ballerina.toml"
fi

# ─── Phase 8: wire [wso2.icp.runtime.bridge] into a TOML file ────────────────
# Shared by Config.toml (no indentation) and a config-map-*.yaml's
# BAL_CONFIG_DATA literal block (indented to match its existing content).
write_icp_block() {
  local target_file="$1" indent="$2"
  python3 -c "
import re

path = '$target_file'
indent = '$indent'
with open(path) as f:
    content = f.read()

block_lines = [
    '[wso2.icp.runtime.bridge]',
    'environment = \"$ICP_ENVIRONMENT\"',
    'project = \"$ICP_PROJECT_HANDLER\"',
    'integration = \"$ICP_INTEGRATION_NAME\"',
    'runtime = \"$RUNTIME_NAME\"',
    'secret = \"$SECRET\"',
    'serverUrl = \"https://icp-service.icp.svc.cluster.local:9445\"',
]

# Bounded to the exact keys this script writes (plus blank lines) rather
# than 'consume until the next [section] or end of file' — the latter
# silently swallowed trailing unrelated content (e.g. commented-out example
# sections after this block, when this happens to be the last real section
# in the file) since a bare '\\Z' is a valid stop condition too.
key_alt = '|'.join(['environment', 'project', 'integration', 'runtime', 'secret', 'serverUrl', 'heartbeatInterval'])
line_pat = r'(?:' + re.escape(indent) + r'(?:' + key_alt + r')\s*=.*\n|[ \t]*\n)'
pattern = re.compile(
    r'^' + re.escape(indent) + r'\[wso2\.icp\.runtime\.bridge\]\n'
    r'(?:' + line_pat + r')*',
    re.MULTILINE,
)

# heartbeatInterval (bridge default 10 s): kept if the block already sets one; otherwise 60 s for an
# integration that exports traces to Agent Manager ([ballerina.otel] present). With tracing on, every
# heartbeat is a 5-span trace in the Agent Manager org (~43k spans/agent/day at 10 s), which burned
# the SaaS 'Trace Spans Ingested' quota (2026-11-25). ICP's heartbeatTimeoutSeconds is raised to 150
# to match (k8_deployments/integration-control-plane-*/kubernetes/icp-config.yaml).
# configure-agent-manager-integration.sh sets the same value; keep AMP_HEARTBEAT_INTERVAL in sync.
m = pattern.search(content)
hb = re.search(r'^\s*heartbeatInterval\s*=\s*(\d+)', m.group(0), re.MULTILINE) if m else None
if hb:
    block_lines.append('heartbeatInterval = ' + hb.group(1))
elif re.search(r'^\s*\[ballerina\.otel\]', content, re.MULTILINE):
    block_lines.append('heartbeatInterval = 60')
block = '\n'.join(indent + l for l in block_lines) + '\n'

if m:
    content = pattern.sub(block, content, count=1)
    print('replaced')
else:
    sep = '' if content.endswith('\n\n') else ('\n' if content.endswith('\n') else '\n\n')
    content = content + sep + block
    print('appended')
with open(path, 'w') as f:
    f.write(content)
"
}

log "Phase 8: Writing [wso2.icp.runtime.bridge] into Config.toml"
ACTION=$(write_icp_block "$CONFIG_TOML" "")
ok "Config.toml: $ACTION [wso2.icp.runtime.bridge] block"

if [[ -n "$CONFIG_MAP_YAML" ]]; then
  log "Phase 8b: Writing [wso2.icp.runtime.bridge] into $(basename "$CONFIG_MAP_YAML")"
  # Match the indentation already used by the existing BAL_CONFIG_DATA content
  # (this repo's config-map-*.yaml files use 4 spaces — detect it rather than
  # assume, in case a future file differs).
  YAML_INDENT=$(python3 -c "
import re
with open('$CONFIG_MAP_YAML') as f:
    content = f.read()
m = re.search(r'BAL_CONFIG_DATA: \|\n( +)\S', content)
print(m.group(1) if m else '    ')
")
  ACTION=$(write_icp_block "$CONFIG_MAP_YAML" "$YAML_INDENT")
  ok "$(basename "$CONFIG_MAP_YAML"): $ACTION [wso2.icp.runtime.bridge] block"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  ICP project      : $ICP_PROJECT_NAME ($ICP_PROJECT_HANDLER) -> $PROJECT_ID"
echo "  ICP integration   : $ICP_INTEGRATION_NAME -> $COMPONENT_ID"
echo "  Environment       : $ICP_ENVIRONMENT -> $ENV_ID"
echo "  Runtime name      : $RUNTIME_NAME"
echo ""
echo "  Next: rebuild and redeploy this project so the bridge takes effect,"
echo "  then verify with the runtimes GraphQL query, e.g.:"
echo "    curl -sk $ICP_BASE_URL/graphql -H \"Authorization: Bearer <token>\" \\"
echo "      -d '{\"query\":\"query { runtimes(componentId: \\\"$COMPONENT_ID\\\") { items { runtimeName status lastHeartbeat } } }\"}'"
echo "  (or check the Runtimes view under this integration in the ICP console)"
echo "================================================"

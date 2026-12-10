#!/usr/bin/env bash
# configure-agent-manager-integration.sh
#
# Syncs a WSO2 Agent Manager (AMP) Externally-Hosted Agent's tracing
# credentials into a Ballerina project's Config.toml (+ optionally a
# config-map-*.yaml used for k8s deployment) — writes the [ballerina.otel] +
# [ballerina.otel.tracesResourceAttributes] blocks that make
# `import ballerina/otel as _;` export traces to AMP. (Until 2026-10-18 this wrote
# [ballerinax.amp] for `import ballerinax/amp as _;` — see write_amp_block for why
# that changed with Ballerina 2201.14.)
#
# Generic across use cases — not tied to any specific integration. Written
# after doing the equivalent by hand for use_cases/insurance/integration/
# insurance_customer_agent and insurance_internal_agent; see
# [[project_agent_manager_integration.md]] in memory.
#
# Unlike ICP (configure-icp-integration.sh), this script does NOT call any
# Agent Manager API to create the agent or generate its tracing key —
# Agent Manager Cloud requires an interactive OAuth login (console or
# `amctl login`) that cannot run unattended from this script, and the
# tracing API key is a one-time-reveal value the console never returns
# again after generation. Registration stays a manual, one-time console
# step:
#
#   1. AMP Console -> Projects -> <project> -> + Add Agent -> Externally-
#      Hosted Agent. Name it exactly the same as <agent-name> below (e.g.
#      "insurance_customer_agent") so the AMP-side name matches this repo's
#      integration directory name.
#   2. In the Setup Agent panel, generate an API key (pick a Token
#      Duration) and copy both AMP_OTEL_ENDPOINT and AMP_AGENT_API_KEY
#      immediately — the console will not show the key again.
#   3. Paste both into credentials.json under
#      agentManagerCredentials.<agent-name>.{AMP_OTEL_ENDPOINT,AMP_AGENT_API_KEY}
#      (create the agentManagerCredentials object if it doesn't exist yet).
#
# This script then does the mechanical part every build/deploy: read that
# credentials.json entry and write it into Config.toml (and the config-map
# yaml, if given) — so the two files always mirror whatever is currently in
# credentials.json rather than a stale, hand-copied value in the yaml.
#
# The registered agent's own OTel endpoint always carries a trailing
# /v1/traces (that's what the console's Setup Agent panel gives you) but
# ballerinax/amp appended /v1/traces itself, so this script strips it
# (and now re-appends it explicitly for ballerina/otel's full tracesEndpoint URL) — confirmed live 2026-09-07:
# leaving it in doubles the path and traces never arrive.
#
# Fails loudly (does not create anything, does not fall back to a shared
# key) if credentials.json has no entry for <agent-name> yet — that means
# step 1-3 above haven't been done for this agent.
#
# Idempotent: re-running just rewrites the same [ballerina.otel] blocks —
# safe to call on every build/deploy.
#
# Usage:
#   ./configure-agent-manager-integration.sh <bal-project-dir> <agent-name> [config-map-yaml-path]
#
# Example (what's run for the insurance use case):
#   ./configure-agent-manager-integration.sh \
#     ../../use_cases/insurance/integration/insurance_customer_agent \
#     insurance_customer_agent \
#     ../../use_cases/insurance/integration/insurance_customer_agent/config-map-insurance_customer_agent.yaml
#
# Requires: python3. Reads credentials.json at the repo root.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ $# -ge 2 ]] || fail "Usage: $0 <bal-project-dir> <agent-name> [config-map-yaml-path]"

BAL_PROJECT_DIR="$(cd "$1" && pwd)"
AGENT_NAME="$2"
CONFIG_MAP_YAML="${3:-}"

CONFIG_TOML="$BAL_PROJECT_DIR/Config.toml"

[[ -f "$CONFIG_TOML" ]] || fail "Config.toml not found under $BAL_PROJECT_DIR"
[[ -z "$CONFIG_MAP_YAML" || -f "$CONFIG_MAP_YAML" ]] || fail "config-map yaml not found: $CONFIG_MAP_YAML"
[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"

read_json() {
  # read_json <dotted.path>
  python3 -c "
import json
path = '$CREDENTIALS_FILE'
d = json.load(open(path))
node = d
for key in '$1'.split('.'):
    node = node.get(key, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')
"
}

echo "================================================"
echo "  Configure Agent Manager tracing: $AGENT_NAME"
echo "  Bal project: $BAL_PROJECT_DIR"
echo "================================================"

# ─── Phase 1: read this agent's credentials ──────────────────────────────────
# A pack-specific entry (<pack>_customer_agent) wins; otherwise the generic, shared-by-every-pack entry
# (customer_agent / internal_agent / guardrail_agent: the part after the first "_").
CRED_NAME="$AGENT_NAME"
OTEL_ENDPOINT_RAW=$(read_json "agentManagerCredentials.${AGENT_NAME}.AMP_OTEL_ENDPOINT")
API_KEY=$(read_json "agentManagerCredentials.${AGENT_NAME}.AMP_AGENT_API_KEY")
if [[ -z "$OTEL_ENDPOINT_RAW" || -z "$API_KEY" ]] && [[ "$AGENT_NAME" == *_*_agent ]]; then
  CRED_NAME="${AGENT_NAME#*_}"
  OTEL_ENDPOINT_RAW=$(read_json "agentManagerCredentials.${CRED_NAME}.AMP_OTEL_ENDPOINT")
  API_KEY=$(read_json "agentManagerCredentials.${CRED_NAME}.AMP_AGENT_API_KEY")
fi
log "Phase 1: Read agentManagerCredentials.$CRED_NAME from credentials.json (agent $AGENT_NAME)"

if [[ -z "$OTEL_ENDPOINT_RAW" || -z "$API_KEY" ]]; then
  fail "No agentManagerCredentials.${AGENT_NAME} (or generic ${AGENT_NAME#*_}) entry (with AMP_OTEL_ENDPOINT + AMP_AGENT_API_KEY) found in $CREDENTIALS_FILE.

Register '${AGENT_NAME}' as an Externally-Hosted Agent in the Agent Manager console first:
  1. Console -> Projects -> <the use case's project> -> + Add Agent -> Externally-Hosted Agent, name it '${AGENT_NAME}'
  2. In the Setup Agent panel, generate an API key and copy AMP_OTEL_ENDPOINT + AMP_AGENT_API_KEY immediately (the console will not show the key again)
  3. Add them to credentials.json:
       \"agentManagerCredentials\": { \"${AGENT_NAME}\": { \"AMP_OTEL_ENDPOINT\": \"...\", \"AMP_AGENT_API_KEY\": \"...\" } }
Then re-run this script."
fi

# Strip a trailing /v1/traces — the connector appends it itself.
OTEL_ENDPOINT="${OTEL_ENDPOINT_RAW%/v1/traces}"
SERVICE_NAME="${AGENT_NAME//_/-}"

# Tracing ON/OFF is one switch for every pack: credentials.json AgentManager.tracingEnabled
# (true/false, default false). Flip it — and the live agents — with scripts/usecase/agent-tracing.sh on|off.
# Off by default because the SaaS org's 'Trace Spans Ingested' quota is small (90% used 2026-11-25):
# turn it on for an Agent Manager demo, off afterwards. The credentials/endpoint are written either way.
# Only agents matching AgentManager.tracedAgents (glob list, default ["*_customer_agent"]) ever trace: the
# internal (employee) and guardrail agents stay tracingEnabled=false even when the switch is on (user, 2026-11-25).
TRACING_ENABLED=$(python3 -c "
import json, fnmatch
am = json.load(open('$CREDENTIALS_FILE')).get('AgentManager') or {}
v = am.get('tracingEnabled', False)
on = v is True or str(v).lower() in ('true', 'on', '1', 'yes')
allowed = any(fnmatch.fnmatch('$AGENT_NAME', p) for p in am.get('tracedAgents', ['*_customer_agent']))
print('true' if on and allowed else 'false')
")

# ICP bridge heartbeat for traced agents: 10 s (bridge default) -> 60 s. Each heartbeat is a 5-span trace
# while tracing is on. Must match configure-icp-integration.sh's default and stay well under ICP's
# heartbeatTimeoutSeconds (150, set in icp-config.yaml) or ICP marks the runtime OFFLINE.
AMP_HEARTBEAT_INTERVAL=60

ok "Read otelEndpoint=$OTEL_ENDPOINT, serviceName=$SERVICE_NAME (apiKey redacted); tracingEnabled=$TRACING_ENABLED"

# ─── Phase 2: wire [ballerinax.amp] into a TOML file ─────────────────────────
# Shared by Config.toml (no indentation) and a config-map-*.yaml's
# BAL_CONFIG_DATA literal block (indented to match its existing content).
# Same regex-bounded replace pattern as configure-icp-integration.sh's
# write_icp_block — bounded to the exact keys this script writes (plus
# blank lines), not "consume until the next [section] or end of file",
# so it can't silently swallow unrelated trailing content.
write_amp_block() {
  # Writes the ballerina/otel tracing config that exports to Agent Manager.
  # (2026-10-18: ballerinax/amp 1.1.0 — the only release, built for 2201.13 —
  # crashes on Ballerina 2201.14 with an OpenTelemetry jar conflict against the
  # distribution's own ballerina/otel, so the agents now `import ballerina/otel as _;`
  # and send exactly what ballerinax/amp sent: OTLP/HTTP protobuf to
  # <endpoint>/v1/traces, header x-amp-api-key, resource attribute service.name.)
  # Also migrates an existing [ballerinax.amp] block away (an unconsumed config
  # table is a FATAL startup error) and flips tracingProvider "amp" -> "otel".
  local target_file="$1" indent="$2"
  python3 -c "
import re
path = '$target_file'
indent = '$indent'
with open(path) as f:
    content = f.read()

def section_pat(header, keys):
    line_pat = r'(?:' + re.escape(indent) + r'(?:' + '|'.join(keys) + r')\s*=.*\n|[ \t]*\n)'
    return re.compile(r'^' + re.escape(indent) + re.escape(header) + r'\n(?:' + line_pat + r')*', re.MULTILINE)

def upsert(content, header, keys, lines):
    block = '\n'.join(indent + l for l in [header] + lines) + '\n\n'
    pat = section_pat(header, keys)
    if pat.search(content):
        return pat.sub(lambda m: block, content, count=1), 'replaced'
    sep = '' if content.endswith('\n\n') else ('\n' if content.endswith('\n') else '\n\n')
    return content + sep + block, 'appended'

actions = []
amp = section_pat('[ballerinax.amp]', ['otelEndpoint', 'apiKey', 'serviceName'])
if amp.search(content):
    content = amp.sub('', content, count=1); actions.append('removed [ballerinax.amp]')
n = re.subn(r'^(' + re.escape(indent) + r'tracingProvider\s*=\s*)\"amp\"', r'\g<1>\"otel\"', content, flags=re.MULTILINE)
content = n[0]
if n[1]: actions.append('tracingProvider amp->otel')
# Tracing on/off from credentials.json AgentManager.tracingEnabled (see TRACING_ENABLED above).
content, a = upsert(content, '[ballerina.observe]', ['tracingEnabled', 'tracingProvider'],
    ['tracingEnabled = $TRACING_ENABLED', 'tracingProvider = \"otel\"'])
actions.append(a + ' [ballerina.observe] tracingEnabled=$TRACING_ENABLED')
# heartbeatInterval inside an existing [wso2.icp.runtime.bridge] block (added after its last key/value
# line, or replaced). No block yet -> configure-icp-integration.sh adds it with the same value.
bridge = re.compile(r'^' + re.escape(indent) + r'\[wso2\.icp\.runtime\.bridge\]\n(?:' + re.escape(indent) + r'[A-Za-z]\w*\s*=.*\n)*', re.MULTILINE)
bm = bridge.search(content)
if bm:
    body = re.sub(r'^' + re.escape(indent) + r'heartbeatInterval\s*=.*\n', '', bm.group(0), flags=re.MULTILINE)
    body += indent + 'heartbeatInterval = $AMP_HEARTBEAT_INTERVAL\n'
    content = content[:bm.start()] + body + content[bm.end():]
    actions.append('heartbeatInterval=$AMP_HEARTBEAT_INTERVAL')
content, a = upsert(content, '[ballerina.otel]',
    ['tracesProtocol', 'tracesEndpoint', 'tracesExporterHeaders'],
    ['tracesProtocol = \"http/protobuf\"',
     'tracesEndpoint = \"$OTEL_ENDPOINT/v1/traces\"',
     'tracesExporterHeaders = \"x-amp-api-key=$API_KEY\"'])
actions.append(a + ' [ballerina.otel]')
content, a = upsert(content, '[ballerina.otel.tracesResourceAttributes]', ['\"service.name\"'],
    ['\"service.name\" = \"$SERVICE_NAME\"'])
actions.append(a + ' [ballerina.otel.tracesResourceAttributes]')
with open(path, 'w') as f:
    f.write(content)
print(', '.join(actions))
"
}

log "Phase 2: Writing ballerina/otel tracing config into Config.toml"
ACTION=$(write_amp_block "$CONFIG_TOML" "")
ok "Config.toml: $ACTION"

if [[ -n "$CONFIG_MAP_YAML" ]]; then
  log "Phase 2b: Writing ballerina/otel tracing config into $(basename "$CONFIG_MAP_YAML")"
  YAML_INDENT=$(python3 -c "
import re
with open('$CONFIG_MAP_YAML') as f:
    content = f.read()
m = re.search(r'BAL_CONFIG_DATA: \|\n( +)\S', content)
print(m.group(1) if m else '    ')
")
  ACTION=$(write_amp_block "$CONFIG_MAP_YAML" "$YAML_INDENT")
  ok "$(basename "$CONFIG_MAP_YAML"): $ACTION"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  Agent        : $AGENT_NAME"
echo "  otelEndpoint : $OTEL_ENDPOINT"
echo "  serviceName  : $SERVICE_NAME"
echo ""
echo "  Next: rebuild and redeploy this project so the new key takes effect"
echo "  (this script only edits Config.toml/config-map — it does not build"
echo "  or restart anything itself)."
echo "================================================"

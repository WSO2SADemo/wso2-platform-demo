#!/usr/bin/env bash
# agent-tracing.sh on|off|status
#
# One switch for Agent Manager (AMP) tracing across ALL use-case packs. Default is OFF: the SaaS
# org's 'Trace Spans Ingested' quota is small (90% used on 2026-11-25, mostly ICP-bridge heartbeat
# traces — 5 spans every 10 s per traced agent, even with no traffic). Turn it on for an Agent
# Manager demo, off afterwards.
#
#   on|off  1. writes credentials.json AgentManager.tracingEnabled (true|false) — every later deploy
#              (configure-agent-manager-integration.sh, called by each pack's 12/13/17 scripts) honours it;
#           2. for every agent registered with Agent Manager (its config-map has [ballerina.otel]) whose
#              ConfigMap is LIVE in the cluster: sets tracingEnabled in its config-map-*.yaml + Config.toml,
#              applies the ConfigMap and restarts the Deployment(s) that use it. No rebuild needed.
#           Only agents matching AgentManager.tracedAgents (default ["*_customer_agent"]) are ever set to
#           true; internal (employee) and guardrail agents always stay false.
#   status  shows the flag and each live traced agent's tracingEnabled / heartbeatInterval.
#
# Packs that aren't deployed only get their local files updated, so a later deploy matches the flag.

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
NS=ballerina
MODE=${1:-}
[[ "$MODE" =~ ^(on|off|status)$ ]] || { echo "usage: $0 on|off|status" >&2; exit 1; }
[[ -f "$CREDENTIALS_FILE" ]] || { echo "[ERROR] $CREDENTIALS_FILE not found" >&2; exit 1; }

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }

cm_name() { awk '/^metadata:/{m=1} m && /^  name:/{print $2; exit}' "$1"; }
# Deployments in $NS that read ConfigMap $1 (env valueFrom, envFrom or a volume).
cm_deployments() {
  kubectl get deploy -n "$NS" -o json | jq -r --arg cm "$1" '.items[]
    | select([.spec.template.spec.containers[]
              | (.env // [])[].valueFrom.configMapKeyRef.name?, (.envFrom // [])[].configMapRef.name?]
             + [(.spec.template.spec.volumes // [])[].configMap.name?] | index($cm))
    | .metadata.name'
}

if [[ "$MODE" == status ]]; then
  echo "credentials.json AgentManager.tracingEnabled = $(jq -r '.AgentManager.tracingEnabled // false' "$CREDENTIALS_FILE")"
else
  VALUE=$([[ "$MODE" == on ]] && echo true || echo false)
  python3 - "$CREDENTIALS_FILE" "$VALUE" <<'PY'
import json, sys
path, value = sys.argv[1], sys.argv[2] == "true"
d = json.load(open(path))
d.setdefault("AgentManager", {})["tracingEnabled"] = value
with open(path, "w") as f:
    f.write(json.dumps(d, indent=2, ensure_ascii=False) + "\n")
PY
  ok "credentials.json AgentManager.tracingEnabled = $VALUE"
fi

LIVE_CMS=$(kubectl get cm -n "$NS" -o name 2>/dev/null | sed 's|configmap/||' || true)
found=0
for cmf in "$ROOT_DIR"/use_cases/*/integration/*/config-map-*.yaml; do
  grep -qE '^\s*\[ballerina\.otel\]' "$cmf" || continue          # not registered with Agent Manager
  pkg_dir=$(dirname "$cmf"); cm=$(cm_name "$cmf")
  live=0; grep -qx "$cm" <<<"$LIVE_CMS" && live=1

  if [[ "$MODE" == status ]]; then
    [[ $live == 1 ]] || continue
    data=$(kubectl get cm -n "$NS" "$cm" -o jsonpath='{.data.BAL_CONFIG_DATA}')
    printf '  %-45s tracingEnabled=%-5s heartbeatInterval=%s\n' "$cm" \
      "$(grep -oE 'tracingEnabled *= *(true|false)' <<<"$data" | grep -oE 'true|false' || echo '?')" \
      "$(grep -oE 'heartbeatInterval *= *[0-9]+' <<<"$data" | grep -oE '[0-9]+' || echo '10 (default)')"
    found=1; continue
  fi

  # Only allow-listed agents (AgentManager.tracedAgents, default *_customer_agent) ever get true.
  AGENT_VALUE=$(python3 -c "
import json, fnmatch, sys
am = json.load(open('$CREDENTIALS_FILE')).get('AgentManager') or {}
ok = any(fnmatch.fnmatch('$(basename "$pkg_dir")', p) for p in am.get('tracedAgents', ['*_customer_agent']))
print('$VALUE' if ok else 'false')")
  [[ "$AGENT_VALUE" == "$VALUE" ]] || log "$(basename "$pkg_dir"): not in AgentManager.tracedAgents — kept tracingEnabled=false"
  for f in "$cmf" "$pkg_dir/Config.toml"; do
    [[ -f "$f" ]] && sed -E -i '' "s/^([[:space:]]*tracingEnabled[[:space:]]*=[[:space:]]*)(true|false)/\1$AGENT_VALUE/" "$f"
  done
  if [[ $live == 0 ]]; then
    log "$(basename "$pkg_dir"): not deployed — local config set to tracingEnabled=$VALUE"
    continue
  fi
  found=1
  kubectl apply -f "$cmf" >/dev/null
  deps=$(cm_deployments "$cm")
  [[ -n "$deps" ]] || { warn "$cm applied, but no Deployment in $NS uses it"; continue; }
  for d in $deps; do
    kubectl rollout restart deployment "$d" -n "$NS" >/dev/null
    ok "$cm -> tracingEnabled=$AGENT_VALUE, restarted $d"
  done
done
[[ $found == 1 ]] || log "No live agent registered with Agent Manager in namespace $NS"

if [[ "$MODE" != status && $found == 1 ]]; then
  log "Waiting for rollouts"
  for cmf in "$ROOT_DIR"/use_cases/*/integration/*/config-map-*.yaml; do
    grep -qE '^\s*\[ballerina\.otel\]' "$cmf" || continue
    cm=$(cm_name "$cmf"); grep -qx "$cm" <<<"$LIVE_CMS" || continue
    for d in $(cm_deployments "$cm"); do kubectl rollout status deployment "$d" -n "$NS" --timeout=180s >/dev/null && ok "$d ready"; done
  done
fi

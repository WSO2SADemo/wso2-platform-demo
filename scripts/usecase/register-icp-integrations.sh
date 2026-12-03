#!/usr/bin/env bash
# register-icp-integrations.sh <usecase-id>
#
# Registers the use case's four agent/relay integrations with ICP and writes their runtime secret into each
# package's (untracked) Config.toml and config-map-<pkg>.yaml, so the deploy steps that follow ship a valid
# [wso2.icp.runtime.bridge] block:
#   <id>_customer_agent       -> ICP integration <id>-customer-agent
#   <id>_internal_agent       -> <id>-internal-agent
#   <id>_ai_guardrailed_agent -> <id>-guardrail-agent
#   <id>_ai_gw_relay          -> <id>-ai-gw-relay
# (The mock backend (script 01) and the durable workflow (script 30) register themselves.)
#
# Why a step of its own: a teardown deletes the pack's ICP project and the cached ids/secrets in credentials.json,
# but the local config-maps keep the old secrets — after a switch back the agents ran with stale secrets and ICP
# never listed them (found on the energy <-> insurance round trip, 2026-11-23). Idempotent: configure-icp-integration.sh
# reuses a cached project/integration/secret and only rewrites the bridge block.
# Deploy step: icp-register (requires icp, optional), before ai-gw-relay.

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
UC=${1:?usage: $0 <usecase-id>}
M="$ROOT_DIR/use_cases/$UC/usecase.json"
[[ -f "$M" ]] || { echo "[ERROR] no manifest $M" >&2; exit 1; }
PROJECT=$(jq -r '.icp.project // empty' "$M"); PROJECT=${PROJECT:-$UC}
HELPER="$ROOT_DIR/scripts/wso2_component_configurations/configure-icp-integration.sh"

python3 "$ROOT_DIR/scripts/usecase/render-local-config.py" "$UC" --quiet   # fresh clone: local config from *.tmpl

fail=0
for spec in "customer_agent customer-agent" "internal_agent internal-agent" \
            "ai_guardrailed_agent guardrail-agent" "ai_gw_relay ai-gw-relay"; do
  set -- $spec
  pkg="${UC}_$1"; name="${UC}-$2"
  dir="$ROOT_DIR/use_cases/$UC/integration/$pkg"; cm="$dir/config-map-$pkg.yaml"
  if [[ ! -f "$cm" ]]; then
    echo "[ERROR] $cm missing — no template either: use_cases/$UC/integration/$pkg/config-map-$pkg.yaml.tmpl" >&2; fail=1; continue
  fi
  echo "[INFO]  $name"
  if ! "$HELPER" "$dir" "$PROJECT" "$PROJECT" "$name" dev "$cm" 2>&1 \
       | grep -E "^\[(OK|WARN|ERROR)\]" | grep -v -i -E "secret =|secret:"; then
    echo "[ERROR] ICP registration of $name failed" >&2; fail=1
  fi
  grep -q "wso2.icp.runtime.bridge" "$cm" || { echo "[ERROR] bridge block missing in $cm" >&2; fail=1; }
done
exit $fail

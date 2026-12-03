#!/usr/bin/env bash
# ========================================
# Heal the Platform Gateway (selfhosted-gw / platform.gw.demo.choreolabs.com:8443)
# after a cold restart (colima stop/start, node restart, pod restart).
#
# Symptom: every request that PASSES auth returns 503 with
# "respCdDtl":"cluster_not_found" in the runtime's [rtr] access log;
# unauthenticated calls still 401, so it looks healthy.
#
# Cause (gateway-controller 1.2.0): on a cold start the controller rebuilds
# its xDS snapshot from SQLite and gives Envoy clusters named
# cluster_http_<host>_<port>, while the policy engine routes via
# x-target-upstream = upstream_main_<host>_<port> / upstream_sandbox_...
# Restarting the controller does NOT fix it (same cold-start path).
#
# Fix: PUT one stored API back to the controller unchanged. That makes the
# controller regenerate the whole snapshot (all APIs) with the correct
# upstream_* cluster names. A lighter alternative to re-running the active use
# case's Platform Gateway deploy script (manifest platformGateway.redeployStep).
#
# The positive-path canary (a no-auth health URL) and the fallback script come from the
# ACTIVE use case's manifest (credentials.json useCase.active -> use_cases/<id>/usecase.json
# -> platformGateway.canary / .redeployStep). With no active use case only the
# Envoy/policy-engine consistency check runs.
#
# Usage: ./fix-platform-gw-after-restart.sh [--force]
#   --force  re-PUT even if no mismatch is detected
# Idempotent — safe to run any time.
# ========================================
set -euo pipefail

NS="selfhosted-gw"
CTRL_SVC="apim-selfhosted-gw-controller"
AUTH="admin:admin"   # chart default, [controller.auth.basic.users] in config.toml
LOCAL_PORT="${LOCAL_PORT:-19090}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ACTIVE=${USECASE_ACTIVE-$(jq -r '.useCase.active // empty' "$ROOT_DIR/credentials.json" 2>/dev/null || true)}   # USECASE_ACTIVE= overrides
MANIFEST="$ROOT_DIR/use_cases/$ACTIVE/usecase.json"
CANARY_URL=""; REDEPLOY="the active use case's Platform Gateway deploy script"
if [[ -n "$ACTIVE" && -f "$MANIFEST" ]]; then
  CANARY_URL=$(jq -r '.platformGateway.canary // empty' "$MANIFEST")
  R=$(jq -r '.platformGateway.redeployStep // empty' "$MANIFEST"); [[ -n "$R" ]] && REDEPLOY="$R"
fi
FORCE=0; [[ "${1:-}" == "--force" ]] && FORCE=1

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

RUNTIME_POD=$(kubectl -n "$NS" get pod -o name | grep gateway-runtime | head -1)
[[ -n "$RUNTIME_POD" ]] || fail "no gateway-runtime pod in $NS"
kubectl -n "$NS" wait --for=condition=Ready "$RUNTIME_POD" --timeout=180s >/dev/null
kubectl -n "$NS" rollout status "deploy/$CTRL_SVC" --timeout=180s >/dev/null

# Prints the policy-engine upstream names that Envoy has no cluster for.
missing_clusters() {
  local envoy pe
  envoy=$(kubectl -n "$NS" exec "$RUNTIME_POD" -- curl -s localhost:9901/clusters | grep -o '^[^:]*' | sort -u)
  pe=$(kubectl -n "$NS" exec "$RUNTIME_POD" -- curl -s localhost:9002/config_dump \
       | grep -o '"default_upstream_cluster": *"[^"]\+"' | sed 's/.*: *"//; s/"$//' | sort -u)
  comm -13 <(echo "$envoy") <(echo "$pe")
}

MISSING=$(missing_clusters)
if [[ -z "$MISSING" && "$FORCE" == 0 ]]; then
  ok "Envoy clusters and policy-engine routes agree — nothing to fix"
else
  [[ -n "$MISSING" ]] && { warn "policy engine routes to clusters Envoy doesn't have:"; echo "$MISSING" | sed 's/^/          /' >&2; }

  kubectl -n "$NS" port-forward "svc/$CTRL_SVC" "$LOCAL_PORT:9090" >/dev/null 2>&1 &
  PF_PID=$!
  trap 'kill $PF_PID 2>/dev/null || true' EXIT
  for _ in $(seq 1 20); do curl -s -o /dev/null "localhost:$LOCAL_PORT" && break; sleep 0.5; done

  BASE="http://localhost:$LOCAL_PORT/api/management/v1/rest-apis"
  API_NAME=$(curl -sf -u "$AUTH" "$BASE" | python3 -c 'import sys,json; a=json.load(sys.stdin).get("apis") or []; print(a[0]["metadata"]["name"] if a else "")') \
    || fail "could not list APIs from the controller"
  [[ -n "$API_NAME" ]] || fail "the controller has no APIs to re-PUT — redeploy them: $REDEPLOY"
  log "Re-PUTting '$API_NAME' unchanged to force a full snapshot regeneration"
  curl -sf -u "$AUTH" "$BASE/$API_NAME" \
    | python3 -c 'import sys,json; d=json.load(sys.stdin); d.pop("status",None); print(json.dumps(d))' \
    | curl -sf -u "$AUTH" -X PUT -H 'Content-Type: application/json' --data @- "$BASE/$API_NAME" -o /dev/null \
    || fail "PUT failed"

  for _ in $(seq 1 15); do
    sleep 2
    MISSING=$(missing_clusters)
    [[ -z "$MISSING" ]] && break
  done
  [[ -z "$MISSING" ]] || fail "still mismatched after re-PUT — fall back to $REDEPLOY"
  ok "Envoy now has the upstream_* clusters the policy engine routes to"
fi

# Positive-path canary (no auth needed) — 401-only checks can't see this bug.
if [[ -z "$CANARY_URL" ]]; then
  ok "no active use case canary (useCase.active='${ACTIVE:-<none>}') — consistency check only"; exit 0
fi
CACERT_OPT=(-k)
command -v mkcert >/dev/null && [[ -f "$(mkcert -CAROOT)/rootCA.pem" ]] && CACERT_OPT=(--cacert "$(mkcert -CAROOT)/rootCA.pem")
CODE=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${CACERT_OPT[@]}" "$CANARY_URL" || true)
if [[ "$CODE" == 200 ]]; then
  ok "canary $CANARY_URL -> 200"
elif [[ "$CODE" == 000 ]] && [[ "$(curl -sk -o /dev/null -w '%{http_code}' -m 10 "$CANARY_URL" || true)" == 200 ]]; then
  warn "canary $CANARY_URL -> TLS verification failed (200 only with -k): Platform GW is not serving the mkcert cert"
  warn "  (a helm upgrade of platform-gw re-creates the self-signed cert-manager Certificate; browsers show ERR_CERT_AUTHORITY_INVALID)"
  warn "  fix: scripts/deployment/15-setup-trusted-ingress-tls.sh apply"
else
  warn "canary $CANARY_URL -> $CODE (expected 200; check /etc/hosts and the $ACTIVE workload behind it)"
fi

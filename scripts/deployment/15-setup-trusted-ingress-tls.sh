#!/bin/bash
set -euo pipefail

# ========================================
# STEP 15: Trusted TLS for the browser-facing ingresses (mkcert)
#
# Replaces the self-signed ingress certs (which force "thisisunsafe" in Chrome)
# with ONE wildcard leaf cert (*.demo.choreolabs.com) signed by a local mkcert CA that the
# Mac trusts. The CA private key stays on the Mac — only the leaf goes to the
# cluster.
#
# Run AFTER the ingresses exist (02-deploy-is, 03-deploy-apim-aio, 06-deploy-icp,
# 12-deploy-ai-workspace, 14-deploy-api-portal, and the active use case's UI apps).
# Idempotent: safe to re-run, and REQUIRED again if one of those scripts is
# re-run (they re-create their self-signed cert-manager Certificate).
#
# Touches browser-facing TLS secrets only:
#   sample-ui-apps/sample-ui-apps-tls             (manual secret, 4 UI hosts)
#   ai-workspace/ai-workspace-ingress-tls         (cert-manager: ai-workspace-ingress-cert)
#   api-portal/api-portal-ingress-tls             (cert-manager: api-portal-ingress-cert)
#   apim-aio/aio-wso2am-all-in-one-am-tls-secret  (cert-manager: aio-ingress-cert)
#   icp/icp-tls                                   (cert-manager: icp-cert)
#   iam/is740-tls                                 (manual secret, 02.1-deploy-is740.sh; IS 7.4.0.
#       In-cluster the IS host bypasses the ingress — CoreDNS points it at the IS Service, which
#       serves the is740 TLS cert — so APIM's Key Manager calls are unaffected by this swap)
#   selfhosted-gw/apim-selfhosted-gw-runtime-tls  (cert-manager: same name; Platform Gateway
#       data-plane listener platform.gw.demo.choreolabs.com:8443 — the UIs' fetch() calls and the OAuth
#       OBO callback hit it straight from the browser, so it must be trusted too)
#   ai-gw/ai-gw-ingress-tls                       (cert-manager: ai-gw-ingress-cert; nginx ingress
#       https://ai.gw.demo.choreolabs.com on 443 from 13.2-expose-ai-gw-browser-ingress.sh — the API
#       Portal's MCP Playground calls the AI Gateway from the browser through it)
# It deliberately does NOT touch:
#   - ai-gw-controller-tls (ai.gw.demo.choreolabs.com:18443): pinned as alias 'ai-gw-cert' in
#     generic_keystores_secrets/integration/truststore.p12 and new_keys/ai-gw-gateway-runtime.crt
#     by the agents/relay; swapping it needs a truststore rebuild + restarts. Its SAN is also
#     only the svc DNS name, so browsers warn on ai.gw.demo.choreolabs.com:18443 regardless of trust.
#     Browsers use the 443 ingress above instead.
#   - the *controller* certs (apim-selfhosted-gw-controller-tls, ai-gw-*) or any
#     *-platform-api-tls / *-ai-workspace-tls (service-level, pinned e.g. by script 14).
#
# For cert-manager-owned targets the Certificate is deleted first (otherwise
# cert-manager re-issues over our secret); the secret survives that delete.
# Workloads that MOUNT a target secret (only the Platform Gateway's controller and
# gateway-runtime do — ingress-nginx hot-reloads the rest) are found automatically
# and rolling-restarted, since they read the cert at startup.
# A restarted Platform Gateway comes back with its Envoy clusters and its policy
# engine's route table out of step ("declared config != running config": every
# request that passes auth then fails 503 cluster_not_found — the negative-path 401
# check can't see it). So after restarting anything in selfhosted-gw this script runs
# fix-platform-gw-after-restart.sh, falling back to the active use case's
# platformGateway.redeployStep (use_cases/<id>/usecase.json).
# The hosts it verifies are the platform hosts plus the active use case's manifest "hosts".
#
# Usage:
#   ./15-setup-trusted-ingress-tls.sh            # apply (default)
#   ./15-setup-trusted-ingress-tls.sh status     # what each host serves + trusted?
#   ./15-setup-trusted-ingress-tls.sh revert     # restore the pre-apply state
#
# One-time, needs your admin password (cannot be scripted non-interactively):
#   mkcert -install      # trusts the local CA in the macOS keychain
# then restart Chrome (chrome://restart).
#
# Backups: every target is saved (private keys included, chmod 600) to
#   $HOME/k8s-backups/ingress-tls-<timestamp>/   (override: TLS_BACKUP_ROOT)
# before it is changed; `revert` restores the newest backup per target.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="$ROOT_DIR/generic_keystores_secrets/ingress-tls"   # gitignored
CERT="$OUT_DIR/wso2-wildcard.crt"
KEY="$OUT_DIR/wso2-wildcard.key"
BACKUP_ROOT="${TLS_BACKUP_ROOT:-$HOME/k8s-backups}"
ACTIVE_UC=${USECASE_ACTIVE-$(jq -r '.useCase.active // empty' "$ROOT_DIR/credentials.json" 2>/dev/null || true)}   # deploy-usecase.sh exports USECASE_ACTIVE
UC_MANIFEST="$ROOT_DIR/use_cases/$ACTIVE_UC/usecase.json"
UC_HOSTS=(); PLATFORM_GW_REDEPLOY=""
if [[ -n "$ACTIVE_UC" && -f "$UC_MANIFEST" ]]; then
  while IFS= read -r h; do [[ -n "$h" ]] && UC_HOSTS+=("$h"); done < <(jq -r '.hosts // [] | .[]' "$UC_MANIFEST")
  R=$(jq -r '.platformGateway.redeployStep // empty' "$UC_MANIFEST"); [[ -n "$R" ]] && PLATFORM_GW_REDEPLOY="$ROOT_DIR/$R"
fi
PLATFORM_GW_RESTARTED=0
MODE="${1:-apply}"

# namespace|tls secret|cert-manager Certificate owning it (empty = manual secret)
TARGETS=(
  "sample-ui-apps|sample-ui-apps-tls|"
  "ai-workspace|ai-workspace-ingress-tls|ai-workspace-ingress-cert"
  "api-portal|api-portal-ingress-tls|api-portal-ingress-cert"
  "apim-aio|aio-wso2am-all-in-one-am-tls-secret|aio-ingress-cert"
  "icp|icp-tls|icp-cert"
  "iam|is740-tls|"                                # IS 7.4.0 ingress (manual secret from 02.1-deploy-is740.sh)
  "selfhosted-gw|apim-selfhosted-gw-runtime-tls|apim-selfhosted-gw-runtime-tls"
  "ai-gw|ai-gw-ingress-tls|ai-gw-ingress-cert"   # browser ingress ai.gw.demo.choreolabs.com:443 (13.2-expose-ai-gw-browser-ingress.sh)
)
# SANs of the shared leaf. A wildcard is one label deep only, so the two-label gateway hosts
# need '*.gw.<zone>'; the svc DNS name keeps in-cluster clients that verify the Platform
# Gateway's hostname working (it was in the old cert's SAN too). Demo hosts moved to
# *.demo.choreolabs.com on 2026-11-23 (the legacy WSO2-domain SANs were dropped the same day).
LEAF_NAMES=("*.demo.choreolabs.com" "demo.choreolabs.com" "*.gw.demo.choreolabs.com"
            "apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local")
# IS 7.4.0's public hostname (credentials.json -> ngrok.domain): the Mac browser reaches it via /etc/hosts ->
# ingress, so the local leaf must cover it too (docs/README_verifiable_credentials.md Step 3).
IS740_PUBLIC_HOST=$(jq -r '.ngrok.domain // empty' "$(cd "$(dirname "$0")/../.." && pwd)/credentials.json" 2>/dev/null || true)
[[ -n "$IS740_PUBLIC_HOST" ]] && LEAF_NAMES+=("$IS740_PUBLIC_HOST")
# host[:port] to verify (default 443). The last one is NOT managed here — shown for contrast.
HOSTS=(aio.demo.choreolabs.com ${IS740_PUBLIC_HOST:-is740.demo.choreolabs.com} icp.demo.choreolabs.com aiworkspace.demo.choreolabs.com apiportal.demo.choreolabs.com
       ${UC_HOSTS[@]+"${UC_HOSTS[@]}"}
       platform.gw.demo.choreolabs.com:8443 selfhosted-gw.demo.choreolabs.com:8443 ai.gw.demo.choreolabs.com
       ai.gw.demo.choreolabs.com:18443)

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

require() { command -v "$1" >/dev/null 2>&1 || fail "'$1' not found. $2"; }
require kubectl "Is your kube context set?"
require openssl ""
require jq "brew install jq"

ROOT_CA=""
load_root_ca() {
  require mkcert "brew install mkcert"
  ROOT_CA="$(mkcert -CAROOT)/rootCA.pem"
  [[ -f "$ROOT_CA" ]] || fail "mkcert CA not found at $ROOT_CA — run: mkcert -install"
}

is_mkcert_issued() {  # ns secret
  kubectl -n "$1" get secret "$2" -o jsonpath='{.data.tls\.crt}' 2>/dev/null | base64 -d 2>/dev/null \
    | openssl x509 -noout -issuer 2>/dev/null | grep -qi mkcert
}

leaf_covers_all_names() {
  local text n; text=$(openssl x509 -in "$CERT" -noout -text)
  for n in "${LEAF_NAMES[@]}"; do grep -qF "DNS:$n" <<<"$text" || return 1; done
  # ...and nothing else: a leaf carrying stale names (e.g. after a hostname move) is re-issued
  [[ $(grep -o "DNS:" <<<"$text" | wc -l | tr -d ' ') -eq ${#LEAF_NAMES[@]} ]]
}

prepare_cert() {
  mkdir -p "$OUT_DIR"
  if [[ -s "$CERT" && -s "$KEY" ]] \
     && openssl x509 -in "$CERT" -noout -checkend $((30 * 86400)) >/dev/null \
     && leaf_covers_all_names \
     && openssl verify -CAfile "$ROOT_CA" "$CERT" >/dev/null 2>&1; then
    ok "Reusing wildcard cert $CERT"
  else
    log "Generating leaf cert with mkcert for: ${LEAF_NAMES[*]}"
    mkcert -cert-file "$CERT" -key-file "$KEY" "${LEAF_NAMES[@]}" >&2
    chmod 600 "$KEY"
  fi
}

# Workloads that mount the secret read the cert at startup (ingress-nginx hot-reloads, pods don't).
restart_mounting_workloads() {  # ns secret
  local ns=$1 secret=$2 w name replicas i
  for w in $(kubectl -n "$ns" get deploy,statefulset,daemonset -o json 2>/dev/null \
      | jq -r --arg s "$secret" '.items[] | select(.spec.template.spec.volumes[]?.secret.secretName==$s) | "\(.kind|ascii_downcase)/\(.metadata.name)"'); do
    name=${w##*/}
    if [[ "$w" == deployment/*controller* ]]; then
      # Gateway controllers keep a websocket to the APIM control plane. A rolling restart
      # overlaps old+new pods: APIM sees two connections for one gatewayId, closes one, and
      # shows the gateway INACTIVE in the Admin portal while the controller thinks it is fine
      # (hit on 2026-09-23, platform_gw). Restart with no overlap instead: scale to 0, then back.
      replicas=$(kubectl -n "$ns" get "$w" -o jsonpath='{.spec.replicas}')
      log "Restarting $ns/$w without overlap (scale 0 -> ${replicas:-1}; mounts $secret)"
      kubectl -n "$ns" scale "$w" --replicas=0 >/dev/null
      for i in $(seq 1 45); do kubectl -n "$ns" get pods --no-headers 2>/dev/null | grep -q "^${name}-" || break; sleep 2; done
      sleep 3   # let APIM register the close before the new connection arrives
      kubectl -n "$ns" scale "$w" --replicas="${replicas:-1}" >/dev/null
    else
      log "Restarting $ns/$w (mounts $secret, reads it at startup)"
      kubectl -n "$ns" rollout restart "$w" >/dev/null
    fi
    kubectl -n "$ns" rollout status "$w" --timeout=240s >/dev/null \
      || warn "$ns/$w rollout not finished — check: kubectl -n $ns get pods; kubectl -n $ns logs $w"
    [[ "$ns" == selfhosted-gw ]] && PLATFORM_GW_RESTARTED=1
  done
}

redeploy_platform_gw_apis() {
  [[ "$PLATFORM_GW_RESTARTED" == 1 ]] || return 0
  log "Platform Gateway was restarted — running fix-platform-gw-after-restart.sh so its clusters/routes are regenerated"
  if "$SCRIPT_DIR/fix-platform-gw-after-restart.sh" --force >"${TMPDIR:-/tmp}/platform-gw-fix.log" 2>&1; then
    ok "Platform Gateway clusters/routes regenerated"
  elif [[ -n "$PLATFORM_GW_REDEPLOY" && -x "$PLATFORM_GW_REDEPLOY" ]]; then
    log "restart fix failed — re-running $PLATFORM_GW_REDEPLOY (takes ~1 min)"
    if "$PLATFORM_GW_REDEPLOY" >"${TMPDIR:-/tmp}/platform-gw-redeploy.log" 2>&1; then ok "Platform Gateway APIs redeployed"
    else warn "redeploy failed — authenticated calls will 503 (cluster_not_found). Log: ${TMPDIR:-/tmp}/platform-gw-redeploy.log"; fi
  else
    warn "restart fix failed (log ${TMPDIR:-/tmp}/platform-gw-fix.log) and no active use case redeploy step — authenticated calls may 503 (cluster_not_found)"
  fi
}

# Replace if present (drops stale ca.crt / cert-manager annotations), else create.
put_secret_json() {  # ns secret json-on-stdin
  local ns=$1 secret=$2 json; json=$(cat)
  if kubectl -n "$ns" get secret "$secret" >/dev/null 2>&1; then
    echo "$json" | kubectl replace -f - >/dev/null
  else
    echo "$json" | kubectl create -f - >/dev/null
  fi
}

BACKUP_DIR=""
backup_target() {  # ns secret cert
  local ns=$1 secret=$2 cert=$3
  kubectl -n "$ns" get secret "$secret" -o json \
    | jq 'del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.managedFields,.metadata.ownerReferences,.status)' \
    > "$BACKUP_DIR/${ns}__${secret}.secret.json"
  if [[ -n "$cert" ]] && kubectl -n "$ns" get certificate "$cert" >/dev/null 2>&1; then
    kubectl -n "$ns" get certificate "$cert" -o json \
      | jq 'del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.generation,.metadata.managedFields,.status)' \
      > "$BACKUP_DIR/${ns}__${cert}.certificate.json"
  fi
  chmod 600 "$BACKUP_DIR"/*.json
}

apply_target() {  # ns secret cert
  local ns=$1 secret=$2 cert=$3
  if ! kubectl -n "$ns" get secret "$secret" >/dev/null 2>&1; then
    warn "$ns/$secret not found (ingress not deployed yet?) — skipping; re-run after deploying it"
    return
  fi
  local current has_cert=0
  current=$(kubectl -n "$ns" get secret "$secret" -o jsonpath='{.data.tls\.crt}' | base64 -d 2>/dev/null || true)
  [[ -n "$cert" ]] && kubectl -n "$ns" get certificate "$cert" >/dev/null 2>&1 && has_cert=1
  if [[ "$current" == "$(cat "$CERT")" && "$has_cert" == 0 ]]; then
    ok "$ns/$secret already up to date — nothing to do"
    return
  fi
  if is_mkcert_issued "$ns" "$secret"; then
    log "$ns/$secret already serves an mkcert cert — refreshing in place (no new backup)"
  else
    backup_target "$ns" "$secret" "$cert"
  fi
  if [[ -n "$cert" ]] && kubectl -n "$ns" get certificate "$cert" >/dev/null 2>&1; then
    kubectl -n "$ns" delete certificate "$cert" >/dev/null   # stop cert-manager re-issuing over us
    kubectl -n "$ns" get secret "$secret" >/dev/null 2>&1 || fail "$ns/$secret vanished with its Certificate (owner-ref GC on?) — restore from $BACKUP_DIR"
  fi
  kubectl -n "$ns" create secret generic "$secret" --type=kubernetes.io/tls \
      --from-file=tls.crt="$CERT" --from-file=tls.key="$KEY" --from-file=ca.crt="$ROOT_CA" \
      --dry-run=client -o json | put_secret_json "$ns" "$secret"
  ok "$ns/$secret now serves the mkcert cert"
  restart_mounting_workloads "$ns" "$secret"
}

latest_backup() {  # file name -> newest path or empty
  ls -1dt "$BACKUP_ROOT"/ingress-tls-*/"$1" 2>/dev/null | head -1 || true
}

revert_target() {  # ns secret cert
  local ns=$1 secret=$2 cert=$3 sj cj=""
  sj=$(latest_backup "${ns}__${secret}.secret.json")
  [[ -n "$cert" ]] && cj=$(latest_backup "${ns}__${cert}.certificate.json")
  if [[ -z "$sj" ]]; then
    warn "no backup for $ns/$secret under $BACKUP_ROOT — skipping (re-run its original deploy script to regenerate)"
    return
  fi
  if [[ -n "$cj" ]]; then
    # cert-manager target: hand the secret back to cert-manager (fresh self-signed)
    kubectl -n "$ns" delete secret "$secret" --ignore-not-found >/dev/null
    kubectl apply -f "$cj" >/dev/null
    kubectl -n "$ns" wait --for=condition=Ready "certificate/$cert" --timeout=90s >/dev/null \
      || warn "$ns/$cert not Ready yet — check: kubectl describe certificate $cert -n $ns"
    ok "$ns/$secret restored via cert-manager Certificate $cert (freshly issued self-signed)"
  else
    put_secret_json "$ns" "$secret" < "$sj"
    ok "$ns/$secret restored from $sj"
  fi
  restart_mounting_workloads "$ns" "$secret"
}

verify_hosts() {
  printf '\n%-38s %-9s %-10s %s\n' HOST "CA-check" "sys-trust" ISSUER
  local hp fqdn port out verify sys issuer
  for hp in "${HOSTS[@]}"; do
    fqdn=${hp%%:*}; port=443; [[ "$hp" == *:* ]] && port=${hp##*:}
    out=$(echo | openssl s_client -connect "$fqdn:$port" -servername "$fqdn" ${ROOT_CA:+-CAfile "$ROOT_CA"} 2>/dev/null || true)
    if [[ -z "$out" ]]; then printf '%-38s %s\n' "$hp" "(no answer — /etc/hosts or gateway down?)"; continue; fi
    verify=$(grep -c 'Verify return code: 0' <<<"$out" || true); [[ "$verify" == 1 ]] && verify=yes || verify=NO
    if /usr/bin/curl -sS -o /dev/null --max-time 8 "https://$fqdn:$port/" 2>/dev/null; then sys=yes; else sys=NO; fi
    issuer=$(echo "$out" | openssl x509 -noout -issuer 2>/dev/null | sed 's/^issuer= *//' | cut -c1-60)
    printf '%-38s %-9s %-10s %s\n' "$hp" "$verify" "$sys" "$issuer"
  done
  echo
  echo "  ai.gw.demo.choreolabs.com:18443 is intentionally NOT managed (pinned by the agents' truststore; see header)."
  echo "  CA-check  = chains to the mkcert CA;  sys-trust = macOS trusts it (what Chrome/curl use)."
  echo "  sys-trust NO everywhere => run once:  mkcert -install   (admin password), then chrome://restart"
}

case "$MODE" in
  apply)
    load_root_ca
    prepare_cert
    umask 077
    BACKUP_DIR="$BACKUP_ROOT/ingress-tls-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_ROOT" "$BACKUP_DIR"
    for t in "${TARGETS[@]}"; do IFS='|' read -r ns secret cert <<<"$t"; apply_target "$ns" "$secret" "$cert"; done
    rmdir "$BACKUP_DIR" 2>/dev/null || log "Backup of original secrets/Certificates: $BACKUP_DIR"
    redeploy_platform_gw_apis
    sleep 3   # ingress-nginx hot-reloads changed TLS secrets; no restart needed
    verify_hosts
    # APIM's gateway fetches Resident-KM JWKS through the aio ingress: trust the new mkcert cert/CA there too
    "$(dirname "$0")/04-update-truststores-with-ingress-certs.sh" || log "WARN: 04-update-truststores-with-ingress-certs.sh failed — run it by hand"
    ;;
  status)
    ROOT_CA="$(mkcert -CAROOT 2>/dev/null || true)/rootCA.pem"; [[ -f "$ROOT_CA" ]] || ROOT_CA=""
    verify_hosts
    ;;
  revert)
    for t in "${TARGETS[@]}"; do IFS='|' read -r ns secret cert <<<"$t"; revert_target "$ns" "$secret" "$cert"; done
    redeploy_platform_gw_apis
    ROOT_CA="$(mkcert -CAROOT 2>/dev/null || true)/rootCA.pem"; [[ -f "$ROOT_CA" ]] || ROOT_CA=""
    sleep 3; verify_hosts
    "$(dirname "$0")/04-update-truststores-with-ingress-certs.sh" || log "WARN: 04-update-truststores-with-ingress-certs.sh failed — run it by hand"
    ;;
  *) fail "usage: $0 [apply|status|revert]" ;;
esac

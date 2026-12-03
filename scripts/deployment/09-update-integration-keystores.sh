#!/bin/bash
# ========================================
# STEP 9 (utility): re-sync the Ballerina integrations' truststore with the current platform certificates
# ========================================
# generic_keystores_secrets/integration/truststore.p12 is created by integration/key_gen.sh (script 01 runs it) and
# extended by the deploy scripts (02.1, 06, 12, 13, 17). Run this after a platform certificate changed — new APIM or
# is740 keystore, a new aio ingress certificate (Phase O / mkcert) — to refresh these entries:
#   control-cert         APIM's wso2carbon cert (integrations call APIM on aio-wso2am-all-in-one-am-service.apim-aio.svc)
#   is740-internal-cert  is740's TLS cert (generic_keystores_secrets/is740/is740-tls.pem)
#   aio-ingress          the cert https://aio.demo.choreolabs.com serves (in-cluster it resolves to ingress-nginx)
#   mkcert-root-ca       the mkcert root CA, when mkcert is installed (Phase O certificates)
# then updates ballerina/ballerina-integration-secret (all four key names: keystore.p12, truststore.p12,
# ballerinaKeystore.p12, ballerinaTruststore.p12 — the packs mount the first two). Integrations read the secret at
# start, so restart the ones you need: kubectl rollout restart deploy -n ballerina <name> (or RESTART=1 for all).
#
# Replaces the distributed-APIM version, which fetched cp/is/gw.demo.choreolabs.com (no longer deployed) and
# recreated the secret WITHOUT the keystore.p12/truststore.p12 keys the packs mount.
# Env: DRY_RUN=1 — work on a temp copy, show what would change, touch nothing. RESTART=1 — restart every
# deployment in namespace ballerina afterwards.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
INT_DIR="$ROOT_DIR/generic_keystores_secrets/integration"
APIM_KS="$ROOT_DIR/generic_keystores_secrets/apim/new_keys/wso2carbon.jks"
IS740_PEM="$ROOT_DIR/generic_keystores_secrets/is740/is740-tls.pem"
HOST=aio.demo.choreolabs.com
PASS=ballerina
DRY_RUN=${DRY_RUN:-0}

fail() { echo "[ERROR] $*" >&2; exit 1; }
[[ -f "$INT_DIR/keystore.p12" && -f "$INT_DIR/truststore.p12" ]] \
  || fail "integration keystores missing — run generic_keystores_secrets/integration/key_gen.sh (or script 01)"

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
TS="$INT_DIR/truststore.p12"
if [[ "$DRY_RUN" == 1 ]]; then cp "$TS" "$WORK/ts.p12"; TS="$WORK/ts.p12"; echo "DRY_RUN=1: using a temp copy of the truststore"; fi
fingerprints() { keytool -list -keystore "$TS" -storetype PKCS12 -storepass "$PASS" 2>/dev/null | grep -i fingerprint | sort | shasum | cut -c1-12; }
BEFORE=$(fingerprints)

put() {  # put <alias> <pem-file>
  keytool -delete -alias "$1" -keystore "$TS" -storetype PKCS12 -storepass "$PASS" -noprompt >/dev/null 2>&1 || true
  keytool -importcert -noprompt -alias "$1" -file "$2" -keystore "$TS" -storetype PKCS12 -storepass "$PASS" >/dev/null 2>&1
  echo "  $1: $(openssl x509 -in "$2" -noout -subject 2>/dev/null | sed 's/^subject=//')"
}

echo "================================================"
echo "9a. Truststore entries"
echo "================================================"
if [[ -f "$APIM_KS" ]]; then
  keytool -exportcert -alias wso2carbon -keystore "$APIM_KS" -storepass wso2carbon -rfc -file "$WORK/apim.pem" >/dev/null 2>&1
  put control-cert "$WORK/apim.pem"
else echo "  control-cert: skipped ($APIM_KS missing)"; fi
if [[ -f "$IS740_PEM" ]]; then put is740-internal-cert "$IS740_PEM"; else echo "  is740-internal-cert: skipped (no $IS740_PEM)"; fi
echo | openssl s_client -connect "$HOST:443" -servername "$HOST" 2>/dev/null | openssl x509 -outform PEM > "$WORK/aio.pem" 2>/dev/null || true
if [[ -s "$WORK/aio.pem" ]]; then put aio-ingress "$WORK/aio.pem"; else echo "  aio-ingress: skipped ($HOST not reachable)"; fi
ROOT_CA="$(mkcert -CAROOT 2>/dev/null || true)/rootCA.pem"
[[ -f "$ROOT_CA" ]] && put mkcert-root-ca "$ROOT_CA"
AFTER=$(fingerprints)

if [[ "$DRY_RUN" == 1 ]]; then
  [[ "$BEFORE" == "$AFTER" ]] && echo "DRY_RUN: truststore would NOT change" || echo "DRY_RUN: truststore WOULD change -> secret update"
  exit 0
fi

echo "================================================"
echo "9b. ballerina/ballerina-integration-secret"
echo "================================================"
kubectl create namespace ballerina --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl create secret generic ballerina-integration-secret -n ballerina \
  --from-file=keystore.p12="$INT_DIR/keystore.p12" \
  --from-file=truststore.p12="$TS" \
  --from-file=ballerinaKeystore.p12="$INT_DIR/keystore.p12" \
  --from-file=ballerinaTruststore.p12="$TS" \
  --dry-run=client -o yaml | kubectl apply -f -

if [[ "${RESTART:-0}" == 1 ]]; then
  kubectl rollout restart deployment -n ballerina
  kubectl rollout status deployment -n ballerina --timeout=300s || true
elif [[ "$BEFORE" != "$AFTER" ]]; then
  echo "Truststore changed: restart the integrations that need it (kubectl rollout restart deploy -n ballerina <name>, or RESTART=1)."
fi

#!/bin/bash
# ========================================
# STEP 4: make APIM All-in-One trust the certificate its own ingress serves (aio.demo.choreolabs.com)
# ========================================
# Why: the AIO classic gateway validates Resident Key Manager JWTs (iss https://aio.demo.choreolabs.com/oauth2/token)
# by fetching https://aio.demo.choreolabs.com/oauth2/jwks — in-cluster that goes through the ingress. If APIM's
# client-truststore.jks doesn't trust the ingress certificate, the fetch fails with "PKIX path building failed" and
# every Dev Portal OAuth token from the Resident KM gets 900900 Unclassified Authentication Failure.
#
# What the ingress serves:
#   - after 03-deploy-apim-aio.sh: cert-manager's self-signed certificate (Certificate aio-ingress-cert)
#   - after Phase O (15-setup-trusted-ingress-tls.sh): an mkcert certificate (15 re-runs this script)
# This script imports the served certificate (alias aio-ingress) and, when mkcert is installed, the mkcert root CA
# (alias mkcert-root-ca) into generic_keystores_secrets/apim/new_keys/client-truststore.jks (+ .p12), recreates
# apim-aio/apim-keystore-secret, and restarts APIM only if the truststore changed.
# Re-run it whenever the ingress certificate changes (cert-manager renewal, a new mkcert cert).
#
# Replaces the distributed-APIM version (fetched cp.demo.choreolabs.com, wrote apim-cp/apim-gw secrets): that host
# and those namespaces have no pods in the All-in-One set-up, so the old script never changed what AIO runs.
#
# Env: DRY_RUN=1 — work on a temp copy of the truststore, print what would change, touch nothing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
KEYS_DIR="$ROOT_DIR/generic_keystores_secrets/apim/new_keys"
HOST=aio.demo.choreolabs.com
NS=apim-aio
DEPLOY=aio-wso2am-all-in-one-am-deployment-1
PASS=wso2carbon
DRY_RUN=${DRY_RUN:-0}

fail() { echo "[ERROR] $*" >&2; exit 1; }
[[ -f "$KEYS_DIR/client-truststore.jks" && -f "$KEYS_DIR/wso2carbon.jks" ]] \
  || fail "$KEYS_DIR/{wso2carbon,client-truststore}.jks missing — generate them first (generic_keystores_secrets/apim/new_keys/key_gen.sh)"

TS="$KEYS_DIR/client-truststore.jks"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
if [[ "$DRY_RUN" == 1 ]]; then cp "$TS" "$WORK/ts.jks"; TS="$WORK/ts.jks"; echo "DRY_RUN=1: using a temp copy of the truststore"; fi
fingerprints() { keytool -list -keystore "$TS" -storepass "$PASS" 2>/dev/null | grep -i fingerprint | sort | shasum | cut -c1-12; }
BEFORE=$(fingerprints)

echo "================================================"
echo "4a. Certificate served by https://$HOST"
echo "================================================"
echo | openssl s_client -connect "$HOST:443" -servername "$HOST" 2>/dev/null | openssl x509 -outform PEM > "$WORK/aio-ingress.crt" || true
[[ -s "$WORK/aio-ingress.crt" ]] || fail "could not fetch the certificate of $HOST — is /etc/hosts mapping it to the ingress and APIM AIO deployed (03)?"
openssl x509 -in "$WORK/aio-ingress.crt" -noout -subject -issuer -enddate | sed 's/^/  /'

echo "================================================"
echo "4b. Importing into client-truststore.jks"
echo "================================================"
keytool -delete -alias aio-ingress -keystore "$TS" -storepass "$PASS" -noprompt >/dev/null 2>&1 || true
keytool -importcert -alias aio-ingress -file "$WORK/aio-ingress.crt" -keystore "$TS" -storepass "$PASS" -noprompt >/dev/null 2>&1
echo "  alias aio-ingress: imported"
ROOT_CA="$(mkcert -CAROOT 2>/dev/null || true)/rootCA.pem"
if [[ -f "$ROOT_CA" ]]; then
  keytool -delete -alias mkcert-root-ca -keystore "$TS" -storepass "$PASS" -noprompt >/dev/null 2>&1 || true
  keytool -importcert -alias mkcert-root-ca -file "$ROOT_CA" -keystore "$TS" -storepass "$PASS" -noprompt >/dev/null 2>&1
  echo "  alias mkcert-root-ca: imported (covers the mkcert certificates of Phase O)"
fi
AFTER=$(fingerprints)

if [[ "$DRY_RUN" == 1 ]]; then
  [[ "$BEFORE" == "$AFTER" ]] && echo "DRY_RUN: truststore would NOT change" || echo "DRY_RUN: truststore WOULD change -> secret update + APIM restart"
  exit 0
fi

# PKCS12 copy (used by IS-era tooling and kept in sync)
rm -f "$KEYS_DIR/client-truststore.p12"
keytool -importkeystore -srckeystore "$TS" -srcstoretype JKS -srcstorepass "$PASS" \
  -destkeystore "$KEYS_DIR/client-truststore.p12" -deststoretype PKCS12 -deststorepass "$PASS" >/dev/null 2>&1

echo "================================================"
echo "4c. apim-aio/apim-keystore-secret"
echo "================================================"
kubectl create secret generic apim-keystore-secret -n "$NS" \
  --from-file=wso2carbon.jks="$KEYS_DIR/wso2carbon.jks" \
  --from-file=client-truststore.jks="$TS" \
  --dry-run=client -o yaml | kubectl apply -f -

LIVE_SUM=$(kubectl get secret apim-keystore-secret -n "$NS" -o jsonpath='{.data.client-truststore\.jks}' | shasum | cut -c1-12)
POD_SUM=$(kubectl get deploy "$DEPLOY" -n "$NS" -o jsonpath='{.spec.template.metadata.annotations.demo/truststore-sum}' 2>/dev/null || true)
if [[ "$LIVE_SUM" == "$POD_SUM" ]]; then
  echo "APIM already runs this truststore — no restart"
  exit 0
fi

echo "================================================"
echo "4d. Restarting APIM AIO to load the truststore"
echo "================================================"
# The annotation records which truststore the running pods were started with (and triggers the rollout).
kubectl patch deploy "$DEPLOY" -n "$NS" --type merge \
  -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"demo/truststore-sum\":\"$LIVE_SUM\"}}}}}"
kubectl rollout status deploy "$DEPLOY" -n "$NS" --timeout=600s
if kubectl get svc apim-selfhosted-gw-controller -n selfhosted-gw >/dev/null 2>&1; then
  echo "Platform Gateway present: running the restart fix (APIM restart drops its xDS clusters)"
  "$SCRIPT_DIR/fix-platform-gw-after-restart.sh" || echo "[WARN] fix-platform-gw-after-restart.sh failed — run it by hand"
fi
echo "Done: APIM AIO trusts the certificate of https://$HOST"

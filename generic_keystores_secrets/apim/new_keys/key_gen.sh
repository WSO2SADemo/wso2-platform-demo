#!/bin/bash
# ========================================
# APIM keystores for the All-in-One (generic_keystores_secrets/apim/new_keys/, all gitignored):
#   wso2carbon.jks / .p12          APIM's primary keystore (RSA 2048, alias wso2carbon, password wso2carbon)
#   client-truststore.jks / .p12   APIM's truststore = public CA bundle + the wso2carbon cert
#   wso2carbon.crt                 the wso2carbon public cert (DER)
#
# Run once per environment, before scripts/deployment/01-create-secrets-and-core-dns.sh (which turns these files
# into apim-aio/apim-keystore-secret and runs this script itself when they're missing). Later scripts add to the
# truststore: 02.1 (is740 cert), 04 (aio ingress cert + mkcert CA).
#
# The CA bundle comes from client-truststore-pack.jks next to this script if you have one, otherwise from the APIM
# image the chart runs (k8_deployments/am-all-in-one/aio-min.yaml, public on Docker Hub), via docker.
#
# Refuses to replace an existing wso2carbon.jks: a new keystore invalidates every token and trust relationship
# built on the old one (APIM restart, 02.1/04 re-runs, integration truststores). Pass --force to do it anyway.
# Does not touch Kubernetes; run 01 (and 02.1, 04) afterwards.
# ========================================
set -euo pipefail
cd "$(dirname "$0")"
ROOT_DIR="$(cd ../../.. && pwd)"
PASS=wso2carbon
FORCE=0; [[ "${1:-}" == "--force" ]] && FORCE=1

if [[ -f wso2carbon.jks && "$FORCE" != 1 ]]; then
  echo "wso2carbon.jks already exists — keeping it (pass --force to generate a new keystore and truststore)."
  exit 0
fi
rm -f wso2carbon.jks wso2carbon.p12 wso2carbon.crt client-truststore.jks client-truststore.p12

echo "================================================"
echo "1. Keystore wso2carbon.jks"
echo "================================================"
keytool -genkeypair -alias wso2carbon -keyalg RSA -keysize 2048 -validity 3650 \
  -dname "CN=*.wso2.com, OU=WSO2, O=WSO2, L=Colombo, ST=Western, C=LK" \
  -ext "SAN=DNS:is.demo.choreolabs.com,DNS:extgw.demo.choreolabs.com,DNS:gw.demo.choreolabs.com,DNS:cp.demo.choreolabs.com,DNS:aio.demo.choreolabs.com,DNS:localhost,DNS:acp-wso2am-acp-service.apim-cp.svc.cluster.local,DNS:acp-wso2am-acp-1-service.apim-cp.svc.cluster.local,DNS:extgw-wso2am-universal-gw-service.apim-gw.svc.cluster.local,DNS:gw-wso2am-universal-gw-service.apim-gw.svc.cluster.local,DNS:aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local,DNS:*.apim-cp.svc.cluster.local,DNS:*.apim-gw.svc.cluster.local,DNS:*.apim-aio.svc.cluster.local" \
  -keystore wso2carbon.jks -storepass "$PASS" -keypass "$PASS"
keytool -export -alias wso2carbon -file wso2carbon.crt -keystore wso2carbon.jks -storepass "$PASS"

echo "================================================"
echo "2. Truststore client-truststore.jks"
echo "================================================"
if [[ -f client-truststore-pack.jks ]]; then
  echo "CA bundle: client-truststore-pack.jks"
  cp client-truststore-pack.jks client-truststore.jks
else
  IMAGE_REPO=$(awk '/^ *repository:/{gsub(/"/,"",$2); print $2; exit}' "$ROOT_DIR/k8_deployments/am-all-in-one/aio-min.yaml")
  IMAGE="${APIM_IMAGE:-${IMAGE_REPO:-ramilu90/wso2am-aio-arm:4.7.0.14}}"
  echo "CA bundle: the default client-truststore.jks of $IMAGE"
  command -v docker >/dev/null || { echo "[ERROR] docker not found — put a client-truststore-pack.jks here instead"; exit 1; }
  CID=$(docker create "$IMAGE")
  trap 'docker rm "$CID" >/dev/null 2>&1 || true' EXIT
  docker cp "$CID:/home/wso2carbon/wso2am-4.7.0/repository/resources/security/client-truststore.jks" client-truststore.jks
fi
keytool -delete -alias wso2carbon -keystore client-truststore.jks -storepass "$PASS" -noprompt >/dev/null 2>&1 || true
keytool -importcert -alias wso2carbon -file wso2carbon.crt -keystore client-truststore.jks -storepass "$PASS" -noprompt

echo "================================================"
echo "3. PKCS12 copies"
echo "================================================"
keytool -importkeystore -srckeystore wso2carbon.jks -srcstoretype JKS -srcstorepass "$PASS" \
  -destkeystore wso2carbon.p12 -deststoretype PKCS12 -deststorepass "$PASS" -noprompt
keytool -importkeystore -srckeystore client-truststore.jks -srcstoretype JKS -srcstorepass "$PASS" \
  -destkeystore client-truststore.p12 -deststoretype PKCS12 -deststorepass "$PASS" -noprompt

echo ""
echo "Done: $(keytool -list -keystore client-truststore.jks -storepass "$PASS" 2>/dev/null | grep -c trustedCertEntry) trusted certificates."
echo "Next: scripts/deployment/01-create-secrets-and-core-dns.sh (creates apim-aio/apim-keystore-secret from these files)."

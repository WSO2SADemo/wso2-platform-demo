#!/bin/bash
# ========================================
# Ballerina integration keystores (generic_keystores_secrets/integration/, gitignored):
#   keystore.p12    the integrations' own key (alias ballerina, password ballerina)
#   truststore.p12  what the integrations trust (password ballerina):
#                     ballerina    — their own cert
#                     control-cert — APIM's wso2carbon cert (integrations call APIM on its in-cluster service name,
#                                    aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local, which serves it)
#                   Later scripts add the rest: is740-internal-cert (02.1, 12, 13), icp-backend (06),
#                   ai-gw-cert (12, 13, 17); 09 re-syncs the APIM/IS/aio-ingress entries.
#
# Run after the APIM keystores exist (apim/new_keys/key_gen.sh). Script 01 runs this one when keystore.p12 or
# truststore.p12 is missing, then creates ballerina/ballerina-integration-secret from them.
# Refuses to replace an existing keystore.p12 (every deployed integration would need a new secret + restart);
# pass --force to do it anyway. Does not touch Kubernetes.
# ========================================
set -euo pipefail
cd "$(dirname "$0")"
PASS=ballerina
APIM_KS=../apim/new_keys/wso2carbon.jks
FORCE=0; [[ "${1:-}" == "--force" ]] && FORCE=1

if [[ -f keystore.p12 && -f truststore.p12 && "$FORCE" != 1 ]]; then
  echo "keystore.p12 / truststore.p12 already exist — keeping them (pass --force to regenerate)."
  exit 0
fi
[[ -f "$APIM_KS" ]] || { echo "[ERROR] $APIM_KS missing — run generic_keystores_secrets/apim/new_keys/key_gen.sh first"; exit 1; }
rm -f keystore.p12 truststore.p12
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

echo "================================================"
echo "1. keystore.p12 (alias ballerina)"
echo "================================================"
keytool -genkeypair -alias ballerina -keyalg RSA -keysize 2048 -validity 3650 \
  -dname "CN=ballarina-integration.demo.choreolabs.com, OU=WSO2, O=WSO2, L=Colombo, ST=Western, C=LK" \
  -ext "SAN=DNS:ballarina-integration.demo.choreolabs.com,DNS:localhost,DNS:*.ballerina.svc.cluster.local,DNS:*.ballarina-integration.svc.cluster.local" \
  -keystore keystore.p12 -storetype PKCS12 -storepass "$PASS" -keypass "$PASS"
keytool -exportcert -alias ballerina -keystore keystore.p12 -storetype PKCS12 -storepass "$PASS" -rfc -file "$WORK/ballerina.pem"

echo "================================================"
echo "2. truststore.p12"
echo "================================================"
keytool -exportcert -alias wso2carbon -keystore "$APIM_KS" -storepass wso2carbon -rfc -file "$WORK/apim.pem"
keytool -importcert -noprompt -alias ballerina -file "$WORK/ballerina.pem" -keystore truststore.p12 -storetype PKCS12 -storepass "$PASS"
keytool -importcert -noprompt -alias control-cert -file "$WORK/apim.pem" -keystore truststore.p12 -storetype PKCS12 -storepass "$PASS"
if [[ -f ../is740/is740-tls.pem ]]; then   # present when is740/key_gen.sh already ran; 02.1 adds it otherwise
  keytool -importcert -noprompt -alias is740-internal-cert -file ../is740/is740-tls.pem -keystore truststore.p12 -storetype PKCS12 -storepass "$PASS"
fi

echo ""
keytool -list -keystore truststore.p12 -storetype PKCS12 -storepass "$PASS" 2>/dev/null | grep trustedCertEntry | awk -F, '{print "  trusted: "$1}'
echo "Next: scripts/deployment/01-create-secrets-and-core-dns.sh (creates ballerina/ballerina-integration-secret)."

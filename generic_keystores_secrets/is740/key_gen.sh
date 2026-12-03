#!/bin/bash
# TLS-ONLY keystore for the WSO2 IS 7.4.0-SNAPSHOT deployment (is740.demo.choreolabs.com,
# scripts/deployment/02.1-deploy-is740.sh).
#
# Why a separate cert: the shared new_keys/wso2carbon cert's SAN only has is.demo.choreolabs.com, and APIM
# runs with -Dhttpclient.hostnameVerifier=Strict. IS 7.4.0 keeps new_keys/wso2carbon.p12 as its
# PRIMARY + INTERNAL keystore (its DBs are a copy of 7.3.0's — encrypted data, token signing key
# and JWKS stay the same); only [keystore.tls] (Tomcat HTTPS) uses this one.
# Whoever calls https://is740.demo.choreolabs.com in-cluster (CoreDNS -> IS Service) must trust
# is740-tls.crt: 02.1 imports it into APIM's live client-truststore.
#
# Re-running regenerates the keypair -> re-run 02.1 (re-imports + restarts APIM and IS 7.4.0).
set -euo pipefail
cd "$(dirname "$0")"
# Never silently replace the TLS keystore of a running IS (02.1 runs this only when it's missing)
if [[ -f wso2is740-tls.p12 && "${1:-}" != "--force" ]]; then
  echo "wso2is740-tls.p12 already exists — keeping it (pass --force to regenerate)."; exit 0
fi
# Public hostname (credentials.json -> ngrok.domain, docs/README_verifiable_credentials.md Step 3): IS's
# [server] hostname. Pods reach it via CoreDNS -> the IS Service, so this cert must carry it too.
PUBLIC_HOST=$(jq -r '.ngrok.domain // empty' ../../credentials.json 2>/dev/null || true)
EXTRA_SAN=${PUBLIC_HOST:+,DNS:$PUBLIC_HOST}
rm -f wso2is740-tls.p12 is740-tls.crt is740-tls.pem
keytool -genkeypair -alias is740 -keyalg RSA -keysize 2048 -validity 3650 \
  -dname "CN=is740.demo.choreolabs.com, OU=WSO2, O=WSO2, L=Colombo, ST=Western, C=LK" \
  -ext "SAN=DNS:is740.demo.choreolabs.com${EXTRA_SAN},DNS:localhost,DNS:wso2is740-identity-server,DNS:wso2is740-identity-server.iam,DNS:wso2is740-identity-server.iam.svc,DNS:wso2is740-identity-server.iam.svc.cluster.local" \
  -keystore wso2is740-tls.p12 -storetype PKCS12 -storepass wso2carbon -keypass wso2carbon
keytool -exportcert -alias is740 -keystore wso2is740-tls.p12 -storepass wso2carbon -rfc -file is740-tls.pem
openssl x509 -in is740-tls.pem -outform DER -out is740-tls.crt
echo "Generated wso2is740-tls.p12 (alias is740), is740-tls.pem (PEM), is740-tls.crt (DER)"

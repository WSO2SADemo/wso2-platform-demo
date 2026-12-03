#!/bin/bash
# PRIMARY keystore for WSO2 IS 7.4.0-SNAPSHOT (is740) = the shared new_keys/wso2carbon.p12 (RSA alias
# wso2carbon, kept from 7.3.0: its copied DBs' encrypted secrets, the token-signing key and JWKS stay
# the same) PLUS an EC P-256 key, alias wso2carbon_ec.
#
# Why: IS 7.4's OpenID4VP verifier signs every presentation request it sends to a wallet with the
# tenant's EC key (KeyStoreUtil.getTenantECKeyAlias -> wso2carbon_ec) and identifies itself with the
# x509_san_dns client-id scheme: client_id = "x509_san_dns:<dNSName SAN of that certificate>". The
# 7.3.0-era new_keys keystore has no EC entry -> "Failed to load server certificate for
# x509_san_dns scheme" (VPV-65001, hit 2026-10-05). The stock pack ships an EC key with
# CN/SAN carbon.super; this one is production-style instead: CN + SAN = IS's real public hostname
# (credentials.json -> ngrok.domain), so the request's response_uri host matches the SAN, as the
# OpenID4VP spec expects for x509_san_dns. Self-signed: wallets treat the verifier as "untrusted"
# (Heidi: Always Ask) until a CA-issued certificate is used.
#
# new_keys/wso2carbon.p12 is NOT modified (APIM and IS 7.3.0 use it). Re-running regenerates the EC
# key -> re-run scripts/deployment/02.1-deploy-is740.sh (secret sync + IS restart).
set -euo pipefail
cd "$(dirname "$0")"
# Never silently replace is740's primary keystore (VC/OpenID4VP signing keys hang off it; 02.1 runs this only when missing)
if [[ -f wso2carbon.p12 && "${1:-}" != "--force" ]]; then
  echo "wso2carbon.p12 already exists — keeping it (pass --force to regenerate)."; exit 0
fi
SRC=../apim/new_keys/wso2carbon.p12
HOST=$(jq -r '.ngrok.domain // empty' ../../credentials.json)
[[ -n "$HOST" ]] || { echo "credentials.json ngrok.domain is empty"; exit 1; }

cp "$SRC" wso2carbon.p12
keytool -genkeypair -alias wso2carbon_ec -keyalg EC -groupname secp256r1 -sigalg SHA256withECDSA \
  -validity 3650 -dname "CN=$HOST, OU=WSO2, O=WSO2, L=Colombo, ST=Western, C=LK" -ext "SAN=DNS:$HOST" \
  -keystore wso2carbon.p12 -storetype PKCS12 -storepass wso2carbon -keypass wso2carbon
keytool -exportcert -alias wso2carbon_ec -keystore wso2carbon.p12 -storetype PKCS12 -storepass wso2carbon -rfc -file wso2carbon_ec.pem
echo "Generated wso2carbon.p12 (aliases: wso2carbon [RSA, unchanged], wso2carbon_ec [EC P-256, SAN $HOST])"

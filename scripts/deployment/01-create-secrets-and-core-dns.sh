#!/bin/bash
set -e

# ========================================
# STEP 1: Create Secrets (keystores, app secrets)
# Run AFTER key_gen.sh has generated keystores
# but BEFORE deploying IS/CP/GW
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
KEYS_DIR="$ROOT_DIR/generic_keystores_secrets/apim/new_keys"

# Fresh clone: the APIM keystores are gitignored — generate them (key_gen.sh never replaces an existing keystore)
if [[ ! -f "$KEYS_DIR/wso2carbon.jks" || ! -f "$KEYS_DIR/client-truststore.jks" ]]; then
  echo "APIM keystores missing — running generic_keystores_secrets/apim/new_keys/key_gen.sh"
  "$KEYS_DIR/key_gen.sh"
fi
INT_DIR="$ROOT_DIR/generic_keystores_secrets/integration"
if [[ ! -f "$INT_DIR/keystore.p12" || ! -f "$INT_DIR/truststore.p12" ]]; then
  echo "Ballerina integration keystores missing — running generic_keystores_secrets/integration/key_gen.sh"
  "$INT_DIR/key_gen.sh"
fi

echo "================================================"
echo "1a. Creating keystore secrets"
echo "================================================"

# Delete existing secrets (if any)
kubectl delete secret apim-keystore-secret -n apim-gw --ignore-not-found=true
kubectl delete secret apim-keystore-secret -n apim-cp --ignore-not-found=true
kubectl delete secret apim-keystore-secret -n apim-aio --ignore-not-found=true

# Create APIM keystore secrets (JKS format)
for NS in apim-gw apim-cp apim-aio; do
  echo "Creating apim-keystore-secret in $NS..."
  kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
  kubectl create secret generic apim-keystore-secret \
    --from-file=wso2carbon.jks="$KEYS_DIR/wso2carbon.jks" \
    --from-file=client-truststore.jks="$KEYS_DIR/client-truststore.jks" \
    -n "$NS"
done

# IS 7.4.0's keystore/TLS secrets (iam/wso2is740-keystore-secret, iam/is740-tls) are created by
# 02.1-deploy-is740.sh. (IS 7.3.0's wso2is-keystore-secret / is-tls were removed 2026-11-19.)
kubectl create namespace iam --dry-run=client -o yaml | kubectl apply -f - >/dev/null

echo "Creating ballerina-integration-secret in ballerina..."
kubectl delete secret ballerina-integration-secret -n ballerina --ignore-not-found=true
kubectl create namespace ballerina --dry-run=client -o yaml | kubectl apply -f -
# Both key name conventions are included: some integrations use keystore.p12/truststore.p12
# and others use ballerinaKeystore.p12/ballerinaTruststore.p12
kubectl create secret generic ballerina-integration-secret \
  --from-file=keystore.p12="$ROOT_DIR/generic_keystores_secrets/integration/keystore.p12" \
  --from-file=truststore.p12="$ROOT_DIR/generic_keystores_secrets/integration/truststore.p12" \
  --from-file=ballerinaKeystore.p12="$ROOT_DIR/generic_keystores_secrets/integration/keystore.p12" \
  --from-file=ballerinaTruststore.p12="$ROOT_DIR/generic_keystores_secrets/integration/truststore.p12" \
  -n ballerina

# Legacy (SAP / Salesforce / ServiceNow sample integrations, not the use-case packs): applied only if you have the file
if [[ -f "$INT_DIR/ballerina-secrets.yaml" ]]; then
  echo "Creating ballerina-secrets in ballerina..."
  kubectl delete secret ballerina-secrets -n ballerina --ignore-not-found=true
  kubectl apply -f "$INT_DIR/ballerina-secrets.yaml" -n ballerina
fi

echo "================================================"
echo "1b. Creating app secrets"
echo "================================================"

# Legacy apim-secrets (distributed gateways' Moesif key; the All-in-One uses apim-moesif-secret from 03): only if present
APIM_SECRETS="$ROOT_DIR/generic_keystores_secrets/apim/secrets_and_configs/apim-secrets.yaml"
[[ -f "$APIM_SECRETS" ]] && kubectl apply -f "$APIM_SECRETS"

echo "================================================"
echo "1c. Creating ConfigMaps"
echo "================================================"

# ── CoreDNS: check if the Nginx Ingress IP has changed ───────────────────────
COREDNS_YAML="$ROOT_DIR/scripts/deployment/coredns-custom.yaml"
CURRENT_IP=$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$COREDNS_YAML" | head -1)

echo ""
echo "Current Nginx Ingress IP in coredns-custom.yaml: $CURRENT_IP"
echo "Live Nginx Ingress LoadBalancer IP:"
kubectl get svc -A -l app.kubernetes.io/name=ingress-nginx 2>/dev/null \
  | grep LoadBalancer | awk '{print "  " $3}' \
  || echo "  (could not retrieve – check manually with: kubectl get svc -A | grep ingress)"
echo ""

read -r -p "Has the Nginx Ingress IP changed from $CURRENT_IP? [y/N]: " IP_CHANGED
case "$IP_CHANGED" in
  [yY][eE][sS]|[yY])
    read -r -p "Enter the new IP: " NEW_IP
    if [ -z "$NEW_IP" ]; then
      echo "ERROR: No IP entered. Aborting."
      exit 1
    fi
    sed -i '' "s|${CURRENT_IP}|${NEW_IP}|g" "$COREDNS_YAML"
    echo "Updated coredns-custom.yaml: $CURRENT_IP → $NEW_IP"
    ;;
  *)
    echo "Keeping existing IP ($CURRENT_IP) in coredns-custom.yaml."
    ;;
esac

# CoreDNS custom config (maps wso2 hostnames to nginx ingress ClusterIP).
# 02.1-deploy-is740.sh adds the IS hostnames to the LIVE ConfigMap only (hosts lines tagged
# "(02.1-deploy-is740.sh)" + the is740-public.server zone block for the ngrok domain). A plain apply of the
# file would drop them and break in-cluster resolution of IS, so carry them over into what we apply.
if kubectl get cm coredns-custom -n kube-system >/dev/null 2>&1; then
  LIVE_JSON=$(kubectl get cm coredns-custom -n kube-system -o json)
  kubectl create --dry-run=client -o json -f "$COREDNS_YAML" | python3 -c '
import json, sys
desired = json.load(sys.stdin); live = json.loads(sys.argv[1]).get("data", {})
data = desired.setdefault("data", {})
for key, val in live.items():
    if key not in data:                      # e.g. is740-public.server
        data[key] = val; continue
    keep = [l for l in val.splitlines() if "(02.1-deploy-is740.sh)" in l and l not in data[key].splitlines()]
    if keep:                                 # insert before the hosts block fallthrough
        lines = data[key].splitlines()
        idx = next((i for i, l in enumerate(lines) if l.strip() == "fallthrough"), len(lines))
        data[key] = "\n".join(lines[:idx] + keep + lines[idx:])
print(json.dumps(desired))' "$LIVE_JSON" | kubectl apply -f -
else
  kubectl apply -f "$COREDNS_YAML"
fi
kubectl rollout restart deployment coredns -n kube-system


echo ""
echo "All secrets and configmaps created."

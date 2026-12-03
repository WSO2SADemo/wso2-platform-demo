#!/bin/bash
set -euo pipefail
# ========================================
# Deploy the standalone OpenID4VP verifier portal (https://vc-verifier.demo.choreolabs.com)
#
# The vp-resources "verifier-portal" from the OpenID4VP guide (Google Doc, use case 4), unchanged
# app code, run in k8s: it gets an M2M token (client_credentials, internal_vc_verification_create/
# view), starts a verification for a presentation definition, shows the wallet QR, polls IS for the
# result and displays the disclosed claims. See docs/README_verifiable_credentials.md (Step 7).
#
# Prerequisites (IS Console — IS is never configured by this script):
#   - M2M app "Verifier Portal" authorized for the VC Verification API (both scopes); its client
#     id/secret recorded in credentials.json -> <IS section>.applications.VerifierPortal.
#   - Presentation definition personal-data-verification (DEFINITION_ID below to override).
# Also once on the Mac: vc-verifier.demo.choreolabs.com on the 127.0.0.1 line of /etc/hosts.
#
# Usage: ./deploy.sh            DEFINITION_ID=insurance-policy-verification ./deploy.sh
# Idempotent — safe to re-run.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
IMAGE="ramilu90/vc-verifier-portal:1.0.0"
NAMESPACE="sample-ui-apps"
DEFINITION_ID="${DEFINITION_ID:-personal-data-verification}"
source "$ROOT_DIR/scripts/lib/idp.sh"

ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

idp_is_onprem || fail "needs an on-prem WSO2 IS (identityProvider.active = is|is740)"
IS_SEC=$(idp_is_section)
IS_URL=$(idp_base_url)
CLIENT_ID=$(jq -r ".$IS_SEC.applications.VerifierPortal.clientId // empty" "$CREDENTIALS_FILE")
CLIENT_SECRET=$(jq -r ".$IS_SEC.applications.VerifierPortal.clientSecret // empty" "$CREDENTIALS_FILE")
[[ -n "$CLIENT_ID" && -n "$CLIENT_SECRET" ]] || fail "set $IS_SEC.applications.VerifierPortal.{clientId,clientSecret} in credentials.json"

# Fail early if the M2M app can't get the verification scopes (pods reach IS via CoreDNS, same name).
SCOPE=$(curl -s -u "$CLIENT_ID:$CLIENT_SECRET" -d 'grant_type=client_credentials&scope=internal_vc_verification_create internal_vc_verification_view' \
  "$IS_URL/oauth2/token" | jq -r '.scope // empty')
[[ "$SCOPE" == *internal_vc_verification_create* && "$SCOPE" == *internal_vc_verification_view* ]] \
  || fail "Verifier Portal app didn't get both VC verification scopes (got '$SCOPE') — authorize the VC Verification API in the Console"
ok "M2M token OK ($SCOPE)"

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NAMESPACE" create configmap vc-verifier-portal-config \
  --from-literal=IS_BASE_URL="$IS_URL" --from-literal=ORG_ID="" --from-literal=DEFINITION_ID="$DEFINITION_ID" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NAMESPACE" create secret generic vc-verifier-portal-credentials \
  --from-literal=CLIENT_ID="$CLIENT_ID" --from-literal=CLIENT_SECRET="$CLIENT_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "ConfigMap + Secret applied (IS $IS_URL, definition $DEFINITION_ID)"

docker build -t "$IMAGE" "$SCRIPT_DIR"
if [ -f "$HOME/.docker/config.json" ] && jq -e '.auths | length > 0' "$HOME/.docker/config.json" >/dev/null 2>&1; then
  docker push "$IMAGE"
else
  warn "No Docker registry login — using the local image (works on Colima)"
fi
kubectl apply -f "$SCRIPT_DIR/k8s-deployment.yaml"
kubectl apply -f "$SCRIPT_DIR/k8s-ingress.yaml"
kubectl -n "$NAMESPACE" rollout restart deployment/vc-verifier-portal >/dev/null
kubectl -n "$NAMESPACE" rollout status deployment/vc-verifier-portal --timeout=180s

grep -qE '^[^#]*[[:space:]]vc-verifier\.demo\.choreolabs\.com([[:space:]]|$)' /etc/hosts \
  || warn "/etc/hosts: add vc-verifier.demo.choreolabs.com to the 127.0.0.1 line"
echo ""
echo "Verifier portal: https://vc-verifier.demo.choreolabs.com   (definition: $DEFINITION_ID)"

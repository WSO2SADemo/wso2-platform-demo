#!/bin/bash
set -euo pipefail
# ========================================
# Deploy the simulated government Digital-ID portal (https://gov-id.demo.choreolabs.com)
#
# A citizen signs in (GovIdPortalApp on WSO2 IS, the stand-in for a national eID login), sees
# their identity record, and gets the Person Identity credential's offer QR to add it to a
# wallet (OID4VCI). See docs/README_verifiable_credentials.md.
#
# Prerequisites (in the gov root organization, https://<IS host>/t/gov/console — IS is never configured here):
#   - App GovIdPortalApp (Single-Page Application, redirect https://gov-id.demo.choreolabs.com, User
#     Attributes: First Name, Last Name, Email).
#   - Credential template person-identity with its offer generated ONCE (the offer names the
#     credential type, not the user, so one link is reused for every citizen).
# Their ids are recorded in credentials.json -> <IS section>.applications.GovIdPortalApp.clientId
# and <IS section>.vc.offers.person-identity (read-only lookups fill them in if missing).
#
# Also needed once on the Mac: gov-id.demo.choreolabs.com on the 127.0.0.1 line of /etc/hosts.
#
# Idempotent — safe to re-run.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
APP_DIR="$SCRIPT_DIR"
IMAGE="ramilu90/gov-id-portal:1.0.0"
NAMESPACE="sample-ui-apps"
source "$ROOT_DIR/scripts/lib/idp.sh"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

idp_is_onprem || fail "the Gov portal needs an on-prem WSO2 IS (identityProvider.active = is|is740)"
IS_SEC=$(idp_is_section)
# The "government" is its OWN root organization (tenant) on the same IS: citizens, the Person Identity
# template, its offer and GovIdPortalApp all live there (credentials.json -> <IS section>.gov).
GOV=$(jq -r ".$IS_SEC.gov.domain // empty" "$CREDENTIALS_FILE")
[[ -n "$GOV" ]] || fail "set $IS_SEC.gov.{domain,admin} in credentials.json (the gov root organization)"
IS_URL="$(idp_base_url)/t/$GOV"
ADMIN=(-u "$(jq -r ".$IS_SEC.gov.admin.username" "$CREDENTIALS_FILE")@$GOV:$(jq -r ".$IS_SEC.gov.admin.password" "$CREDENTIALS_FILE")")
cred_set() {  # path value
  local t; t=$(mktemp)
  jq --arg p "$1" --arg v "$2" 'setpath($p|split("."); $v)' "$CREDENTIALS_FILE" > "$t" && mv "$t" "$CREDENTIALS_FILE"
}

# ─── 1. GovIdPortalApp client id in the gov tenant (read-only lookup if not recorded yet) ─
CLIENT_ID=$(jq -r ".$IS_SEC.gov.applications.GovIdPortalApp.clientId // empty" "$CREDENTIALS_FILE")
if [[ -z "$CLIENT_ID" ]]; then
  APP_ID=$(curl -sf "${ADMIN[@]}" "$IS_URL/api/server/v1/applications?filter=name+eq+GovIdPortalApp" | jq -r '.applications[0].id // empty')
  [[ -n "$APP_ID" ]] || fail "GovIdPortalApp not found in root organization '$GOV' — create it there first"
  CLIENT_ID=$(curl -sf "${ADMIN[@]}" "$IS_URL/api/server/v1/applications/$APP_ID/inbound-protocols/oidc" | jq -r '.clientId')
  cred_set "$IS_SEC.gov.applications.GovIdPortalApp.appId" "$APP_ID"
  cred_set "$IS_SEC.gov.applications.GovIdPortalApp.clientId" "$CLIENT_ID"
  ok "Recorded GovIdPortalApp clientId in credentials.json"
fi

# ─── 2. Person Identity offer link (read-only lookup; never regenerated here) ─
OFFER=$(jq -r ".$IS_SEC.gov.vc.offers[\"person-identity\"] // empty" "$CREDENTIALS_FILE")
if [[ -z "$OFFER" ]]; then
  TPL_ID=$(curl -sf "${ADMIN[@]}" "$IS_URL/api/server/v1/vc-templates" | jq -r '.VCTemplates[]? | select(.identifier=="person-identity") | .id')
  [[ -n "$TPL_ID" ]] && OFFER_ID=$(curl -sf "${ADMIN[@]}" "$IS_URL/api/server/v1/vc-templates/$TPL_ID" | jq -r '.offerId // empty')
  [[ -n "${OFFER_ID:-}" ]] || fail "No offer for the person-identity template in '$GOV' — generate it once (Credential Templates -> Person Identity Credential -> Offer)"
  OFFER="openid-credential-offer://?credential_offer_uri=$IS_URL/oid4vci/credential-offer/$OFFER_ID"
  cred_set "$IS_SEC.gov.vc.offers.person-identity" "$OFFER"
  ok "Recorded the person-identity offer link in credentials.json"
fi

# ─── 3. Build-time config ────────────────────────────────────────────────────
cat > "$APP_DIR/.env" <<EOF
# Written by use_cases/sample_ui_apps/gov-id-portal/deploy.sh — do not edit by hand.
VITE_IS_BASE_URL=$IS_URL
VITE_IS_CLIENT_ID=$CLIENT_ID
VITE_PID_OFFER_URL=$OFFER
EOF
ok ".env written (IS $IS_URL, client $CLIENT_ID)"

# ─── 4. Build + deploy ───────────────────────────────────────────────────────
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NAMESPACE" get secret sample-ui-apps-tls >/dev/null 2>&1 \
  || fail "TLS secret $NAMESPACE/sample-ui-apps-tls missing — run 06-deploy-sample-ui-apps.sh (or step 15) first"
log "Building $IMAGE"
docker build -t "$IMAGE" "$APP_DIR"
if [ -f "$HOME/.docker/config.json" ] && jq -e '.auths | length > 0' "$HOME/.docker/config.json" >/dev/null 2>&1; then
  docker push "$IMAGE"
else
  warn "No Docker registry login — using the local image (works on Colima, where k8s shares this Docker daemon)"
fi
kubectl apply -f "$APP_DIR/k8s-deployment.yaml"
kubectl apply -f "$APP_DIR/k8s-ingress.yaml"
# Static tag + IfNotPresent: restart so a rebuilt image is actually picked up.
kubectl -n "$NAMESPACE" rollout restart deployment/gov-id-portal >/dev/null
kubectl -n "$NAMESPACE" rollout status deployment/gov-id-portal --timeout=180s

grep -qE '^[^#]*[[:space:]]gov-id\.demo\.choreolabs\.com([[:space:]]|$)' /etc/hosts \
  || warn "/etc/hosts: add gov-id.demo.choreolabs.com to the 127.0.0.1 line"
echo ""
echo "Gov Digital-ID portal: https://gov-id.demo.choreolabs.com"

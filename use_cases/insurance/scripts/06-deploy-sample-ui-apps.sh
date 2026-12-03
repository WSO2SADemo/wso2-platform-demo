#!/usr/bin/env bash
# 06-deploy-sample-ui-apps.sh
#
# STEP 12: Build, provision login for, and deploy all three sample UI apps
# (insurance-customer-portal, insurance-employee-portal,
# ai_ui_guardrail_app_insurance) to Kubernetes. The third was added
# 2026-09-09 (moved from use_cases/sample_ui_apps/ai_ui_app_insurance,
# rewired with a "Guardrail Agent Chat" tab on top of its existing AI
# Gateway guardrail-policy playground tabs) — same login app
# (InsurancePortalApp), same generic build_and_deploy_app/write_env_file
# helpers below, just a third call site.
#
# Exposure pattern — generic, meant to be copied by future use cases'
# own UI-app deploy scripts, not just this one:
#   - One shared namespace, `sample-ui-apps`, for every use case's sample UI
#     apps (not just insurance's).
#   - Per-app SUBDOMAIN (insurance-customer.demo.choreolabs.com, not a shared host with
#     path prefixes) — matches this repo's existing convention (aio.demo.choreolabs.com,
#     gw.demo.choreolabs.com, aiworkspace.demo.choreolabs.com, ...), and needs no Vite base-path
#     rewriting or path-uniqueness coordination across use cases. A future
#     use case just picks its own <name>.demo.choreolabs.com hostname.
#   - One shared wildcard TLS cert/secret (CN/SAN *.demo.choreolabs.com) for the whole
#     `sample-ui-apps` namespace — created once, reused by every app's
#     Ingress in that namespace (Ingress TLS secrets must live in the same
#     namespace as the Ingress, which is why this can't just reuse APIM's
#     own product certs from a different namespace).
#   - Every app's container serves on port 80 (nginx, static content only)
#     and its Service exposes 80 -> 80, always — apps are told apart purely
#     by hostname, never by port. This is what lets any number of apps sit
#     side by side without picking a distinct port for each one.
#
# What this provisions, in order:
#   1. The `sample-ui-apps` namespace (if missing).
#   2. The shared wildcard TLS secret (generated once; skipped on re-run).
#   3. Login apps come from IS 7.4.0 (setup-is-identity-resources.sh), NOT from this script:
#      InsuranceCustomerPortalApp (customer portal) and InsurancePortalApp (employee + guardrail
#      portals) — both public/PKCE-only, no client secret ships to the browser. Their client ids are
#      read from credentials.json IdentityServer740.applications.*.
#   4. Per app: writes/updates its .env (VITE_IS_BASE_URL -> IS, VITE_IS_CLIENT_ID -> the app's).
#   5. Per app: `docker build` (multi-stage: npm install + vite build, then
#      nginx:alpine serving the static output — see each app's own
#      Dockerfile/nginx.conf, both generic enough to reuse for any future
#      Vite/React sample UI app), push if a registry login is configured
#      (same skip-if-no-creds pattern as
#      mock_insurance_backend/arm64-deploy.sh and
#      scripts/05-deploy-insurance-agent.sh-retired), then `kubectl apply` its
#      Deployment/Service/Ingress.
#
# What this does NOT do:
#   - Does not change either portal's *requested* scopes beyond baseline
#     openid/profile/email, even though InsurancePortalApp is already
#     authorized for the insurance-specific ones — so login works but
#     in-app calls to the actual insurance APIs may still 401/403 until
#     that follow-up wiring happens (see use_cases/insurance/README.md's
#     "Next up" — same gap already flagged there before this script
#     existed).
#   - Does not add the new hostnames to /etc/hosts or any DNS — printed at
#     the end for you to add by hand (same as every other *.demo.choreolabs.com host
#     in this repo).
#
# Adding a FOURTH+ sample UI app to this script? Read
# use_cases/insurance/README.md's "Known issues" entry "Sample UI apps:
# two gotchas for any future app" FIRST — a macOS-generated
# package-lock.json can silently break the Docker build inside
# node:20-alpine (real fix: don't COPY the lockfile into the image,
# `npm install` fresh instead of `npm ci`), and build_and_deploy_app's
# optional third `deployment_name` argument is REQUIRED if your app's
# folder name doesn't exactly match its k8s-deployment.yaml Deployment
# name (e.g. underscores vs hyphens) — both bit ai_ui_guardrail_app_insurance
# (2026-09-09) and cost several rebuild cycles to isolate.
#
# Idempotent — safe to re-run: every phase checks for an existing
# resource by name first (namespace, secret) and skips creation if found. Re-running always re-builds/re-pushes/re-applies the k8s
# manifests, then force-restarts each Deployment — see
# build_and_deploy_app's own comment for why the restart has to be
# explicit (the image tag is static, so `kubectl apply` alone doesn't
# notice a rebuilt image's contents changed).
#
# Requires: credentials.json IdentityServer740 (setup-is-identity-resources.sh), Docker, kubectl configured against the target cluster, and an nginx
# Ingress controller already installed (same one aio.demo.choreolabs.com etc. use).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
UI_APPS_DIR="$USECASE_DIR/sample_ui_apps"
NAMESPACE="sample-ui-apps"
TLS_SECRET="sample-ui-apps-tls"

[[ -f "$CREDENTIALS_FILE" ]] || { echo "[ERROR] Credentials file not found: $CREDENTIALS_FILE" >&2; exit 1; }

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

read_cred() {
  python3 -c "
import json
d = json.load(open('$CREDENTIALS_FILE'))
node = d
for key in '$1'.split('.'):
    node = node.get(key, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')
"
}

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

# ─── Identity provider: IS 7.4.0 (scripts/lib/idp.sh) ──────────────────────
# Nothing is provisioned in IS here — apps/roles come from setup-is-identity-resources.sh.
source "$ROOT_DIR/scripts/lib/idp.sh"
source "$ROOT_DIR/scripts/lib/build-cache.sh"   # REUSE_IMAGES=1: reuse unchanged images
IDP=$(idp_active)
IS_SEC=$(idp_is_section)
IDP_BASE_URL=$(idp_base_url)
PORTAL_CLIENT_ID=$(read_cred $IS_SEC.applications.InsurancePortalApp.clientId)
CUSTOMER_PORTAL_CLIENT_ID=$(read_cred $IS_SEC.applications.InsuranceCustomerPortalApp.clientId)
GUARDRAIL_CLIENT_ID=$(read_cred $IS_SEC.applications.InsuranceGuardrailApp.clientId)
GUARDRAIL_CLIENT_SECRET=$(read_cred $IS_SEC.applications.InsuranceGuardrailApp.clientSecret)
for v in PORTAL_CLIENT_ID CUSTOMER_PORTAL_CLIENT_ID GUARDRAIL_CLIENT_ID GUARDRAIL_CLIENT_SECRET; do
  [[ -n "${!v}" ]] || fail "$v is empty — run scripts/wso2_component_configurations/setup-is-identity-resources.sh first"
done
GUARDRAIL_TOKEN_URL="${IDP_BASE_URL}/oauth2/token"

echo "================================================"
echo "  Insurance use case — Step 12: deploy sample UI apps"
echo "================================================"

log "Identity provider: $IDP ($IDP_BASE_URL)"

# ─── Phase 1: namespace ──────────────────────────────────────────────────────
log "Phase 1: Ensuring namespace '${NAMESPACE}' exists"
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "Namespace '${NAMESPACE}' ready"

# ─── Phase 2: shared wildcard TLS secret ─────────────────────────────────────
log "Phase 2: Ensuring shared wildcard TLS secret '${TLS_SECRET}' exists"

if kubectl get secret "$TLS_SECRET" -n "$NAMESPACE" >/dev/null 2>&1; then
  warn "TLS secret '${TLS_SECRET}' already exists — not regenerating."
else
  TMP_CERT_DIR=$(mktemp -d)
  trap 'rm -rf "$TMP_CERT_DIR"' EXIT
  # *.demo.choreolabs.com wildcard, self-signed, 5-year validity — dedicated to this
  # namespace's UI apps only. Does NOT touch or replace the separate
  # per-product certs APIM/IS/CP/etc. use (generic_keystores_secrets/apim/
  # new_keys/wso2carbon.jks and friends) — those are the products' own
  # serving keypairs with a much narrower blast radius if rotated; this one
  # exists purely so any <name>.demo.choreolabs.com sample UI app Ingress in this
  # namespace has TLS termination without minting its own cert per app.
  openssl req -x509 -newkey rsa:2048 -nodes -days 1825 \
    -keyout "$TMP_CERT_DIR/tls.key" -out "$TMP_CERT_DIR/tls.crt" \
    -subj "/C=LK/ST=Western/L=Colombo/O=WSO2/OU=WSO2/CN=*.demo.choreolabs.com" \
    -addext "subjectAltName=DNS:*.demo.choreolabs.com" 2>/dev/null
  kubectl create secret tls "$TLS_SECRET" -n "$NAMESPACE" \
    --cert="$TMP_CERT_DIR/tls.crt" --key="$TMP_CERT_DIR/tls.key"
  ok "Created wildcard TLS secret '${TLS_SECRET}' (*.demo.choreolabs.com, self-signed)"
fi

# ─── Helpers shared by both apps ──────────────────────────────────────────────

# write_env_file APP_DIR KEY=VALUE... — rewrites those VITE_* keys in APP_DIR/.env in place (adding
# missing ones), drops any leftover VITE_IS_CLIENT_SECRET (InsurancePortalApp is public/PKCE-only),
# and leaves every other line (API bases, chat/OBO endpoints) untouched.
write_env_file() {
  local app_dir=$1; shift
  local env_file="${app_dir}/.env"
  touch "$env_file"
  python3 - "$env_file" "$@" <<'PY'
import sys
path, pairs = sys.argv[1], sys.argv[2:]
values = dict(p.split('=', 1) for p in pairs)
lines = open(path).readlines()
out, seen = [], set()
for line in lines:
    if line.startswith('VITE_IS_CLIENT_SECRET='):
        continue
    key = line.split('=', 1)[0]
    if key in values:
        out.append(f'{key}={values[key]}\n'); seen.add(key)
    else:
        out.append(line)
for key, val in values.items():
    if key not in seen:
        out.insert(0, f'{key}={val}\n')
open(path, 'w').writelines(out)
PY
  ok "Updated ${env_file} ($(printf '%s ' "${@%%=*}"))"
}

build_and_deploy_app() {
  # $3 (deployment_name) is optional — defaults to basename(app_dir), which
  # holds for insurance-customer-portal/insurance-employee-portal (folder
  # name == k8s Deployment name). ai_ui_guardrail_app_insurance's folder
  # uses underscores (the user's explicit naming request) while its
  # k8s-deployment.yaml Deployment is named ai-ui-guardrail-app-insurance
  # (hyphens, matching every other sample UI app's convention) — pass it
  # explicitly there rather than deriving it wrong.
  local app_dir=$1 image=$2 deployment_name=${3:-$(basename "$1")}

  log "Building Docker image ${image}"
  DOCKER_HAS_CREDS=false
  if [ -f "$HOME/.docker/config.json" ] && python3 -c "
import json, sys
d = json.load(open('$HOME/.docker/config.json'))
sys.exit(0 if d.get('auths') else 1)
" 2>/dev/null; then
    DOCKER_HAS_CREDS=true
  fi

  # REUSE_IMAGES=1 skips the build when the app's files (incl. the .env baked into the bundle) are unchanged
  local bc_key bc_h; bc_key=ui-$(basename "$app_dir"); bc_h=$(bc_hash "$app_dir" .DS_Store)
  if bc_reuse "$bc_key" "$image" "$bc_h"; then return_reused=1
  else docker build -t "$image" "$app_dir"; bc_record "$bc_key" "$bc_h"; return_reused=0; fi

  if [ "$DOCKER_HAS_CREDS" = true ] && [ "$return_reused" = 0 ]; then
    docker push "$image" || echo "[WARN]  docker push $image failed — continuing with the local image (Colima runs it without a registry)" >&2
  else
    warn "No Docker registry login configured — using the local image only"
    warn "(works only if Kubernetes and this Docker daemon are the same machine, e.g. Colima)."
  fi

  kubectl apply -f "${app_dir}/k8s-deployment.yaml"
  kubectl apply -f "${app_dir}/k8s-ingress.yaml"

  # The image tag is static (1.0.0) and k8s-deployment.yaml sets
  # imagePullPolicy: IfNotPresent, so `kubectl apply` above does NOT by
  # itself restart already-running pods when only the image's *contents*
  # changed (the Deployment spec is unchanged, so there's nothing for
  # Kubernetes to notice) — confirmed live: a rebuild with a new
  # clientId baked in via .env left old pods serving the old bundle
  # indefinitely until this restart was added. Always restart, even if
  # nothing changed — cheap and keeps this script's "re-run to pick up a
  # code change" idempotency claim actually true.
  kubectl rollout restart "deployment/${deployment_name}" -n "$NAMESPACE"
}

# ─── Phase 3-5: per app ───────────────────────────────────────────────────────

CUSTOMER_DIR="${UI_APPS_DIR}/insurance-customer-portal"
EMPLOYEE_DIR="${UI_APPS_DIR}/insurance-employee-portal"
GUARDRAIL_DIR="${UI_APPS_DIR}/ai_ui_guardrail_app_insurance"
CUSTOMER_ORIGIN="https://insurance-customer.demo.choreolabs.com"
EMPLOYEE_ORIGIN="https://insurance-employee.demo.choreolabs.com"
GUARDRAIL_ORIGIN="https://insurance-guardrail.demo.choreolabs.com"


log "Phase 4: Writing .env files"
# The customer portal uses InsuranceCustomerPortalApp; employee + guardrail portals use InsurancePortalApp.
write_env_file "$CUSTOMER_DIR" "VITE_IS_BASE_URL=$IDP_BASE_URL" "VITE_IS_CLIENT_ID=$CUSTOMER_PORTAL_CLIENT_ID"
# "Login via Curity" button only when the add-on is enabled for this pack (features/curity/portal-login)
CURITY_ENABLED=$(jq -r '(.Curity.portalLogin.enabled // []) | index("insurance") != null' "$CREDENTIALS_FILE")
write_env_file "$EMPLOYEE_DIR" "VITE_IS_BASE_URL=$IDP_BASE_URL" "VITE_IS_CLIENT_ID=$PORTAL_CLIENT_ID" "VITE_CURITY_ENABLED=$CURITY_ENABLED"
write_env_file "$GUARDRAIL_DIR" "VITE_IS_BASE_URL=$IDP_BASE_URL" "VITE_IS_CLIENT_ID=$PORTAL_CLIENT_ID" \
  "VITE_GUARDRAIL_TOKEN_URL=$GUARDRAIL_TOKEN_URL" "VITE_GUARDRAIL_CLIENT_ID=$GUARDRAIL_CLIENT_ID" \
  "VITE_GUARDRAIL_CLIENT_SECRET=$GUARDRAIL_CLIENT_SECRET"

log "Phase 5: Building and deploying all three apps"
build_and_deploy_app "$CUSTOMER_DIR" "ramilu90/insurance-customer-portal:1.0.0"
build_and_deploy_app "$EMPLOYEE_DIR" "ramilu90/insurance-employee-portal:1.0.0"
build_and_deploy_app "$GUARDRAIL_DIR" "ramilu90/ai-ui-guardrail-app-insurance:1.0.0" "ai-ui-guardrail-app-insurance"

log "Waiting for rollouts..."
kubectl rollout status deployment/insurance-customer-portal -n "$NAMESPACE" --timeout=120s
kubectl rollout status deployment/insurance-employee-portal -n "$NAMESPACE" --timeout=120s
kubectl rollout status deployment/ai-ui-guardrail-app-insurance -n "$NAMESPACE" --timeout=120s

# On Colima (and similar local-VM setups), the ingress Service's own
# LoadBalancer IP is only reachable from inside the cluster/VM network, not
# from the host machine — hit this for real: aio.demo.choreolabs.com/gw.demo.choreolabs.com/etc.
# all resolve to 127.0.0.1 in /etc/hosts here (Colima port-forwards host
# 80/443 to the ingress controller), not the ingress Service's IP. Reuse
# whatever IP an existing *.demo.choreolabs.com /etc/hosts entry already uses, since
# that's confirmed working in this environment already; only fall back to
# the ingress Service's own IP (which may or may not actually be reachable
# from the host, depending on the cluster setup) if no such entry exists yet.
EXISTING_HOSTS_IP=$(grep -E "aio\.demo\.choreolabs\.com|gw\.demo\.choreolabs\.com" /etc/hosts 2>/dev/null | grep -v "^#" | awk '{print $1}' | head -1)
INGRESS_IP="${EXISTING_HOSTS_IP:-$(kubectl get svc -n ingress-nginx ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)}"

echo ""
echo "================================================"
echo "  Done."
echo "  Identity provider: IS 7.4.0 (${IDP_BASE_URL})"
echo "  Customer portal : ${CUSTOMER_ORIGIN}  (clientId=${CUSTOMER_PORTAL_CLIENT_ID}$([[ "$CUSTOMER_PORTAL_CLIENT_ID" != "$PORTAL_CLIENT_ID" ]] && echo ', InsuranceCustomerPortalApp' || echo ', InsurancePortalApp'))"
echo "  Employee portal : ${EMPLOYEE_ORIGIN}  (via InsurancePortalApp, clientId=${PORTAL_CLIENT_ID})"
echo ""
echo "  Add to /etc/hosts if not already there:"
echo "    ${INGRESS_IP:-<INGRESS_IP>} insurance-customer.demo.choreolabs.com insurance-employee.demo.choreolabs.com insurance-guardrail.demo.choreolabs.com"
if [[ -n "$EXISTING_HOSTS_IP" ]]; then
  echo "  (reused the IP an existing *.demo.choreolabs.com /etc/hosts entry already uses —"
  echo "  the ingress Service's own IP is often not directly reachable from"
  echo "  the host on local-VM setups like Colima)"
fi
echo ""
echo "  NOTE: login only requests 'openid profile email' right now. Since"
echo "  both portals share InsurancePortalApp — already authorized for"
echo "  user_action / list_policies / update_policy / insurance_agent_ops —"
echo "  expanding the 'scopes' prop in each portal's main.jsx to include"
echo "  those would let a logged-in user's token actually authorize calls"
echo "  to the real insurance APIs. Not done here since it wasn't asked"
echo "  for; see use_cases/insurance/README.md's \"Next up\"."
echo "================================================"

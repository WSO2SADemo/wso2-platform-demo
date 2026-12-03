#!/usr/bin/env bash
# scripts/lib/idp.sh — the ONE place that knows the demo's identity provider.
#
# Source it from any script:   source "<repo>/scripts/lib/idp.sh"
#
# Since 2026-11-19 the demo has exactly ONE identity provider: on-prem WSO2 IS 7.4.0-SNAPSHOT
# ("is740", scripts/deployment/02.1-deploy-is740.sh), public hostname = credentials.json ngrok.domain.
# Asgardeo and IS 7.3.0 were removed (code, credentials.json sections, live key managers).
# The function names below are kept from the multi-IdP days so callers did not have to change;
# idp_active always answers "is740".
#
# credentials.json:
#   "identityProvider": {
#     "active": "is740",                    # informational; only is740 is supported
#     "platformOrgHandle": "fullfloworg",   # API Platform (AI Workspace / API Portal) organization handle
#     "platformOrgIdpRef": { "is740": "<IS super-org uuid>" }   # org_id IS puts in its tokens
#   }
#   "IdentityServer740": { baseUrl, applications.*, agents.*, users.*, ... }  (written by
#                          scripts/wso2_component_configurations/setup-is-identity-resources.sh)

_IDP_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDP_ROOT_DIR="$(cd "$_IDP_LIB_DIR/../.." && pwd)"
IDP_CREDENTIALS_FILE="${IDP_CREDENTIALS_FILE:-$IDP_ROOT_DIR/credentials.json}"

_idp_jq() { jq -r "$1 // empty" "$IDP_CREDENTIALS_FILE"; }
_idp_die() { echo "[ERROR] idp.sh: $*" >&2; exit 1; }

idp_active() {
  local a="${IDP:-$(_idp_jq '.identityProvider.active')}"
  [[ -z "$a" || "$a" == is740 ]] || _idp_die "only identityProvider.active=is740 is supported (got '$a') — Asgardeo and IS 7.3.0 were removed 2026-11-19"
  echo is740
}

# kept for callers written for several IdPs: the IdP is always an on-prem IS
idp_is_onprem() { return 0; }

# credentials.json section holding IS's apps/agents/users/orgs
idp_is_section() { echo IdentityServer740; }

# https://<ngrok domain>  (IdentityServer740.baseUrl)
# (written by 02.1-deploy-is740.sh; before that, falls back to the ngrok domain, then the legacy name)
idp_base_url() {
  local b n; b=$(_idp_jq '.IdentityServer740.baseUrl'); n=$(_idp_jq '.ngrok.domain')
  [[ "$n" == your-* || "$n" == "<"* ]] && n=""
  if [[ -n "$b" ]]; then echo "$b"; elif [[ -n "$n" ]]; then echo "https://$n"; else echo "https://is740.demo.choreolabs.com"; fi
}
idp_issuer()    { echo "$(idp_base_url)/oauth2/token"; }
idp_token_url() { echo "$(idp_base_url)/oauth2/token"; }
idp_jwks_url()  { echo "$(idp_base_url)/oauth2/jwks"; }

# idp_app_client <app> -> sets IDP_CLIENT_ID / IDP_CLIENT_SECRET (secret empty for public clients)
# <app>: the platform aliases aiworkspace / apiportal, or any key under credentials.json
# IdentityServer740.applications (a use case's app key from its identity.json, e.g. InsurancePortalApp)
idp_app_client() {
  local app=$1 is
  case "$app" in
    aiworkspace)          is=AIWorkspace ;;
    apiportal)            is=APIPortal ;;
    *)                    is=$app ;;
  esac
  IDP_CLIENT_ID=$(_idp_jq ".IdentityServer740.applications.$is.clientId")
  IDP_CLIENT_SECRET=$(_idp_jq ".IdentityServer740.applications.$is.clientSecret")
  [[ -n "$IDP_CLIENT_ID" ]] || _idp_die "no client id for '$app' (IdentityServer740.applications.$is) in credentials.json — run setup-is-identity-resources.sh"
}

# API Platform organization handle (AI Workspace / API Portal) and the org_id IS issues
idp_platform_org_handle() { local h; h=$(_idp_jq '.identityProvider.platformOrgHandle'); [[ -n "$h" ]] || _idp_die "identityProvider.platformOrgHandle missing"; echo "$h"; }
idp_platform_org_ref()    { local r; r=$(_idp_jq '.identityProvider.platformOrgIdpRef.is740'); [[ -n "$r" ]] || _idp_die "identityProvider.platformOrgIdpRef.is740 missing"; echo "$r"; }

# Claim the API Portal reads the organization from (IS's own org_name is "Super"; org_ref is
# added by setup-is-identity-resources.sh)
idp_portal_org_claim() { echo org_ref; }

# PEM a workload must trust to reach IS from INSIDE the cluster (in-cluster the IS hostname resolves
# to the IS Service, which serves the self-signed is740 TLS cert, generic_keystores_secrets/is740/key_gen.sh).
# Always returns a PEM file (Go's cert pool and NODE_EXTRA_CA_CERTS silently ignore DER).
idp_ca_cert_file() {
  local src="$IDP_ROOT_DIR/generic_keystores_secrets/is740/is740-tls.pem"
  local pem="${TMPDIR:-/tmp}/idp-ca-is740.pem"
  openssl x509 -in "$src" -inform PEM -outform PEM -out "$pem" 2>/dev/null \
    || openssl x509 -in "$src" -inform DER -outform PEM -out "$pem" \
    || _idp_die "cannot read IdP CA cert $src"
  echo "$pem"
}

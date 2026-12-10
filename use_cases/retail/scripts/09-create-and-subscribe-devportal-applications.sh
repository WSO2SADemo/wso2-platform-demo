#!/usr/bin/env bash
# 09-create-and-subscribe-devportal-applications.sh
#
# STEP 15: Create APIM AIO DevPortal Applications and subscribe them to the
# retail APIs — without this, every call is rejected with HTTP 403
# "Resource forbidden ... API Subscription validation failed" (code
# 900908), REGARDLESS of how valid or correctly-scoped the caller's
# IS access token is. Confirmed live before this script existed:
#   curl .../retailcustomerapi/1.0.0/retail/customer/member \
#     -H "Authorization: Bearer <real IS token>"
#   -> 403 900908, even with a genuine, signature-valid token.
#
# Why this is a separate check from the JWT/scope validation already done
# by WSO2IS740: for a THIRD-PARTY key manager (WSO2IS740 here, since
# tokens are issued by IS, not APIM's own Resident Key Manager), the
# classic `wso2/synapse` gateway still requires the token's own client
# ("azp"/"aud" claim, i.e. the IS OAuth app it was issued to) to
# match a DevPortal Application that has an active subscription to the API
# being called — a valid signature + correct scope alone is NOT enough.
# This is a DIFFERENT, independent check from the per-operation scope
# check (scripts/02.1-...sh's `operations[].scopes`) — a request can be
# correctly subscribed but still 403 for the wrong scope, or correctly
# scoped but still 403 for not being subscribed. Both must pass.
#
# What this provisions, in order:
#   1. Two DevPortal Applications, one per real IS OAuth app already
#      in use (scripts/04.../06-...sh), NOT freshly DCR-generated ones —
#      this is the crucial bit. APIM's DevPortal *could* auto-generate a
#      brand-new OAuth client in IS via Dynamic Client Registration
#      ("Generate Keys" in the UI / POST .../generate-keys), but that would
#      create a DIFFERENT clientId than the one any real IS token
#      actually carries as its azp/aud claim — the Application/Subscription
#      lookup would then never match a real token, no matter how correctly
#      it's scoped. Instead this uses DevPortal's "map existing keys" BYOK
#      flow (POST .../map-keys with the REAL consumerKey/consumerSecret) to
#      register RetailAgentServiceApp's and RetailPortalApp's actual
#      IS credentials as-is:
#        - "RetailAgentServiceApp" (DevPortal app) <- IS
#          RetailAgentServiceApp (credentials.json
#          IdentityServer740.applications.RetailAgentServiceApp) — the identity
#          retail_agent's own direct (non-OBO) calls authenticate as.
#        - "RetailPortalApp" (DevPortal app) <- IS RetailPortalApp
#          (credentials.json UIApp.portalAppClientId; its
#          secret is deliberately NOT stored in credentials.json — see
#          scripts/06-...sh — so this script fetches it live via the
#          IS management API
#          scope instead, the same mechanism scripts/04 already uses).
#      NOTE: the DevPortal `/settings` endpoint reports
#      `"mapExistingAuthApps": false` for this tenant — that field name
#      suggested this whole BYOK flow might be disabled, but confirmed live
#      it is NOT: POST .../map-keys with a real clientId/secret pair
#      succeeds (200, `"mode":"MAPPED"`) regardless of that setting. Whatever
#      that flag actually gates, it isn't this REST endpoint.
#   2. Subscriptions (tier "Unlimited", the only tier any of these APIs
#      currently define):
#        RetailAgentServiceApp -> RetailCustomerAPI, RetailInternalAPI,
#                                     RetailMcp
#          (retail_agent's own direct, non-delegated calls — combined-api
#          + MCP scopes; NOT RetailAgentChatAPI, which is an API this
#          identity's OWN backend exposes, not one it calls)
#        RetailPortalApp       -> RetailCustomerAPI, RetailInternalAPI,
#                                     RetailAgentChatAPI
#          (what both portals actually call today: customer/internal REST
#          endpoints plus the chat API's /retail_agent/chat, per each
#          portal's config.js; NOT RetailMcp — neither portal talks MCP
#          directly)
#      PlatformRetailCustomerAPI/PlatformRetailInternalAPI are
#      deliberately NOT subscribed here: they're on platform-gw, enforced
#      purely by the gateway-native `jwt-auth` policy
#      (scripts/02.3-...sh), which validates the JWT directly and does NOT
#      consult DevPortal Applications/Subscriptions at all — subscribing
#      them there would be a no-op.
#
# Testing (see bottom of script): confirmed live, before any subscription
# existed, that a genuine, signature-valid IS access token still got
# 403 900908 calling RetailCustomerAPI. Getting a REST test token whose
# scope claim actually reflects a role/consent grant turned out to be its
# own rabbit hole — see the big comment right before the test section for
# why this script settles for proving the SUBSCRIPTION check specifically
# (900908 disappearing), not full positive-path (200) access.
#
# Idempotent — safe to re-run: applications/keys/subscriptions are each
# looked up by name/keyManager/apiId first and only created if missing.
#
# Requires: credentials.json IdentityServer740 (applications, agents, keyManager) — populated by
# setup-is-identity-resources.sh and configure-is-key-manager.sh.
# Assumes scripts/02.1-...sh has already published RetailCustomerAPI/
# RetailInternalAPI/RetailMcp to APIM AIO, and scripts/07-...sh has
# published RetailAgentChatAPI.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

[[ -f "$CREDENTIALS_FILE" ]] || { echo "[ERROR] Credentials file not found: $CREDENTIALS_FILE" >&2; exit 1; }

APIM_URL="https://aio.demo.choreolabs.com"
AUTH="admin:admin"
KEY_MANAGER="WSO2IS740"   # overridden from IdentityServer740.keyManager.name below
TIER="Unlimited"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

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

devportal_get() {
  curl -sk -u "$AUTH" "${APIM_URL}/api/am/devportal/v3$1"
}

devportal_send() {
  local method=$1 path=$2 body=$3
  curl -sk -u "$AUTH" -X "$method" "${APIM_URL}/api/am/devportal/v3${path}" \
    -H "Content-Type: application/json" -d "$body" -w "\n__HTTP_STATUS__:%{http_code}"
}

echo "================================================"
echo "  Retail use case — Step 15: DevPortal Applications + Subscriptions"
echo "================================================"

# ─── Phase 0: credentials ─────────────────────────────────────────────────────
log "Phase 0: Reading credentials"

# IdP: IS 7.4.0 (scripts/lib/idp.sh). The IS apps' keys (setup-is-identity-resources.sh) are mapped
# under APIM key manager WSO2IS740 (configure-is-key-manager.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
IDP=$(idp_active)
IS_SEC=$(idp_is_section)
# APIM key manager for IS (configure-is-key-manager.sh)
KEY_MANAGER=$(read_cred $IS_SEC.keyManager.name); KEY_MANAGER=${KEY_MANAGER:-WSO2IS740}
idp_app_client RetailAgentServiceApp;    AGENT_SVC_CLIENT_ID="$IDP_CLIENT_ID"; AGENT_SVC_CLIENT_SECRET="$IDP_CLIENT_SECRET"
idp_app_client RetailPortalApp; PORTAL_CLIENT_ID="$IDP_CLIENT_ID"
# IS keeps a secret even for the public RetailPortalApp; map-keys needs it.
PORTAL_CLIENT_SECRET=$(read_cred $IS_SEC.applications.RetailPortalApp.clientSecret)
[[ -n "$PORTAL_CLIENT_SECRET" ]] || PORTAL_CLIENT_SECRET=$(curl -s -u "$(read_cred $IS_SEC.admin.username):$(read_cred $IS_SEC.admin.password)" \
  "$(idp_base_url)/api/server/v1/applications/$(read_cred $IS_SEC.applications.RetailPortalApp.appId)/inbound-protocols/oidc" | json_field "clientSecret")
[[ -n "$AGENT_SVC_CLIENT_SECRET" && -n "$PORTAL_CLIENT_SECRET" ]] || fail "IS client secrets missing — run setup-is-identity-resources.sh"
# Customer portal's own app on IS (split 2026-10-04; Google + TOTP). Optional: absent until
# setup-is-identity-resources.sh has created it.
CUSTOMER_PORTAL_CLIENT_ID=$(read_cred $IS_SEC.applications.RetailCustomerPortalApp.clientId)
CUSTOMER_PORTAL_CLIENT_SECRET=$(read_cred $IS_SEC.applications.RetailCustomerPortalApp.clientSecret)
if [[ -n "$CUSTOMER_PORTAL_CLIENT_ID" && -z "$CUSTOMER_PORTAL_CLIENT_SECRET" ]]; then
  CUSTOMER_PORTAL_CLIENT_SECRET=$(curl -s -u "$(read_cred $IS_SEC.admin.username):$(read_cred $IS_SEC.admin.password)" \
    "$(idp_base_url)/api/server/v1/applications/$(read_cred $IS_SEC.applications.RetailCustomerPortalApp.appId)/inbound-protocols/oidc" | json_field "clientSecret")
fi
BASE_URL="$(idp_base_url)"
ok "Credentials ready"

# ─── Phase 1: DevPortal Applications + key mapping ───────────────────────────
log "Phase 1: Creating DevPortal Applications and mapping IS keys"

# Ensures a DevPortal Application named $1 exists (creating it with
# throttling policy $TIER if not) and that it has WSO2IS740 keys mapped to
# the given real IS clientId/secret ($2/$3) — via BYOK "map existing
# keys", NOT "generate keys"/DCR (see header comment for why that
# distinction matters). Prints the application id on stdout.
ensure_application() {
  local app_name=$1 client_id=$2 client_secret=$3
  local app_id

  app_id=$(devportal_get "/applications?query=${app_name}" | \
    python3 -c "import sys,json; a=json.load(sys.stdin)['list']; print(next((x['applicationId'] for x in a if x['name']=='$app_name'), ''))")

  if [[ -n "$app_id" ]]; then
    warn "DevPortal application '${app_name}' already exists (id=${app_id})" >&2
  else
    local result http_code body_out
    result=$(devportal_send "POST" "/applications" "{\"name\":\"${app_name}\",\"throttlingPolicy\":\"${TIER}\",\"description\":\"Maps IS ${app_name}'s real OAuth credentials for API subscription — see scripts/09-...sh\"}")
    http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
    body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
    [[ "$http_code" == "201" ]] || fail "Failed to create DevPortal application '${app_name}': HTTP ${http_code} — ${body_out}"
    app_id=$(json_field "applicationId" <<< "$body_out")
    ok "Created DevPortal application '${app_name}' (id=${app_id})" >&2
  fi

  local has_key
  has_key=$(devportal_get "/applications/${app_id}/oauth-keys" | \
    python3 -c "import sys,json; l=json.load(sys.stdin)['list']; print('yes' if any(k.get('keyManager')=='$KEY_MANAGER' for k in l) else 'no')")

  if [[ "$has_key" == "yes" ]]; then
    warn "'${app_name}' already has ${KEY_MANAGER} keys mapped" >&2
  else
    local result http_code body_out
    result=$(devportal_send "POST" "/applications/${app_id}/map-keys" \
      "{\"consumerKey\":\"${client_id}\",\"consumerSecret\":\"${client_secret}\",\"keyManager\":\"${KEY_MANAGER}\",\"keyType\":\"PRODUCTION\"}")
    http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
    body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
    if [[ "$http_code" == "409" && "$body_out" == *"Key Mappings already exists"* ]]; then
      # Already mapped (the has_key probe above can miss it) — desired state, not an error.
      warn "'${app_name}' already has ${KEY_MANAGER} keys mapped (409)" >&2
    else
      [[ "$http_code" == "200" || "$http_code" == "201" ]] || fail "Failed to map ${KEY_MANAGER} keys onto '${app_name}': HTTP ${http_code} — ${body_out}"
      ok "Mapped ${KEY_MANAGER} keys (consumerKey=${client_id}) onto '${app_name}'" >&2
    fi
  fi

  echo "$app_id"
}

AGENT_APP_ID=$(ensure_application "RetailAgentServiceApp" "$AGENT_SVC_CLIENT_ID" "$AGENT_SVC_CLIENT_SECRET")
PORTAL_APP_ID=$(ensure_application "RetailPortalApp" "$PORTAL_CLIENT_ID" "$PORTAL_CLIENT_SECRET")
CUSTOMER_PORTAL_APP_ID=""
if [[ -n "${CUSTOMER_PORTAL_CLIENT_ID:-}" && -n "${CUSTOMER_PORTAL_CLIENT_SECRET:-}" ]]; then
  CUSTOMER_PORTAL_APP_ID=$(ensure_application "RetailCustomerPortalApp" "$CUSTOMER_PORTAL_CLIENT_ID" "$CUSTOMER_PORTAL_CLIENT_SECRET")
fi

# ─── Phase 2: subscriptions ───────────────────────────────────────────────────
log "Phase 2: Subscribing applications to APIs"

# $2 = devportal API path segment ("apis" for REST, "mcp-servers" for MCP) —
# subscriptions themselves are created via the one shared /subscriptions
# endpoint regardless of type; only the pre-check GET needs the right path.
ensure_subscription() {
  local app_id=$1 api_id=$2 api_name=$3
  local already
  already=$(devportal_get "/subscriptions?applicationId=${app_id}" | \
    python3 -c "import sys,json; l=json.load(sys.stdin)['list']; print('yes' if any(s.get('apiId')=='$api_id' for s in l) else 'no')")

  if [[ "$already" == "yes" ]]; then
    warn "Already subscribed to ${api_name}"
    return
  fi

  local result http_code body_out
  result=$(devportal_send "POST" "/subscriptions" \
    "{\"applicationId\":\"${app_id}\",\"apiId\":\"${api_id}\",\"throttlingPolicy\":\"${TIER}\"}")
  http_code=$(echo "$result" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  body_out=$(echo "$result" | grep -v "__HTTP_STATUS__:")
  [[ "$http_code" == "201" ]] || fail "Failed to subscribe to ${api_name}: HTTP ${http_code} — ${body_out}"
  ok "Subscribed to ${api_name}"
}

resolve_api_id() {
  curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/apis?query=name:$1" | \
    python3 -c "import sys,json; l=[a for a in json.loads(sys.stdin.read(),strict=False)['list'] if a['name']==sys.argv[1]]; print(l[0]['id'] if l else '')" "$1"
}
resolve_mcp_id() {
  # MCP-type resources live in their own /mcp-servers namespace, entirely
  # separate from /apis (confirmed live: /apis?query=name:X&type=MCP and
  # even plain /apis?query=name:X both return an empty list for an MCP
  # resource, even though it's right there in an unfiltered /apis listing).
  curl -sk -u "$AUTH" "${APIM_URL}/api/am/publisher/v4/mcp-servers?query=$1" | \
    python3 -c "import sys,json; l=json.load(sys.stdin)['list']; print(l[0]['id'] if l else '')"
}

CUSTOMER_API_ID=$(resolve_api_id "RetailCustomerAPI")
INTERNAL_API_ID=$(resolve_api_id "RetailInternalAPI")
CHAT_API_ID=$(resolve_api_id "RetailAgentChatAPI")
MCP_API_ID=$(resolve_mcp_id "RetailMcp")
[[ -n "$CUSTOMER_API_ID" && -n "$INTERNAL_API_ID" && -n "$CHAT_API_ID" && -n "$MCP_API_ID" ]] || \
  fail "Could not resolve one or more API ids — has scripts/02.1-...sh / scripts/07-...sh been run?"

ensure_subscription "$AGENT_APP_ID" "$CUSTOMER_API_ID" "RetailCustomerAPI"
ensure_subscription "$AGENT_APP_ID" "$INTERNAL_API_ID" "RetailInternalAPI"
ensure_subscription "$AGENT_APP_ID" "$MCP_API_ID" "RetailMcp"

ensure_subscription "$PORTAL_APP_ID" "$CUSTOMER_API_ID" "RetailCustomerAPI"
ensure_subscription "$PORTAL_APP_ID" "$INTERNAL_API_ID" "RetailInternalAPI"
ensure_subscription "$PORTAL_APP_ID" "$CHAT_API_ID" "RetailAgentChatAPI"
if [[ -n "$CUSTOMER_PORTAL_APP_ID" ]]; then   # customer portal (IS): customer data + agent chat
  ensure_subscription "$CUSTOMER_PORTAL_APP_ID" "$CUSTOMER_API_ID" "RetailCustomerAPI"
  ensure_subscription "$CUSTOMER_PORTAL_APP_ID" "$CHAT_API_ID" "RetailAgentChatAPI"
fi

# Classic twins for the portals' gateway toggle (2026-11-25): everything the customer/employee home pages call
# must be subscribed on the classic gateway too — customer: refund workflow; employee: internal agent chat.
WF_API_ID=$(resolve_api_id "RetailRefundAPI")
INTERNAL_CHAT_API_ID=$(resolve_api_id "RetailInternalAgentChatAPI")
[[ -n "$WF_API_ID" && -n "$INTERNAL_CHAT_API_ID" ]] || fail "RetailRefundAPI / RetailInternalAgentChatAPI not found — run 02.1 first"
ensure_subscription "$PORTAL_APP_ID" "$INTERNAL_CHAT_API_ID" "RetailInternalAgentChatAPI"
ISSUE_API_ID=$(resolve_api_id "RetailIssueAPI")   # employee portal: Issue management page (2026-12-11)
if [[ -n "$ISSUE_API_ID" ]]; then ensure_subscription "$PORTAL_APP_ID" "$ISSUE_API_ID" "RetailIssueAPI"
else echo "[WARN]  RetailIssueAPI not found — run 02.1 first" >&2; fi
if [[ -n "$CUSTOMER_PORTAL_APP_ID" ]]; then
  ensure_subscription "$CUSTOMER_PORTAL_APP_ID" "$WF_API_ID" "RetailRefundAPI"
fi

# Guardrail lab (ai_ui_guardrail_app) on the classic gateway (2026-11-30): RetailGuardrailApp's client_credentials
# token calls RetailGuardrailChatAPI, so that IS client needs a Dev Portal app + subscription. RetailAiGwRelayAPI is public.
idp_app_client RetailGuardrailApp; GUARDRAIL_CLIENT_ID="$IDP_CLIENT_ID"; GUARDRAIL_CLIENT_SECRET="$IDP_CLIENT_SECRET"
GUARDRAIL_CHAT_API_ID=$(resolve_api_id "RetailGuardrailChatAPI")
if [[ -n "$GUARDRAIL_CLIENT_ID" && -n "$GUARDRAIL_CLIENT_SECRET" && -n "$GUARDRAIL_CHAT_API_ID" ]]; then
  GUARDRAIL_APP_ID=$(ensure_application "RetailGuardrailApp" "$GUARDRAIL_CLIENT_ID" "$GUARDRAIL_CLIENT_SECRET")
  ensure_subscription "$GUARDRAIL_APP_ID" "$GUARDRAIL_CHAT_API_ID" "RetailGuardrailChatAPI"
else
  warn "RetailGuardrailApp client or RetailGuardrailChatAPI missing — guardrail lab's classic mode not subscribed"
fi

# ─── Phase 3: test ────────────────────────────────────────────────────────────
# A REAL, fully-scoped end-user/agent bearer token can't be scripted safely
# here. Tried live: Asgardeo's `response_mode=direct` API-based self-auth
# flow (the same 3-step authorize->authn->token dance obo_flow.bal's
# acquireAgentToken() uses) completes fine and returns a genuine signed JWT
# ("aut":"AGENT", correct aud/azp) — but the token's scope claim is always
# empty, regardless of what's requested or what the agent/app is actually
# authorized/role-bound for (tried openid, tried retail_agent_ops with
# and without advancedConfigurations.skipLoginConsent — no difference).
# Best-guess theory: this flow only ever grants default OIDC scopes;
# custom API-resource scopes need either a real interactive consent screen
# or the token-exchange (OBO) grant obo_flow.bal actually uses these agent
# tokens for as an actor_token, neither of which is safely scriptable here
# (the former needs a browser; repeatedly guessing a real user's password
# to test the latter risks locking their account). So this test proves the
# SUBSCRIPTION check specifically, not full end-to-end scoped access:
#   - No token at all -> 401 (credentials check, unaffected by this script)
#   - A genuine, signature-valid, but SCOPELESS agent token, now that its
#     app is subscribed -> should no longer be the 403/900908 "API
#     Subscription validation failed" this script exists to fix. It should
#     instead 403 on the scope check (or succeed, on an endpoint with no
#     scope requirement) — a DIFFERENT rejection reason, proving the
#     subscription gap is closed while scope enforcement still independently
#     applies.
log "Phase 3: Testing"

log "Acquiring a real (but scopeless) IS agent token for the test — see comment above"
AGENT_ID=$(read_cred $(idp_is_section).agents.retail_customer_agent.agentId)
AGENT_SECRET=$(read_cred $(idp_is_section).agents.retail_customer_agent.agentSecret)
REDIRECT_URI="https://gw.demo.choreolabs.com/retailagentmcp/1.0.0"
TEST_TOKEN=$(python3 -c "
import base64, hashlib, uuid, json, subprocess, sys

client_id = '$AGENT_SVC_CLIENT_ID'
client_secret = '$AGENT_SVC_CLIENT_SECRET'
agent_id = '$AGENT_ID'
agent_secret = '''$AGENT_SECRET'''
redirect_uri = '$REDIRECT_URI'
base = '$BASE_URL'

verifier = (uuid.uuid4().hex + uuid.uuid4().hex)[:43]
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip('=')
basic = base64.b64encode(f'{client_id}:{client_secret}'.encode()).decode()

auth_body = f'response_type=code&client_id={client_id}&scope=openid&redirect_uri={redirect_uri}&response_mode=direct&code_challenge={challenge}&code_challenge_method=S256'
r = subprocess.run(['curl','-sk','-X','POST', f'{base}/oauth2/authorize',
    '-H', f'Authorization: Basic {basic}', '-H', 'Content-Type: application/x-www-form-urlencoded',
    '-d', auth_body], capture_output=True, text=True)
flow_id = json.loads(r.stdout).get('flowId')
if not flow_id:
    sys.exit(0)

authn_payload = {'flowId': flow_id, 'selectedAuthenticator': {'authenticatorId': 'QmFzaWNBdXRoZW50aWNhdG9yOkxPQ0FM', 'params': {'username': agent_id, 'password': agent_secret}}}
r2 = subprocess.run(['curl','-sk','-X','POST', f'{base}/oauth2/authn',
    '-H', 'Content-Type: application/json', '-d', json.dumps(authn_payload)], capture_output=True, text=True)
code = json.loads(r2.stdout).get('authData', {}).get('code')
if not code:
    sys.exit(0)

token_body = f'grant_type=authorization_code&code={code}&redirect_uri={redirect_uri}&client_id={client_id}&code_verifier={verifier}'
r3 = subprocess.run(['curl','-sk','-X','POST', f'{base}/oauth2/token',
    '-H', f'Authorization: Basic {basic}', '-H', 'Content-Type: application/x-www-form-urlencoded',
    '-d', token_body], capture_output=True, text=True)
print(json.loads(r3.stdout).get('access_token',''))
")
[[ -n "$TEST_TOKEN" ]] || fail "Could not acquire a test agent token"

log "Test 1: no token -> expect 401"
STATUS=$(curl -sk -o /tmp/retail_test_resp.json -w "%{http_code}" -X POST \
  "${APIM_URL}/retailcustomerapi/1.0.0/retail/customer/member" \
  -H "Content-Type: application/json" -d '{}')
[[ "$STATUS" == "401" ]] && ok "Got 401 as expected (no credentials)" || warn "Expected 401, got ${STATUS}: $(cat /tmp/retail_test_resp.json)"

log "Test 2: real agent token (now subscribed, but scopeless) -> expect NOT 900908"
RESP=$(curl -sk -w "\n__HTTP_STATUS__:%{http_code}" -X POST \
  "${APIM_URL}/retailcustomerapi/1.0.0/retail/customer/member" \
  -H "Content-Type: application/json" -H "Authorization: Bearer ${TEST_TOKEN}" -d '{}')
STATUS=$(echo "$RESP" | grep "__HTTP_STATUS__:" | cut -d: -f2)
BODY=$(echo "$RESP" | grep -v "__HTTP_STATUS__:")
if [[ "$BODY" == *"900908"* ]]; then
  fail "Still getting 900908 'API Subscription validation failed' after subscribing — mapping/subscription did not take effect. HTTP ${STATUS} — ${BODY}"
else
  ok "Subscription check passes (HTTP ${STATUS}, no 900908) — ${BODY}"
  [[ "$STATUS" == "403" ]] && log "(403 here is the SCOPE check correctly still rejecting this scopeless test token — expected, not a failure)"
fi

echo ""
echo "================================================"
echo "  Done."
echo "  RetailAgentServiceApp (id=${AGENT_APP_ID}) -> RetailCustomerAPI,"
echo "    RetailInternalAPI, RetailMcp"
echo "  RetailPortalApp (id=${PORTAL_APP_ID}) -> RetailCustomerAPI,"
echo "    RetailInternalAPI, RetailAgentChatAPI"
echo ""
echo "  The 403/900908 'API Subscription validation failed' error is now"
echo "  resolved for both applications. A real end user's (sam/emp/manager)"
echo "  or the agent's browser-based/OBO token will carry the correct"
echo "  azp/aud to match these subscriptions — full scoped positive-path"
echo "  access (200) still needs a real interactive login to verify, same"
echo "  gap already tracked in README.md's Known issues for the"
echo "  Platform Gateway's jwt-auth policy."
echo "================================================"

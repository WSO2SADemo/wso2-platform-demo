#!/bin/bash
set -e

# ========================================
# STEP 13: Deploy AI Gateway (runtime)
#
# Run AFTER 12-deploy-ai-workspace.sh — this connects a gateway to that
# control plane. Shares the same underlying `gateway` Helm chart that
# scripts/deployment/05.1 uses for APIM's Platform Gateway, but THIS gateway
# connects to the AI Workspace control plane, not aio.demo.choreolabs.com. Don't mix the
# two up — different control plane, different registration token, different
# encryption key.
#
# Docs: https://wso2.com/api-platform/docs/ai-workspace/1.0.0/ai-gateways/setting-up/
# Chart (OCI, pulled live, no local vendoring):
#   oci://ghcr.io/wso2/api-platform/helm-charts/gateway
#
# GATEWAY REGISTRATION IS FULLY AUTOMATED HERE — NOT a manual UI step
# anymore. This used to require logging into the AI Workspace UI, clicking
# "+ Add AI Gateway", and pasting the endpoint URL + copying the
# one-time-shown registration token by hand. That manual step is exactly
# what caused a real bug: the "+ Add AI Gateway" form's URL field is
# PRE-FILLED with the chart's default example, `https://localhost:8443` (see
# docs-api-platform's ai-gateways/setting-up.md screenshot) — nothing warns
# that this repo's gatewayRuntime.service.ports remaps to 18443 (see "Known
# issues" below), so a human clicking through that form has every reason to
# accept the pre-filled :8443 and end up with a gateway registration that
# silently never matches the pod's real listener port. Once wrong, it never
# self-corrects — the gateway controller doesn't re-report its endpoint on
# reconnect (confirmed live: this exact drift sat unnoticed for 2+ days
# while the pod was healthy and serving real traffic on :18443 the whole
# time). Hit this for real via an MCP proxy (insurance-mcp-server-test)
# whose auto-generated connection URL inherited the stale :8443.
#
# Instead, this script calls the Platform API directly (same
# client_credentials grant on IS's AIWorkspace app, as the insurance AI GW
# scripts do)
# to create/self-heal the gateway record with the correct endpoint baked in
# — no human ever needs to open the UI or transcribe an endpoint for this
# step. See "Known issues" for the two real Platform API schema mismatches
# found verifying this (the vendored
# k8_deployments/api-platform-helm-gateway-1.1.2/ OpenAPI spec doesn't match
# what's actually accepted).
#
# The registration TOKEN, by contrast, is entered manually — same UX as
# 05.1-deploy-platform-gateways.sh's platform gateway token: prompted every
# run, defaulting to credentials.json's "aiGateway.registrationToken" (Enter
# to reuse). Generate/rotate it via the Platform API
# (POST /gateways/{id}/tokens, ap:gateway:manage scope) or the AI Workspace
# UI, then paste it in here and save it to credentials.json for next time.
#
# Prerequisites:
#   - 12-deploy-ai-workspace.sh already run and its Ingress reachable
#   - IS 7.4.0's AIWorkspace app (client_credentials, ap:* scopes) in
#     credentials.json IdentityServer740.applications.AIWorkspace — written by
#     setup-is-identity-resources.sh
#
# Re-running this script upgrades an existing gateway release in place
# (idempotent), except for the encryption key, which is generated once and
# never rotated on re-run. The registration token is re-entered (or reused
# via the credentials.json default) on every run.
# ========================================

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

[[ -f "$CREDENTIALS_FILE" ]] || { echo "ERROR: $CREDENTIALS_FILE not found."; exit 1; }

read_cred() {
  python3 -c "
import json
with open('$CREDENTIALS_FILE') as f:
    d = json.load(f)
node = d
for key in '$1'.split('.'):
    node = node.get(key, {}) if isinstance(node, dict) else {}
print(node if isinstance(node, str) else '')
"
}

AIW_HOST=aiworkspace.demo.choreolabs.com

# The AI Workspace Platform API trusts only IS 7.4.0 (12-deploy-ai-workspace.sh), so the Platform API
# token comes from IS's AIWorkspace app (client_credentials set by setup-is-identity-resources.sh).
source "$ROOT_DIR/scripts/lib/idp.sh"
idp_app_client aiworkspace
AIW_CLIENT_ID="$IDP_CLIENT_ID"; AIW_CLIENT_SECRET="$IDP_CLIENT_SECRET"
[[ -n "$AIW_CLIENT_SECRET" ]] || { echo "ERROR: IdentityServer740.applications.AIWorkspace.clientSecret missing — run setup-is-identity-resources.sh."; exit 1; }

# Own dedicated Moesif key for this gateway — see credentials.json's
# "AIMoesif" block (separate from "APIPlatformMoesif", which
# 05.1-deploy-platform-gateways.sh uses for the APIM platform gateway).
DEFAULT_MOESIF_KEY=$(read_cred AIMoesif.key)

# Registration token default — see credentials.json's "aiGateway" block
# (separate from "platformGateway", which 05.1-deploy-platform-gateways.sh
# uses for the APIM platform gateway).
DEFAULT_GW_TOKEN=$(read_cred aiGateway.registrationToken)

GW_CHART_REF="oci://ghcr.io/wso2/api-platform/helm-charts/gateway"
GW_CHART_VERSION="1.2.2"
GW_RELEASE="ai-gw"
GW_NAMESPACE="ai-gw"
# ai-gw-min.yaml carries __IS740_HOST__ placeholders; render them from credentials.json.
source "$ROOT_DIR/scripts/lib/render-values.sh"
GW_VALUES_FILE=$(render_values "$SCRIPT_DIR/ai-gw-min.yaml" "$CREDENTIALS_FILE")

CERT_MANAGER_VERSION="v1.19.1"

# Must match gateway.gatewayRuntime.service.ports.https in ai-gw-min.yaml —
# see that file for why this differs from the chart default 8443.
GW_HTTPS_PORT="18443"

# Fixed gateway ID/endpoint — same values already live in this cluster
# (registered by hand before this automation existed; keeping the same ID
# means this script self-heals the existing gateway rather than creating a
# duplicate). Change GW_ID here if you want a second, independent gateway —
# same caveat as before: this script always manages exactly ONE gateway
# release (ai-gw); a second one needs its own copy under a new name.
GW_ID="onprem-ai-gw"
GW_DISPLAY_NAME="onprem ai gw"
GW_ENDPOINT="${GW_RELEASE}-gateway-runtime.${GW_NAMESPACE}.svc.cluster.local:${GW_HTTPS_PORT}"

BASE_URL="$(idp_base_url)"
TOKEN_URL="${BASE_URL}/oauth2/token"
PF_LOCAL_PORT="9243"
PLATFORM_API_NAMESPACE="ai-workspace"
PLATFORM_API_SVC="ai-workspace-platform-api"
PLATFORM_API_URL="https://localhost:${PF_LOCAL_PORT}/api/v0.9"

echo "================================================"
echo "13. Deploy AI Gateway (runtime)"
echo "================================================"

json_field() { python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"; }

api_get() {
  local url=$1 auth=$2
  local resp http_code body_out
  resp=$(curl -sk -H "Authorization: Bearer ${auth}" "${url}" -w "\n__HTTP_STATUS__:%{http_code}")
  http_code=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  body_out=$(echo "$resp" | grep -v "__HTTP_STATUS__:")
  echo "${http_code}|${body_out}"
}

api_send() {
  local method=$1 url=$2 auth=$3 body=$4
  local resp http_code body_out
  resp=$(curl -sk -X "${method}" -H "Authorization: Bearer ${auth}" -H "Content-Type: application/json" \
    -d "${body}" "${url}" -w "\n__HTTP_STATUS__:%{http_code}")
  http_code=$(echo "$resp" | grep "__HTTP_STATUS__:" | cut -d: -f2)
  body_out=$(echo "$resp" | grep -v "__HTTP_STATUS__:")
  echo "${http_code}|${body_out}"
}

# ─── Phase 1: Platform API access token ──────────────────────────────────────
echo ""
echo "--- Phase 1: Requesting a Platform API access token (client_credentials) ---"

AP_SCOPES="ap:gateway:manage"
TOKEN_RESP=$(curl -sk -X POST "${TOKEN_URL}" \
  -u "${AIW_CLIENT_ID}:${AIW_CLIENT_SECRET}" \
  -d "grant_type=client_credentials" \
  --data-urlencode "scope=${AP_SCOPES}")
PA_TOKEN=$(json_field "access_token" <<< "$TOKEN_RESP")
[[ -n "$PA_TOKEN" && "$PA_TOKEN" != "None" ]] || { echo "ERROR: Could not obtain a Platform API token. Response: ${TOKEN_RESP}"; exit 1; }
GRANTED_SCOPE=$(json_field "scope" <<< "$TOKEN_RESP")
[[ "$GRANTED_SCOPE" == *"ap:gateway:manage"* ]] || { echo "ERROR: Token issued but missing ap:gateway:manage — is IS's AIWorkspace app authorized/role-assigned for it? Granted scope: '${GRANTED_SCOPE}'"; exit 1; }
echo "Obtained Platform API token (scope: ${GRANTED_SCOPE})"

# ─── Phase 2: port-forward to Platform API (no external Ingress) ────────────
echo ""
echo "--- Phase 2: Opening port-forward to ${PLATFORM_API_SVC}:${PF_LOCAL_PORT} ---"

if curl -sk -o /dev/null -w "" --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null; then
  echo "Platform API already reachable on localhost:${PF_LOCAL_PORT} (reusing existing port-forward)"
  OWN_PORT_FORWARD=false
else
  kubectl port-forward "svc/${PLATFORM_API_SVC}" "${PF_LOCAL_PORT}:${PF_LOCAL_PORT}" -n "$PLATFORM_API_NAMESPACE" >/dev/null 2>&1 &
  PF_PID=$!
  OWN_PORT_FORWARD=true
  cleanup() { [[ "${OWN_PORT_FORWARD:-false}" == "true" ]] && kill "$PF_PID" 2>/dev/null || true; }
  trap cleanup EXIT
  for i in $(seq 1 15); do
    curl -sk -o /dev/null --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null && break
    sleep 1
  done
  curl -sk -o /dev/null --max-time 2 "https://localhost:${PF_LOCAL_PORT}/api/v0.9/gateways" 2>/dev/null || { echo "ERROR: Platform API port-forward did not become ready"; exit 1; }
  echo "Port-forward ready (pid=${PF_PID})"
fi

# ─── Phase 3: create/self-heal the gateway registration ──────────────────────
# Payload shape verified live against the real Platform API before writing
# this (created + deleted a throwaway test gateway) — the vendored
# k8_deployments/api-platform-helm-gateway-1.1.2/ OpenAPI spec's
# CreateGatewayRequest schema requires "name"+"vhost"; the real API instead
# wants "id" and "endpoints" (no vhost at all). Confirmed live.
echo ""
echo "--- Phase 3: Registering gateway '${GW_ID}' (endpoint: ${GW_ENDPOINT}) ---"

result=$(api_get "${PLATFORM_API_URL}/gateways/${GW_ID}" "$PA_TOKEN")
http_code=$(cut -d'|' -f1 <<< "$result")
body_out=$(cut -d'|' -f2- <<< "$result")

if [[ "$http_code" == "200" ]]; then
  CURRENT_ENDPOINT=$(python3 -c "import sys,json; d=json.loads(sys.argv[1]); ep=d.get('endpoints',[]); print(ep[0] if ep else '')" "$body_out")
  if [[ "$CURRENT_ENDPOINT" == "$GW_ENDPOINT" ]]; then
    echo "Gateway '${GW_ID}' already registered with the correct endpoint."
  else
    echo "Gateway '${GW_ID}' registered with a stale endpoint (${CURRENT_ENDPOINT}) — self-healing to ${GW_ENDPOINT}."
    echo "(This is exactly the class of drift that motivated automating this step —"
    echo " see this script's header comment.)"
    result=$(api_send "PUT" "${PLATFORM_API_URL}/gateways/${GW_ID}" "$PA_TOKEN" \
      "{\"displayName\":\"${GW_DISPLAY_NAME}\",\"endpoints\":[\"${GW_ENDPOINT}\"]}")
    http_code=$(cut -d'|' -f1 <<< "$result")
    [[ "$http_code" == "200" ]] || { echo "ERROR: Failed to update gateway endpoint: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"; exit 1; }
    echo "Gateway endpoint corrected."
  fi
  GW_JUST_CREATED=false
elif [[ "$http_code" == "404" ]]; then
  echo "Gateway '${GW_ID}' not found — creating it."
  result=$(api_send "POST" "${PLATFORM_API_URL}/gateways" "$PA_TOKEN" \
    "{\"id\":\"${GW_ID}\",\"displayName\":\"${GW_DISPLAY_NAME}\",\"description\":\"AI Gateway for ${AIW_HOST}, deployed by 13-deploy-ai-gateway.sh\",\"endpoints\":[\"${GW_ENDPOINT}\"],\"functionalityType\":\"ai\"}")
  http_code=$(cut -d'|' -f1 <<< "$result")
  [[ "$http_code" == "201" ]] || { echo "ERROR: Failed to create gateway: HTTP ${http_code} — $(cut -d'|' -f2- <<< "$result")"; exit 1; }
  echo "Gateway '${GW_ID}' created."
  GW_JUST_CREATED=true
else
  echo "ERROR: Unexpected response checking gateway '${GW_ID}': HTTP ${http_code} — ${body_out}"
  exit 1
fi

# ─── Phase 4: registration token (manual — same UX as the platform gateway) ──
# Generate/rotate via the Platform API (POST /gateways/${GW_ID}/tokens,
# ap:gateway:manage scope) or the AI Workspace UI, then paste it below. Save
# it to credentials.json's "aiGateway.registrationToken" so subsequent runs
# can just hit Enter to reuse it.
echo ""
echo "--- Phase 4: Registration token ---"

kubectl create namespace "$GW_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null

echo "A gateway registration token is required for gateway '${GW_ID}'."
[[ "$DEFAULT_GW_TOKEN" == your-* ]] && DEFAULT_GW_TOKEN=""   # credentials.json_example placeholder
if [ -n "$DEFAULT_GW_TOKEN" ]; then
  read -r -s -p "Enter gateway registration token [from credentials.json, Enter to reuse]: " GW_TOKEN
  echo ""
  GW_TOKEN="${GW_TOKEN:-$DEFAULT_GW_TOKEN}"
else
  read -r -s -p "Enter gateway registration token [Enter to mint one via the Platform API]: " GW_TOKEN
  echo ""
fi
if [[ -z "$GW_TOKEN" ]]; then
  # No token given and none saved: mint one with the Platform API token from Phase 1
  # (POST /gateways/{id}/tokens, ap:gateway:manage) and save it for the next run.
  result=$(api_send "POST" "${PLATFORM_API_URL}/gateways/${GW_ID}/tokens" "$PA_TOKEN" '{}')
  http_code=$(cut -d'|' -f1 <<< "$result"); body_out=$(cut -d'|' -f2- <<< "$result")
  GW_TOKEN=$(jq -r '.token // .registrationToken // empty' <<< "$body_out" 2>/dev/null)
  [[ "$http_code" =~ ^20[01]$ && -n "$GW_TOKEN" ]] || { echo "ERROR: could not mint a registration token: HTTP ${http_code} — $(jq -c 'del(.token,.registrationToken)' <<< "$body_out" 2>/dev/null || echo "$body_out")"; exit 1; }
  T=$(mktemp); jq --arg t "$GW_TOKEN" '.aiGateway.registrationToken=$t' "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
  echo "Minted a registration token via the Platform API and saved it to credentials.json aiGateway.registrationToken."
fi

echo ""
echo "Moesif application key for gateway analytics (leave blank to skip)."
if [ -n "$DEFAULT_MOESIF_KEY" ]; then
  read -r -s -p "Enter Moesif key [from credentials.json, Enter to reuse]: " MOESIF_KEY
  echo ""
  MOESIF_KEY="${MOESIF_KEY:-$DEFAULT_MOESIF_KEY}"
else
  read -r -s -p "Enter Moesif key [Enter to skip]: " MOESIF_KEY
  echo ""
fi

TOKEN_PREVIEW="${GW_TOKEN:0:8}...${GW_TOKEN: -4}"
echo ""
echo "================================================"
echo "Configuration:"
echo "  CHART                      = $GW_CHART_REF:$GW_CHART_VERSION"
echo "  NAMESPACE                  = $GW_NAMESPACE"
echo "  GATEWAY ID                 = $GW_ID ($([ "$GW_JUST_CREATED" = true ] && echo "just created" || echo "already existed"))"
echo "  GATEWAY ENDPOINT           = $GW_ENDPOINT"
echo "  GATEWAY_REGISTRATION_TOKEN = $TOKEN_PREVIEW"
if [ -n "$MOESIF_KEY" ]; then
  MOESIF_PREVIEW="${MOESIF_KEY:0:8}...${MOESIF_KEY: -4}"
  echo "  MOESIF_KEY                 = $MOESIF_PREVIEW"
else
  echo "  MOESIF_KEY                 = (skipped)"
fi
echo "================================================"
echo ""
read -r -p "Proceed with deployment? [y/N]: " CONFIRMED
case "$CONFIRMED" in
  [yY][eE][sS]|[yY]) ;;
  *)
    echo "Aborted."
    exit 1
    ;;
esac

# ── cert-manager: ensure controller is running (same check as 05.1 / 12) ─────
echo ""
echo "Checking cert-manager..."
if kubectl get deployment cert-manager -n cert-manager &>/dev/null; then
  echo "cert-manager already installed, skipping."
else
  echo "Installing cert-manager $CERT_MANAGER_VERSION via Helm OCI chart..."
  helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
    --version "$CERT_MANAGER_VERSION" \
    --namespace cert-manager \
    --create-namespace \
    --set crds.enabled=true \
    --wait --timeout=180s
fi
echo "Waiting for cert-manager webhook to be ready..."
kubectl wait --for=condition=Available deployment/cert-manager-webhook -n cert-manager --timeout=120s

# ── Deploy AI Gateway runtime, connected to AI Workspace ──────────────────────
echo ""
echo "Creating namespace $GW_NAMESPACE..."
kubectl create namespace "$GW_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic ai-gw-secrets \
  --from-literal=token="${GW_TOKEN}" \
  -n "$GW_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

# Own dedicated secret (separate from APIM's Moesif key) — referenced via
# extraEnv/secretKeyRef in ai-gw-min.yaml, not embedded as a literal value in
# the pod spec. Re-created on every run so entering a new key here actually
# takes effect (unlike the token/encryption key, this isn't a "generate once,
# never touch again" credential — it's just a third-party API key).
kubectl create secret generic ai-gw-moesif-secret \
  --from-literal=MOESIF_KEY="${MOESIF_KEY}" \
  -n "$GW_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

if kubectl get secret ai-gw-encryption-keys -n "$GW_NAMESPACE" &>/dev/null; then
  echo "Encryption key secret ai-gw-encryption-keys already exists, leaving it untouched."
else
  echo "Generating AES-256 at-rest encryption key (ai-gw-encryption-keys)..."
  KEY_FILE="$(mktemp)"
  openssl rand 32 > "$KEY_FILE"
  kubectl create secret generic ai-gw-encryption-keys \
    --from-file=default-aesgcm256-v1.bin="$KEY_FILE" \
    -n "$GW_NAMESPACE"
  rm -f "$KEY_FILE"
fi

# ai-gw-min.yaml mounts ai-gw-embedding-secret (OPENAI_EMBEDDING_KEY) unconditionally, so on a fresh
# cluster the pods sit in CreateContainerConfigError and `helm --wait` times out until 13.1 runs.
# Create it here too (same content 13.1 writes; 13.1 still adds Redis + the embedding config).
if ! kubectl get secret ai-gw-embedding-secret -n "$GW_NAMESPACE" &>/dev/null; then
  EMB_KEY=$(jq -r '.openAI.wso2openAIKey // empty' "$CREDENTIALS_FILE")
  if [[ -n "$EMB_KEY" && "$EMB_KEY" != your-* ]]; then
    kubectl create secret generic ai-gw-embedding-secret \
      --from-literal=OPENAI_EMBEDDING_KEY="$EMB_KEY" -n "$GW_NAMESPACE"
  else
    echo "WARN: openAI.wso2openAIKey not set — pods wait for ai-gw-embedding-secret until 13.1 runs"
  fi
fi

# ai-gw-min.yaml points at locally built custom images (stock 1.2.1 + the 4 LLM routing policies)
# with pullPolicy IfNotPresent — build them first if this Docker doesn't have them yet.
"$SCRIPT_DIR/13a-build-custom-ai-gateway-image.sh"

echo "Deploying AI Gateway (chart $GW_CHART_VERSION)..."
helm upgrade --install "$GW_RELEASE" "$GW_CHART_REF" \
  --version "$GW_CHART_VERSION" \
  -n "$GW_NAMESPACE" \
  -f "$GW_VALUES_FILE" \
  --set "gateway.controller.controlPlane.token.value=${GW_TOKEN}" \
  --wait --timeout=300s

# MOESIF_KEY is sourced via secretKeyRef, so the pod spec is byte-identical
# whether the secret holds an old key, a new key, or nothing — helm has
# nothing to diff and won't roll the deployment on its own. Force it so a
# changed key (or a first-time key added via credentials.json after an
# earlier skipped run) actually reaches the running container. Hit this for
# real: re-ran with a real key in credentials.json, deploy "succeeded", and
# the container was still holding the old empty value until this restart.
echo "Restarting gateway-runtime to pick up the current Moesif key..."
kubectl rollout restart deployment/ai-gw-gateway-runtime -n "$GW_NAMESPACE"
kubectl rollout status deployment/ai-gw-gateway-runtime -n "$GW_NAMESPACE" --timeout=120s

echo ""
echo "================================================"
# In-cluster DNS: point ai.gw.demo.choreolabs.com at this gateway's (possibly new) Service ClusterIP.
source "$(cd "$(dirname "$0")/.." && pwd)/lib/coredns-host.sh"
coredns_map_host ai.gw.demo.choreolabs.com "$GW_NAMESPACE" ai-gw-gateway-runtime
# Browser-facing https://ai.gw.demo.choreolabs.com (443): trusted cert after Phase O + CORS preflight
# handled by nginx — needed by the API Portal's MCP Playground (see the script's header).
"$(dirname "$0")/13.2-expose-ai-gw-browser-ingress.sh"
echo "AI Gateway deployed/upgraded."
echo "  Gateway ID: $GW_ID   Endpoint: $GW_ENDPOINT"
echo "  Pods:     kubectl get pods -n $GW_NAMESPACE"
echo "  Services: kubectl get svc -n $GW_NAMESPACE"
echo ""
echo "In AI Workspace (https://${AIW_HOST}/ai-workspace/), the gateway status"
echo "should show 'Active' within a few seconds of the pod becoming Ready —"
echo "no manual gateway-creation step needed, it's already registered above."
echo ""
echo "Next steps (done in the AI Workspace UI, not automated here):"
echo "  1. LLM > LLM Providers > + Add New Provider (OpenAI / Anthropic / Azure OpenAI / ...)"
echo "  2. Deploy to Gateway > select this gateway"
echo "  3. Configure per-application access via App LLM Proxies if needed"
echo "================================================"

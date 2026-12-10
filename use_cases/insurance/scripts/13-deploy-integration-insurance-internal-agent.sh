#!/bin/bash
set -e
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/render-local-config.py" insurance --quiet   # fresh clone: gitignored Config.toml/config-maps/secrets from *.tmpl + credentials.json

# ========================================
# STEP 19b: Build and (re)deploy insurance_internal_agent
#
# Split out of the combined insurance_agent package on 2026-09-08 — see
# use_cases/insurance/integration/insurance_internal_agent (forked from
# insurance_agent's internal_obo_service.bal/internal_obo_flow.bal, with
# every internal*/Internal* identifier renamed to the plain name now that
# this flow has its own package — agentID, mistralModelprovider,
# AiInsuranceOboMcpToolkit, etc.). The original combined package is
# retired as of 2026-09-09 — renamed to
# use_cases/insurance/integration/insurance_agent-retired (no longer
# deployed).
#
# Ballerina package name is "internal_agent" (NOT
# "insurance_internal_agent") deliberately — same 15-character Kubernetes
# ServicePort-name cap that forced the customer package's name, see
# 12-deploy-integration-insurance-customer-agent.sh's header for the full
# explanation. Generates clean "internal-agent"/"internal-agent-deployment"
# — confirmed live. The containing directory name is independent of the
# Ballerina.toml package name.
#
# Prerequisites:
#   - setup-is-identity-resources.sh already run (agent identity + InsuranceInternalAgentServiceApp)
#     (InsuranceInternalAgentServiceApp + the internal agent identity)
#   - 02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh Phase 4b already run
#     (insurance-llmproxy-internal, AI Gateway cert) — needed either way
#   - If answering "yes" to the OpenAI prompt below: 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh
#     already run, and credentials.json's openAI.wso2openAIKey /
#     openAI.insurnce_app_employee_llm_proxy(_url) populated. connections.bal
#     must have openaiModelprovider uncommented / mistralModelprovider
#     commented out.
#   - If answering "no": credentials.json's mistral.insurnce_app_employee_llm_proxy(_url)
#     populated (as before), plus wso2ModelProvider.aiKey set to a real
#     access token. connections.bal must have the ai:Wso2EmbeddingProvider
#     alternative uncommented / the OpenAI embedding lines commented out.
#   - Ballerina (`bal`) and Docker installed locally
#
# Asks interactively (Step 0) whether a valid OpenAI key is available and
# pushes the matching credentials — see connections.bal's own header
# comments for exactly which code blocks need to be active for each
# answer; this script does not edit connections.bal for you.
#
# Idempotent: re-running rebuilds, re-pushes, and does a rolling restart
# every time.
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USECASE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_DIR="$(cd "$USECASE_DIR/../.." && pwd)"
AGENT_DIR="$USECASE_DIR/integration/insurance_internal_agent"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
KEYSTORE_DIR="$ROOT_DIR/generic_keystores_secrets/integration"
NEW_KEYS_DIR="$AGENT_DIR/new_keys"
NAMESPACE="ballerina"
DEPLOY_NAME="internal-agent-deployment"

GW_HOST="ai-gw-gateway-runtime.ai-gw.svc.cluster.local"
GW_PORT="18443"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"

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

# ─── Step 0: which model/embedding provider is this deploy for? ─────────────
# A single yes/no decides BOTH providers together — connections.bal only
# has commented-out alternatives for each (see its header comments), it
# does not runtime-branch, so this script can't make the code match your
# answer automatically. It only pushes the matching credentials and tells
# you which blocks to have active before building.
#   yes -> openaiEmbeddingprovider (already the default) + openaiModelprovider
#          (commented out by default — must be uncommented, with
#          mistralModelprovider commented out, before this build)
#   no  -> mistral:ModelProvider (already the default, no code change) +
#          ai:Wso2EmbeddingProvider (commented out by default — must be
#          uncommented, with the OpenAI embedding lines commented out,
#          before this build), and wso2ModelProvider.aiKey in
#          credentials.json must hold a real, non-placeholder access token
read -r -p "Do you have a valid OpenAI API key configured in credentials.json's openAI.wso2openAIKey? [y/N]: " OPENAI_AVAILABLE
if [[ "$OPENAI_AVAILABLE" =~ ^[Yy] ]]; then
  PROVIDER_NS="openAI"
  ok "Using OpenAI: openaiEmbeddingprovider + openaiModelprovider"
  warn "Make sure connections.bal has openaiModelprovider UNCOMMENTED and mistralModelprovider COMMENTED OUT before this build — this script does not edit connections.bal for you."
else
  PROVIDER_NS="mistral"
  ok "Using WSO2/Mistral fallback: ai:Wso2EmbeddingProvider + mistral:ModelProvider"
  warn "Make sure connections.bal has the ai:Wso2EmbeddingProvider alternative UNCOMMENTED (and the OpenAI embedding lines commented out) before this build — this script does not edit connections.bal for you."
  echo "" >&2
  read -r -p "Is credentials.json's wso2ModelProvider.aiKey set to a real (non-placeholder) WSO2 intelligence access token? [y/N]: " WSO2_KEY_READY
  [[ "$WSO2_KEY_READY" =~ ^[Yy] ]] || fail "Update credentials.json's wso2ModelProvider.aiKey to a real access token first, then re-run this script."
fi

echo "================================================"
echo "  Insurance use case — Step 19b: build & deploy insurance_internal_agent"
echo "================================================"

# ─── Step 1: fetch + import the AI Gateway's self-signed TLS cert ───────────
log "Step 1: Fetching AI Gateway's self-signed TLS cert"
mkdir -p "$NEW_KEYS_DIR"
if getent hosts ai.gw.demo.choreolabs.com >/dev/null 2>&1 || python3 -c "import socket; socket.gethostbyname('ai.gw.demo.choreolabs.com')" 2>/dev/null; then
  echo | openssl s_client -connect "ai.gw.demo.choreolabs.com:${GW_PORT}" -servername "$GW_HOST" 2>/dev/null \
    | openssl x509 -outform PEM > "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt"
  [[ -s "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt" ]] || fail "Failed to fetch AI Gateway cert via ai.gw.demo.choreolabs.com:${GW_PORT}"
  ok "Fetched AI Gateway cert -> $NEW_KEYS_DIR/ai-gw-gateway-runtime.crt"
else
  fail "ai.gw.demo.choreolabs.com doesn't resolve from this machine — add it via scripts/deployment/coredns-custom.yaml + /etc/hosts before running this script."
fi

log "Importing AI Gateway cert into truststore.p12 (alias: ai-gw-cert)"
keytool -delete -alias ai-gw-cert -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina 2>/dev/null || true
keytool -importcert -noprompt -alias ai-gw-cert \
  -file "$NEW_KEYS_DIR/ai-gw-gateway-runtime.crt" \
  -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina
ok "AI Gateway cert imported into truststore.p12"

# ─── Step 2: re-import apim-aio's own certs (kept current by script 09) ────
log "Step 2: Re-importing apim-aio certs into truststore.p12"
for pair in "gw-internal-cert:gw_internal.crt" "gw-ingress-cert:gw_ingress.crt"; do
  alias="${pair%%:*}"; file="${pair##*:}"
  if [[ -f "$NEW_KEYS_DIR/$file" ]]; then
    keytool -delete -alias "$alias" -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina 2>/dev/null || true
    keytool -importcert -noprompt -alias "$alias" -file "$NEW_KEYS_DIR/$file" \
      -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina
    ok "Re-imported $alias"
  else
    warn "$NEW_KEYS_DIR/$file not found — skipping $alias (expected if apim-aio certs haven't changed since last export)"
  fi
done
# IS 7.4.0 (is740.demo.choreolabs.com, IDP=is740) serves its own TLS cert, not wso2carbon (is-internal-cert).
IS740_CERT="$ROOT_DIR/generic_keystores_secrets/is740/is740-tls.pem"
if [[ -f "$IS740_CERT" ]]; then
  keytool -delete -alias is740-internal-cert -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina 2>/dev/null || true
  keytool -importcert -noprompt -alias is740-internal-cert -file "$IS740_CERT" \
    -keystore "$KEYSTORE_DIR/truststore.p12" -storetype PKCS12 -storepass ballerina
  ok "Re-imported is740-internal-cert"
fi

# ─── Step 2b: sync Agent Manager tracing credentials ────────────────────────
# Agent Manager registration is manual (feedback: never automated in use-case packs): skip until the
# user has pasted this agent's AMP_OTEL_ENDPOINT/AMP_AGENT_API_KEY into credentials.json.
AM_ENTRY=$(read_cred "agentManagerCredentials.insurance_internal_agent.AMP_OTEL_ENDPOINT")
# no pack-specific entry: the generic internal_agent one (shared by every pack) is used
[[ -n "$AM_ENTRY" ]] || AM_ENTRY=$(read_cred "agentManagerCredentials.internal_agent.AMP_OTEL_ENDPOINT")
if [[ -n "$AM_ENTRY" ]]; then
  log "Step 2b: Syncing Agent Manager tracing credentials into Config.toml/config-map"
  "$ROOT_DIR/scripts/wso2_component_configurations/configure-agent-manager-integration.sh" \
    "$AGENT_DIR" insurance_internal_agent \
    "$AGENT_DIR/config-map-insurance_internal_agent.yaml"
else
  warn "Step 2b: credentials.json has no agentManagerCredentials.insurance_internal_agent entry yet — skipping AMP tracing sync. Register 'insurance_internal_agent' in the Agent Manager console, paste AMP_OTEL_ENDPOINT/AMP_AGENT_API_KEY into credentials.json, then re-run this script to enable tracing."
fi

# ─── Step 2c: sync insurance agent identity/OBO credentials ─────────────────
# Reads IdentityServer740 (populated by setup-is-identity-resources.sh) fresh
# from credentials.json into Config.toml, before Step 3's build — same slot
# as Step 2b. This used to be scripts/11-...sh's own job (it wrote these
# same fields, under internalAgent*-prefixed names, directly into
# Config.toml right after provisioning), but it wrote into the now-deleted
# insurance_agent-retired folder, not this live package, so this script
# owns it instead — using this package's own generic field names
# (agentID/agentSecret/agentAppClientId/agentAppClientSecret), not
# internalAgent*-prefixed (that prefix was only needed in the old combined
# package where both flows shared one Config.toml). redirectUri/
# oboCallbackUrl are deliberately left untouched — static per-app values.
log "Step 2c: Syncing insurance agent identity credentials into Config.toml"
# Identity provider = IS 7.4.0 (its own agent identity, the service app used for PKCE/app-native auth,
# the MCP toolkit's token calls and the user-facing OBO consent); values from credentials.json
# IdentityServer740.* (setup-is-identity-resources.sh). idpUseTruststore=true so the agent's IdP
# clients trust IS's self-signed TLS cert via truststore.p12.
source "$ROOT_DIR/scripts/lib/idp.sh"
IDP=$(idp_active)
IS_SEC=$(idp_is_section)
IDP_BASE=$(read_cred $IS_SEC.baseUrl)
AGENT_ID_CRED=$(read_cred $IS_SEC.agents.insurance_internal_agent.agentId)
AGENT_SECRET_CRED=$(read_cred $IS_SEC.agents.insurance_internal_agent.agentSecret)
SVC_CLIENT_ID=$(read_cred $IS_SEC.applications.InsuranceInternalAgentServiceApp.clientId)
SVC_CLIENT_SECRET=$(read_cred $IS_SEC.applications.InsuranceInternalAgentServiceApp.clientSecret)
IDP_USE_TRUSTSTORE=true
CRED_HINT="$IS_SEC.* (run scripts/wso2_component_configurations/setup-is-identity-resources.sh first)"
MCP_TOKEN_URL="${IDP_BASE}/oauth2"
for v in IDP_BASE AGENT_ID_CRED AGENT_SECRET_CRED SVC_CLIENT_ID SVC_CLIENT_SECRET; do
  [[ -n "${!v}" ]] || fail "$v is empty — check credentials.json $CRED_HINT"
done
log "Identity provider: $IDP ($IDP_BASE), idpUseTruststore=$IDP_USE_TRUSTSTORE"

python3 -c "
import re
path = '$AGENT_DIR/Config.toml'
with open(path) as f:
    content = f.read()
content = re.sub(r'mcpServerTokenURL = \".*\"', 'mcpServerTokenURL = \"$MCP_TOKEN_URL\"', content)
content = re.sub(r'oboIsBaseUrl = \".*\"', 'oboIsBaseUrl = \"$IDP_BASE\"', content)
if re.search(r'(?m)^\s*idpUseTruststore\s*=', content):
    content = re.sub(r'(?m)^(\s*)idpUseTruststore\s*=.*$', r'\g<1>idpUseTruststore = $IDP_USE_TRUSTSTORE', content)
else:
    content = re.sub(r'(?m)^(\s*)(oboIsBaseUrl = .*)$', r'\g<1>\g<2>\n\g<1>idpUseTruststore = $IDP_USE_TRUSTSTORE', content, count=1)
content = re.sub(r'agentAppClientId = \".*\"', 'agentAppClientId = \"$SVC_CLIENT_ID\"', content)
content = re.sub(r'agentAppClientSecret = \".*\"', 'agentAppClientSecret = \"$SVC_CLIENT_SECRET\"', content)
content = re.sub(r'agentID = \".*\"', 'agentID = \"$AGENT_ID_CRED\"', content)
content = re.sub(r'agentSecret = \".*\"', 'agentSecret = \"$AGENT_SECRET_CRED\"', content)
with open(path, 'w') as f:
    f.write(content)
"
ok "Config.toml updated with insurance agent identity credentials"

# ─── Step 3: build insurance_internal_agent ─────────────────────────────────
log "Step 3: Building insurance_internal_agent (bal clean && bal build)"
BAL_BIN="/Library/Ballerina/bin/bal"
[[ -x "$BAL_BIN" ]] || BAL_BIN="bal"
# REUSE_IMAGES=1 skips the build when sources + bal version are unchanged (scripts/lib/build-cache.sh)
source "$ROOT_DIR/scripts/lib/build-cache.sh"
BC_KEY=$(basename "$AGENT_DIR")
if ! bc_reuse "$BC_KEY" "$(bc_cloud_image "$AGENT_DIR")" "$(bc_bal_hash "$AGENT_DIR")" "$AGENT_DIR/target/kubernetes"; then
  (
    cd "$AGENT_DIR"
    "$BAL_BIN" clean
    "$BAL_BIN" build
  )
  bc_record "$BC_KEY" "$(bc_bal_hash "$AGENT_DIR")"
  ok "Build complete"
fi

IMAGE=$(grep -h "image:" "$AGENT_DIR"/target/kubernetes/*/*.yaml 2>/dev/null | head -1 | awk '{print $2}' | tr -d '"'"'"'')
[[ -n "$IMAGE" ]] || fail "Could not determine built image name from generated k8s yaml under $AGENT_DIR/target/kubernetes/"
ok "Built image: $IMAGE"

# ─── Step 4: push image (if a registry is logged in) ─────────────────────────
log "Step 4: Pushing image (if Docker registry credentials are available)"
if [[ -f "$HOME/.docker/config.json" ]] && grep -q "auths" "$HOME/.docker/config.json" 2>/dev/null && [[ "$(python3 -c "import json; print(len(json.load(open('$HOME/.docker/config.json')).get('auths',{})))" 2>/dev/null)" != "0" ]]; then
  docker push "$IMAGE" || echo "[WARN]  docker push $IMAGE failed — continuing with the local image (Colima runs it without a registry)" >&2
  ok "Pushed $IMAGE"
else
  warn "No Docker registry login found in ~/.docker/config.json — skipping push, relying on the local image (fine for a single-node k3s/Colima cluster)"
fi

# ─── Step 5: secrets + configmap ─────────────────────────────────────────────
log "Step 5: Recreating ballerina-integration-secret from truststore.p12"
kubectl delete secret ballerina-integration-secret -n "$NAMESPACE" --ignore-not-found
kubectl create secret generic ballerina-integration-secret -n "$NAMESPACE" \
  --from-file=truststore.p12="$KEYSTORE_DIR/truststore.p12"
ok "ballerina-integration-secret recreated"

# wso2aigw_llmInsuranceProxyURL lives inside config-map-insurance_internal_agent.yaml's
# BAL_CONFIG_DATA TOML blob (not a separate top-level key), so it's
# rewritten in the checked-in file itself, in place, before applying —
# simpler and more robust than JSON-merge-patching a substring inside an
# embedded multi-line string, and keeps the checked-in file an accurate
# reflection of what's actually deployed.
LLM_PROXY_URL=$(read_cred "${PROVIDER_NS}.insurnce_app_employee_llm_proxy_url")
[[ -n "$LLM_PROXY_URL" ]] || fail "${PROVIDER_NS}.insurnce_app_employee_llm_proxy_url is missing/empty in $CREDENTIALS_FILE"
log "Setting wso2aigw_llmInsuranceProxyURL to ${PROVIDER_NS}'s employee proxy URL"
python3 -c "
import re
path = '$AGENT_DIR/config-map-insurance_internal_agent.yaml'
with open(path) as f:
    content = f.read()
new_content, count = re.subn(
    r'wso2aigw_llmInsuranceProxyURL = \"[^\"]*\"',
    'wso2aigw_llmInsuranceProxyURL = \"$LLM_PROXY_URL\"',
    content
)
if count == 0:
    raise SystemExit('wso2aigw_llmInsuranceProxyURL line not found in ' + path)
with open(path, 'w') as f:
    f.write(new_content)
"
ok "wso2aigw_llmInsuranceProxyURL set to ${LLM_PROXY_URL}"

# Same in-place-rewrite treatment for pineconeURL — credentials.json's
# pinecone.url (2026-09-09, dimensioned for OpenAI's text-embedding-3-small,
# replaces an earlier index/key Pinecone rejected with a genuine 401
# "Wrong API key" — see README.md's Known issues).
PINECONE_URL=$(read_cred "pinecone.url")
[[ -n "$PINECONE_URL" ]] || fail "pinecone.url is missing/empty in $CREDENTIALS_FILE"
log "Setting pineconeURL from credentials.json"
python3 -c "
import re
path = '$AGENT_DIR/config-map-insurance_internal_agent.yaml'
with open(path) as f:
    content = f.read()
new_content, count = re.subn(
    r'pineconeURL = \"[^\"]*\"',
    'pineconeURL = \"$PINECONE_URL\"',
    content
)
if count == 0:
    raise SystemExit('pineconeURL line not found in ' + path)
with open(path, 'w') as f:
    f.write(new_content)
"
ok "pineconeURL set to ${PINECONE_URL}"

# Same in-place-rewrite treatment for the insurance agent identity's
# non-secret fields — agentSecret/agentAppClientSecret are patched into the
# live k8s Secret below instead, same secret/non-secret split as every
# other credential this script syncs.
log "Setting insurance agent identity fields in config-map from credentials.json"
python3 -c "
import re
path = '$AGENT_DIR/config-map-insurance_internal_agent.yaml'
with open(path) as f:
    content = f.read()
content = re.sub(r'mcpServerTokenURL = \".*\"', 'mcpServerTokenURL = \"$MCP_TOKEN_URL\"', content)
content = re.sub(r'oboIsBaseUrl = \".*\"', 'oboIsBaseUrl = \"$IDP_BASE\"', content)
if re.search(r'(?m)^\s*idpUseTruststore\s*=', content):
    content = re.sub(r'(?m)^(\s*)idpUseTruststore\s*=.*$', r'\g<1>idpUseTruststore = $IDP_USE_TRUSTSTORE', content)
else:
    content = re.sub(r'(?m)^(\s*)(oboIsBaseUrl = .*)$', r'\g<1>\g<2>\n\g<1>idpUseTruststore = $IDP_USE_TRUSTSTORE', content, count=1)
content = re.sub(r'agentAppClientId = \".*\"', 'agentAppClientId = \"$SVC_CLIENT_ID\"', content)
content = re.sub(r'agentID = \".*\"', 'agentID = \"$AGENT_ID_CRED\"', content)
with open(path, 'w') as f:
    f.write(content)
"
ok "config-map-insurance_internal_agent.yaml updated with insurance agent identity fields"

log "Applying ballerina-insurance-internal-agent-secrets.yaml and config-map-insurance_internal_agent.yaml"
kubectl apply -f "$AGENT_DIR/ballerina-insurance-internal-agent-secrets.yaml"
kubectl apply -f "$AGENT_DIR/config-map-insurance_internal_agent.yaml"

# Always refresh llmProxyAccessToken from credentials.json fresh, properly
# base64-encoded, rather than trust whatever's statically in the yaml file.
LLM_PROXY_KEY=$(read_cred "${PROVIDER_NS}.insurnce_app_employee_llm_proxy")
[[ -n "$LLM_PROXY_KEY" ]] || fail "${PROVIDER_NS}.insurnce_app_employee_llm_proxy is missing/empty in $CREDENTIALS_FILE"
LLM_PROXY_KEY_B64=$(printf '%s' "$LLM_PROXY_KEY" | base64)
log "Patching llmProxyAccessToken with a freshly-encoded key from credentials.json (${PROVIDER_NS})"
kubectl patch secret ballerina-insurance-internal-agent-secrets -n "$NAMESPACE" --type merge \
  -p "{\"data\":{\"llmProxyAccessToken\":\"${LLM_PROXY_KEY_B64}\"}}"
ok "llmProxyAccessToken refreshed"

if [[ "$PROVIDER_NS" == "openAI" ]]; then
  OPENAI_KEY=$(read_cred "openAI.wso2openAIKey")
  [[ -n "$OPENAI_KEY" ]] || fail "openAI.wso2openAIKey is missing/empty in $CREDENTIALS_FILE"
  OPENAI_KEY_B64=$(printf '%s' "$OPENAI_KEY" | base64)
  log "Patching openAIKey with a freshly-encoded key from credentials.json"
  kubectl patch secret ballerina-insurance-internal-agent-secrets -n "$NAMESPACE" --type merge \
    -p "{\"data\":{\"openAIKey\":\"${OPENAI_KEY_B64}\"}}"
  ok "openAIKey refreshed"
else
  WSO2_AI_KEY=$(read_cred "wso2ModelProvider.aiKey")
  [[ -n "$WSO2_AI_KEY" ]] || fail "wso2ModelProvider.aiKey is missing/empty in $CREDENTIALS_FILE"
  WSO2_AI_KEY_B64=$(printf '%s' "$WSO2_AI_KEY" | base64)
  log "Patching wso2ProviderConfigAccessToken with a freshly-encoded key from credentials.json"
  kubectl patch secret ballerina-insurance-internal-agent-secrets -n "$NAMESPACE" --type merge \
    -p "{\"data\":{\"wso2ProviderConfigAccessToken\":\"${WSO2_AI_KEY_B64}\"}}"
  ok "wso2ProviderConfigAccessToken refreshed"
fi

PINECONE_KEY=$(read_cred "pinecone.APIKey")
[[ -n "$PINECONE_KEY" ]] || fail "pinecone.APIKey is missing/empty in $CREDENTIALS_FILE"
PINECONE_KEY_B64=$(printf '%s' "$PINECONE_KEY" | base64)
log "Patching pineConeKey with a freshly-encoded key from credentials.json"
kubectl patch secret ballerina-insurance-internal-agent-secrets -n "$NAMESPACE" --type merge \
  -p "{\"data\":{\"pineConeKey\":\"${PINECONE_KEY_B64}\"}}"
ok "pineConeKey refreshed"

# Refresh agentSecret/agentAppClientSecret from credentials.json fresh,
# properly base64-encoded, same pattern as llmProxyAccessToken/pineConeKey
# above (AGENT_SECRET_CRED/SVC_CLIENT_SECRET were read in Step 2c).
AGENT_SECRET_B64=$(printf '%s' "$AGENT_SECRET_CRED" | base64)
SVC_CLIENT_SECRET_B64=$(printf '%s' "$SVC_CLIENT_SECRET" | base64)
log "Patching agentSecret/agentAppClientSecret with freshly-encoded values from credentials.json"
kubectl patch secret ballerina-insurance-internal-agent-secrets -n "$NAMESPACE" --type merge \
  -p "{\"data\":{\"agentSecret\":\"${AGENT_SECRET_B64}\",\"agentAppClientSecret\":\"${SVC_CLIENT_SECRET_B64}\"}}"
ok "agentSecret/agentAppClientSecret refreshed"

# ─── Step 6: deploy ───────────────────────────────────────────────────────────
log "Step 6: Applying generated k8s Deployment"
kubectl apply -f "$AGENT_DIR"/target/kubernetes/*/*.yaml -n "$NAMESPACE"

log "Patching $DEPLOY_NAME to mount keystore-vol (truststore.p12) at ./bre/security"
# Strategic merge patch, not a JSON-patch add-via-"-" — the latter requires
# the volumes/volumeMounts arrays to already exist, which a brand-new
# Deployment does not have, so it silently no-ops (confirmed live
# 2026-09-08: first-ever deploy of insurance_customer_agent left the pod
# with no truststore mounted at all, crashing MistralAiProvider init with
# no useful log beyond "Failed to initialize MistralAiProvider"). Mount
# path is /home/ballerina/bre/security, NOT /home/ballerina/keystore —
# matches truststorePath/keystorePath's "./bre/security/..." values
# (relative to the container's /home/ballerina workdir) — confirmed
# against the actually-live insurance-agent-deployment's real
# volumeMounts, which 08-deploy-integration-insurance-agent.sh's own
# (stale, never-matching) JSON-patch command does not reflect.
kubectl patch deployment "$DEPLOY_NAME" -n "$NAMESPACE" --type strategic -p '{
  "spec": {
    "template": {
      "spec": {
        "volumes": [{"name":"keystore-vol","secret":{"secretName":"ballerina-integration-secret"}}],
        "containers": [{"name":"internal-agent-deployment","volumeMounts":[{"name":"keystore-vol","mountPath":"/home/ballerina/bre/security","readOnly":true}]}]
      }
    }
  }
}'

log "Capping HPA maxReplicas at 1 (single-node demo cluster)"
kubectl patch hpa internal-agent -n "$NAMESPACE" --type merge -p '{"spec":{"maxReplicas":1}}' 2>/dev/null || true

log "Restarting and waiting for rollout"
kubectl rollout restart deployment "$DEPLOY_NAME" -n "$NAMESPACE"
kubectl rollout status deployment "$DEPLOY_NAME" -n "$NAMESPACE" --timeout=180s

echo ""
echo "================================================"
echo "  Done. insurance_internal_agent rebuilt and redeployed."
echo ""
echo "  Check logs:"
echo "  kubectl logs -n $NAMESPACE \$(kubectl get pod -n $NAMESPACE -o name | grep internal-agent) --tail=50"
echo "================================================"

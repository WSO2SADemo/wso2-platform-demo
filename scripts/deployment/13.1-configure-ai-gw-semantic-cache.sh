#!/bin/bash
set -e

# ========================================
# Enables the semantic-cache (v1.1) and semantic-prompt-guard (v1.0) AI
# Workspace policies on the "ai-gw" gateway release by:
#   1. Deploying a small Redis (redis-stack-server, bundles the RediSearch
#      module semantic-cache's REDIS backend requires) in the ai-gw
#      namespace — nothing existed in this cluster to serve as a vector
#      store before this.
#   2. Creating a Secret (ai-gw-embedding-secret) holding an OpenAI API key
#      for EMBEDDINGS, consumed via scripts/deployment/ai-gw-min.yaml's
#      gatewayRuntime.deployment.extraEnv -> OPENAI_EMBEDDING_KEY -> the
#      config_toml `{{ env "OPENAI_EMBEDDING_KEY" }}` token for
#      embedding_provider_api_key. Reuses the same OpenAI account as
#      credentials.json's openAI.wso2openAIKey, but this is a DIFFERENT
#      credential path from that key's existing use: that one is a chat-
#      completions credential owned by the LLM *provider* resource
#      (Platform API-managed, see 02.4-create-openai-provider-and-llm-proxies-in-ai-gw.sh);
#      this one is a gateway-level config.toml system parameter the policy
#      engine resolves at pod startup. Both can point at the same literal
#      OpenAI key value without being the same configuration object.
#   3. helm upgrading the ai-gw release with the embedding_provider /
#      vector_db_provider config_toml block already added to ai-gw-min.yaml,
#      then restarting gateway-runtime to actually pick up the new
#      Secret-backed env var (helm won't roll the deployment on its own for
#      a secretKeyRef-only change — same gotcha 13-deploy-ai-gateway.sh
#      already documents for MOESIF_KEY).
#
# PLATFORM step (moved from use_cases/insurance/scripts/21-... on 2026-11-20): the Redis vector store and
# the embedding config are shared by every use case and survive a use-case teardown.
# Does NOT attach the policies to any LLM proxy — each use case does that for its own proxies
# (insurance: 22-attach-semantic-cache-to-guardrail-proxy.sh, 24-attach-semantic-prompt-guard-...).
#
# Prerequisites:
#   - credentials.json has openAI.wso2openAIKey and aiGateway.registrationToken populated
#   - 13-deploy-ai-gateway.sh already run at least once (ai-gw namespace,
#     release, and its other secrets already exist)
#
# Idempotent: re-running replaces the Redis manifests, updates the secret
# in place, and re-runs helm upgrade (a no-op if nothing changed).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
DEPLOY_SCRIPT_DIR="$ROOT_DIR/scripts/deployment"

GW_NAMESPACE="ai-gw"
GW_RELEASE="ai-gw"
GW_CHART_REF="oci://ghcr.io/wso2/api-platform/helm-charts/gateway"
GW_CHART_VERSION="1.2.2"
# ai-gw-min.yaml carries __IS740_HOST__ placeholders; render them from credentials.json.
source "$ROOT_DIR/scripts/lib/render-values.sh"
GW_VALUES_FILE=$(render_values "$DEPLOY_SCRIPT_DIR/ai-gw-min.yaml" "$CREDENTIALS_FILE")
REDIS_NAME="ai-gw-semantic-cache-redis"
# Fixed (not randomly generated) so it always matches the literal
# ai-gw-min.yaml's vector_db_provider_password carries — the two live in
# separate files with no shared state, and Redis's policy-engine client
# hit "missing DB password in the vector store configuration" when this
# was left empty (the docs call it optional; the real REDIS provider
# implementation requires a non-empty one). Not a real secret: this Redis
# has zero external exposure (ClusterIP only, no Ingress/LoadBalancer,
# demo-only cache data), so a fixed literal here and in ai-gw-min.yaml
# (rather than Secret-indirected like OPENAI_EMBEDDING_KEY) is an
# intentional, lower-ceremony choice for this specific value.
REDIS_PASSWORD="semantic-cache-demo-pw"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ -f "$CREDENTIALS_FILE" ]] || fail "Credentials file not found: $CREDENTIALS_FILE"
[[ -f "$GW_VALUES_FILE" ]] || fail "Gateway values file not found: $GW_VALUES_FILE"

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

OPENAI_KEY=$(read_cred openAI.wso2openAIKey)
GW_TOKEN=$(read_cred aiGateway.registrationToken)
for pair in "OPENAI_KEY:openAI.wso2openAIKey" "GW_TOKEN:aiGateway.registrationToken"; do
  var_name="${pair%%:*}" json_key="${pair##*:}"
  [[ -n "${!var_name}" ]] || fail "${json_key} is missing/empty in $CREDENTIALS_FILE"
done

kubectl get namespace "$GW_NAMESPACE" &>/dev/null || fail "Namespace '${GW_NAMESPACE}' does not exist — run 13-deploy-ai-gateway.sh first."

echo "================================================"
echo "  AI Gateway platform — embedding provider + vector DB (semantic cache / prompt guard)"
echo "================================================"

log "Phase 1: Deploying Redis (${REDIS_NAME}) for semantic-cache"
kubectl apply -n "$GW_NAMESPACE" -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${REDIS_NAME}
  labels:
    app: ${REDIS_NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${REDIS_NAME}
  template:
    metadata:
      labels:
        app: ${REDIS_NAME}
    spec:
      containers:
        - name: redis
          image: redis/redis-stack-server:latest
          env:
            - name: REDIS_ARGS
              value: "--requirepass ${REDIS_PASSWORD}"
          ports:
            - containerPort: 6379
          resources:
            requests:
              cpu: 50m
              memory: 128Mi
            limits:
              cpu: 250m
              memory: 512Mi
          readinessProbe:
            exec:
              command: ["redis-cli", "-a", "${REDIS_PASSWORD}", "--no-auth-warning", "ping"]
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            exec:
              command: ["redis-cli", "-a", "${REDIS_PASSWORD}", "--no-auth-warning", "ping"]
            initialDelaySeconds: 15
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: ${REDIS_NAME}
spec:
  selector:
    app: ${REDIS_NAME}
  ports:
    - port: 6379
      targetPort: 6379
EOF
ok "Redis manifests applied"

log "Waiting for ${REDIS_NAME} rollout..."
kubectl rollout status "deployment/${REDIS_NAME}" -n "$GW_NAMESPACE" --timeout=120s
ok "Redis is up (${REDIS_NAME}.${GW_NAMESPACE}.svc.cluster.local:6379)"

log "Phase 2: Creating/updating ai-gw-embedding-secret"
kubectl create secret generic ai-gw-embedding-secret \
  --from-literal=OPENAI_EMBEDDING_KEY="${OPENAI_KEY}" \
  -n "$GW_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -
ok "Secret ai-gw-embedding-secret set"

log "Phase 3: helm upgrade ${GW_RELEASE} with embedding_provider/vector_db_provider config"
helm upgrade --install "$GW_RELEASE" "$GW_CHART_REF" \
  --version "$GW_CHART_VERSION" \
  -n "$GW_NAMESPACE" \
  -f "$GW_VALUES_FILE" \
  --set "gateway.controller.controlPlane.token.value=${GW_TOKEN}" \
  --wait --timeout=300s
ok "Helm upgrade complete"

# secretKeyRef-only changes don't change the pod spec hash, so helm won't
# roll the deployment on its own (same gotcha already documented in
# 13-deploy-ai-gateway.sh for MOESIF_KEY) — force it.
log "Restarting gateway-runtime to pick up OPENAI_EMBEDDING_KEY..."
kubectl rollout restart deployment/ai-gw-gateway-runtime -n "$GW_NAMESPACE"
kubectl rollout status deployment/ai-gw-gateway-runtime -n "$GW_NAMESPACE" --timeout=120s

echo ""
echo "================================================"
echo "  Done. ai-gw now has:"
echo "    - embedding_provider = OPENAI (text-embedding-3-small, dim 1536)"
echo "    - vector_db_provider = REDIS (${REDIS_NAME}.${GW_NAMESPACE}.svc.cluster.local:6379)"
echo ""
echo "  Next: the active use case attaches semantic-cache / semantic-prompt-guard"
echo "  to its own proxies (insurance: scripts 22 and 24)."
echo "================================================"

#!/usr/bin/env bash
# 30-deploy-integration-insurance-claims-workflow.sh
#
# Builds and deploys use_cases/insurance/integration/insurance_claims_workflow — durable insurance
# claims (WSO2 Integrator 5.1, ballerina/workflow) on Temporal, with human tasks decided in the
# ICP 2.1.0 task inbox. Idempotent; safe to re-run (rebuilds, re-pushes, restarts).
#
#   1. MySQL (existing databases/wso2-mysql): database insurance_claims + user insurance_claims
#      (ALL on that DB only). Password generated once -> credentials.json insuranceClaimsWorkflow.
#   2. Renders config-map-insurance_claims_workflow.yaml (gitignored): Temporal SELF_HOSTED
#      connection + task queue, demo timings, is740 userinfo URL, Management REST API (API key).
#   3. ICP: registers integration `insurance-claims-workflow` in project `insurance` as a
#      WORKFLOW integration (ICP_DISPLAY_TYPE=ballerinaWorkflow) and writes its runtime-bridge
#      block into the config-map (configure-icp-integration.sh).
#   4. Secret ballerina-insurance-claims-workflow-secrets (truststorePassword, dbPassword).
#   5. bal build -> docker build from target/docker (explicit, so a stale image can't be pushed)
#      -> push ramilu90/insurance_claims_workflow:1.0.0.
#   6. kubectl apply (config-map, generated Deployment/Service/HPA), mount
#      ballerina-integration-secret (truststore) at ./bre/security, imagePullPolicy IfNotPresent (the image just built locally, never the Docker Hub copy),
#      HPA maxReplicas 1, rollout.
#   7. Verifies: pod Ready, /insurance_claims/health, ICP runtime RUNNING.
#
# Prereqs: Ballerina 2201.14.1; scripts/deployment/16-deploy-temporal.sh (Temporal);
#          31-create-claims-agent-llm-proxy-in-ai-gw.sh (LLM proxy for the Claims (Agent) flow);
#          06-deploy-icp.sh (+ configure-icp-access-control.sh for the ClaimsAdjuster /
#          ClaimsFinance roles the human tasks are addressed to); mock backend (01).
# Usage:   ./30-deploy-integration-insurance-claims-workflow.sh

set -euo pipefail
python3 "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/usecase/render-local-config.py" insurance --quiet   # fresh clone: gitignored Config.toml/config-maps/secrets from *.tmpl + credentials.json

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
APP_DIR="$ROOT_DIR/use_cases/insurance/integration/insurance_claims_workflow"
CONFIG_MAP="$APP_DIR/config-map-insurance_claims_workflow.yaml"
NAMESPACE=ballerina
DEPLOY_NAME=insurance-claims-workflow-deployment   # set by c2c from the package name? verified below
ICP_INTEGRATION=insurance-claims-workflow
TEMPORAL_URL=temporal-frontend.temporal.svc.cluster.local:7233
TASK_QUEUE=INSURANCE_CLAIMS_TASK_QUEUE

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

command -v jq >/dev/null || fail "jq not found"
bal version | grep -q "2201.14" || fail "Ballerina 2201.14.x required (bal version: $(bal version | head -1))"
kubectl get svc temporal-frontend -n temporal >/dev/null 2>&1 || fail "Temporal not deployed — run scripts/deployment/16-deploy-temporal.sh"

echo "================================================"
echo "  Insurance — build & deploy insurance_claims_workflow"
echo "================================================"

# ─── 1. MySQL ────────────────────────────────────────────────────────────────
log "Step 1: MySQL database insurance_claims"
DB_PW=$(jq -r '.insuranceClaimsWorkflow.dbPassword // empty' "$CREDENTIALS_FILE")
API_KEY=$(jq -r '.insuranceClaimsWorkflow.managementApiKey // empty' "$CREDENTIALS_FILE")
if [[ -z "$DB_PW" || -z "$API_KEY" ]]; then
  [[ -n "$DB_PW" ]] || DB_PW=$(openssl rand -hex 16)
  [[ -n "$API_KEY" ]] || API_KEY=$(openssl rand -hex 24)
  T=$(mktemp); jq --arg p "$DB_PW" --arg k "$API_KEY" '.insuranceClaimsWorkflow = ((.insuranceClaimsWorkflow // {}) +
    {_comment: "insurance_claims_workflow — written by use_cases/insurance/scripts/30-...sh", dbPassword: $p, managementApiKey: $k})' \
    "$CREDENTIALS_FILE" > "$T" && mv "$T" "$CREDENTIALS_FILE"
  ok "Generated DB password / management API key -> credentials.json insuranceClaimsWorkflow"
fi
out=$(kubectl exec -i -n databases deploy/wso2-mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N 2>&1 | grep -v "Using a password" || true' <<SQL
CREATE DATABASE IF NOT EXISTS insurance_claims;
CREATE USER IF NOT EXISTS 'insurance_claims'@'%' IDENTIFIED BY '$DB_PW';
ALTER USER 'insurance_claims'@'%' IDENTIFIED BY '$DB_PW';
GRANT ALL PRIVILEGES ON insurance_claims.* TO 'insurance_claims'@'%';
FLUSH PRIVILEGES;
SQL
)
[[ "$out" == *ERROR* ]] && fail "MySQL setup failed: $out"
ok "Database insurance_claims + user insurance_claims ready (tables are created by the service on start)"

# ─── 2. Config-map ───────────────────────────────────────────────────────────
log "Step 2: rendering $(basename "$CONFIG_MAP")"
IS_BASE=$(jq -r '.IdentityServer740.baseUrl // empty' "$CREDENTIALS_FILE")
LLM_URL=$(jq -r '.openAI.insurnce_app_claims_agent_llm_proxy_url // empty' "$CREDENTIALS_FILE")
LLM_KEY=$(jq -r '.openAI.insurnce_app_claims_agent_llm_proxy // empty' "$CREDENTIALS_FILE")
[[ -n "$LLM_URL" && -n "$LLM_KEY" ]] || fail "Claims agent LLM proxy missing — run 31-create-claims-agent-llm-proxy-in-ai-gw.sh first"
[[ -n "$IS_BASE" ]] || fail "credentials.json IdentityServer740.baseUrl missing"
cat > "$CONFIG_MAP" <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: ballerina-values-insurance-claims-workflow
  namespace: ballerina
data:
  BAL_CONFIG_DATA: |
    # Rendered by use_cases/insurance/scripts/30-deploy-integration-insurance-claims-workflow.sh
    # (re-rendered on every run — edit the script, not this file).

    # Demo timings / rules (see config.bal)
    autoApproveLimit = 1000
    adjusterTimeoutHours = 24
    documentsTimeoutMinutes = 30
    payoutTimeoutMinutes = 30
    adjusterRole = "ClaimsAdjuster"
    financeRole = "ClaimsFinance"

    backendCustomerUrl = "http://insurance-backend-svc.ballerina.svc.cluster.local:8082"
    userinfoUrl = "$IS_BASE/oauth2/userinfo"
    truststorePath = "/home/ballerina/bre/security/truststore.p12"
    dbHost = "wso2-mysql.databases.svc.cluster.local"

    # Claims AI agent (claimsAgent) — AI Gateway proxy insurance-claims-agent-llmproxy (script 31)
    claimsLlmProxyUrl = "$LLM_URL"
    agentChatTimeoutMinutes = 30

    [ballerina.workflow]
    mode = "SELF_HOSTED"
    url = "$TEMPORAL_URL"
    namespace = "default"
    taskQueue = "$TASK_QUEUE"

    [ballerina.workflow.management.rest]
    enableManagementApi = true
    enableBasicAuth = false
    enableApiKey = true
    apiKeyValue = "$API_KEY"
EOF
ok "Rendered (Temporal $TEMPORAL_URL, queue $TASK_QUEUE)"

# ─── 3. ICP registration (Workflow integration) ──────────────────────────────
log "Step 3: ICP registration ($ICP_INTEGRATION, Workflow type)"
ICP_DISPLAY_TYPE=ballerinaWorkflow "$ROOT_DIR/scripts/wso2_component_configurations/configure-icp-integration.sh" \
  "$APP_DIR" insurance "insurance" "$ICP_INTEGRATION" dev "$CONFIG_MAP" 2>&1 \
  | grep -E "^\[(OK|WARN|ERROR)\]" | grep -v -i "secret ="
grep -q "wso2.icp.runtime.bridge" "$CONFIG_MAP" || fail "ICP bridge block missing from $CONFIG_MAP"

# ─── 4. Secret ───────────────────────────────────────────────────────────────
log "Step 4: secret ballerina-insurance-claims-workflow-secrets"
kubectl create secret generic ballerina-insurance-claims-workflow-secrets -n "$NAMESPACE" \
  --from-literal=truststorePassword=ballerina --from-literal=dbPassword="$DB_PW" \
  --from-literal=claimsLlmProxyKey="$LLM_KEY" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "Secret applied"

# ─── 5. Build + push ─────────────────────────────────────────────────────────
log "Step 5: bal build + fresh docker image"
cd "$APP_DIR"
source "$ROOT_DIR/scripts/lib/build-cache.sh"   # REUSE_IMAGES=1 skips an unchanged build
IMAGE=$(bc_cloud_image .)
if ! bc_reuse insurance_claims_workflow "$IMAGE" "$(bc_bal_hash .)" target/kubernetes/insurance_claims_workflow; then
  bal clean >/dev/null
  bal build 2>&1 | grep -E "ERROR|error:|Generating executable" || true
  [[ -f target/bin/insurance_claims_workflow.jar ]] || fail "bal build failed"
  docker build -q -t "$IMAGE" "$(ls -d target/docker/*/)" >/dev/null
  bc_record insurance_claims_workflow "$(bc_bal_hash .)"
fi
if [[ "$(python3 -c "import json,os; print(len(json.load(open(os.path.expanduser('~/.docker/config.json'))).get('auths',{})))" 2>/dev/null)" != "0" ]]; then
  docker push "$IMAGE" | tail -1 || echo "[WARN]  docker push $IMAGE failed — continuing with the local image (Colima runs it without a registry)" >&2
else
  warn "No Docker registry login — using the local image only (single-node Colima)"
fi
ok "Image $IMAGE"

# ─── 6. Deploy ───────────────────────────────────────────────────────────────
log "Step 6: deploy"
kubectl apply -f "$CONFIG_MAP" >/dev/null
kubectl apply -f target/kubernetes/insurance_claims_workflow/ -n "$NAMESPACE" >/dev/null
DEPLOY_NAME=$(kubectl get deploy -n "$NAMESPACE" -o name | grep -i "insurance-cla" | head -1 | cut -d/ -f2)
[[ -n "$DEPLOY_NAME" ]] || fail "generated Deployment not found"
CONTAINER_NAME=$(kubectl get deploy "$DEPLOY_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].name}')
kubectl patch deployment "$DEPLOY_NAME" -n "$NAMESPACE" --type strategic -p "{
  \"spec\": {\"template\": {\"spec\": {
    \"volumes\": [{\"name\":\"keystore-vol\",\"secret\":{\"secretName\":\"ballerina-integration-secret\"}}],
    \"containers\": [{\"name\":\"$CONTAINER_NAME\",\"imagePullPolicy\":\"IfNotPresent\",
      \"volumeMounts\":[{\"name\":\"keystore-vol\",\"mountPath\":\"/home/ballerina/bre/security\",\"readOnly\":true}]}]
  }}}}" >/dev/null
HPA_NAME=$(kubectl get hpa -n "$NAMESPACE" -o name | grep -i "insurance-cla" | head -1 | cut -d/ -f2 || true)
[[ -n "$HPA_NAME" ]] && kubectl patch hpa "$HPA_NAME" -n "$NAMESPACE" --type merge -p '{"spec":{"minReplicas":1,"maxReplicas":1}}' >/dev/null
kubectl rollout restart deployment "$DEPLOY_NAME" -n "$NAMESPACE" >/dev/null
kubectl rollout status deployment "$DEPLOY_NAME" -n "$NAMESPACE" --timeout=300s
ok "Deployment $DEPLOY_NAME rolled out"

# ─── 7. Verify ───────────────────────────────────────────────────────────────
log "Step 7: verify"
SVC=$(kubectl get svc -n "$NAMESPACE" -o name | grep -i "insurance-cla" | head -1 | cut -d/ -f2)
for _ in $(seq 1 30); do
  code=$(kubectl run claims-health-$RANDOM --rm -i --restart=Never -n "$NAMESPACE" --image=curlimages/curl:8.10.1 --quiet -- \
    curl -s -o /dev/null -w '%{http_code}' "http://$SVC:9090/insurance_claims/health" 2>/dev/null | tail -c 3 || true)
  [[ "$code" == "200" ]] && break; sleep 5
done
[[ "$code" == "200" ]] || fail "health check failed (svc $SVC) — kubectl logs -n $NAMESPACE deploy/$DEPLOY_NAME"
ok "http://$SVC.$NAMESPACE.svc.cluster.local:9090/insurance_claims/health -> 200"
COMP_ID=$(jq -r --arg n "$ICP_INTEGRATION" '.ICP.integrations[$n].id // empty' "$CREDENTIALS_FILE")
TOKEN=$(curl -sk --max-time 10 https://icp.demo.choreolabs.com/auth/login -H 'Content-Type: application/json' -d '{"username":"admin","password":"admin"}' | jq -r '.token // empty' 2>/dev/null || true)
st=""
if [[ -z "$TOKEN" ]]; then
  warn "ICP not reachable — skipping the runtime check (the bridge connects once ICP is scaled back up)"
else
  for _ in $(seq 1 24); do
    st=$(curl -sk https://icp.demo.choreolabs.com/graphql -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
      -d "{\"query\":\"query { runtimes(componentId: \\\"$COMP_ID\\\") { items { runtimeName status } } }\"}" | jq -r '.data.runtimes.items[0].status // empty')
    [[ "$st" == "RUNNING" ]] && break; sleep 5
  done
fi
[[ -z "$TOKEN" ]] || { [[ "$st" == "RUNNING" ]] && ok "ICP runtime ${ICP_INTEGRATION}-1 RUNNING" || warn "ICP runtime status: ${st:-none}"; }

echo ""
echo "================================================"
echo "  Done. Service: http://$SVC.$NAMESPACE.svc.cluster.local:9090/insurance_claims"
echo "  Management REST (tests): kubectl port-forward -n $NAMESPACE deploy/$DEPLOY_NAME 8234:8234"
echo "    then curl -H 'x-api-key: <credentials.json insuranceClaimsWorkflow.managementApiKey>' http://localhost:8234/workflow/workflows"
echo "================================================"

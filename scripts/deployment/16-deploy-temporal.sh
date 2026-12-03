#!/bin/bash
set -euo pipefail

# ========================================
# STEP 16: Minimal Temporal (workflow engine for WSO2 Integrator 5.1 durable workflows)
#
# One pod (temporalio/auto-setup 1.29.3, all Temporal services in one process),
# persisting to the EXISTING wso2-mysql in the `databases` namespace — no second
# database server. Cluster-internal only (ClusterIP, no ingress, no Temporal web
# UI; ICP is the workflow UI). Demo-shaped: 1 replica, no HA.
#
# Only needs MySQL (databases/wso2-mysql), so it can run any time after that
# exists. Idempotent: safe to re-run.
#
#   a. MySQL: databases `temporal` + `temporal_visibility`, user 'temporal'@'%'
#      with ALL on those two only (Temporal never uses root). auto-setup creates
#      the tables itself on first start (39 + 4); SKIP_DB_CREATE=true in the manifest.
#   b. Secret temporal/temporal-mysql (username/password). The password is random
#      on first run and REUSED on re-runs (read back from the secret); the MySQL
#      user's password is (re)set to match it every run, so the two never drift.
#      It is never printed.
#   c. Apply k8_deployments/temporal/temporal-dev.yaml, wait for rollout.
#   d. Verify through the Service: `temporal operator namespace describe default`.
#
# Integrations point at it with (Config.toml or the mounted config):
#   [ballerina.workflow]
#   mode = "SELF_HOSTED"
#   url = "temporal-frontend.temporal.svc.cluster.local:7233"
#   namespace = "default"
#   taskQueue = "<PROGRAM_NAME>_TASK_QUEUE"   # one queue per integration program
#
# Cleanup:
#   kubectl delete ns temporal
#   DROP DATABASE temporal; DROP DATABASE temporal_visibility; DROP USER 'temporal'@'%';
# ========================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST="$ROOT_DIR/k8_deployments/temporal/temporal-dev.yaml"
NS=temporal
SECRET=temporal-mysql
SVC_ADDR=temporal-frontend.temporal.svc.cluster.local:7233

fail() { echo "ERROR: $*" >&2; exit 1; }

mysql_root() {  # SQL on stdin ; prints output (errors included)
  kubectl exec -i -n databases deploy/wso2-mysql -- \
    sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N 2>&1 | { grep -v 'Using a password' || true; }"
}

kubectl get deploy wso2-mysql -n databases >/dev/null 2>&1 \
  || fail "databases/wso2-mysql not found — deploy MySQL first (k8_deployments/am-is-database)"

# ── b (first half). Password: reuse the secret's, else generate ─────────────
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if kubectl get secret "$SECRET" -n "$NS" >/dev/null 2>&1; then
  echo ">>> Reusing password from secret $NS/$SECRET"
  PW=$(kubectl get secret "$SECRET" -n "$NS" -o jsonpath='{.data.password}' | base64 -d)
else
  echo ">>> Generating a new password for MySQL user 'temporal'"
  PW=$(openssl rand -hex 24)
fi
[[ -n "$PW" ]] || fail "empty password"

# ── a. MySQL databases + user ───────────────────────────────────────────────
echo ">>> MySQL: databases temporal / temporal_visibility, user 'temporal'@'%'"
out=$(mysql_root <<SQL
CREATE DATABASE IF NOT EXISTS temporal;
CREATE DATABASE IF NOT EXISTS temporal_visibility;
CREATE USER IF NOT EXISTS 'temporal'@'%' IDENTIFIED BY '$PW';
ALTER USER 'temporal'@'%' IDENTIFIED BY '$PW';
GRANT ALL PRIVILEGES ON temporal.* TO 'temporal'@'%';
GRANT ALL PRIVILEGES ON temporal_visibility.* TO 'temporal'@'%';
FLUSH PRIVILEGES;
SQL
)
[[ "$out" == *ERROR* ]] && fail "MySQL setup failed: $out"

# ── b (second half). Secret ─────────────────────────────────────────────────
kubectl create secret generic "$SECRET" -n "$NS" \
  --from-literal=username=temporal --from-literal=password="$PW" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
unset PW

# ── c. Deploy ───────────────────────────────────────────────────────────────
echo ">>> Applying $MANIFEST"
kubectl apply -f "$MANIFEST"
# Pick up a rotated secret / changed MySQL password on re-runs
kubectl rollout restart deploy/temporal -n "$NS" >/dev/null
kubectl rollout status deploy/temporal -n "$NS" --timeout=300s

# ── d. Verify through the Service ───────────────────────────────────────────
echo ">>> Verifying $SVC_ADDR"
ok=0
for _ in $(seq 1 24); do
  if kubectl exec -n "$NS" deploy/temporal -- \
       temporal operator namespace describe -n default --address "$SVC_ADDR" 2>/dev/null \
       | grep -q 'State *Registered'; then ok=1; break; fi
  sleep 5
done
[[ $ok == 1 ]] || fail "Temporal 'default' namespace not reachable at $SVC_ADDR — check: kubectl logs -n $NS deploy/temporal"

tables=$(echo "SELECT table_schema, COUNT(*) FROM information_schema.tables WHERE table_schema IN ('temporal','temporal_visibility') GROUP BY table_schema;" | mysql_root | tr '\t\n' ': ')
echo
echo "✅ Temporal ready at $SVC_ADDR (namespace 'default'); MySQL tables: $tables"
echo "   Integrations: [ballerina.workflow] mode=\"SELF_HOSTED\" url=\"$SVC_ADDR\" namespace=\"default\" taskQueue=\"<PROGRAM>_TASK_QUEUE\""

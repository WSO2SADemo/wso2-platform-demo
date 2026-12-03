#!/bin/bash
# ========================================
# Phase A database step: MySQL in the cluster + the APIM 4.7.0 databases and schema.
#
#   1. kubectl apply k8_deployments/am-is-database/mysql-deployment.yaml (namespace databases), wait until ready
#   2. create WSO2AM_DB_460 / WSO2AM_SHARED_DB_460 (latin1) and the wso2carbon user
#   3. load the schema (dbscripts/mysql.sql -> SHARED, dbscripts/apimgt/mysql.sql -> AM DB), only into empty DBs
#
# Everything runs inside the MySQL pod (kubectl exec): no local mysql client, no port-forward.
# Schema source: a local wso2am-4.7.0 distribution if one exists (AM_DIST=<path>, or the default paths below; AM_DIST=image
# forces the image), otherwise
# the dbscripts inside the APIM image the chart runs (k8_deployments/am-all-in-one/aio-min.yaml, public), via docker.
# Idempotent: existing databases, user and tables are left alone.
# The is740, ICP and Temporal databases are created by their own deploy scripts (02.1, 06, 16).
# ========================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
AM_VERSION="4.7.0"
NS=databases

echo "================================================"
echo "A1. MySQL (namespace $NS)"
echo "================================================"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f "$ROOT_DIR/k8_deployments/am-is-database/mysql-deployment.yaml"
kubectl rollout status deployment/wso2-mysql -n "$NS" --timeout=300s
POD=$(kubectl get pods -n "$NS" -o name | grep wso2-mysql | head -1)
sql() { kubectl exec -i -n "$NS" "$POD" -- mysql -uroot -proot "$@" 2>/dev/null; }
for _ in $(seq 1 60); do sql -e "SELECT 1" >/dev/null && break; sleep 3; done
sql -e "SELECT 1" >/dev/null || { echo "[ERROR] MySQL in $POD does not accept connections"; exit 1; }

echo "================================================"
echo "A2. APIM databases + user"
echo "================================================"
sql <<'SQL'
CREATE DATABASE IF NOT EXISTS WSO2AM_DB_460 CHARACTER SET latin1;
CREATE DATABASE IF NOT EXISTS WSO2AM_SHARED_DB_460 CHARACTER SET latin1;
CREATE USER IF NOT EXISTS 'wso2carbon'@'%' IDENTIFIED BY 'wso2carbon';
GRANT ALL PRIVILEGES ON WSO2AM_DB_460.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2AM_SHARED_DB_460.* TO 'wso2carbon'@'%';
FLUSH PRIVILEGES;
SQL
echo "WSO2AM_DB_460, WSO2AM_SHARED_DB_460 and user wso2carbon ready"

echo "================================================"
echo "A3. APIM schema"
echo "================================================"
tables() { sql -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$1'"; }
if [[ "$(tables WSO2AM_DB_460)" -gt 0 && "$(tables WSO2AM_SHARED_DB_460)" -gt 0 ]]; then
  echo "Schema already loaded ($(tables WSO2AM_SHARED_DB_460) + $(tables WSO2AM_DB_460) tables) — nothing to do"
  exit 0
fi

AM_DIST="${AM_DIST:-}"
if [[ -z "$AM_DIST" ]]; then
  for p in "$HOME/wso2/products/wso2am-${AM_VERSION}" "$HOME/wso2/general_demo/wso2am-${AM_VERSION}" "$ROOT_DIR/wso2am-${AM_VERSION}"; do
    [[ -f "$p/dbscripts/mysql.sql" && -f "$p/dbscripts/apimgt/mysql.sql" ]] && { AM_DIST="$p"; break; }
  done
fi
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
if [[ -n "$AM_DIST" && "$AM_DIST" != image ]]; then
  echo "dbscripts: local distribution $AM_DIST"
  cp "$AM_DIST/dbscripts/mysql.sql" "$WORK/shared.sql"; cp "$AM_DIST/dbscripts/apimgt/mysql.sql" "$WORK/am.sql"
else
  IMAGE=$(awk '/^ *repository:/{gsub(/"/,"",$2); print $2; exit}' "$ROOT_DIR/k8_deployments/am-all-in-one/aio-min.yaml")
  echo "dbscripts: from the APIM image $IMAGE"
  CID=$(docker create "$IMAGE")
  docker cp "$CID:/home/wso2carbon/wso2am-${AM_VERSION}/dbscripts/mysql.sql" "$WORK/shared.sql"
  docker cp "$CID:/home/wso2carbon/wso2am-${AM_VERSION}/dbscripts/apimgt/mysql.sql" "$WORK/am.sql"
  docker rm "$CID" >/dev/null
fi
[[ "$(tables WSO2AM_SHARED_DB_460)" -gt 0 ]] || sql WSO2AM_SHARED_DB_460 < "$WORK/shared.sql"
[[ "$(tables WSO2AM_DB_460)" -gt 0 ]]        || sql WSO2AM_DB_460 < "$WORK/am.sql"
echo "APIM schema loaded: $(tables WSO2AM_SHARED_DB_460) + $(tables WSO2AM_DB_460) tables"

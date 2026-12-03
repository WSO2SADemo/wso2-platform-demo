#!/bin/bash
set -euo pipefail

# Run this script from the directory that contains both wso2am-4.6.0/ and dbscripts/
# e.g. from /Users/ramindu/wso2/general_demo/

MYSQL_HOST="127.0.0.1"
MYSQL_PORT="3306"
MYSQL_ROOT_PASSWORD="root"

# wso2carbon is created by the SQL block below; used for both IS and APIM grants
WSO2_USER="wso2carbon"
WSO2_PASSWORD="wso2carbon"

# NOTE: apimadmin is not created in the SQL block — if this user doesn't exist,
# change APIM_USER/APIM_PASSWORD to wso2carbon or your actual admin credentials
APIM_USER="wso2carbon"
APIM_PASSWORD="wso2carbon"

# Directory containing wso2am-4.6.0/
APIM_HOME="/Users/ramindu/wso2/products/wso2am-4.7.0"

# Directory containing IS dbscripts/ (identity/, etc.)
IS_SCRIPTS_DIR="/Users/ramindu/wso2/products/wso2is-7.3.0/dbscripts"

K8_ARTEFACTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && cd ../.. && pwd)"

# ── 1. Deploy MySQL ──────────────────────────────────────────────────────────
echo ">>> Creating namespaces (if not exist)..."
kubectl create namespace databases 2>/dev/null || true

echo ">>> Deploying MySQL (am-is-database → namespace: databases)..."
kubectl apply -f "$K8_ARTEFACTS_DIR/k8_deployments/am-is-database/mysql-deployment.yaml"

echo ">>> Deploying MySQL (am-control-plane → namespace: databases)..."
kubectl apply -f "$K8_ARTEFACTS_DIR/k8_deployments/am-control-plane/mysql-deployment.yaml"

# ── 2. Wait for MySQL pod to be ready ────────────────────────────────────────
echo ">>> Waiting for MySQL pod to be ready (namespace: databases)..."
kubectl wait --for=condition=ready pod \
  -l app=wso2-mysql \
  -n databases \
  --timeout=120s

# ── 3. Port-forward in background ────────────────────────────────────────────
echo ">>> Starting port-forward (svc/wso2-mysql 3306:3306 -n databases)..."
kubectl port-forward svc/wso2-mysql "$MYSQL_PORT:$MYSQL_PORT" -n databases &
PF_PID=$!
trap 'echo ">>> Stopping port-forward..."; kill "$PF_PID" 2>/dev/null || true' EXIT

# Wait until MySQL accepts connections
echo -n ">>> Waiting for MySQL to accept connections"
for i in $(seq 1 30); do
  if mysqladmin ping -h "$MYSQL_HOST" -P "$MYSQL_PORT" -u root -p"$MYSQL_ROOT_PASSWORD" \
      --connect-timeout=2 --silent 2>/dev/null; then
    echo " ready."
    break
  fi
  echo -n "."
  sleep 2
  if [ "$i" -eq 30 ]; then
    echo " timed out. Exiting."
    exit 1
  fi
done

# ── 4. Create databases, user, and grants ────────────────────────────────────
echo ">>> Creating databases and user..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u root -p"$MYSQL_ROOT_PASSWORD" \
  --get-server-public-key <<'SQL'

-- Drop existing databases for a clean re-run
DROP DATABASE IF EXISTS WSO2AM_DB_460;
DROP DATABASE IF EXISTS WSO2AM_SHARED_DB_460;
DROP DATABASE IF EXISTS WSO2_SHARED_DB_720;
DROP DATABASE IF EXISTS WSO2_IDENTITY_DB_720;
DROP DATABASE IF EXISTS AGENT_DB_720;

-- APIM 4.6 databases
CREATE DATABASE WSO2AM_DB_460;
CREATE DATABASE WSO2AM_SHARED_DB_460;
ALTER DATABASE WSO2AM_DB_460 CHARACTER SET latin1;
ALTER DATABASE WSO2AM_SHARED_DB_460 CHARACTER SET latin1;

-- IS 7.2 databases
CREATE DATABASE WSO2_SHARED_DB_720;
CREATE DATABASE WSO2_IDENTITY_DB_720;
CREATE DATABASE AGENT_DB_720;
ALTER DATABASE WSO2_IDENTITY_DB_720 CHARACTER SET latin1;
ALTER DATABASE WSO2_SHARED_DB_720 CHARACTER SET latin1;
ALTER DATABASE AGENT_DB_720 CHARACTER SET latin1;

-- User
USE mysql;
CREATE USER IF NOT EXISTS 'wso2carbon'@'%' IDENTIFIED BY 'wso2carbon';
ALTER USER 'wso2carbon'@'%' IDENTIFIED BY 'wso2carbon';

-- Grants
GRANT ALL PRIVILEGES ON WSO2AM_DB_460.*       TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2AM_SHARED_DB_460.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2_SHARED_DB_720.*   TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2_IDENTITY_DB_720.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON AGENT_DB_720.*         TO 'wso2carbon'@'%';
FLUSH PRIVILEGES;

SQL

# ── 5. Import APIM 4.6 schemas ───────────────────────────────────────────────
echo ">>> Importing APIM 4.6 shared DB schema..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u "$APIM_USER" -p"$APIM_PASSWORD" \
  --get-server-public-key \
  WSO2AM_SHARED_DB_460 < "$APIM_HOME/dbscripts/mysql.sql"

echo ">>> Importing APIM 4.6 DB schema..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u "$APIM_USER" -p"$APIM_PASSWORD" \
  --get-server-public-key \
  WSO2AM_DB_460 < "$APIM_HOME/dbscripts/apimgt/mysql.sql"

# ── 6. Import IS 7.2 schemas ─────────────────────────────────────────────────
echo ">>> Importing IS 7.2 identity DB schema..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u "$WSO2_USER" -p"$WSO2_PASSWORD" \
  --get-server-public-key \
  WSO2_IDENTITY_DB_720 < "$IS_SCRIPTS_DIR/identity/mysql.sql"

echo ">>> Importing IS 7.2 shared DB schema..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u "$WSO2_USER" -p"$WSO2_PASSWORD" \
  --get-server-public-key \
  WSO2_SHARED_DB_720 < "$IS_SCRIPTS_DIR/mysql.sql"

echo ">>> Importing IS 7.2 agent DB schema..."
mysql -h "$MYSQL_HOST" -P "$MYSQL_PORT" \
  -u "$WSO2_USER" -p"$WSO2_PASSWORD" \
  --get-server-public-key \
  AGENT_DB_720 < "$IS_SCRIPTS_DIR/identity/agent/mysql.sql"

echo ""
echo ">>> Done. All databases created and schemas imported."
echo ">>> Port-forward will stop when this script exits."

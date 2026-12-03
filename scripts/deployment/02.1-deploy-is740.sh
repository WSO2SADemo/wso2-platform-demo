#!/bin/bash
set -euo pipefail

# ========================================
# STEP 2.1: Deploy WSO2 Identity Server 7.4.0-SNAPSHOT — the demo's ONLY identity provider
#           (public hostname = credentials.json ngrok.domain; IS 7.3.0 and Asgardeo were removed
#           2026-11-19). Users/apps/roles/agents/orgs are NOT created here: run
#           scripts/wso2_component_configurations/setup-is-identity-resources.sh once IS is up.
#
# Idempotent — safe to re-run. Order of work:
#   a. MySQL: WSO2_SHARED_DB_is740 / WSO2_IDENTITY_DB_is740 / AGENT_DB_is740.
#      Kept as they are when their 7.4.0 marker tables exist. Otherwise (fresh cluster) — or with
#      RECREATE=1, which scales IS down and DISCARDS everything in it — they are (re)created empty
#      and loaded with the pack's own dbscripts (image_builders/is-arm-image-builder/
#      wso2is-7.4.0-SNAPSHOT/dbscripts, or the image's copy). migration/openid4vp-presentation.sql
#      is applied on every run (tables the pack's dbscripts lack).
#      History: until 2026-11-19 these DBs were a migrated COPY of IS 7.3.0's (*_720); the live
#      cluster's DBs still come from that copy.
#   b. Secrets (iam/wso2is740-keystore-secret):
#        wso2carbon.p12          = is740's own copy of the new_keys primary keystore (+ EC key for
#                                  OpenID4VP) — the chart's encryption.key decrypts the secrets
#                                  stored in the DBs with it, so never swap it on a live install
#        wso2is740-tls.p12       = generic_keystores_secrets/is740 (TLS only, SAN is740.demo.choreolabs.com)
#        client-truststore.p12   = new_keys + the is740 cert (IS calls its own hostname in-cluster)
#      iam/is740-tls (ingress) is created from the is740 cert if missing; step 15 swaps in mkcert.
#   c. helm upgrade --install wso2is740 (k8_deployments/kubernetes-is-7.4.0,
#      image ramilu90/wso2is-arm:7.4.0-SNAPSHOT from image_builders/is-arm-image-builder/Dockerfile.is740).
#   d. Service patch (443 -> 9443).
#   e. CoreDNS: the IS hostname(s) -> the IS 7.4.0 Service ClusterIP.
#   f. APIM (apim-aio) trusts the is740 cert: imported into the LIVE apim-keystore-secret
#      client-truststore.jks (it differs from new_keys/ — never overwritten from the repo) and
#      into new_keys/client-truststore.{jks,p12}; APIM is restarted ONLY if the import changed it.
#   g. Step 15 (mkcert) so https://is740.demo.choreolabs.com is trusted by the browser.
#
# Not done here: /etc/hosts (needs sudo — the command is printed at the end).
# ========================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHART_DIR="$ROOT_DIR/k8_deployments/kubernetes-is-7.4.0"
MIGRATION_DIR="$CHART_DIR/migration"
KEYS_DIR="$ROOT_DIR/generic_keystores_secrets/apim/new_keys"
IS740_KEYS_DIR="$ROOT_DIR/generic_keystores_secrets/is740"
# Primary keystore: is740's own copy (new_keys RSA wso2carbon + EC wso2carbon_ec for OpenID4VP request
# signing, generic_keystores_secrets/is740/key_gen_ec.sh) when present, else the shared new_keys one.
# Fresh clone: both are gitignored — generate them (each script keeps an existing keystore)
[[ -f "$IS740_KEYS_DIR/wso2is740-tls.p12" ]] || "$IS740_KEYS_DIR/key_gen.sh"
[[ -f "$IS740_KEYS_DIR/wso2carbon.p12" || ! -f "$KEYS_DIR/wso2carbon.p12" ]] || "$IS740_KEYS_DIR/key_gen_ec.sh"
PRIMARY_KS="$IS740_KEYS_DIR/wso2carbon.p12"; [[ -f "$PRIMARY_KS" ]] || PRIMARY_KS="$KEYS_DIR/wso2carbon.p12"
NS=iam
RELEASE=wso2is740
SVC=wso2is740-identity-server
# IS's hostname = credentials.json ngrok.domain (the public ngrok domain since 2026-10-04), default
# is740.demo.choreolabs.com. values.yaml only has the __IS740_HOST__ placeholder; the helm upgrade below sets
# deployment.ingress.hostName from $HOST.
source "$ROOT_DIR/scripts/lib/render-values.sh"
HOST=$(is740_host "$ROOT_DIR/credentials.json")
LEGACY_HOST=is740.demo.choreolabs.com   # still mapped in CoreDNS so in-cluster callers of the old name keep working
# Every later script reads IS's URL from credentials.json IdentityServer740.baseUrl: keep it = the public hostname
# (a fresh credentials.json has no baseUrl yet — nothing else writes it).
if [[ "$(jq -r '.IdentityServer740.baseUrl // empty' "$ROOT_DIR/credentials.json")" != "https://$HOST" ]]; then
  _t=$(mktemp); jq --arg u "https://$HOST" '.IdentityServer740.baseUrl = $u' "$ROOT_DIR/credentials.json" > "$_t" && mv "$_t" "$ROOT_DIR/credentials.json"
  echo "credentials.json IdentityServer740.baseUrl = https://$HOST"
fi
IS_IMAGE="ramilu90/wso2is-arm:7.4.0-SNAPSHOT"
IS_HOME_IN_IMAGE=/home/wso2carbon/wso2is-7.4.0-SNAPSHOT
SNAPSHOT_DBSCRIPTS="$ROOT_DIR/image_builders/is-arm-image-builder/wso2is-7.4.0-SNAPSHOT/dbscripts"
APIM_NS=apim-aio
APIM_DEPLOY=aio-wso2am-all-in-one-am-deployment-1
BACKUP_DIR="$HOME/k8s-backups/is740-$(date +%Y%m%d-%H%M%S)"
RECREATE="${RECREATE:-0}"
# -|db|marker table that only the 7.4.0 schema has|which dbscripts
DB_SETS=(
  "-|WSO2_SHARED_DB_is740|UM_ORG_GOVERNANCE_POLICY|shared"
  "-|AGENT_DB_is740|UM_ORG_USER_ASSOCIATION|agent"
  "-|WSO2_IDENTITY_DB_is740|CM_PURPOSE_VERSION_PROPERTY|identity"
)

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

echo "================================================"
echo "2.1 Deploying WSO2 Identity Server 7.4.0-SNAPSHOT ($HOST)"
echo "================================================"

TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
docker image inspect "$IS_IMAGE" >/dev/null 2>&1 || docker pull "$IS_IMAGE" >/dev/null 2>&1 \
  || fail "$IS_IMAGE not in the local (colima) docker and the pull failed — build it: cd image_builders/is-arm-image-builder && docker build -f Dockerfile.is740 -t $IS_IMAGE ."
[[ -f "$IS740_KEYS_DIR/wso2is740-tls.p12" ]] || fail "missing $IS740_KEYS_DIR/wso2is740-tls.p12 — run $IS740_KEYS_DIR/key_gen.sh"

# ── a. MySQL ────────────────────────────────────────────────────────────────
mysql_root() {  # [db] ; SQL on stdin ; prints output (errors included)
  kubectl exec -i -n databases deploy/wso2-mysql -- \
    sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N ${1:-} 2>&1 | { grep -v 'Using a password' || true; }" || true
}
table_exists() {  # db table -> 0/1
  echo "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$1' AND table_name='$2';" | mysql_root | tail -1
}
schema_present() {
  local s src dst marker f
  for s in "${DB_SETS[@]}"; do
    IFS='|' read -r src dst marker f <<<"$s"
    [[ "$(table_exists "$dst" "$marker")" == 1 ]] || return 1
  done
}
snapshot_sql() {  # path relative to dbscripts/
  if [[ -f "$SNAPSHOT_DBSCRIPTS/$1" ]]; then cat "$SNAPSHOT_DBSCRIPTS/$1"
  else docker run --rm --entrypoint cat "$IS_IMAGE" "$IS_HOME_IN_IMAGE/dbscripts/$1"; fi
}
create_fresh_schema() {  # empty *_is740 DBs + the pack's own 7.4.0-SNAPSHOT dbscripts
  local s src dst marker f out
  for s in "${DB_SETS[@]}"; do
    IFS='|' read -r src dst marker f <<<"$s"
    log "Creating $dst from the 7.4.0-SNAPSHOT dbscripts"
    echo "DROP DATABASE IF EXISTS \`$dst\`; CREATE DATABASE \`$dst\` CHARACTER SET latin1; GRANT ALL PRIVILEGES ON \`$dst\`.* TO 'wso2carbon'@'%'; FLUSH PRIVILEGES;" | mysql_root >/dev/null
    case "$f" in
      shared)   out=$(snapshot_sql mysql.sql | mysql_root "$dst") ;;
      agent)    out=$(snapshot_sql identity/agent/mysql.sql | mysql_root "$dst") ;;
      identity) out=$({ snapshot_sql identity/mysql.sql; snapshot_sql consent/mysql.sql; } | mysql_root "$dst") ;;
    esac
    grep -q '^ERROR' <<<"$out" && fail "creating the $dst schema failed: $out"
  done
  ok "Fresh 7.4.0-SNAPSHOT schema created — run setup-is-identity-resources.sh once IS is up"
}

log "a. Databases"
if [[ "$RECREATE" == 1 ]]; then
  warn "RECREATE=1: dropping and re-creating the *_is740 DBs — EVERYTHING in IS is discarded"
  kubectl scale deployment/$SVC -n "$NS" --replicas=0 >/dev/null 2>&1 && kubectl rollout status deployment/$SVC -n "$NS" --timeout=120s >/dev/null 2>&1 || true
  create_fresh_schema
elif schema_present; then
  ok "*_is740 DBs present — keeping them (RECREATE=1 to start from an empty IS)"
else
  create_fresh_schema
fi
# OpenID4VP presentation tables: used by the presentation dropins but missing from the pack's
# dbscripts (so NOT part of the fresh-schema verification above). Additive + idempotent, so it
# runs on every deploy. Drop once the official 7.4.0 dbscripts create them.
out=$(mysql_root WSO2_IDENTITY_DB_is740 < "$MIGRATION_DIR/openid4vp-presentation.sql")
grep -q '^ERROR' <<<"$out" && fail "migration/openid4vp-presentation.sql failed: $out"
ok "OpenID4VP presentation tables present (migration/openid4vp-presentation.sql)"

# ── b. Secrets ──────────────────────────────────────────────────────────────
log "b. Secrets"
keytool -importkeystore -srckeystore "$KEYS_DIR/client-truststore.p12" -srcstoretype PKCS12 -srcstorepass wso2carbon \
  -destkeystore "$TMPD/client-truststore.p12" -deststoretype PKCS12 -deststorepass wso2carbon -noprompt >/dev/null 2>&1
keytool -delete -alias is740 -keystore "$TMPD/client-truststore.p12" -storepass wso2carbon >/dev/null 2>&1 || true
keytool -importcert -alias is740 -file "$IS740_KEYS_DIR/is740-tls.pem" -keystore "$TMPD/client-truststore.p12" \
  -storetype PKCS12 -storepass wso2carbon -noprompt >/dev/null 2>&1
want_sha() { cat "$PRIMARY_KS" "$IS740_KEYS_DIR/wso2is740-tls.p12" "$IS740_KEYS_DIR/is740-tls.pem" | shasum -a 256 | cut -d' ' -f1; }
LIVE_SHA=$(kubectl get secret wso2is740-keystore-secret -n "$NS" -o jsonpath='{.metadata.annotations.is740/source-sha}' 2>/dev/null || true)
KEYSTORE_CHANGED=0
if [[ "$LIVE_SHA" != "$(want_sha)" ]]; then
  # delete+create, not apply: apply's last-applied annotation would carry the whole truststore
  # and exceed the 256 KiB annotation limit
  kubectl delete secret wso2is740-keystore-secret -n "$NS" --ignore-not-found >/dev/null
  kubectl create secret generic wso2is740-keystore-secret -n "$NS" \
    --from-file=wso2carbon.p12="$PRIMARY_KS" \
    --from-file=wso2is740-tls.p12="$IS740_KEYS_DIR/wso2is740-tls.p12" \
    --from-file=client-truststore.p12="$TMPD/client-truststore.p12" >/dev/null
  kubectl annotate secret wso2is740-keystore-secret -n "$NS" is740/source-sha="$(want_sha)" --overwrite >/dev/null
  KEYSTORE_CHANGED=1
  ok "wso2is740-keystore-secret synced"
fi
if ! kubectl get secret is740-tls -n "$NS" >/dev/null 2>&1; then
  openssl pkcs12 -in "$IS740_KEYS_DIR/wso2is740-tls.p12" -nocerts -nodes -passin pass:wso2carbon -out "$TMPD/k" 2>/dev/null
  kubectl create secret tls is740-tls -n "$NS" --cert="$IS740_KEYS_DIR/is740-tls.pem" --key="$TMPD/k" >/dev/null
  ok "Created is740-tls (self-signed; step 15 replaces it with the mkcert one)"
fi

# ── c. Helm ─────────────────────────────────────────────────────────────────
log "c. helm upgrade --install $RELEASE"
EXISTED=0; kubectl get deployment/$SVC -n "$NS" >/dev/null 2>&1 && EXISTED=1
# Super-org SMTP sender ([output_adapter.email], only configurable in deployment.toml): credentials.json
# IdentityServer740.smtp (gitignored — values.yaml is committed and keeps it disabled/empty).
SMTP_ARGS=()
CREDS="$ROOT_DIR/credentials.json"
if [[ -f "$CREDS" && "$(jq -r '.IdentityServer740.smtp.enabled // false' "$CREDS")" == true ]]; then
  P=deploymentToml.outputAdapter.email
  for k in fromAddress authType username password hostname signature; do
    SMTP_ARGS+=(--set-string "$P.$k=$(jq -r ".IdentityServer740.smtp.$k // \"\"" "$CREDS")")
  done
  for k in port enableStartTls enableAuthentication; do
    SMTP_ARGS+=(--set "$P.$k=$(jq -r ".IdentityServer740.smtp.$k" "$CREDS")")
  done
  SMTP_ARGS+=(--set "$P.enabled=true")
  log "SMTP sender: $(jq -r '.IdentityServer740.smtp.hostname + ":" + (.IdentityServer740.smtp.port|tostring)' "$CREDS")"
fi
# Super admin: credentials.json IdentityServer740.admin (IS is public on ngrok — never the chart's admin:admin).
# The chart only uses it to CREATE the account on a fresh database; changing it later is done on the live
# user (SCIM PATCH) + credentials.json, see scripts/wso2_component_configurations/rotate-is-admin-password.sh.
ADMIN_ARGS=()
# Fresh install: no password yet, or still the credentials.json_example placeholder ("<strong password: …>",
# whose ", " also breaks helm --set-string) → generate a strong one and save it (2026-12-01).
if [[ -f "$CREDS" ]]; then
  CUR_PW=$(jq -r '.IdentityServer740.admin.password // empty' "$CREDS")
  if [[ -z "$CUR_PW" || "$CUR_PW" == "<"* ]]; then
    NEW_PW="Is$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 18)@9"
    t=$(mktemp); jq --arg p "$NEW_PW" '.IdentityServer740.admin.password = $p | .IdentityServer740.admin.username = (.IdentityServer740.admin.username // "admin")' "$CREDS" > "$t" && mv "$t" "$CREDS" && chmod 600 "$CREDS"
    ok "Generated a strong IS super admin password → credentials.json IdentityServer740.admin.password"
  fi
fi
if [[ -f "$CREDS" && -n "$(jq -r '.IdentityServer740.admin.password // empty' "$CREDS")" ]]; then
  ADMIN_ARGS=(--set-string "deploymentToml.superAdmin.username=$(jq -r '.IdentityServer740.admin.username // "admin"' "$CREDS")"
              --set-string "deploymentToml.superAdmin.password=$(jq -r '.IdentityServer740.admin.password' "$CREDS")")
else warn "credentials.json has no IdentityServer740.admin.password — IS starts with the chart default admin:admin; change it right after (rotate-is-admin-password.sh)"; fi
helm upgrade --install "$RELEASE" "$CHART_DIR" -n "$NS" -f "$CHART_DIR/values.yaml" --set-string "deployment.ingress.hostName=$HOST" ${SMTP_ARGS[@]+"${SMTP_ARGS[@]}"} ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"} >/dev/null
kubectl scale deployment/$SVC -n "$NS" --replicas=1 >/dev/null
# The keystore is mounted via subPath, which never hot-updates — restart an EXISTING pod to pick it up.
[[ "$KEYSTORE_CHANGED" == 1 && "$EXISTED" == 1 ]] && kubectl rollout restart deployment/$SVC -n "$NS" >/dev/null

# ── d. Service patch ────────────────────────────────────────────────────────
kubectl patch svc $SVC -n "$NS" --patch-file "$CHART_DIR/patch-iam-service.yaml" >/dev/null
ok "Service patched (ports 9443 + 443)"

# ── e. CoreDNS: is740.demo.choreolabs.com -> IS 7.4.0 Service ClusterIP ────────────────
IS_IP=$(kubectl get svc $SVC -n "$NS" -o jsonpath='{.spec.clusterIP}')
# coredns-custom's choreolabs.server block answers only the demo.choreolabs.com zone, so *.demo.choreolabs.com
# names go there (the entry is added before the block's fallthrough)
# and any other public name (the ngrok domain) gets its own one-name zone block (is740-public.server).
for DNS_HOST in $(printf "%s\n" "$HOST" "$LEGACY_HOST" | sort -u | grep -E '(^|\.)demo\.choreolabs\.com$'); do
  DNS_JSON=$(kubectl get cm coredns-custom -n kube-system -o json | python3 -c '
import json,sys,re
ip,host=sys.argv[1],sys.argv[2]
entry="        %s %s   # IS 7.4.0 Service ClusterIP (02.1-deploy-is740.sh)" % (ip,host)
cm=json.load(sys.stdin)
pat=re.compile(r"^\s*\S+\s+"+re.escape(host)+r"(\s.*)?$")
changed=False
for k,v in cm["data"].items():
    lines=v.split("\n")
    hits=[i for i,l in enumerate(lines) if pat.match(l)]
    if hits:
        new=[l for i,l in enumerate(lines) if i not in hits[1:]]
        new[hits[0]]=entry
    else:
        new=[]
        for l in lines:
            if l.strip()=="fallthrough":
                new.append(entry)
            new.append(l)
    if new!=lines:
        cm["data"][k]="\n".join(new); changed=True
if not changed:
    print("unchanged"); sys.exit()
for m in ("resourceVersion","uid","creationTimestamp","managedFields","annotations"): cm["metadata"].pop(m,None)
print(json.dumps(cm))' "$IS_IP" "$DNS_HOST")
  if [[ "$DNS_JSON" == "unchanged" ]]; then
    ok "CoreDNS already maps $DNS_HOST -> $IS_IP"
  else
    echo "$DNS_JSON" | kubectl replace -f - >/dev/null
    kubectl rollout restart deployment coredns -n kube-system >/dev/null
    kubectl rollout status deployment coredns -n kube-system --timeout=90s >/dev/null
    ok "CoreDNS: $DNS_HOST -> $IS_IP (IS 7.4.0 Service)"
  fi

done

if [[ ! "$HOST" =~ (^|\.)demo\.choreolabs\.com$ ]]; then
  # No fallthrough: the zone holds only this name, so AAAA gets an empty answer instead of ngrok's
  # public IPv6 (pods must never leave the cluster to reach IS).
  ZONE_BLOCK="$HOST:53 {
    errors
    cache 30
    hosts {
        $IS_IP $HOST   # IS 7.4.0 Service ClusterIP (02.1-deploy-is740.sh)
    }
}"
  if [[ "$(kubectl get cm coredns-custom -n kube-system -o jsonpath='{.data.is740-public\.server}')" == "$ZONE_BLOCK" ]]; then
    ok "CoreDNS already maps $HOST -> $IS_IP (own zone)"
  else
    kubectl get cm coredns-custom -n kube-system -o json \
      | jq --arg b "$ZONE_BLOCK" '.data["is740-public.server"]=$b | del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.managedFields,.metadata.annotations)' \
      | kubectl replace -f - >/dev/null
    kubectl rollout restart deployment coredns -n kube-system >/dev/null
    kubectl rollout status deployment coredns -n kube-system --timeout=90s >/dev/null
    ok "CoreDNS: $HOST -> $IS_IP (own zone block is740-public.server)"
  fi
fi

# Wait only now: d/e run while IS boots, because e restarts CoreDNS — an IS that is already serving
# would hit UnknownHostException for MySQL during that restart, and the AGENT user store's JDBC
# circuit breaker then stays open for 2 min (SCIM /Users and /Agents 500; hit 2026-10-03).
log "Waiting for IS 7.4.0 to become ready (~3-5 min)..."
kubectl rollout status deployment/$SVC -n "$NS" --timeout=900s || {
  warn "IS 7.4.0 not ready yet. Check: kubectl logs -f deployment/$SVC -n $NS"
  exit 1
}
ok "IS 7.4.0 is ready"

# ── f. APIM trusts the is740 cert ───────────────────────────────────────────
log "f. APIM truststore"
add_to_store() {  # store type -> 0 if it changed
  local store=$1 type=$2 have
  have=$(keytool -exportcert -alias is740 -keystore "$store" -storetype "$type" -storepass wso2carbon -rfc 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null || true)
  [[ "$have" == "$(openssl x509 -in "$IS740_KEYS_DIR/is740-tls.pem" -noout -fingerprint -sha256)" ]] && return 1
  keytool -delete -alias is740 -keystore "$store" -storetype "$type" -storepass wso2carbon >/dev/null 2>&1 || true
  keytool -importcert -alias is740 -file "$IS740_KEYS_DIR/is740-tls.pem" -keystore "$store" -storetype "$type" -storepass wso2carbon -noprompt >/dev/null 2>&1
}
add_to_store "$KEYS_DIR/client-truststore.jks" JKS && ok "is740 cert added to new_keys/client-truststore.jks" || true
add_to_store "$KEYS_DIR/client-truststore.p12" PKCS12 && ok "is740 cert added to new_keys/client-truststore.p12" || true
APIM_CHANGED=0
if kubectl get secret apim-keystore-secret -n "$APIM_NS" >/dev/null 2>&1; then
  kubectl get secret apim-keystore-secret -n "$APIM_NS" -o jsonpath='{.data.client-truststore\.jks}' | base64 -d > "$TMPD/apim-ts.jks"
  if add_to_store "$TMPD/apim-ts.jks" JKS; then
    mkdir -p "$BACKUP_DIR"
    kubectl get secret apim-keystore-secret -n "$APIM_NS" -o yaml > "$BACKUP_DIR/apim-keystore-secret.yaml"; chmod 600 "$BACKUP_DIR/apim-keystore-secret.yaml"
    kubectl get secret apim-keystore-secret -n "$APIM_NS" -o json \
      | jq --arg ts "$(base64 < "$TMPD/apim-ts.jks" | tr -d '\n')" '.data["client-truststore.jks"]=$ts | del(.metadata.resourceVersion,.metadata.uid,.metadata.creationTimestamp,.metadata.managedFields)' \
      | kubectl replace -f - >/dev/null
    APIM_CHANGED=1
    ok "is740 cert added to the live $APIM_NS/apim-keystore-secret (backup: $BACKUP_DIR)"
  else
    ok "APIM already trusts the is740 cert"
  fi
fi
if [[ "$APIM_CHANGED" == 1 ]] && kubectl get deployment "$APIM_DEPLOY" -n "$APIM_NS" >/dev/null 2>&1; then
  log "Restarting APIM ($APIM_DEPLOY) to load the truststore (~3-5 min)..."
  kubectl rollout restart deployment "$APIM_DEPLOY" -n "$APIM_NS" >/dev/null
  kubectl rollout status deployment "$APIM_DEPLOY" -n "$APIM_NS" --timeout=900s >/dev/null || warn "APIM not ready yet — check it"
  ok "APIM restarted"
  warn "If Platform Gateway APIs now return 503: scripts/deployment/fix-platform-gw-after-restart.sh"
fi

# ── g. Browser-trusted TLS ──────────────────────────────────────────────────
if command -v mkcert >/dev/null 2>&1 && [[ -f "$(mkcert -CAROOT)/rootCA.pem" ]]; then
  log "g. Applying mkcert TLS (step 15)"
  "$SCRIPT_DIR/15-setup-trusted-ingress-tls.sh" apply || warn "step 15 failed — re-run it by hand"
else
  warn "mkcert not set up — $HOST keeps its self-signed cert in the browser"
fi

echo ""
echo "IS 7.4.0-SNAPSHOT deployed."
echo "  Console : https://$HOST/console   (admin / credentials.json IdentityServer740.admin.password)"
echo "  In-cluster $HOST -> $IS_IP (IS 7.4.0 Service, is740 TLS cert)"
grep -qE "^[^#]*[[:space:]]$HOST([[:space:]]|$)" /etc/hosts \
  || echo "  /etc/hosts: sudo sed -i '' '/^127\.0\.0\.1.*[[:space:]]is\.demo\.choreolabs\.com/ s/\$/ $HOST/' /etc/hosts"
echo "Next: scripts/wso2_component_configurations/setup-is-identity-resources.sh (users, apps, roles, agents, orgs)"

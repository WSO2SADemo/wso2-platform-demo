#!/usr/bin/env bash
# audit-usecase.sh <usecase-id> [--files]
#
# Read-only. Searches every product for anything that belongs to the use case, by the manifest's
# audit.terms (case-insensitive substrings, e.g. "insur", "insu_") plus the exact names its identity.json
# and manifest list. Each hit is printed as
#   HIT     <where>  <what>      — should not exist while the use case is torn down
#   KEPT    <where>  <what>      — matches audit.keep (kept on purpose: issuer holders, cached ICP ids, ...)
# Use it after teardown-usecase.sh: a clean platform has 0 HITs. While the use case is deployed the HITs
# are simply its artefacts.
#   --files  also lists non-comment lines in the shared platform scripts/values that mention the terms
#
# Covers: IS (apps, roles, groups, users, agents, API resources + scopes, orgs, connections, presentation
# definitions), APIM (APIs, MCP servers, scopes, DevPortal apps, API products), AI Workspace (projects,
# LLM/MCP proxies), API Portal, Kubernetes (object names + ConfigMap data), Helm values, MySQL, ICP (if
# running), credentials.json key paths.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id> [--files]}; FILES=0; [[ "${2:-}" == --files ]] && FILES=1
M=$(uc_manifest "$UC"); I="$(uc_dir "$UC")/identity.json"

# terms: manifest audit.terms + exact names from identity.json / manifest
TERMS=$(jq -r '.audit.terms // [] | .[]' "$M")
EXACT=$( { [[ -f "$I" ]] && jq -r '[.applications[]?.name, .roles[]?.name, .groups[]?.name, .users[]?.username, .agents[]?.displayName,
            .apiResources[]?.identifier, (.apimSharedScopes // [])[][0], .b2b.organizations[]?.name] | .[]' "$I";
           jq -r '[.apim.apis[]?, .apim.mcpServers[]?, .apim.devportalApps[]?, .apiPortal.apis[]?, .apiPortal.mcpServers[]?,
            (.aiWorkspace.proxyKeys // {} | keys[] | select(startswith("_")|not)), .databases.mysql[]?] | .[]' "$M"; } | sort -u)
KEEP=$(jq -r '.audit.keep // [] | .[]' "$M")
HITS=0; KEPT=0

TF=$(mktemp); EF=$(mktemp); trap 'papi_close; rm -f "$RESP" "$TF" "$EF"' EXIT
grep -v '^$' <<<"$TERMS" > "$TF"; grep -v '^$' <<<"$EXACT" > "$EF"
kept() {  # "<where> <what>" -> 0 if it matches an audit.keep glob
  local k; while IFS= read -r k; do [[ -n "$k" ]] && [[ "$1" == $k ]] && return 0; done <<<"$KEEP"; return 1
}
# lines WHERE NEWLINE-LIST: one grep pass for the terms (substring, case-insensitive) and the exact names
lines() {
  local where=$1 h
  [[ -z "${2//[[:space:]]/}" ]] && return 0
  while IFS= read -r h; do
    [[ -z "$h" ]] && continue
    if kept "$where $h"; then KEPT=$((KEPT+1)); printf '  %-5s %-22s %s\n' KEPT "$where" "$h"
    else HITS=$((HITS+1)); printf '  %-5s %-22s %s\n' HIT "$where" "$h"; fi
  done < <({ [[ -s "$TF" ]] && grep -i -F -f "$TF" <<<"$2"; [[ -s "$EF" ]] && grep -x -F -f "$EF" <<<"$2"; } | sort -u)
}

echo "Audit for use case '$UC' (terms: $(tr '\n' ' ' <<<"$TERMS"))"

echo "IS 7.4.0 (carbon.super)"
CODE=$(is_http GET "/api/server/v1/applications?limit=500");              lines is-app        "$(jq -r '.applications[]?.name' "$RESP")"
CODE=$(is_http GET "/scim2/v2/Roles?count=1000");                          lines is-role       "$(jq -r '.Resources[]?.displayName' "$RESP")"
CODE=$(is_http GET "/scim2/Groups?count=1000&excludedAttributes=members"); lines is-group      "$(jq -r '.Resources[]?.displayName' "$RESP")"
CODE=$(is_http GET "/scim2/Users?count=1000&attributes=userName");         lines is-user       "$(jq -r '.Resources[]?.userName' "$RESP")"
CODE=$(is_http GET "/scim2/Agents?count=500");                             lines is-agent      "$(jq -r '.Resources[]?["urn:scim:wso2:agent:schema"].DisplayName' "$RESP")"
CODE=$(is_http GET "/api/server/v1/api-resources?limit=1000"); AR=$(cat "$RESP")
lines is-api-resource "$(jq -r '.apiResources[]?|select(.type=="BUSINESS" or .type=="MCP")|.identifier' <<<"$AR")"
for rid in $(jq -r '.apiResources[]?|select(.type=="BUSINESS" or .type=="MCP")|.id' <<<"$AR"); do
  CODE=$(is_http GET "/api/server/v1/api-resources/$rid"); lines "is-scope($(jq -r .identifier "$RESP"))" "$(jq -r '.scopes[]?.name' "$RESP")"
done
CODE=$(is_http GET "/api/server/v1/organizations?limit=100");              lines is-org        "$(jq -r '.organizations[]?.name' "$RESP")"
CODE=$(is_http GET "/api/server/v1/identity-providers?limit=100");         lines is-connection "$(jq -r '.identityProviders[]?.name' "$RESP")"
CODE=$(is_http GET "/api/server/v1/presentation-definitions"); [[ "$CODE" == 200 ]] || CODE=$(is_http GET "/api/server/v1/openid4vp/presentation-definitions");   lines is-presentation-def "$(jq -r '.presentationDefinitions[]?.identifier' "$RESP")"
for iss in $(ls "$ROOT_DIR"/vc_issuers 2>/dev/null); do
  isf="$ROOT_DIR/vc_issuers/$iss/issuer.json"; ten=$(jq -r .tenant.domain "$isf"); ck=$(jq -r '.tenant.credentialsKey // .tenant.domain' "$isf")
  a=$(cred ".IdentityServer740.$ck.admin.username"); p=$(cred ".IdentityServer740.$ck.admin.password"); [[ -z "$a" ]] && continue
  curl -s -o "$RESP" -u "$a@$ten:$p" "$IS_URL/t/$ten/scim2/Users?count=1000&attributes=userName"
  lines "issuer($iss)-user" "$(jq -r '.Resources[]?.userName' "$RESP" 2>/dev/null)"
done

echo "APIM AIO"
CODE=$(apim_http GET "/api/am/publisher/v4/apis?limit=500");          lines apim-api       "$(jq -r '.list[]?.name' "$RESP")"
CODE=$(apim_http GET "/api/am/publisher/v4/mcp-servers?limit=200");   lines apim-mcp       "$(jq -r '.list[]?.name' "$RESP")"
CODE=$(apim_http GET "/api/am/publisher/v4/api-products?limit=200");  lines apim-product   "$(jq -r '.list[]?.name' "$RESP")"
CODE=$(apim_http GET "/api/am/publisher/v4/scopes?limit=500");        lines apim-scope     "$(jq -r '.list[]?.name' "$RESP")"
CODE=$(apim_http GET "/api/am/devportal/v3/applications?limit=200");  lines apim-app       "$(jq -r '.list[]?.name' "$RESP")"

echo "AI Workspace"
CODE=$(papi_http GET "/projects"); PROJ=$(jq -r '(.list // .)[]?.id' "$RESP" 2>/dev/null)
lines aiws-project "$PROJ"
for pr in $PROJ; do
  for kind in llm-proxies mcp-proxies; do
    CODE=$(papi_http GET "/$kind?projectId=$pr")
    lines "aiws-$kind($pr)" "$(jq -r '(.list // .)[]?|"\(.id)"' "$RESP" 2>/dev/null)"
    lines "aiws-$kind-ctx($pr)" "$(jq -r '(.list // .)[]?|"\(.context)"' "$RESP" 2>/dev/null)"
  done
done

echo "API Portal"
if ap_open; then
  for k in apis mcp-servers; do CODE=$(ap_http GET "/$k?limit=100"); lines "portal-$k" "$(jq -r '(.list // .data // .)[]?.id' "$RESP" 2>/dev/null)"; done
else echo "  (no API Portal token — skipped)"; fi

echo "Kubernetes"
K=$(kubectl get deployments,statefulsets,services,ingresses,configmaps,secrets,cronjobs,jobs,pvc -A -o json 2>/dev/null)
for ns in $(jq -r '[.items[].metadata.namespace]|unique|.[]' <<<"$K" | grep -v -E '^(kube-system|kube-public|kube-node-lease)$'); do
  for kind in $(jq -r --arg n "$ns" '[.items[]|select(.metadata.namespace==$n)|.kind]|unique|.[]' <<<"$K"); do
    lines "k8s-$kind($ns)" "$(jq -r --arg n "$ns" --arg k "$kind" '.items[]|select(.metadata.namespace==$n and .kind==$k)|.metadata.name' <<<"$K" | grep -v '^sh.helm.release\|^kube-root-ca')"
  done
  for cm in $(jq -r --arg n "$ns" '.items[]|select(.metadata.namespace==$n and .kind=="ConfigMap" and .metadata.name!="kube-root-ca.crt")|.metadata.name' <<<"$K"); do
    lines "k8s-cm-data($ns/$cm)" "$(jq -r --arg n "$ns" --arg c "$cm" '.items[]|select(.metadata.namespace==$n and .kind=="ConfigMap" and .metadata.name==$c)|.data // {}|.[]' <<<"$K" | grep -v '^\s*#' | grep -o -E '[A-Za-z0-9_./:@-]+' | sort -u)"
  done
done
for r in $(helm list -A -q 2>/dev/null); do
  ns=$(helm list -A --filter "^$r\$" -o json | jq -r '.[0].namespace')
  lines "helm-values($ns/$r)" "$(helm get values "$r" -n "$ns" -o yaml 2>/dev/null | grep -v '^\s*#' | grep -o -i -E '[A-Za-z0-9_./:-]+' | sort -u)"
done

echo "MySQL"
lines mysql "$(kubectl exec -n databases deploy/wso2-mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -e "SELECT schema_name FROM information_schema.schemata; SELECT user FROM mysql.user"' 2>/dev/null)"

echo "ICP"
if icp_up; then
  T=$(curl -sk https://icp.demo.choreolabs.com/auth/login -H 'Content-Type: application/json' -d '{"username":"admin","password":"admin"}' | jq -r '.token // empty')
  lines icp-project "$(curl -sk https://icp.demo.choreolabs.com/graphql -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
    -d '{"query":"query { projects(orgId: 1) { items { handler } } }"}' | jq -r '.data.projects.items[]?.handler')"
else echo "  (ICP scaled to 0 — skipped)"; fi

echo "credentials.json"
lines credentials "$(jq -r 'paths(scalars) | map(tostring) | join(".")' "$CREDENTIALS_FILE" | sed -E 's/\.[0-9]+$//' | sort -u)"

if [[ $FILES == 1 ]]; then
  echo "Shared platform files (non-comment lines)"
  while IFS= read -r t; do [[ -z "$t" ]] && continue
    grep -rn -i -F -- "$t" "$ROOT_DIR/scripts/deployment" "$ROOT_DIR/scripts/wso2_component_configurations" "$ROOT_DIR/scripts/lib" \
      "$ROOT_DIR/scripts/usecase" 2>/dev/null | grep -v -E ':[0-9]+:\s*(#|//)' | sed "s|$ROOT_DIR/||; s/^/  FILE  /" | cut -c1-170
  done <<<"$TERMS"
fi

echo "------------------------------------------------"
echo "  $HITS HIT(s), $KEPT kept on purpose"
exit $(( HITS > 0 ? 1 : 0 ))

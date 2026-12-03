#!/usr/bin/env bash
# status-usecase.sh <usecase-id>
# Read-only: for every artefact use_cases/<id>/usecase.json lists, prints whether it exists right now
# (IS, APIM, AI Workspace, Kubernetes, MySQL). After a teardown everything should be "absent";
# after a deploy everything "present". Exit code = number of items in the minority state is NOT used;
# the summary line says "all present", "all absent" or "mixed".
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id>}
M=$(uc_manifest "$UC")
P=0; A=0
row() { if [[ $2 == 1 ]]; then P=$((P+1)); printf '  %-8s %-14s %s\n' present "$1" "$3"; else A=$((A+1)); printf '  %-8s %-14s %s\n' ABSENT "$1" "$3"; fi; }
has() { [[ -n "$1" ]] && echo 1 || echo 0; }
trap 'papi_close; rm -f "$RESP"' EXIT

echo "Use case '$UC' — active: $(uc_active || true)"
"$UC_LIB_DIR/check-identity.sh" "$UC" >/dev/null 2>&1 || echo "  [DRIFT] usecase.json identity lists differ from identity.json — run scripts/usecase/check-identity.sh $UC"
echo "IS 7.4.0"
for app in $(mfl "$UC" '.identity.applications'); do CODE=$(is_http GET "/api/server/v1/applications?filter=$(enc "name eq $app")"); row app "$(has "$(jq -r '.applications[0].id // empty' "$RESP")")" "$app"; done
for r in $(mfl "$UC" '.identity.roles'); do CODE=$(is_http GET "/scim2/v2/Roles?filter=$(enc "displayName eq $r")"); row role "$(has "$(jq -r '.Resources[0].id // empty' "$RESP")")" "$r"; done
CODE=$(is_http GET "/scim2/Agents?count=500"); AG=$(cat "$RESP")
while IFS= read -r a; do [[ -z "$a" ]] && continue; row agent "$(has "$(jq -r --arg d "$a" '[.Resources[]?|select(.["urn:scim:wso2:agent:schema"].DisplayName==$d)][0].id // empty' <<<"$AG")")" "$a"; done < <(mfl "$UC" '.identity.agents')
for g in $(mfl "$UC" '.identity.groups'); do CODE=$(is_http GET "/scim2/Groups?filter=$(enc "displayName eq $g")"); row group "$(has "$(jq -r '.Resources[0].id // empty' "$RESP")")" "$g"; done
for u in $(mfl "$UC" '.identity.users'); do CODE=$(is_http GET "/scim2/Users?filter=$(enc "userName eq $u")"); row user "$(has "$(jq -r '.Resources[0].id // empty' "$RESP")")" "$u"; done
for i in $(mfl "$UC" '.identity.apiResources'); do CODE=$(is_http GET "/api/server/v1/api-resources?filter=$(enc "identifier eq $i")"); row api-resource "$(has "$(jq -r '.apiResources[0].id // empty' "$RESP")")" "$i"; done
while IFS= read -r o; do [[ -z "$o" ]] && continue; CODE=$(is_http GET "/api/server/v1/organizations?filter=$(enc "name eq $o")"); row org "$(has "$(jq -r '.organizations[0].id // empty' "$RESP")")" "$o"; done < <(mfl "$UC" '.identity.organizations')

echo "APIM AIO"
CODE=$(apim_http GET "/api/am/publisher/v4/apis?limit=200"); APIS=$(cat "$RESP")
for a in $(mfl "$UC" '.apim.apis'); do row api "$(has "$(jq -r --arg n "$a" '[.list[]?|select(.name==$n)][0].id // empty' <<<"$APIS")")" "$a"; done
CODE=$(apim_http GET "/api/am/publisher/v4/mcp-servers?limit=100"); MC=$(cat "$RESP")
for a in $(mfl "$UC" '.apim.mcpServers'); do row mcp-server "$(has "$(jq -r --arg n "$a" '[.list[]?|select(.name==$n)][0].id // empty' <<<"$MC")")" "$a"; done
CODE=$(apim_http GET "/api/am/publisher/v4/scopes?limit=200"); SC=$(cat "$RESP")
for a in $(mfl "$UC" '.apim.sharedScopes'); do row scope "$(has "$(jq -r --arg n "$a" '[.list[]?|select(.name==$n)][0].id // empty' <<<"$SC")")" "$a"; done
CODE=$(apim_http GET "/api/am/devportal/v3/applications?limit=200"); DA=$(cat "$RESP")
for a in $(mfl "$UC" '.apim.devportalApps'); do row devportal-app "$(has "$(jq -r --arg n "$a" '[.list[]?|select(.name==$n)][0].applicationId // empty' <<<"$DA")")" "$a"; done

echo "API Portal"
if ap_open; then
  for kind in apis mcp-servers; do key=$([[ $kind == apis ]] && echo apis || echo mcpServers)
    for id in $(mfl "$UC" ".apiPortal.$key"); do CODE=$(ap_http GET "/$kind/$id"); row portal-${kind%s} "$([[ $CODE == 200 ]] && echo 1 || echo 0)" "$id"; done
  done
else echo "  (no API Portal token — skipped)"; fi

echo "AI Workspace (project $(jq -r .aiWorkspace.project "$M"))"
PROJECT=$(jq -r '.aiWorkspace.project' "$M")
for kind in llm-proxies mcp-proxies; do
  CODE=$(papi_http GET "/$kind?projectId=$PROJECT")
  ids=$(jq -r '(.list // .)[]?.id' "$RESP" 2>/dev/null)
  for id in $(jq -r '.aiWorkspace.proxyKeys|keys[]|select(startswith("_")|not)' "$M") $( [[ $kind == mcp-proxies ]] && echo customer-employee-mcp-server ); do
    [[ $kind == llm-proxies && $id == customer-employee-mcp-server ]] && continue
    [[ $kind == mcp-proxies && $id != customer-employee-mcp-server ]] && continue
    grep -qx "$id" <<<"$ids" && row ${kind%-proxies}-proxy 1 "$id" || row ${kind%-proxies}-proxy 0 "$id"
  done
done

echo "Kubernetes"
for ns in $(jq -r '.kubernetes|keys[]' "$M"); do
  for name in $(jq -r --arg n "$ns" '.kubernetes[$n].deployments // [] | .[]' "$M"); do
    r=$(kubectl get deploy "$name" -n "$ns" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
    kubectl get deploy "$name" -n "$ns" >/dev/null 2>&1 && row deploy 1 "$ns/$name (ready ${r:-0})" || row deploy 0 "$ns/$name"
  done
done
echo "MySQL"
for db in $(mfl "$UC" '.databases.mysql'); do
  n=$(kubectl exec -n databases deploy/wso2-mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N -e \"SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$db'\"" 2>/dev/null | tail -1)
  row database "$([[ $n == 1 ]] && echo 1 || echo 0)" "$db"
done

echo "------------------------------------------------"
if [[ $A == 0 ]]; then echo "  all present ($P)"; elif [[ $P == 0 ]]; then echo "  all absent ($A)"; else echo "  mixed: $P present, $A absent"; fi

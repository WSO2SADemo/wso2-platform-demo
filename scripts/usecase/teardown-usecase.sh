#!/usr/bin/env bash
# teardown-usecase.sh <usecase-id>      (DRY_RUN=1 to only print what would be removed)
#
# Removes everything a use case OWNS, as listed in use_cases/<id>/usecase.json, through the products'
# REST APIs. The shared platform (IS, APIM, gateways, AI Workspace, ICP, Temporal, API Portal, LLM
# providers, the platform apps/users in IS, VC issuer) stays installed and untouched.
#
# Order (traffic first, identity last, so nothing is left pointing at a deleted dependency):
#   0. export the AI Workspace project (snapshot-ai-workspace.sh) — hand-made proxies/policies survive
#   1. Kubernetes: integration + UI deployments/services/ingresses/configmaps/secrets
#   2. ICP (only if ICP is running): access control (SSO mappings, group-role mappings, groups, roles), the
#      project's integrations, the project; their cached ids/secrets are cleared from credentials.json in 7
#   3. APIM: subscriptions, DevPortal apps, APIs (also undeploys the Platform Gateway ones), MCP servers,
#      shared scopes
#   3b. API Portal: the entries listed in apiPortal (password-grant token as the IS admin)
#   4. AI Workspace: undeploy + delete the project's proxies (except aiWorkspace.retain), then the project
#   5. IS 7.4.0: B2B orgs, apps (and their app-audience roles), leftover roles, agents, groups, users,
#      use-case API resources and scopes
#   6. MySQL databases/users of the use case
#   7. credentials.json: use-case entries under IdentityServer740 (apps, agents, users, groups, orgs, roles,
#      API resources) + the manifest's credentials.remove paths
#      (backup first), useCase.active cleared
# Agent Manager is never touched: the user manages those registrations by hand (see agentManager._doc).
#
# Every step is idempotent: a missing object is reported and skipped, so a re-run finishes the job.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id>}
M=$(uc_manifest "$UC")
ERRORS=0; ICP_PROJECT_CLEARED=0; ICP_CLEARED_COMPONENTS=()
err() { echo "[ERROR] $*" >&2; ERRORS=$((ERRORS+1)); }
trap 'papi_close; rm -f "$RESP"' EXIT

echo "================================================"
echo "  Teardown of use case '$UC' $([[ $DRY_RUN == 1 ]] && echo '(DRY RUN)')"
echo "================================================"

# ─── 0. AI Workspace export ──────────────────────────────────────────────────
log "0. Exporting the AI Workspace project"
if [[ $DRY_RUN == 1 ]]; then echo "  (dry-run) snapshot-ai-workspace.sh $UC" >&2
else SNAP=$("$UC_LIB_DIR/snapshot-ai-workspace.sh" "$UC" | tail -1) || fail "export failed — not tearing down"; ok "export: $SNAP"; fi

# ─── 1. Kubernetes ───────────────────────────────────────────────────────────
log "1. Kubernetes workloads"
for ns in $(jq -r '.kubernetes|keys[]' "$M"); do
  for kind in deployments services ingresses configmaps secrets; do
    for name in $(jq -r --arg n "$ns" --arg k "$kind" '.kubernetes[$n][$k] // [] | .[]' "$M"); do
      k=${kind%s}; [[ $kind == ingresses ]] && k=ingress
      if kubectl get "$k" "$name" -n "$ns" >/dev/null 2>&1; then
        act "kubectl delete $k $ns/$name" || { kubectl delete "$k" "$name" -n "$ns" --wait=false >/dev/null && ok "deleted $k $ns/$name" || err "delete $k $ns/$name"; }
      fi
      # c2c also generates an HPA per Ballerina deployment (name cut to 15 chars, not in the manifest):
      # delete every HPA that scales this deployment, or it stays behind after the switch.
      if [[ $kind == deployments ]]; then
        for hpa in $(kubectl get hpa -n "$ns" -o jsonpath="{range .items[?(@.spec.scaleTargetRef.name=='$name')]}{.metadata.name}{'\n'}{end}" 2>/dev/null); do
          act "kubectl delete hpa $ns/$hpa" || { kubectl delete hpa "$hpa" -n "$ns" >/dev/null && ok "deleted hpa $ns/$hpa" || err "delete hpa $ns/$hpa"; }
        done
      fi
    done
  done
done

# ─── 2. ICP ──────────────────────────────────────────────────────────────────
log "2. ICP"
ICP_PROJECT=$(jq -r '.icp.project // empty' "$M")
if [[ -z "$ICP_PROJECT" ]]; then :
elif ! icp_up; then warn "ICP is not running (icp-deployment scaled to 0) — project '$ICP_PROJECT' and its integrations are kept"
else
  T=$(curl -sk https://icp.demo.choreolabs.com/auth/login -H 'Content-Type: application/json' -d '{"username":"admin","password":"admin"}' | jq -r '.token // empty')
  # access control (configure-icp-access-control.sh): SSO mappings -> groups -> roles of this use case
  if [[ -n "$T" ]]; then
    ICP_ORG=$(cred .ICP.orgHandler); ICP_ORG=${ICP_ORG:-default}
    icp_api() { curl -sk -o "$RESP" -w '%{http_code}' -X "$1" "https://icp.demo.choreolabs.com$2" -H "Authorization: Bearer $T"; }
    icp_items() { jq -c 'if type=="array" then .[] else (.roles // .groups // .mappings // .items // [])[] end' "$RESP"; }
    while IFS='|' read -r ROLE GROUP CLAIM; do
      [[ -z "$ROLE" ]] && continue
      icp_api GET "/auth/orgs/$ICP_ORG/groups" >/dev/null; GID=$(icp_items | jq -r --arg n "$GROUP" 'select(.groupName==$n)|.groupId' | head -1)
      if [[ -n "$GID" ]]; then
        icp_api GET "/auth/orgs/$ICP_ORG/sso/group-mappings" >/dev/null
        for mid in $(jq -r --arg g "$GID" '[.. | objects | select((.groupId? // "")==$g) | (.mappingId // .id // empty)] | .[]' "$RESP"); do
          act "ICP SSO mapping $mid -> $GROUP" || { c=$(icp_api DELETE "/auth/orgs/$ICP_ORG/sso/group-mappings/$mid"); [[ $c =~ ^20 ]] && ok "ICP SSO mapping $CLAIM -> $GROUP deleted" || err "ICP SSO mapping $mid: HTTP $c"; }
        done
        icp_api GET "/auth/orgs/$ICP_ORG/groups/$GID/roles" >/dev/null
        for gm in $(jq -r '.mappings[]?.id' "$RESP"); do
          act "ICP group $GROUP role mapping $gm" || { c=$(icp_api DELETE "/auth/orgs/$ICP_ORG/groups/$GID/roles/$gm"); [[ $c =~ ^20 ]] && ok "ICP group $GROUP role mapping $gm removed" || err "ICP group $GROUP role mapping $gm: HTTP $c"; }
        done
        act "ICP group $GROUP" || { c=$(icp_api DELETE "/auth/orgs/$ICP_ORG/groups/$GID"); [[ $c =~ ^20 ]] && ok "ICP group $GROUP deleted" || err "ICP group $GROUP: HTTP $c"; }
      fi
      icp_api GET "/auth/orgs/$ICP_ORG/roles" >/dev/null; RID=$(icp_items | jq -r --arg n "$ROLE" 'select(.roleName==$n)|.roleId' | head -1)
      [[ -n "$RID" ]] && { act "ICP role $ROLE" || { c=$(icp_api DELETE "/auth/orgs/$ICP_ORG/roles/$RID"); [[ $c =~ ^20 ]] && ok "ICP role $ROLE deleted" || err "ICP role $ROLE: HTTP $c"; }; }
    done < <(jq -r '.icp.accessControl // [] | .[] | "\(.role)|\(.group)|\(.ssoGroup)"' "$M")
    # SSO (OIDC) user records: ICP keys them by the IS user id but also refuses a second record with the same
    # username. The teardown deletes the IS users, so the next deploy's emp@/manager@ get new ids and their SSO
    # login failed with "Error creating user record" (…already exists in main database), 2026-11-25. ICP
    # recreates SSO users on their next login (roles come from the groups claim), so drop them all.
    icp_api GET "/auth/orgs/$ICP_ORG/users" >/dev/null
    while IFS='|' read -r uid uname; do
      [[ -z "$uid" ]] && continue
      act "ICP SSO user $uname" || { c=$(icp_api DELETE "/auth/orgs/$ICP_ORG/users/$uid"); [[ $c =~ ^20 ]] && ok "ICP SSO user $uname deleted" || err "ICP SSO user $uname: HTTP $c"; }
    done < <(jq -r '(if type=="array" then . else (.users // .items // []) end)[] | select(.isOidcUser == true) | "\(.userId)|\(.username)"' "$RESP")
  fi
  # project last: its components (= the integrations registered by configure-icp-integration.sh) first,
  # then the project (its "<project> Admins" group goes with it). ICP's GraphQL parser rejects these
  # mutations when the UUIDs come in as $variables ("Syntax Error: Expected Name") — ids are inlined.
  # The cached project/integration ids + runtime secrets in credentials.json are cleared in step 7, so
  # the next deploy registers fresh ones.
  icp_gql() { curl -sk https://icp.demo.choreolabs.com/graphql -H "Authorization: Bearer $T" -H 'Content-Type: application/json' -d "$(jq -nc --arg q "$1" '{query:$q}')"; }
  ICP_ORG=$(cred .ICP.orgHandler); ICP_ORG=${ICP_ORG:-default}
  PID=""; [[ -n "$T" ]] && PID=$(icp_gql "{ projects(orgId: 1) { items { id handler } } }" | jq -r --arg h "$ICP_PROJECT" '.data.projects.items[]?|select(.handler==$h)|.id')
  if [[ -n "$PID" ]]; then
    # runtimes first (ICP refuses to delete a component with registered runtimes; the pods are gone by now,
    # so they are OFFLINE). revokeSecret: the runtime secrets die with the components anyway.
    for rid in $(icp_gql "{ runtimes(projectId:\"$PID\") { items { runtimeId } } }" | jq -r '.data.runtimes.items[]?.runtimeId'); do
      act "ICP delete runtime $rid" || {
        out=$(icp_gql "mutation { deleteRuntime(runtimeId:\"$rid\", revokeSecret: true) { deleted } }")
        [[ "$(jq -r '.data.deleteRuntime.deleted // false' <<<"$out")" == true ]] && ok "ICP runtime $rid deleted" || err "ICP runtime $rid: $(head -c 300 <<<"$out")"; }
    done
    ICP_COMPONENTS=$(icp_gql "{ components(orgHandler:\"$ICP_ORG\", projectId:\"$PID\") { items { id name } } }" | jq -r '.data.components.items[]?|"\(.id)|\(.name)"')
    while IFS='|' read -r cid cname; do
      [[ -z "$cid" ]] && continue
      act "ICP delete integration $cname" || {
        out=$(icp_gql "mutation { deleteComponentV2(orgHandler:\"$ICP_ORG\", componentId:\"$cid\", projectId:\"$PID\") { status message } }")
        if [[ -z "$(jq -r '.errors // empty' <<<"$out")" && "$(jq -r '.data.deleteComponentV2.status // "failed"' <<<"$out" | tr A-Z a-z)" != failed ]]; then
          ok "ICP integration $cname deleted"; ICP_CLEARED_COMPONENTS+=("$cname")
        else err "ICP integration $cname: $(head -c 300 <<<"$out")"; fi; }
    done <<<"$ICP_COMPONENTS"
    act "ICP deleteProject $ICP_PROJECT ($PID)" || {
      out=$(icp_gql "mutation { deleteProject(orgId: 1, projectId:\"$PID\") { status details } }")
      if [[ "$(jq -r '.data.deleteProject.status // "failed"' <<<"$out")" != failed && -z "$(jq -r '.errors // empty' <<<"$out")" ]]; then
        ok "ICP project $ICP_PROJECT deleted"; ICP_PROJECT_CLEARED=1
      else err "ICP deleteProject: $(head -c 300 <<<"$out")"; fi; }
  else log "  ICP project $ICP_PROJECT not present"; ICP_PROJECT_CLEARED=1; fi
fi

# ─── 3. APIM ─────────────────────────────────────────────────────────────────
log "3. APIM AIO"
api_id() { CODE=$(apim_http GET "/api/am/publisher/v4/apis?query=$(enc "name:\"$1\"")&limit=50"); jq -r --arg n "$1" '[.list[]?|select(.name==$n)][0].id // empty' "$RESP"; }
for app in $(mfl "$UC" '.apim.devportalApps'); do
  CODE=$(apim_http GET "/api/am/devportal/v3/applications?query=$(enc "$app")&limit=50")
  id=$(jq -r --arg n "$app" '[.list[]?|select(.name==$n)][0].applicationId // empty' "$RESP")
  [[ -z "$id" ]] && continue
  act "delete DevPortal app $app" || { CODE=$(apim_http DELETE "/api/am/devportal/v3/applications/$id"); [[ $CODE =~ ^20 ]] && ok "DevPortal app $app deleted" || err "DevPortal app $app: HTTP $CODE $(head -c 200 "$RESP")"; }
done
for api in $(mfl "$UC" '.apim.apis'); do
  id=$(api_id "$api"); [[ -z "$id" ]] && continue
  # remaining subscriptions (e.g. from DefaultApplication) block the delete
  CODE=$(apim_http GET "/api/am/publisher/v4/subscriptions?apiId=$id&limit=100")
  for sid in $(jq -r '.list[]?.subscriptionId' "$RESP"); do
    act "delete subscription $sid on $api" || { CODE=$(apim_http DELETE "/api/am/devportal/v3/subscriptions/$sid"); [[ $CODE =~ ^20 ]] || warn "subscription $sid on $api: HTTP $CODE"; }
  done
  act "delete API $api" || { CODE=$(apim_http DELETE "/api/am/publisher/v4/apis/$id"); [[ $CODE =~ ^20 ]] && ok "API $api deleted" || err "API $api: HTTP $CODE $(head -c 200 "$RESP")"; }
done
for mcp in $(mfl "$UC" '.apim.mcpServers'); do
  CODE=$(apim_http GET "/api/am/publisher/v4/mcp-servers?limit=100")
  id=$(jq -r --arg n "$mcp" '[.list[]?|select(.name==$n)][0].id // empty' "$RESP"); [[ -z "$id" ]] && continue
  act "delete MCP server $mcp" || { CODE=$(apim_http DELETE "/api/am/publisher/v4/mcp-servers/$id"); [[ $CODE =~ ^20 ]] && ok "MCP server $mcp deleted" || err "MCP server $mcp: HTTP $CODE $(head -c 200 "$RESP")"; }
done
CODE=$(apim_http GET "/api/am/publisher/v4/scopes?limit=200"); SCOPES=$(cat "$RESP")
for sc in $(mfl "$UC" '.apim.sharedScopes'); do
  id=$(jq -r --arg n "$sc" '[.list[]?|select(.name==$n)][0].id // empty' <<<"$SCOPES"); [[ -z "$id" ]] && continue
  act "delete shared scope $sc" || { CODE=$(apim_http DELETE "/api/am/publisher/v4/scopes/$id"); [[ $CODE =~ ^20 ]] && ok "shared scope $sc deleted" || err "shared scope $sc: HTTP $CODE $(head -c 200 "$RESP")"; }
done

# ─── 3b. API Portal ──────────────────────────────────────────────────────────
log "3b. API Portal"
if [[ "$(jq '(.apiPortal.apis // []) + (.apiPortal.mcpServers // []) | length' "$M")" -gt 0 ]]; then
  if [[ "$DRY_RUN" != 1 ]] && ! ap_open; then err "API Portal token (password grant on the API-Portal app) failed — entries left in place"
  else
    for kind in apis mcp-servers; do
      key=$([[ $kind == apis ]] && echo apis || echo mcpServers)
      for id in $(mfl "$UC" ".apiPortal.$key"); do
        act "delete portal $kind/$id" && continue
        CODE=$(ap_http DELETE "/$kind/$id")
        case $CODE in 20*) ok "portal $kind/$id deleted";; 404) log "  portal $kind/$id already absent";; *) err "portal $kind/$id: HTTP $CODE $(head -c 200 "$RESP")";; esac
      done
    done
  fi
fi

# ─── 4. AI Workspace ─────────────────────────────────────────────────────────
log "4. AI Workspace"
PROJECT=$(jq -r '.aiWorkspace.project // empty' "$M")
if [[ -n "$PROJECT" ]]; then
  for kind in llm-proxies mcp-proxies; do
    rk=$([[ $kind == llm-proxies ]] && echo llmProxies || echo mcpProxies)
    CODE=$(papi_http GET "/$kind?projectId=$PROJECT"); [[ $CODE == 200 ]] || { err "list $kind: $CODE"; continue; }
    for id in $(jq -r '(.list // .)[]?.id' "$RESP"); do
      jq -e --arg i "$id" --arg k "$rk" '.aiWorkspace.retain[$k] // [] | index($i)' "$M" >/dev/null && { log "  keep $id (shared)"; continue; }
      if act "undeploy + delete $kind/$id"; then continue; fi
      CODE=$(papi_http GET "/$kind/$id/deployments?projectId=$PROJECT")
      for d in $(jq -r '((.list // .) // [])[]|select(.status=="DEPLOYED")|"\(.deploymentId // .id)|\(.gatewayId)"' "$RESP" 2>/dev/null); do
        CODE=$(papi_http POST "/$kind/$id/deployments/undeploy?deploymentId=${d%%|*}&gatewayId=${d##*|}&projectId=$PROJECT")
        [[ $CODE =~ ^20 ]] || warn "undeploy $kind/$id: HTTP $CODE $(head -c 200 "$RESP")"
      done
      CODE=$(papi_http DELETE "/$kind/$id?projectId=$PROJECT")
      if [[ ! $CODE =~ ^20 ]]; then sleep 5; CODE=$(papi_http DELETE "/$kind/$id?projectId=$PROJECT"); fi
      [[ $CODE =~ ^20 ]] && ok "$kind/$id deleted" || err "$kind/$id: HTTP $CODE $(head -c 200 "$RESP")"
    done
  done
fi

if [[ -n "$PROJECT" ]] && ! jq -e '(.aiWorkspace.retain.llmProxies // []) + (.aiWorkspace.retain.mcpProxies // []) | length > 0' "$M" >/dev/null; then
  # the project itself (the proxy deploy scripts 02.2/02.4 create it when missing)
  CODE=$(papi_http GET "/applications?projectId=$PROJECT")
  for id in $([[ $CODE == 200 ]] && jq -r '(.list // .)[]?.id' "$RESP"); do
    act "delete AI Workspace application $id" || { CODE=$(papi_http DELETE "/applications/$id?projectId=$PROJECT"); [[ $CODE =~ ^20 ]] && ok "AI Workspace application $id deleted" || err "AI Workspace application $id: HTTP $CODE $(head -c 200 "$RESP")"; }
  done
  CODE=$(papi_http GET "/projects/$PROJECT")
  if [[ $CODE == 200 ]]; then
    act "delete AI Workspace project $PROJECT" || { CODE=$(papi_http DELETE "/projects/$PROJECT"); [[ $CODE =~ ^20 ]] && ok "AI Workspace project $PROJECT deleted" || err "AI Workspace project $PROJECT: HTTP $CODE $(head -c 200 "$RESP")"; }
  fi
fi

# ─── 5. IS 7.4.0 ─────────────────────────────────────────────────────────────
log "5. IS 7.4.0 ($IS_URL)"
# org_token <org id>: an organization_switch token for the org. The root token is the management app's;
# the switch is done by InsuranceB2BProvisioner-style apps that are shared into the org
# (identity.orgSwitchApp in the manifest), same as setup-is-identity-resources.sh Phase 5.
org_token() {
  local mid msec pid psec root sw
  mid=$(cred .IdentityServer740.applications.managementApp.clientId); msec=$(cred .IdentityServer740.applications.managementApp.clientSecret)
  sw=$(jq -r '.identity.orgSwitchApp // empty' "$M")
  pid=$(cred ".IdentityServer740.applications.\"$sw\".clientId"); psec=$(cred ".IdentityServer740.applications.\"$sw\".clientSecret")
  [[ -n "$pid" && -n "$psec" ]] || return 0
  root=$(curl -sk -u "$mid:$msec" "$IS_URL/oauth2/token" -d grant_type=client_credentials \
    --data-urlencode "scope=internal_org_user_mgt_list internal_org_user_mgt_delete internal_organization_view" | jq -r '.access_token // empty')
  curl -sk -u "$pid:$psec" "$IS_URL/oauth2/token" -d grant_type=organization_switch --data-urlencode "token=$root" \
    -d "switching_organization=$1" --data-urlencode "scope=internal_org_user_mgt_list internal_org_user_mgt_view internal_org_user_mgt_delete" \
    | jq -r '.access_token // empty'
}
while IFS= read -r org; do
  [[ -z "$org" ]] && continue
  CODE=$(is_http GET "/api/server/v1/organizations?filter=$(enc "name eq $org")"); oid=$(jq -r '.organizations[0].id // empty' "$RESP")
  [[ -z "$oid" ]] && continue
  act "delete organization $org (its users first if needed)" && continue
  CODE=$(is_http DELETE "/api/server/v1/organizations/$oid")
  if [[ ! $CODE =~ ^20 ]]; then
    log "  organization $org: HTTP $CODE ($(jq -r '.description // .message // empty' "$RESP" | head -c 150)) — deleting its users first"
    OT=$(org_token "$oid")
    if [[ -n "$OT" ]]; then
      for uid in $(curl -sk -H "Authorization: Bearer $OT" "$IS_URL/o/scim2/Users?count=500" | jq -r '.Resources[]?.id'); do
        curl -sk -o /dev/null -X DELETE -H "Authorization: Bearer $OT" "$IS_URL/o/scim2/Users/$uid"
      done
    else warn "  no organization_switch token for $org"; fi
    CODE=$(is_http DELETE "/api/server/v1/organizations/$oid")
  fi
  [[ $CODE =~ ^20 ]] && ok "organization $org deleted" || err "organization $org: HTTP $CODE $(head -c 250 "$RESP")"
done < <(mfl "$UC" '.identity.organizations')
for app in $(mfl "$UC" '.identity.applications'); do
  CODE=$(is_http GET "/api/server/v1/applications?filter=$(enc "name eq $app")"); id=$(jq -r '.applications[0].id // empty' "$RESP")
  [[ -z "$id" ]] && continue
  act "delete IS app $app" || { CODE=$(is_http DELETE "/api/server/v1/applications/$id"); [[ $CODE =~ ^20 ]] && ok "IS app $app deleted" || err "IS app $app: HTTP $CODE $(head -c 200 "$RESP")"; }
done
for role in $(mfl "$UC" '.identity.roles'); do
  CODE=$(is_http GET "/scim2/v2/Roles?filter=$(enc "displayName eq $role")")
  for id in $(jq -r '.Resources[]?.id' "$RESP"); do
    act "delete role $role" || { CODE=$(is_http DELETE "/scim2/v2/Roles/$id"); [[ $CODE =~ ^20 ]] && ok "role $role deleted" || err "role $role: HTTP $CODE"; }
  done
done
CODE=$(is_http GET "/scim2/Agents?count=500"); AGENTS=$(cat "$RESP")
while IFS= read -r ag; do
  [[ -z "$ag" ]] && continue
  for id in $(jq -r --arg d "$ag" '.Resources[]?|select(.["urn:scim:wso2:agent:schema"].DisplayName==$d)|.id' <<<"$AGENTS"); do
    act "delete agent $ag" || { CODE=$(is_http DELETE "/scim2/Agents/$id"); [[ $CODE =~ ^20 ]] && ok "agent '$ag' deleted" || err "agent $ag: HTTP $CODE"; }
  done
done < <(mfl "$UC" '.identity.agents')
for g in $(mfl "$UC" '.identity.groups'); do
  CODE=$(is_http GET "/scim2/Groups?filter=$(enc "displayName eq $g")"); id=$(jq -r '.Resources[0].id // empty' "$RESP")
  [[ -z "$id" ]] && continue
  act "delete group $g" || { CODE=$(is_http DELETE "/scim2/Groups/$id"); [[ $CODE =~ ^20 ]] && ok "group $g deleted" || err "group $g: HTTP $CODE"; }
done
for u in $(mfl "$UC" '.identity.users'); do
  CODE=$(is_http GET "/scim2/Users?filter=$(enc "userName eq $u")"); id=$(jq -r '.Resources[0].id // empty' "$RESP")
  [[ -z "$id" ]] && continue
  act "delete user $u" || { CODE=$(is_http DELETE "/scim2/Users/$id"); [[ $CODE =~ ^20 ]] && ok "user $u deleted" || err "user $u: HTTP $CODE"; }
done
for ident in $(mfl "$UC" '.identity.apiResources'); do
  CODE=$(is_http GET "/api/server/v1/api-resources?filter=$(enc "identifier eq $ident")"); id=$(jq -r '.apiResources[0].id // empty' "$RESP")
  [[ -z "$id" ]] && continue
  act "delete API resource $ident" || { CODE=$(is_http DELETE "/api/server/v1/api-resources/$id"); [[ $CODE =~ ^20 ]] && ok "API resource $ident deleted" || err "API resource $ident: HTTP $CODE $(head -c 200 "$RESP")"; }
done
# APIM shared scopes live in IS's User-defined-oauth2-resource (the IS7 key manager connector removes them
# when APIM deletes a shared scope; this catches leftovers)
CODE=$(is_http GET "/api/server/v1/api-resources?filter=$(enc "identifier eq User-defined-oauth2-resource")"); UDR=$(jq -r '.apiResources[0].id // empty' "$RESP")
if [[ -n "$UDR" ]]; then
  CODE=$(is_http GET "/api/server/v1/api-resources/$UDR"); HAVE=$(jq -c '[.scopes[]?.name]' "$RESP")
  for sc in $(mfl "$UC" '.identity.apimSharedScopes'); do
    jq -e --arg s "$sc" 'index($s)' <<<"$HAVE" >/dev/null || continue
    act "delete IS scope $sc" || { CODE=$(is_http DELETE "/api/server/v1/api-resources/$UDR/scopes/$sc"); [[ $CODE =~ ^20 ]] && ok "IS scope $sc deleted" || err "IS scope $sc: HTTP $CODE $(head -c 200 "$RESP")"; }
  done
fi

# ─── 6. MySQL ────────────────────────────────────────────────────────────────
log "6. Databases"
for db in $(mfl "$UC" '.databases.mysql'); do
  act "DROP DATABASE $db" || { kubectl exec -n databases deploy/wso2-mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e 'DROP DATABASE IF EXISTS \`$db\`'" 2>/dev/null && ok "database $db dropped" || err "drop database $db"; }
done
for usr in $(mfl "$UC" '.databases.mysqlUsers'); do
  act "DROP USER $usr" || { kubectl exec -n databases deploy/wso2-mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e \"DROP USER IF EXISTS '$usr'@'%'\"" 2>/dev/null && ok "MySQL user $usr dropped" || err "drop user $usr"; }
done

# ─── 7. credentials.json ─────────────────────────────────────────────────────
log "7. credentials.json"
if ! act "remove the use case's IdentityServer740 entries + credentials.remove paths ($(jq -r '.credentials.remove // [] | join(", ")' "$M"))"; then
  mkdir -p "$HOME/k8s-backups"; BK="$HOME/k8s-backups/credentials.json.pre-teardown-$UC-$(date +%Y%m%d-%H%M%S)"
  cp "$CREDENTIALS_FILE" "$BK"; chmod 600 "$BK"
  t=$(mktemp)
  jq --slurpfile m "$M" --arg icpclear "$ICP_PROJECT_CLEARED" --arg icpcomps "${ICP_CLEARED_COMPONENTS[*]:-}" '
    ($m[0].identity.credentialsKeys) as $k
    | reduce ("applications","agents","users","groups","organizations") as $s (.;
        .IdentityServer740[$s] |= (if . == null then . else with_entries(select(.key as $x | ($k[$s] // []) | index($x) | not)) end))
    | .IdentityServer740.roles |= (if . == null then . else with_entries(select(.key as $x | ($m[0].identity.roles // []) | index($x) | not)) end)
    | .IdentityServer740.apiResources |= (if . == null then . else with_entries(select(.value.identifier as $x | ($m[0].identity.apiResources // []) | index($x) | not)) end)
    | reduce ($m[0].credentials.remove // [] | .[]) as $pat (.;
        ($pat|split(".")) as $p | ($p[:-1]) as $parent | ($p[-1]|gsub("\\*";".*")|"^"+.+"$") as $re
        | if (getpath($parent)|type) == "object" then
            setpath($parent; getpath($parent) | with_entries(select(.key|test($re)|not)))
          else . end)
    | if $icpclear == "1" then (.ICP.projects // {}) |= del(.[$m[0].icp.project]) else . end
    | reduce ($icpcomps | split(" ")[] | select(. != "")) as $c (.; if .ICP.integrations then .ICP.integrations |= del(.[$c]) else . end)
    | if (.useCase.active // "") == $m[0].id then .useCase.active = null else . end' "$CREDENTIALS_FILE" > "$t" \
    && mv "$t" "$CREDENTIALS_FILE" && chmod 600 "$CREDENTIALS_FILE" && ok "use-case entries removed (backup: $BK)"
fi

echo "================================================"
if [[ $ERRORS == 0 ]]; then echo "  Teardown of '$UC' finished cleanly."; else echo "  Teardown of '$UC' finished with $ERRORS error(s) — re-run to retry."; fi
echo "  Check: scripts/usecase/status-usecase.sh $UC"
echo "================================================"
exit $(( ERRORS > 0 ))

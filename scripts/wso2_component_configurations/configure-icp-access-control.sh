#!/usr/bin/env bash
# configure-icp-access-control.sh [<usecase-id>]
#
# ICP access control for a use case's workflow human tasks, driven by is740 SSO. Idempotent.
# Talks to ICP's /auth REST API as the local admin (password login stays on).
#
# What to create comes from use_cases/<id>/usecase.json (default: credentials.json useCase.active):
#   icp.project        the ICP project handler the roles are scoped to
#   icp.accessControl  [{role, group, ssoGroup, description}]
#     role      ICP role name — human-task visibility is decided by EXACT ICP role names (the userRoles
#               a workflow declares in ctx->awaitHumanTask), so these are part of the integration's contract
#     group     ICP group that gets the role, scoped to the project
#     ssoGroup  is740 `groups` claim value mapped to that group at SSO login
#   insurance: ClaimsAdjuster <- insu_employee, ClaimsFinance <- insu_manager
# (Super Admin comes from ssoAdminClaim/ssoAdminValues = groups/icp-platform-admins — platform,
#  rendered into ICP's config by 06-deploy-icp.sh from credentials.json ICP.sso.)
#
# Each role: project_mgt:view, integration_mgt:view, workflow_mgt:view_workflows,
# workflow_mgt:view_human_tasks, workflow_mgt:manage_human_tasks, observability_mgt:view_logs.
# SSO mappings are applied on each user's next SSO login. scripts/usecase/teardown-usecase.sh removes
# the roles, groups and SSO mappings again (when ICP is running).
#
# Prereqs: 06-deploy-icp.sh with credentials.json ICP.sso (setup-icp-sso-is.sh); the ICP project exists.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

ICP_URL=$(jq -r '.ICP.baseUrl // "https://icp.demo.choreolabs.com"' "$CREDENTIALS_FILE")
ICP_USER=$(jq -r '.ICP.adminUser // "admin"' "$CREDENTIALS_FILE")
ICP_PASS=$(jq -r '.ICP.adminPassword // "admin"' "$CREDENTIALS_FILE")
ORG=$(jq -r '.ICP.orgHandler // "default"' "$CREDENTIALS_FILE")
ISSUER=$(jq -r '.ICP.sso.issuer // empty' "$CREDENTIALS_FILE")
UC=${1:-$(jq -r '.useCase.active // empty' "$CREDENTIALS_FILE")}
MANIFEST="$ROOT_DIR/use_cases/$UC/usecase.json"
[[ -n "$UC" && -f "$MANIFEST" ]] || fail "no use-case manifest for '${UC:-<none>}' — pass a use-case id"
PROJECT_HANDLER=$(jq -r '.icp.project // empty' "$MANIFEST")
[[ -n "$PROJECT_HANDLER" ]] || { ok "use case $UC has no icp.project — nothing to do"; exit 0; }
[[ -n "$ISSUER" ]] || fail "credentials.json ICP.sso.issuer missing — run setup-icp-sso-is.sh first"

ROLE_PERMS='["project_mgt:view","integration_mgt:view","workflow_mgt:view_workflows","workflow_mgt:view_human_tasks","workflow_mgt:manage_human_tasks","observability_mgt:view_logs"]'
# role|group|IdP group claim value|description
MAPPINGS=()
while IFS= read -r l; do [[ -n "$l" ]] && MAPPINGS+=("$l"); done < <(jq -r '.icp.accessControl // [] | .[] | "\(.role)|\(.group)|\(.ssoGroup)|\(.description // "")"' "$MANIFEST")
[[ ${#MAPPINGS[@]} -gt 0 ]] || { ok "use case $UC has no icp.accessControl — nothing to do"; exit 0; }

RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
TOKEN=$(curl -sk "$ICP_URL/auth/login" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg u "$ICP_USER" --arg p "$ICP_PASS" '{username:$u,password:$p}')" | jq -r '.token // empty')
[[ -n "$TOKEN" ]] || fail "ICP login as $ICP_USER failed"
api() {  # METHOD PATH [JSON] -> HTTP code; body in $RESP
  local m=$1 p=$2 b=${3:-}
  if [[ -n "$b" ]]; then
    curl -sk -o "$RESP" -w "%{http_code}" -X "$m" "$ICP_URL$p" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$b"
  else
    curl -sk -o "$RESP" -w "%{http_code}" -X "$m" "$ICP_URL$p" -H "Authorization: Bearer $TOKEN"
  fi
}
must() { [[ "$CODE" =~ ^($1)$ ]] || fail "$2: HTTP $CODE — $(head -c 400 "$RESP")"; }
items() { jq -c 'if type=="array" then .[] else (.roles // .groups // .mappings // .items // [])[] end' "$RESP"; }

echo "================================================"
echo "  ICP access control for use case $UC, project $PROJECT_HANDLER ($ICP_URL)"
echo "================================================"

# Project uuid (GraphQL; list queries are paged since ICP 2.1.0)
PROJECT_ID=$(curl -sk "$ICP_URL/graphql" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"query":"query { projects(orgId: 1) { items { id handler } } }"}' \
  | jq -r --arg h "$PROJECT_HANDLER" '.data.projects.items[] | select(.handler==$h) | .id')
[[ -n "$PROJECT_ID" ]] || fail "ICP project '$PROJECT_HANDLER' not found"
ok "Project $PROJECT_HANDLER -> $PROJECT_ID"

CODE=$(api GET /auth/permissions); must 200 "list permissions"
PERM_IDS=$(jq -c --argjson want "$ROLE_PERMS" '[ (if type=="array" then . else (.permissions // .) end)[]
  | select((.permissionName // .name) as $n | $want | index($n)) | (.permissionId // .id) ]' "$RESP")
[[ "$(jq length <<<"$PERM_IDS")" == "$(jq length <<<"$ROLE_PERMS")" ]] || fail "not all permissions found: $PERM_IDS"

for m in "${MAPPINGS[@]}"; do
  IFS='|' read -r ROLE GROUP CLAIM DESC <<<"$m"
  log "$ROLE / $GROUP / $CLAIM"

  CODE=$(api GET "/auth/orgs/$ORG/roles"); must 200 "list roles"
  ROLE_ID=$(items | jq -r --arg n "$ROLE" 'select(.roleName==$n) | .roleId' | head -1)
  if [[ -z "$ROLE_ID" ]]; then
    CODE=$(api POST "/auth/orgs/$ORG/roles" "$(jq -nc --arg n "$ROLE" --argjson p "$PERM_IDS" --arg d "${DESC:-$UC workflow human tasks} (configure-icp-access-control.sh)" \
      '{roleName:$n,description:$d,permissionIds:$p}')")
    must '200|201' "create role $ROLE"
    CODE=$(api GET "/auth/orgs/$ORG/roles"); must 200 "list roles"
    ROLE_ID=$(items | jq -r --arg n "$ROLE" 'select(.roleName==$n) | .roleId' | head -1)
    ok "Created role $ROLE ($ROLE_ID)"
  else
    CODE=$(api PUT "/auth/orgs/$ORG/roles/$ROLE_ID" "$(jq -nc --arg n "$ROLE" --argjson p "$PERM_IDS" '{roleName:$n,permissionIds:$p}')")
    must '200|204' "update role $ROLE"
    ok "Role $ROLE exists ($ROLE_ID); permissions ensured"
  fi

  CODE=$(api GET "/auth/orgs/$ORG/groups"); must 200 "list groups"
  GROUP_ID=$(items | jq -r --arg n "$GROUP" 'select(.groupName==$n) | .groupId' | head -1)
  if [[ -z "$GROUP_ID" ]]; then
    CODE=$(api POST "/auth/orgs/$ORG/groups" "$(jq -nc --arg n "$GROUP" \
      '{groupName:$n,description:"Mapped from is740 via SSO (configure-icp-access-control.sh)"}')")
    must '200|201' "create group $GROUP"
    CODE=$(api GET "/auth/orgs/$ORG/groups"); must 200 "list groups"
    GROUP_ID=$(items | jq -r --arg n "$GROUP" 'select(.groupName==$n) | .groupId' | head -1)
    ok "Created group $GROUP ($GROUP_ID)"
  else
    ok "Group $GROUP exists ($GROUP_ID)"
  fi

  CODE=$(api GET "/auth/orgs/$ORG/groups/$GROUP_ID/roles"); must 200 "list group roles"
  if jq -e --arg r "$ROLE_ID" --arg p "$PROJECT_ID" '[.. | objects | select((.roleId? // "")==$r)] | length > 0' "$RESP" >/dev/null; then
    ok "$GROUP already has $ROLE"
  else
    CODE=$(api POST "/auth/orgs/$ORG/groups/$GROUP_ID/roles" "$(jq -nc --arg r "$ROLE_ID" --arg p "$PROJECT_ID" '{roleIds:[$r],projectUuid:$p}')")
    must '200|201' "assign $ROLE to $GROUP"
    ok "Assigned $ROLE to $GROUP (project $PROJECT_HANDLER)"
  fi

  CODE=$(api GET "/auth/orgs/$ORG/sso/group-mappings"); must 200 "list SSO mappings"
  if jq -e --arg g "$GROUP_ID" --arg v "$CLAIM" '[.. | objects | select((.groupId? // "")==$g and (.claimValue? // "")==$v)] | length > 0' "$RESP" >/dev/null; then
    ok "SSO mapping groups=$CLAIM -> $GROUP exists"
  else
    CODE=$(api POST "/auth/orgs/$ORG/sso/group-mappings" "$(jq -nc --arg i "$ISSUER" --arg v "$CLAIM" --arg g "$GROUP_ID" \
      '{issuer:$i,claimName:"groups",claimValue:$v,groupId:$g}')")
    must '200|201' "create SSO mapping $CLAIM -> $GROUP"
    ok "SSO mapping groups=$CLAIM -> $GROUP"
  fi
done

echo ""
echo "Done. Sign in to $ICP_URL with 'Sign in with SSO'; is740 groups map to ICP roles:"
for m in "${MAPPINGS[@]}"; do IFS='|' read -r ROLE GROUP CLAIM _ <<<"$m"; echo "  $CLAIM -> $GROUP -> $ROLE (project $PROJECT_HANDLER)"; done
echo "Members of icp-platform-admins become Super Admin."

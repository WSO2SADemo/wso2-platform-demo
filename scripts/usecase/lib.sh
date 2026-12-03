#!/usr/bin/env bash
# scripts/usecase/lib.sh — shared helpers for the use-case pack scripts (teardown / deploy / switch /
# status / snapshot). Source it from bash (not zsh). Every product is driven through its REST API:
#   IS 7.4.0        admin Basic auth (credentials.json IdentityServer740.admin)
#   APIM AIO        admin:admin (Publisher v4, DevPortal v3, Admin v4)
#   AI Workspace    Platform API v0.9, client_credentials token of IS's AIWorkspace app, via port-forward
#   ICP             skipped (with a warning) when icp-deployment is scaled to 0
# A use case is described by use_cases/<id>/usecase.json (see use_cases/insurance/usecase.json).

UC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$UC_LIB_DIR/../.." && pwd)"
CREDENTIALS_FILE="$ROOT_DIR/credentials.json"
source "$ROOT_DIR/scripts/lib/idp.sh"

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
cred() { jq -r "$1 // empty" "$CREDENTIALS_FILE"; }
enc()  { jq -rn --arg v "$1" '$v|@uri'; }

DRY_RUN="${DRY_RUN:-0}"
# run_or_echo: in DRY_RUN=1 only prints what would be deleted/changed
act() { if [[ "$DRY_RUN" == 1 ]]; then echo "  (dry-run) $*" >&2; return 0; fi; return 1; }

# ─── manifest ────────────────────────────────────────────────────────────────
uc_dir()      { echo "$ROOT_DIR/use_cases/$1"; }
uc_manifest() { local m; m="$(uc_dir "$1")/usecase.json"; [[ -f "$m" ]] || fail "no manifest $m"; echo "$m"; }
mf()          { jq -r "$2" "$(uc_manifest "$1")"; }            # mf <id> <jq filter> (raw)
# mf list -> one per line; "$googleDemoUser" -> credentials.json demoUsers.googleUser (default rami.desilva@gmail.com)
mfl()         { local g; g=$(cred '.demoUsers.googleUser' | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'); g=${g:-rami.desilva@gmail.com}
                jq -r --arg g "$g" \
                  "($2 // [])[] | if . == \"\$googleDemoUser\" then (if \$g == \"\" then empty else \$g end) else . end" "$(uc_manifest "$1")"; }
uc_active()   { cred '.useCase.active'; }
uc_set_active() {
  local t; t=$(mktemp); jq --arg a "$1" '.useCase = ((.useCase // {}) + {active: $a, since: (now|todate)})' "$CREDENTIALS_FILE" > "$t" \
    && mv "$t" "$CREDENTIALS_FILE" && chmod 600 "$CREDENTIALS_FILE"
}

# ─── HTTP: http METHOD URL [body] [extra curl args...] -> code; body in $RESP ─────
RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
http() {
  local m=$1 u=$2 b=${3:-}; shift 3 2>/dev/null || shift $#
  if [[ -n "$b" ]]; then curl -sk -o "$RESP" -w '%{http_code}' -X "$m" -H 'Content-Type: application/json' -d "$b" "$@" "$u"
  else curl -sk -o "$RESP" -w '%{http_code}' -X "$m" "$@" "$u"; fi
}

# ─── IS 7.4.0 (admin Basic auth) ─────────────────────────────────────────────
IS_URL="$(idp_base_url)"
IS_AUTH=(-u "$(cred .IdentityServer740.admin.username):$(cred .IdentityServer740.admin.password)")
is_http() { local m=$1 p=$2 b=${3:-}; http "$m" "$IS_URL$p" "$b" "${IS_AUTH[@]}"; }

# ─── APIM AIO ────────────────────────────────────────────────────────────────
APIM_URL="https://aio.demo.choreolabs.com"
APIM_AUTH=(-u admin:admin)
apim_http() { local m=$1 p=$2 b=${3:-}; http "$m" "$APIM_URL$p" "$b" "${APIM_AUTH[@]}"; }

# ─── API Portal (role mode: needs an ap_admin USER token → password grant on the API-Portal app) ──
AP_URL="https://apiportal.demo.choreolabs.com/api-portal/api/v0.9"; AP_TOKEN=""
ap_open() {
  [[ -n "$AP_TOKEN" ]] && return 0
  idp_app_client apiportal
  AP_TOKEN=$(curl -sk -u "$IDP_CLIENT_ID:$IDP_CLIENT_SECRET" "$IS_URL/oauth2/token" --data-urlencode grant_type=password \
    --data-urlencode "username=$(cred .IdentityServer740.admin.username)" --data-urlencode "password=$(cred .IdentityServer740.admin.password)" \
    -d "scope=openid roles" | jq -r '.access_token // empty')
  [[ -n "$AP_TOKEN" ]]
}
ap_http() { local m=$1 p=$2; ap_open || { echo 000; return; }; http "$m" "$AP_URL$p" "" -H "Authorization: Bearer $AP_TOKEN"; }

# ─── AI Workspace Platform API ───────────────────────────────────────────────
PF_PORT=9243; PAPI="https://localhost:$PF_PORT/api/v0.9"; PAPI_PF_PID=""; PAPI_TOKEN=""
papi_open() {
  [[ -n "$PAPI_TOKEN" ]] && return 0
  idp_app_client aiworkspace
  PAPI_TOKEN=$(curl -sk -u "$IDP_CLIENT_ID:$IDP_CLIENT_SECRET" -d grant_type=client_credentials \
    --data-urlencode "scope=ap:project:manage ap:application:manage ap:llm_provider:manage ap:llm_proxy:manage ap:mcp_proxy:manage ap:api_key:all:manage ap:api_key:read ap:gateway:manage" \
    "$(idp_token_url)" | jq -r '.access_token // empty')
  [[ -n "$PAPI_TOKEN" ]] || fail "no Platform API token (IS AIWorkspace app)"
  if ! curl -sk -o /dev/null --max-time 2 "$PAPI/gateways"; then
    kubectl port-forward svc/ai-workspace-platform-api "$PF_PORT:$PF_PORT" -n ai-workspace >/dev/null 2>&1 & PAPI_PF_PID=$!; disown "$PAPI_PF_PID" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 1; curl -sk -o /dev/null --max-time 2 "$PAPI/gateways" && break; done
  fi
}
papi_close() { [[ -n "$PAPI_PF_PID" ]] && kill "$PAPI_PF_PID" 2>/dev/null; PAPI_PF_PID=""; }
papi_http() { local m=$1 p=$2 b=${3:-}; papi_open; http "$m" "$PAPI$p" "$b" -H "Authorization: Bearer $PAPI_TOKEN"; }

# ─── ICP ─────────────────────────────────────────────────────────────────────
icp_up() { [[ "$(kubectl get deploy icp-deployment -n icp -o jsonpath='{.status.readyReplicas}' 2>/dev/null)" -ge 1 ]] 2>/dev/null; }

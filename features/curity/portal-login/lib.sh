# Sourced by enable.sh / disable.sh / test.sh of features/curity/portal-login.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$HERE/../../.." && pwd)"
CREDS="$ROOT_DIR/credentials.json"
ADMIN_URL="https://localhost:6749/admin/api/restconf/data"
PROF="$ADMIN_URL/base:profiles/profile=token-service,profile-oauth%3Aoauth-service"
AS="$PROF/settings/profile-oauth:authorization-server"
CORS_URL="$ADMIN_URL/base:environments/environment/services/zones/default-zone/allowed-origins-for-cors"
PROC_CODE=portal-role-scopes-code; PROC_REFRESH=portal-role-scopes-refresh

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
command -v jq >/dev/null || fail "jq not found"
[[ -f "$CREDS" ]] || fail "credentials.json not found"
ADMIN_PW=$(jq -r '.Curity.adminPassword // empty' "$CREDS"); CURITY_BASE=$(jq -r '.Curity.baseUrl // empty' "$CREDS")
[[ -n "$ADMIN_PW" ]] || fail "credentials.json Curity.adminPassword missing"

usecase_file() { local f="$HERE/usecases/$1.json"; [[ -f "$f" ]] || fail "No Curity portal-login descriptor for '$1' ($f)"; echo "$f"; }

rc() {  # METHOD URL [JSON]; fails on non-2xx (404 allowed for DELETE)
  local out code; out=$(mktemp)
  code=$(curl -sk -o "$out" -w '%{http_code}' -u "admin:$ADMIN_PW" -X "$1" -H 'Content-Type: application/yang-data+json' \
         -H 'Accept: application/yang-data+json' ${3:+--data "$3"} "$2")
  if [[ "$code" != 2* && ! ( "$1" == DELETE && "$code" == 404 ) ]]; then cat "$out" >&2; rm -f "$out"; fail "RESTCONF $1 $2 -> HTTP $code"; fi
  rm -f "$out"
}
rget() { curl -sk -u "admin:$ADMIN_PW" -H 'Accept: application/yang-data+json' "$1"; }

backup() {
  mkdir -p ~/k8s-backups; local b=~/k8s-backups/curity-config-$(date +%Y%m%d-%H%M%S)-$1.json
  rget "$ADMIN_URL" > "$b" && ok "Backup $b"
}

enabled_list() { jq -r '(.Curity.portalLogin.enabled // ["insurance"])[]' "$CREDS"; }
set_enabled() {  # space-separated ids
  local t; t=$(mktemp)
  jq --argjson l "$(printf '%s\n' $1 | jq -R . | jq -sc 'map(select(length>0))')" '.Curity.portalLogin.enabled = $l' "$CREDS" > "$t" && mv "$t" "$CREDS"
}

# Rebuild the code/refresh role->scope procedures from every enabled pack and map them on the token endpoint.
sync_procedures() {
  local packs=("$@") map="{}" p
  for p in "${packs[@]}"; do map=$(jq -c --argjson m "$map" '$m + (.scopes | map_values(.roles))' "$(usecase_file "$p")"); done
  local head; head=$(sed -e "s|__PACKS__|${packs[*]:-none}|" -e "s|__SCOPE_ROLES__|$map|" "$HERE/curity/role-scopes-head.js")
  local code_b64 refresh_b64
  code_b64=$(printf '%s\n%s\n' "$head" "$(cat "$HERE/curity/role-scopes-code.js")" | base64 | tr -d '\n')
  refresh_b64=$(printf '%s\n%s\n' "$head" "$(cat "$HERE/curity/role-scopes-refresh.js")" | base64 | tr -d '\n')
  rc PATCH "$ADMIN_URL/base:processing/procedures" "$(jq -nc --arg c "$PROC_CODE" --arg r "$PROC_REFRESH" --arg cb "$code_b64" --arg rb "$refresh_b64" \
    '{"base:procedures":{"token-procedure":[{id:$c,flow:"base:oauth-token-authorization-code",script:$cb},
                                            {id:$r,flow:"base:oauth-token-refresh",script:$rb}]}}')"
  rc PATCH "$PROF/endpoints/endpoint=token-service-token" "$(jq -nc --arg c "$PROC_CODE" --arg r "$PROC_REFRESH" \
    '{"base:endpoint":[{id:"token-service-token","token-endpoint-procedures":[
       {flow:"base:oauth-token-authorization-code",procedure:$c},{flow:"base:oauth-token-refresh",procedure:$r}]}]}')"
  # the original hand-made procedures (2026-11-10) are superseded once the mapping points at ours
  rc DELETE "$ADMIN_URL/base:processing/procedures/token-procedure=insurance-role-scopes-code,base%3Aoauth-token-authorization-code"
  rc DELETE "$ADMIN_URL/base:processing/procedures/token-procedure=insurance-role-scopes-refresh,base%3Aoauth-token-refresh"
  ok "Role->scope procedures for: ${packs[*]:-none}  $map"
}

# ── Classic gateway (APIM 4.7): Curity tokens need a Dev Portal app whose keys are the Curity client ids,
# subscribed to the pack's classic APIs (descriptor classicApis). Needs the APIM key manager "Curity"
# (features/curity/apim-km). PRODUCTION key = the portal's public client; SANDBOX key = platform-gw-demo-client
# (client_credentials, used by test.sh — the classic gateway routes sandbox keys to the same backend here).
APIM_URL="${APIM_URL:-https://aio.demo.choreolabs.com}"; APIM_AUTH="${APIM_AUTH:-admin:admin}"
DEVP="$APIM_URL/api/am/devportal/v3"
dj() { curl -sk -u "$APIM_AUTH" "$@"; }
pyget() { python3 -c "import sys,json; d=json.loads(sys.stdin.read(),strict=False); $1"; }
classic_app_name() { jq -r .clientId "$1" | python3 -c "import sys; print(''.join(w.capitalize() for w in sys.stdin.read().strip().split('-'))+'App')"; }
apim_curity_km() { dj "$APIM_URL/api/am/admin/v4/key-managers" | pyget "print(next((k['id'] for k in d.get('list',[]) if k.get('type')=='Curity' and k.get('enabled')),''))"; }

sync_classic_app() {  # <descriptor>
  local F=$1 app cid apps app_id api api_id
  [[ -n "$(jq -r '.classicApis // empty | .[0] // empty' "$F")" ]] || return 0
  if [[ -z "$(apim_curity_km)" ]]; then
    warn "APIM key manager 'Curity' not found: classic gateway skipped (enable features/curity/apim-km first)"; return 0
  fi
  app=$(classic_app_name "$F"); cid=$(jq -r .clientId "$F")
  app_id=$(dj "$DEVP/applications?query=$app" | pyget "print(next((a['applicationId'] for a in d['list'] if a['name']=='$app'),''))")
  if [[ -z "$app_id" ]]; then
    app_id=$(dj -X POST "$DEVP/applications" -H 'Content-Type: application/json' \
      -d "{\"name\":\"$app\",\"throttlingPolicy\":\"Unlimited\",\"description\":\"Curity login of $(jq -r .portalHost "$F") (features/curity/portal-login)\"}" \
      | pyget "print(d.get('applicationId',''))")
    [[ -n "$app_id" ]] || fail "Could not create Dev Portal app $app"
  fi
  local have; have=$(dj "$DEVP/applications/$app_id/oauth-keys" | pyget "print(' '.join(k['keyType']+':'+k['consumerKey'] for k in d.get('list',[]) if k.get('keyManager')=='Curity'))")
  map_key() {  # keyType consumerKey
    [[ " $have " == *" $1:$2 "* ]] && return 0
    local code; code=$(dj -o /dev/null -w '%{http_code}' -X POST "$DEVP/applications/$app_id/map-keys" -H 'Content-Type: application/json' \
      -d "{\"consumerKey\":\"$2\",\"consumerSecret\":\"not-used-by-curity-connector\",\"keyType\":\"$1\",\"keyManager\":\"Curity\"}")
    [[ "$code" == 200 || "$code" == 201 ]] || fail "map-keys $1 $2 -> HTTP $code"
  }
  map_key PRODUCTION "$cid"; map_key SANDBOX platform-gw-demo-client
  for api in $(jq -r '.classicApis[]' "$F"); do
    api_id=$(dj "$APIM_URL/api/am/publisher/v4/apis?query=name:$api" -u "$APIM_AUTH" | pyget "print(next((a['id'] for a in d['list'] if a['name']=='$api'),''))")
    [[ -n "$api_id" ]] || { warn "Classic API $api not deployed (yet): not subscribed"; continue; }
    if ! dj "$DEVP/subscriptions?applicationId=$app_id" | pyget "sys.exit(0 if any(s['apiId']=='$api_id' for s in d.get('list',[])) else 1)"; then
      dj -o /dev/null -X POST "$DEVP/subscriptions" -H 'Content-Type: application/json' \
        -d "{\"applicationId\":\"$app_id\",\"apiId\":\"$api_id\",\"throttlingPolicy\":\"Unlimited\"}"
    fi
  done
  ok "Classic gateway: Dev Portal app $app (Curity keys $cid / platform-gw-demo-client) subscribed to $(jq -r '.classicApis|join(", ")' "$F")"
}

remove_classic_app() {  # <descriptor>
  local F=$1 app app_id; app=$(classic_app_name "$F")
  app_id=$(dj "$DEVP/applications?query=$app" | pyget "print(next((a['applicationId'] for a in d['list'] if a['name']=='$app'),''))" 2>/dev/null)
  [[ -n "$app_id" ]] && dj -o /dev/null -X DELETE "$DEVP/applications/$app_id" && ok "Dev Portal app $app removed"
  return 0
}

#!/usr/bin/env bash
# check-identity.sh <usecase-id>
# Offline: checks that the manifest's identity lists (usecase.json, used by teardown/status) match what
# use_cases/<id>/identity.json makes setup-is-identity-resources.sh create. Exit 1 on drift.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id>}
M=$(uc_manifest "$UC"); I="$(uc_dir "$UC")/identity.json"
[[ -f "$I" ]] || { warn "no $I — nothing to check"; exit 0; }
DRIFT=0
cmp() {  # label manifest-jq identity-jq
  local a b; a=$(jq -r "$2 // [] | .[]" "$M" | sort); b=$(jq -r "$3" "$I" | sort)
  if [[ "$a" == "$b" ]]; then ok "$1 ($(grep -c . <<<"$b"))"
  else DRIFT=1; echo "[DRIFT] $1"; diff <(echo "$a") <(echo "$b") | sed -n 's/^</  only in usecase.json:/p; s/^>/  only in identity.json:/p'; fi
}
cmp applications     .identity.applications        '.applications[].name'
cmp roles            .identity.roles               '.roles[].name'
cmp agents           .identity.agents              '.agents[].displayName'
cmp groups           .identity.groups              '.groups[].name'
cmp users            .identity.users               '.users[].username'
cmp apiResources     .identity.apiResources        '(.apiResources // [])[].identifier'
cmp apimSharedScopes .identity.apimSharedScopes    '(.apimSharedScopes // [])[][0]'
cmp organizations    .identity.organizations       '(.b2b.organizations // [])[].name'
cmp cred.apps        .identity.credentialsKeys.applications '.applications[].key'
cmp cred.agents      .identity.credentialsKeys.agents       '.agents[].key'
cmp cred.users       .identity.credentialsKeys.users        '.users[].key'
cmp cred.orgs        .identity.credentialsKeys.organizations '(.b2b.organizations // [])[].key'
o=$(jq -r '.identity.orgSwitchApp // ""' "$M"); p=$(jq -r '.b2b.provisionerApp // ""' "$I")
[[ "$o" == "$p" ]] && ok "orgSwitchApp = $p" || { DRIFT=1; echo "[DRIFT] orgSwitchApp: usecase.json '$o' vs identity.json b2b.provisionerApp '$p'"; }
exit $DRIFT

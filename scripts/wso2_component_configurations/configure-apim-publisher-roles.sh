#!/usr/bin/env bash
# configure-apim-publisher-roles.sh — two clean Publisher views in APIM AIO, one per gateway.
#
#   role classic  + user classicadmin  -> sees only classic-gateway APIs / MCP servers (gatewayType wso2/synapse)
#   role platform + user platformadmin -> sees only Platform Gateway APIs            (gatewayType APIPlatform)
#
# How: Publisher access control (accessControl=RESTRICTED, accessControlRoles=[classic|platform]) on every API and
# MCP server in the Publisher, chosen by gatewayType, so it works for any use-case pack without a name list.
# admin is not in the role lists: the APIM admin role bypasses Publisher access control and still sees everything.
# The users also get Internal/creator, Internal/publisher, Internal/subscriber, so each can create, publish and
# subscribe within its own view. Dev Portal visibility and gateway calls are NOT changed.
#
# Users/roles live in the APIM user store (platform level, never torn down). Password: credentials.json
# publisherUsers.password (default Test@123). Idempotent: re-run after new APIs are imported (deploy step
# "publisher-roles" in every pack's usecase.json does that).
#   --check   only report the current access control, change nothing
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; CREDS="$ROOT/credentials.json"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; P="$APIM/api/am/publisher/v4"
PW=$(jq -r '.publisherUsers.password // "Test@123"' "$CREDS" 2>/dev/null || echo 'Test@123')
CHECK=false; [[ "${1:-}" == "--check" ]] && CHECK=true
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

role_for() { [[ "$1" == "APIPlatform" ]] && echo platform || echo classic; }

if ! $CHECK; then
  echo "== 1. Roles classic / platform, users classicadmin / platformadmin (APIM user store)"
  POD=$(kubectl -n apim-aio get pod -o name | grep am-deployment | head -1)
  kubectl -n apim-aio exec -i "$POD" -- env PW="$PW" bash -s <<'EOS'
U=https://localhost:9443/services/RemoteUserStoreManagerService
soap() { curl -sk -u admin:admin -H 'Content-Type: text/xml' -H "SOAPAction: urn:$1" -d "<soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:ser=\"http://service.ws.um.carbon.wso2.org\" xmlns:xsd=\"http://common.mgt.user.carbon.wso2.org/xsd\"><soapenv:Body>$2</soapenv:Body></soapenv:Envelope>" -o /tmp/um.out -w "%{http_code}" $U; }
for r in classic platform; do
  soap isExistingRole "<ser:isExistingRole><ser:roleName>$r</ser:roleName></ser:isExistingRole>" >/dev/null
  if grep -q ">true<" /tmp/um.out; then echo "  role $r exists"
  else echo "  role $r: addRole HTTP $(soap addRole "<ser:addRole><ser:roleName>$r</ser:roleName></ser:addRole>")"; fi
done
add_user() { # user role
  soap isExistingUser "<ser:isExistingUser><ser:userName>$1</ser:userName></ser:isExistingUser>" >/dev/null
  if grep -q ">true<" /tmp/um.out; then echo "  user $1 exists"; else
    echo "  user $1: addUser HTTP $(soap addUser "<ser:addUser><ser:userName>$1</ser:userName><ser:credential>$PW</ser:credential><ser:roleList>Internal/creator</ser:roleList><ser:roleList>Internal/publisher</ser:roleList><ser:roleList>Internal/subscriber</ser:roleList><ser:roleList>$2</ser:roleList><ser:claims><xsd:claimURI>http://wso2.org/claims/emailaddress</xsd:claimURI><xsd:value>$1@demo.choreolabs.com</xsd:value></ser:claims><ser:claims><xsd:claimURI>http://wso2.org/claims/givenname</xsd:claimURI><xsd:value>$1</xsd:value></ser:claims><ser:claims><xsd:claimURI>http://wso2.org/claims/lastname</xsd:claimURI><xsd:value>Admin</xsd:value></ser:claims><ser:profileName>default</ser:profileName><ser:requirePasswordChange>false</ser:requirePasswordChange></ser:addUser>")"
    grep -o "faultstring>[^<]*" /tmp/um.out || true
  fi
  soap getRoleListOfUser "<ser:getRoleListOfUser><ser:userName>$1</ser:userName></ser:getRoleListOfUser>" >/dev/null
  echo "    roles: $(grep -o '<ns:return>[^<]*' /tmp/um.out | sed 's/<ns:return>//' | tr '\n' ' ')"
}
add_user classicadmin classic
add_user platformadmin platform
EOS
fi

echo "== 2. Publisher access control by gateway"
apply() { # kind(apis|mcp-servers)
  curl -sk -u "$A" "$P/$1?limit=500" | jq -r '.list[]? | .id' | while read -r id; do
    curl -sk -u "$A" "$P/$1/$id" > "$TMP/a.json"
    local name gw role cur
    name=$(jq -r .name "$TMP/a.json"); gw=$(jq -r '.gatewayType // ""' "$TMP/a.json"); role=$(role_for "$gw")
    cur="$(jq -r '.accessControl' "$TMP/a.json") $(jq -c '.accessControlRoles' "$TMP/a.json")"
    if [[ "$cur" == "RESTRICTED [\"$role\"]" ]]; then printf '  %-42s %-12s %s (ok)\n' "$name" "$gw" "$role"; continue; fi
    if $CHECK; then printf '  %-42s %-12s %s  <- would set (now %s)\n' "$name" "$gw" "$role" "$cur"; continue; fi
    jq --arg r "$role" '.accessControl="RESTRICTED" | .accessControlRoles=[$r]' "$TMP/a.json" > "$TMP/b.json"
    local code; code=$(curl -sk -u "$A" -o "$TMP/r.json" -w '%{http_code}' -X PUT "$P/$1/$id" -H 'Content-Type: application/json' -d @"$TMP/b.json")
    [[ "$code" == 200 ]] && printf '  %-42s %-12s %s (set)\n' "$name" "$gw" "$role" \
      || { printf '  %-42s HTTP %s %s\n' "$name" "$code" "$(head -c 300 "$TMP/r.json")"; exit 1; }
  done
}
apply apis
apply mcp-servers

echo "== 3. What each user sees in the Publisher"
for u in classicadmin platformadmin; do
  n=$(curl -sk -u "$u:$PW" "$P/apis?limit=500" | jq -r '[.list[]?.name] | join(", ")')
  m=$(curl -sk -u "$u:$PW" "$P/mcp-servers?limit=500" | jq -r '[.list[]?.name] | join(", ")')
  echo "  $u: APIs [$n] MCP [$m]"
done
echo "Publisher: $APIM/publisher  — classicadmin / platformadmin, password $PW"

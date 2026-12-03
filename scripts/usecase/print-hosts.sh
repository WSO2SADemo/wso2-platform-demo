#!/usr/bin/env bash
# print-hosts.sh [<usecase-id>|--all]
# Prints the /etc/hosts lines for the demo: the platform line (scripts/deployment/etc-hosts.wso2-demo,
# <your-ngrok-domain> filled from credentials.json ngrok.domain) and one line per use case from
# use_cases/<id>/usecase.json "hosts" (default: the active use case; --all: every use case).
# Then lists the names your /etc/hosts does not map yet. Read-only — editing /etc/hosts needs sudo,
# so copy the missing lines in by hand.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
SEL=${1:-$(uc_active || true)}
NGROK=$(cred .ngrok.domain)
TEMPLATE="$ROOT_DIR/scripts/deployment/etc-hosts.wso2-demo"
LINES=()
while IFS= read -r l; do LINES+=("${l//<your-ngrok-domain>/$NGROK}"); done < <(sed -n '/^# --- platform ---/,/^$/p' "$TEMPLATE" | grep -v '^#' | grep -v '^$')
if [[ "$SEL" == --all ]]; then ids=$(ls "$ROOT_DIR"/use_cases/*/usecase.json 2>/dev/null | xargs -n1 dirname | xargs -n1 basename)
else ids=$SEL; fi
for id in $ids; do
  m="$ROOT_DIR/use_cases/$id/usecase.json"; [[ -f "$m" ]] || { warn "no manifest for '$id'"; continue; }
  h=$(jq -r '.hosts // [] | join(" ")' "$m"); [[ -n "$h" ]] && LINES+=("# use case: $id" "127.0.0.1	$h")
done
echo "---- /etc/hosts lines ----"; printf '%s\n' "${LINES[@]}"
missing=()
for l in "${LINES[@]}"; do
  [[ "$l" == \#* ]] && continue
  ip=${l%%[[:space:]]*}
  for n in ${l#*[[:space:]]}; do
    awk -v ip="$ip" -v n="$n" '$1==ip { for (i=2;i<=NF;i++) if ($i==n) f=1 } END { exit !f }' /etc/hosts || missing+=("$ip $n")
  done
done
if [[ ${#missing[@]} == 0 ]]; then ok "/etc/hosts maps every name above"
else warn "/etc/hosts is missing: $(printf '%s, ' "${missing[@]}" | sed 's/, $//')"; fi

#!/usr/bin/env bash
# scripts/lib/render-values.sh — fill environment-specific hostnames into committed Helm values files.
#
# Committed values files carry placeholders instead of per-environment hostnames:
#   __IS740_HOST__  -> credentials.json ngrok.domain (IS 7.4.0's public hostname), default is740.demo.choreolabs.com
#
# Usage (after CREDENTIALS_FILE is set):
#   source "$ROOT_DIR/scripts/lib/render-values.sh"
#   VALUES_FILE=$(render_values "$SCRIPT_DIR/platform-gw-min.yaml" "$CREDENTIALS_FILE")
# The rendered copy is a temp file; pass it to `helm -f` in place of the committed one.

# is740_host <credentials.json> — IS 7.4.0's hostname for this environment.
is740_host() {
  local h=""
  [[ -f "${1:-}" ]] && h=$(jq -r '.ngrok.domain // empty' "$1" 2>/dev/null)
  echo "${h:-is740.demo.choreolabs.com}"
}

# render_values <values.yaml> <credentials.json> — prints the path of a rendered temp copy.
render_values() {
  local src="$1" creds="$2" out
  out=$(mktemp "${TMPDIR:-/tmp}/$(basename "$src" .yaml).XXXXXX")
  sed "s/__IS740_HOST__/$(is740_host "$creds")/g" "$src" > "$out"
  echo "$out"
}

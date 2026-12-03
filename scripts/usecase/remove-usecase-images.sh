#!/usr/bin/env bash
# remove-usecase-images.sh <usecase-id> [--dry-run]
#
# Removes the Docker images (in the Colima VM) that belong to a use-case pack that is NOT deployed any more:
# images whose name has the use-case id as a whole word — insurance_customer_agent, insurance-b2b-landing,
# ai-ui-guardrail-app-insurance, ramilu90/energy_backend, ... A switch rebuilds the target pack's images anyway,
# so keeping the previous pack's images only fills the disk (the Colima disk image lives on the Mac's disk).
#
# Safety:
#   - refuses the ACTIVE use case (credentials.json useCase.active)
#   - skips any image a running Kubernetes pod still uses
#   - shared names (customer-agent, internal-agent, platform images) never match: the id must be in the name
# Afterwards `fstrim` inside the Colima VM hands the freed blocks back to macOS.
#
# Called by switch-usecase.sh after the old pack's teardown (skip with KEEP_IMAGES=1).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
UC=${1:?usage: $0 <usecase-id> [--dry-run]}
DRY=""; [[ "${2:-}" == "--dry-run" ]] && DRY=1
log() { echo "[INFO]  $*"; }; ok() { echo "[OK]    $*"; }; warn() { echo "[WARN]  $*"; }

[[ "$UC" =~ ^[a-z][a-z0-9]{2,15}$ ]] || { echo "[ERROR] bad use-case id '$UC'" >&2; exit 1; }
ACTIVE=$(jq -r '.useCase.active // empty' "$ROOT/credentials.json" 2>/dev/null || true)
[[ "$UC" != "$ACTIVE" ]] || { echo "[ERROR] '$UC' is the active use case — not removing its images" >&2; exit 1; }
command -v docker >/dev/null || { warn "docker not found — nothing to do"; exit 0; }

IN_USE=$(kubectl get pods -A -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null | sort -u || true)

IMAGES=$(docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' \
  | awk -v id="$UC" '{ n=$1; sub(/^.*\//, "", n); sub(/:.*$/, "", n);
                        if (n ~ ("(^|[-_])" id "([-_]|$)")) print }')
if [[ -z "$IMAGES" ]]; then ok "no images of '$UC' in Docker"; exit 0; fi

removed=0
while read -r ref id; do
  [[ -n "$ref" ]] || continue
  if grep -qxF "$ref" <<<"$IN_USE"; then warn "kept $ref — used by a running pod"; continue; fi
  if [[ -n "$DRY" ]]; then log "would remove $ref"; continue; fi
  # "No such image" = already gone with an earlier tag of the same image id
  if docker rmi "$ref" >/dev/null 2>&1 || ! docker image inspect "$ref" >/dev/null 2>&1; then
    ok "removed $ref"; removed=$((removed+1))
  else warn "could not remove $ref ($id)"; fi
done <<<"$IMAGES"

if [[ -z "$DRY" && $removed -gt 0 ]] && command -v colima >/dev/null; then
  log "fstrim in the Colima VM (returns the freed space to macOS)"
  colima ssh -- sudo fstrim -a >/dev/null 2>&1 && ok "fstrim done" || warn "fstrim failed (space is freed inside the VM only)"
fi
ok "images of '$UC': $removed removed"

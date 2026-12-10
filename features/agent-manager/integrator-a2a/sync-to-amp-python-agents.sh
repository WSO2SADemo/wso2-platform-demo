#!/usr/bin/env bash
# Copies the two A2A agents and the per-pack runbooks (git-tracked files only) into the amp-python-agents repository, folder a2a/,
# so Agent Manager can build them from there too (Project Paths a2a/concierge-agent and a2a/specialist-agent).
# This folder stays the source: fix here, re-run, then commit and push in amp-python-agents.
#
#   ./sync-to-amp-python-agents.sh [path to amp-python-agents]   (default ~/WSO2Integrator/amp-python-agents)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DEST="${1:-$HOME/WSO2Integrator/amp-python-agents}/a2a"
[[ -d "$(dirname "$DEST")/.git" ]] || { echo "not a git repository: $(dirname "$DEST")"; exit 1; }
for agent in concierge-agent specialist-agent runbooks; do
  rm -rf "${DEST:?}/$agent"
  mkdir -p "$DEST/$agent"
  (cd "$HERE" && git ls-files "$agent" | rsync -a --files-from=- ./ "$DEST/")
done
src=$(cd "$HERE" && git log -1 --format='%h %cs' -- concierge-agent specialist-agent runbooks scenarios)
echo "copied concierge-agent, specialist-agent and runbooks to $DEST (platform repo commit $src)"

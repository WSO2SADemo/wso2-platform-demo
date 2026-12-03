#!/usr/bin/env bash
# One line per gateway request to OPA: ALLOW/DENY, method, path, user, token scopes, API.  (Ctrl+C to stop)
#   --all  replays earlier decisions too
SINCE="--since 1s"; [[ "${1:-}" == "--all" ]] && SINCE=""
docker logs -f $SINCE opa 2>&1 | python3 -u "$(cd "$(dirname "$0")" && pwd)/watch_format.py"

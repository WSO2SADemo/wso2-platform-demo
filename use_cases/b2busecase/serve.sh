#!/usr/bin/env bash
# Serves the B2B landing app on http://localhost:3010 (the origin/callback that
# register-callback.sh adds to InsurancePortalApp). No build step, no deps.
cd "$(dirname "$0")" && echo "B2B landing app: http://localhost:3010" && exec python3 -m http.server 3010

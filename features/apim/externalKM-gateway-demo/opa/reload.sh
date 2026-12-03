#!/usr/bin/env bash
# Pushes energy.rego into the running OPA container (docker "opa", port 8181). No API redeploy needed.
F="$(cd "$(dirname "$0")" && pwd)/energy.rego"
code=$(curl -s -o /tmp/opa-reload.out -w '%{http_code}' -X PUT --data-binary @"$F" -H 'Content-Type: text/plain' \
  http://localhost:8181/v1/policies/energy.rego)
if [[ "$code" == 200 ]]; then echo "[OK]    OPA loaded energy.rego"; else echo "[ERROR] OPA rejected it (HTTP $code):"; cat /tmp/opa-reload.out; echo; exit 1; fi

#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/copy-to-desktop.sh [target-dir]
#
# Copies every artefact the APIM classic gateway + Curity demo shows or runs to one flat folder for easy viewing
# (default /Users/ramindu/Desktop/DemoResources). The demo script uses those Desktop paths. Run it before a demo.
# Prep, fallback and reset scripts (custom-ratelimit.sh, opa/demo-prep.sh, ../../curity/apim-km/*.sh, demo-ui/, devportal-roles/)
# are NOT copied: they need the repo's credentials.json and run from here.
# A Desktop invoke-partner-api.sh with a key/secret pasted in is never overwritten.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../../.." && pwd)"
T="${1:-/Users/ramindu/Desktop/DemoResources}"
mkdir -p "$T"/{policies,opa,apictl,config,curity-connector,diagrams}

cp "$HERE/api/partner-tariff-api.yaml" "$HERE/docs/solution-architecture.png" "$T/"
if [[ -f "$T/invoke-partner-api.sh" ]] && ! grep -q '^CLIENT_KEY=""$' "$T/invoke-partner-api.sh"; then
  echo "[KEEP]  $T/invoke-partner-api.sh has a key pasted in: not overwritten (empty it after the demo)"
else
  cp "$HERE/invoke-partner-api.sh" "$T/"
fi
rm -f "$T"/diagrams/part*.png; cp "$HERE"/docs/part*.png "$T/diagrams/"
cp "$HERE"/policies/validateRequiredHeader_v1.{j2,yaml} "$T/policies/"
cp "$HERE"/opa/{energy.rego,reload.sh,watch.sh,watch_format.py} "$T/opa/"
rsync -a --delete "$HERE/apictl/" "$T/apictl/"
rsync -a --delete --exclude target --exclude .apim-jars "$ROOT/features/curity/apim-km/connector/" "$T/curity-connector/"
cp "$ROOT/k8_deployments/am-all-in-one/aio-min.yaml" "$T/config/aio-min.yaml"
cp "$ROOT/features/curity/apim-km/apim/helm-values.yaml" "$T/config/apim-km-helm-values.yaml"
sed -n '/^## On the Desktop/,$p' "$HERE/README.md" | sed '1s/.*/# Demo resources: APIM classic gateway + Curity/' > "$T/README.md"
chmod +x "$T"/*.sh "$T"/opa/*.sh "$T"/apictl/*.sh
echo "[OK]    Copied to $T:"
(cd "$T" && find . -type f -not -name .DS_Store -not -path "./curity-connector/src/*" | sort | sed 's|^\./|        |')

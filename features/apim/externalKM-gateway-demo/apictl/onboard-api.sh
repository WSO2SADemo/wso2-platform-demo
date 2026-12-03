#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/apictl/onboard-api.sh <api-project-dir> [apictl-env]
#
# API onboarding as a pipeline would do it, with no clicks: import an apictl API project (api.yaml +
# Definitions/ + deployment_environments.yaml) into API Manager, which creates a revision and deploys it to the
# gateway environments listed in the project, then publish it to the Developer Portal and call it once.
#   e.g.  features/apim/externalKM-gateway-demo/apictl/onboard-api.sh features/apim/externalKM-gateway-demo/apictl/EnergyOutageStatusAPI
# Revert: features/apim/externalKM-gateway-demo/apictl/offboard-api.sh <same dir>. Env defaults to "aio" (apictl add env aio --apim https://aio...).
set -euo pipefail
DIR="${1:?Usage: onboard-api.sh <api-project-dir> [apictl-env]}"; ENV="${2:-aio}"
[[ -f "$DIR/api.yaml" ]] || { echo "No api.yaml in $DIR"; exit 1; }
NAME=$(awk '/^  name:/{print $2; exit}' "$DIR/api.yaml"); VER=$(awk '/^  version:/{print $2; exit}' "$DIR/api.yaml")
CTX=$(awk '/^  context:/{print $2; exit}' "$DIR/api.yaml")
step() { echo; echo "== $*"; }

step "1. Log in to API Manager ($ENV)"
echo "admin" | apictl login "$ENV" -u admin --password-stdin -k >/dev/null && echo "logged in"

step "2. Import $NAME $VER (creates a revision, deploys to: $(awk '/deploymentEnvironment:/{printf "%s ", $2}' "$DIR/deployment_environments.yaml"))"
apictl import api -f "$DIR" -e "$ENV" -k --update --rotate-revision

step "3. Publish"
apictl change-status api -a Publish -n "$NAME" -v "$VER" -e "$ENV" -k

step "4. Check"
apictl get apis -e "$ENV" -k -q "name:$NAME"
RES=$(awk '/^paths:/{p=1; next} p && /^  \//{sub(/:$/,"",$1); print $1; exit}' "$DIR"/Definitions/swagger.yaml 2>/dev/null)
for i in $(seq 1 10); do  # the gateway picks up the new revision within a few seconds
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' "https://aio.demo.choreolabs.com${CTX}/${VER}${RES}"); [[ "$CODE" != 404 ]] && break; sleep 2
done
echo "Gateway ${CTX}/${VER}${RES} without a token (expect 401): $CODE"
echo "Done: $NAME is in the Publisher, deployed, and in the Developer Portal."

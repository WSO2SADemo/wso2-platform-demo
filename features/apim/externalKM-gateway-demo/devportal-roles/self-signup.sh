#!/usr/bin/env bash
# features/apim/externalKM-gateway-demo/devportal-roles/self-signup.sh enable|disable — Dev Portal self sign-up WITH admin approval, new users
# land in the external view.
#   enable : registry /_system/governance/apimgt/applicationdata/workflow-extensions.xml -> UserSignUp executor
#            UserSignUpApprovalWorkflowExecutor; tenant-conf SelfSignUp.SignUpRoles = [Internal/subscriber, external]
#   disable: back to UserSignUpSimpleWorkflowExecutor and [Internal/subscriber]
# By hand (what the demo shows): Carbon console https://aio.demo.choreolabs.com/carbon > Registry > Browse > that
# resource > Edit as text; Admin portal > Settings > Advanced > "SelfSignUp". Approve sign-ups: Admin portal >
# Tasks > User Creation.
set -euo pipefail
MODE="${1:?Usage: self-signup.sh enable|disable}"
APIM="${APIM_URL:-https://aio.demo.choreolabs.com}"; A="admin:admin"; AD="$APIM/api/am/admin/v4"
POD=$(kubectl -n apim-aio get pod -o name | grep am-deployment | head -1)
RES=/_system/governance/apimgt/applicationdata/workflow-extensions.xml
SIMPLE='org.wso2.carbon.apimgt.impl.workflow.UserSignUpSimpleWorkflowExecutor'
APPROVAL='org.wso2.carbon.apimgt.impl.workflow.UserSignUpApprovalWorkflowExecutor'
if [[ "$MODE" == enable ]]; then ON=$APPROVAL; OFF=$SIMPLE; ROLES='["Internal/subscriber","external"]'
else ON=$SIMPLE; OFF=$APPROVAL; ROLES='["Internal/subscriber"]'; fi

regsoap() { # action body -> response on stdout (runs inside the APIM pod: the admin services are not on the ingress)
  kubectl -n apim-aio exec -i "$POD" -- sh -c "curl -sk -u $A -H 'Content-Type: text/xml' -H 'SOAPAction: urn:$1' --data-binary @- https://localhost:9443/services/ResourceAdminService" \
    <<<"<soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:ser=\"http://services.resource.registry.carbon.wso2.org\"><soapenv:Body>$2</soapenv:Body></soapenv:Envelope>"
}
CUR=$(regsoap getTextContent "<ser:getTextContent><ser:path>$RES</ser:path></ser:getTextContent>" \
  | python3 -c 'import sys,re,html; s=sys.stdin.read(); m=re.search(r"<ns:return>(.*)</ns:return>",s,re.S); print(html.unescape(m.group(1)) if m else "")')
[[ -n "$CUR" ]] || { echo "Could not read $RES"; exit 1; }
NEW=$(python3 -c '
import sys
on,off=sys.argv[1],sys.argv[2]; t=sys.stdin.read()
t=t.replace("<UserSignUp executor=\"%s\"/>"%off, "<!--UserSignUp executor=\"%s\"/-->"%off)
t=t.replace("<!--UserSignUp executor=\"%s\"/-->"%on, "<UserSignUp executor=\"%s\"/>"%on)
sys.stdout.write(t)' "$ON" "$OFF" <<<"$CUR")
ESC=$(python3 -c 'import sys,html; print(html.escape(sys.stdin.read()))' <<<"$NEW")
regsoap updateTextContent "<ser:updateTextContent><ser:resourcePath>$RES</ser:resourcePath><ser:contentText>$ESC</ser:contentText></ser:updateTextContent>" | grep -q "<ns:return>true" \
  && echo "Workflow: UserSignUp -> ${ON##*.}" || { echo "Registry update failed"; exit 1; }

TC=$(curl -sk -u "$A" "$AD/tenant-config")
curl -sk -u "$A" -o /dev/null -w '' -X PUT "$AD/tenant-config" -H 'Content-Type: application/json' \
  -d "$(jq --argjson r "$ROLES" '.SelfSignUp.SignUpRoles=$r' <<<"$TC")"
echo "SelfSignUp.SignUpRoles -> $(curl -sk -u "$A" "$AD/tenant-config" | jq -c .SelfSignUp.SignUpRoles)"

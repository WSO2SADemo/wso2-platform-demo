# OPA policy for the energy pack's internal API on the CLASSIC gateway (APIM 4.7 "Validate Request with OPA").
# Attach (Publisher > EnergyInternalAPI > Develop > Policies, on POST /energy/agent/contract/update):
#   Server URL http://192.168.5.1:8181/v1/data, Policy energy, Rule allow, Send access token on.
#
#   GET                                  -> allowed (any token the gateway already accepted)
#   POST .../contract/update, .../refund/update -> only if the token's scope has update_contract
#        emp@insu.com (employee: list_contracts)                 -> DENY  (gateway answers 403)
#        manager@insu.com (manager: list_contracts update_contract) -> ALLOW
# The token is the Curity JWT of the employee portal's "Login via Curity" (Classic toggle); the classic gateway
# passes it in input.apiContext.accessToken. Change this file and run reload.sh: no API redeploy.
package energy

import rego.v1

default allow := false

method := upper(input.method)

path := input.path

claims := c if {
	[_, c, _] := io.jwt.decode(input.apiContext.accessToken)
}

scopes := split(claims.scope, " ") if is_string(claims.scope)

scopes := claims.scope if is_array(claims.scope)

write_route if endswith(path, "/energy/agent/contract/update")

write_route if endswith(path, "/energy/agent/refund/update")

allow if method == "GET"

allow if {
	method == "POST"
	write_route
	"update_contract" in scopes
}

reason := "read access" if method == "GET"

reason := "token has update_contract" if {
	method == "POST"
	"update_contract" in scopes
}

reason := sprintf("token scopes %v lack update_contract", [object.get({"s": scopes}, "s", [])]) if {
	method == "POST"
	not "update_contract" in scopes
}

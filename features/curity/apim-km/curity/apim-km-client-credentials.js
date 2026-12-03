/*
 * Curity token procedure, flow base:oauth-token-client-credentials (feature curity/apim-km).
 *
 * Clients that WSO2 API Manager registers through DCR get a Curity-generated UUID client_id. They receive an
 * OPAQUE access token from the custom issuer "apim-opaque"; APIM validates it by introspection and sends a signed
 * backend JWT to the API (phantom token pattern). Every other (statically configured, named) client keeps the
 * profile default, a JWT, so the Platform Gateway key manager flow is unchanged.
 *
 * The introspecting client (apim-km-client) is added to the audience of the opaque tokens.
 */
// Demo claim for the tokens of DCR (Dev Portal) clients. APIM copies it into the backend JWT (connector
// getUserClaims + [apim.jwt] enable_user_claims), so the backend shows it. Change it here (Curity admin UI:
// System > Procedures > apim-km-client-credentials, or features/curity/apim-km/set-claim.sh <value>),
// get a NEW token and call the API: the backend log shows the new value.
var PARTNER_TIER = "silver";

var DCR_CLIENT_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
var OPAQUE_ISSUER = "apim-opaque";
var INTROSPECTING_CLIENT = "apim-km-client";

function result(context) {
  var delegationData = context.getDefaultDelegationData();
  var issuedDelegation = context.delegationIssuer.issue(delegationData);

  var accessTokenData = context.getDefaultAccessTokenData();
  // APIM's Curity key manager maps tokens to Dev Portal apps by the client_id claim (consumerKeyClaim);
  // Curity's JWTs don't carry it by default.
  accessTokenData.client_id = String(context.client.id);
  var issuer = context.accessTokenIssuer;
  if (DCR_CLIENT_ID.test(String(context.client.id))) {
    issuer = context.getAccessTokenIssuer(OPAQUE_ISSUER);
    var aud = accessTokenData.aud;
    var list = [];
    if (aud) {
      if (typeof aud === "string") { list.push(aud); }
      else { var n = (typeof aud.length === "number") ? aud.length : aud.size();
             for (var i = 0; i < n; i++) { list.push(String((typeof aud.length === "number") ? aud[i] : aud.get(i))); } }
    }
    if (list.indexOf(INTROSPECTING_CLIENT) < 0) { list.push(INTROSPECTING_CLIENT); }
    accessTokenData.aud = list;
    accessTokenData.partner_tier = PARTNER_TIER;
  }
  var issuedAccessToken = issuer.issue(accessTokenData, issuedDelegation);

  return {
    scope: accessTokenData.scope,
    access_token: issuedAccessToken,
    token_type: "bearer",
    expires_in: secondsUntil(accessTokenData.exp)
  };
}

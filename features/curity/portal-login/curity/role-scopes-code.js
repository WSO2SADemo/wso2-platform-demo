function result(context) {
  var delegationData = context.getDefaultDelegationData();
  var accessTokenData = context.getDefaultAccessTokenData();
  accessTokenData.client_id = String(context.client.id);  // APIM classic gateway: consumer key claim
  delegationData.scope = filterScopes(delegationData.scope, accessTokenData.roles);
  accessTokenData.scope = filterScopes(accessTokenData.scope, accessTokenData.roles);
  var issuedDelegation = context.delegationIssuer.issue(delegationData);
  var issuedAccessToken = context.accessTokenIssuer.issue(accessTokenData, issuedDelegation);

  var refreshTokenData = context.getDefaultRefreshTokenData();
  refreshTokenData.scope = accessTokenData.scope;
  var issuedRefreshToken = context.refreshTokenIssuer.issue(refreshTokenData, issuedDelegation);

  var responseData = {
    access_token: issuedAccessToken,
    scope: accessTokenData.scope,
    refresh_token: issuedRefreshToken,
    token_type: 'bearer',
    expires_in: secondsUntil(accessTokenData.exp)
  };
  var idTokenData = context.getDefaultIdTokenData();
  if (idTokenData) {
    var idTokenIssuer = context.idTokenIssuer;
    idTokenData.at_hash = idTokenIssuer.atHash(issuedAccessToken);
    responseData.id_token = idTokenIssuer.issue(idTokenData, issuedDelegation);
  }
  return responseData;
}

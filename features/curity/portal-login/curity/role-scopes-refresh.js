function result(context) {
  var accessTokenData = context.getDefaultAccessTokenData(context.delegation);
  accessTokenData.client_id = String(context.client.id);  // APIM classic gateway: consumer key claim
  accessTokenData.scope = filterScopes(accessTokenData.scope, accessTokenData.roles);
  var issuedAccessToken = context.accessTokenIssuer.issue(accessTokenData, context.delegation);
  var refreshToken = context.presentedToken.value;
  if (refreshToken === null) {
    var refreshTokenData = context.getDefaultRefreshTokenData();
    refreshToken = context.refreshTokenIssuer.issue(refreshTokenData, context.delegation);
  }
  return {
    scope: accessTokenData.scope,
    access_token: issuedAccessToken,
    refresh_token: refreshToken,
    token_type: 'bearer',
    expires_in: secondsUntil(accessTokenData.exp)
  };
}

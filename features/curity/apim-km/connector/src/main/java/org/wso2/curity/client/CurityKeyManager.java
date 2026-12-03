package org.wso2.curity.client;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import org.apache.commons.lang.StringUtils;
import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.apache.http.HttpEntity;
import org.apache.http.NameValuePair;
import org.apache.http.client.entity.UrlEncodedFormEntity;
import org.apache.http.client.methods.CloseableHttpResponse;
import org.apache.http.client.methods.HttpDelete;
import org.apache.http.client.methods.HttpGet;
import org.apache.http.client.methods.HttpPost;
import org.apache.http.client.methods.HttpPut;
import org.apache.http.client.methods.HttpRequestBase;
import org.apache.http.entity.ContentType;
import org.apache.http.entity.StringEntity;
import org.apache.http.impl.client.CloseableHttpClient;
import org.apache.http.impl.client.HttpClientBuilder;
import org.apache.http.message.BasicNameValuePair;
import org.apache.http.util.EntityUtils;
import org.wso2.carbon.apimgt.api.APIManagementException;
import org.wso2.carbon.apimgt.api.model.API;
import org.wso2.carbon.apimgt.api.model.AccessTokenInfo;
import org.wso2.carbon.apimgt.api.model.AccessTokenRequest;
import org.wso2.carbon.apimgt.api.model.ApplicationConstants;
import org.wso2.carbon.apimgt.api.model.KeyManagerConfiguration;
import org.wso2.carbon.apimgt.api.model.OAuthAppRequest;
import org.wso2.carbon.apimgt.api.model.OAuthApplicationInfo;
import org.wso2.carbon.apimgt.api.model.Scope;
import org.wso2.carbon.apimgt.api.model.URITemplate;
import org.wso2.carbon.apimgt.impl.APIConstants;
import org.wso2.carbon.apimgt.impl.AbstractKeyManager;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Uses Curity Identity Server as an API Manager key manager.
 *
 * <ul>
 *   <li>Dev Portal "Generate Keys" registers a client in Curity by Dynamic Client Registration (RFC 7591), using
 *       an access token of API Manager's own Curity client with the DCR scope. Read, update and delete use the
 *       registration access token Curity returns (RFC 7592), kept in {@link RegistrationStore}.</li>
 *   <li>Dev Portal "Generate Access Token" calls Curity's token endpoint with the application's credentials.</li>
 *   <li>Opaque (reference) tokens are validated by token introspection (RFC 7662) with API Manager's client.
 *       JWT access tokens are validated by the gateway itself against Curity's JWKS endpoint.</li>
 * </ul>
 * Curity stores client secrets hashed, so a secret is only available in the response to "Generate Keys".
 */
public class CurityKeyManager extends AbstractKeyManager {

    private static final Log log = LogFactory.getLog(CurityKeyManager.class);
    private static final Gson GSON = new Gson();

    private String[] dcrScopes;
    private RegistrationStore registrationStore;

    @Override
    public void loadConfiguration(KeyManagerConfiguration keyManagerConfiguration) throws APIManagementException {
        this.configuration = keyManagerConfiguration;
        String clientId = param(CurityConstants.CLIENT_ID);
        String clientSecret = param(CurityConstants.CLIENT_SECRET);
        String tokenEndpoint = param(APIConstants.KeyManager.TOKEN_ENDPOINT);
        if (StringUtils.isEmpty(clientId) || StringUtils.isEmpty(clientSecret) || StringUtils.isEmpty(tokenEndpoint)) {
            throw new APIManagementException("Curity connector needs Client ID, Client Secret and Token Endpoint");
        }
        String dcrScope = StringUtils.defaultIfEmpty(param(CurityConstants.DCR_SCOPE), CurityConstants.DEFAULT_DCR_SCOPE);
        this.dcrScopes = dcrScope.trim().split("\\s+");
        this.registrationStore = new RegistrationStore();
    }

    // ---------------------------------------------------------------- OAuth clients (DCR)

    @Override
    public OAuthApplicationInfo createApplication(OAuthAppRequest oAuthAppRequest) throws APIManagementException {
        OAuthApplicationInfo appInfo = oAuthAppRequest.getOAuthApplicationInfo();
        if (appInfo == null) {
            return null;
        }
        String endpoint = requiredParam(APIConstants.KeyManager.CLIENT_REGISTRATION_ENDPOINT,
                "Client Registration Endpoint");
        JsonObject request = toRegistrationRequest(appInfo, true);
        HttpPost post = new HttpPost(endpoint);
        post.setHeader(CurityConstants.AUTHORIZATION, CurityConstants.BEARER + dcrAccessToken());
        post.setEntity(new StringEntity(request.toString(), ContentType.APPLICATION_JSON));
        JsonObject response = executeJson(post, "register client in Curity");
        rememberRegistration(response);
        return toOAuthApplicationInfo(response, appInfo);
    }

    @Override
    public OAuthApplicationInfo updateApplication(OAuthAppRequest oAuthAppRequest) throws APIManagementException {
        OAuthApplicationInfo appInfo = oAuthAppRequest.getOAuthApplicationInfo();
        if (appInfo == null || StringUtils.isEmpty(appInfo.getClientId())) {
            return null;
        }
        String clientId = appInfo.getClientId();
        Map<String, String> reg = registrationStore.get(clientId);
        if (reg == null) {
            log.warn("No Curity registration access token stored for client " + clientId
                    + "; update not sent to Curity");
            return appInfo;
        }
        JsonObject request = toRegistrationRequest(appInfo, false);
        request.addProperty(CurityConstants.CLIENT_ID, clientId);
        HttpPut put = new HttpPut(reg.get(CurityConstants.REGISTRATION_CLIENT_URI));
        put.setHeader(CurityConstants.AUTHORIZATION,
                CurityConstants.BEARER + reg.get(CurityConstants.REGISTRATION_ACCESS_TOKEN));
        put.setEntity(new StringEntity(request.toString(), ContentType.APPLICATION_JSON));
        JsonObject response = executeJson(put, "update client " + clientId + " in Curity");
        rememberRegistration(response);
        return toOAuthApplicationInfo(response, appInfo);
    }

    @Override
    public void deleteApplication(String clientId) throws APIManagementException {
        Map<String, String> reg = registrationStore.get(clientId);
        if (reg == null) {
            log.warn("No Curity registration access token stored for client " + clientId
                    + "; delete the client in Curity manually");
            return;
        }
        HttpDelete delete = new HttpDelete(reg.get(CurityConstants.REGISTRATION_CLIENT_URI));
        delete.setHeader(CurityConstants.AUTHORIZATION,
                CurityConstants.BEARER + reg.get(CurityConstants.REGISTRATION_ACCESS_TOKEN));
        execute(delete, "delete client " + clientId + " in Curity");
        registrationStore.remove(clientId);
    }

    @Override
    public OAuthApplicationInfo retrieveApplication(String clientId) throws APIManagementException {
        if (StringUtils.isEmpty(clientId)) {
            return null;
        }
        // Answered from the copy kept at registration/update, NOT by an RFC 7592 read: Curity issues a new
        // client_secret on every read, so reading here (APIM retrieves on every Dev Portal key listing) would
        // silently invalidate the secret the developer holds.
        Map<String, String> reg = registrationStore.get(clientId);
        if (reg != null && StringUtils.isNotEmpty(reg.get(CurityConstants.CLIENT_METADATA))) {
            try {
                JsonObject metadata = JsonParser.parseString(reg.get(CurityConstants.CLIENT_METADATA)).getAsJsonObject();
                return toOAuthApplicationInfo(metadata, null);
            } catch (RuntimeException e) {
                log.warn("Unreadable stored metadata for Curity client " + clientId + ": " + e.getMessage());
            }
        }
        // Clients mapped with "Provide existing keys", or registered before the store existed.
        OAuthApplicationInfo info = new OAuthApplicationInfo();
        info.setClientId(clientId);
        return info;
    }

    @Override
    public OAuthApplicationInfo mapOAuthApplication(OAuthAppRequest oAuthAppRequest) throws APIManagementException {
        OAuthApplicationInfo info = oAuthAppRequest.getOAuthApplicationInfo();
        if (info == null || StringUtils.isBlank(info.getClientId())) {
            throw new APIManagementException("Consumer key is required to map an existing Curity client");
        }
        // Curity keeps secrets hashed and offers no lookup for statically configured clients, so the
        // mapping is accepted as given. A wrong secret shows up on the first token request.
        return info;
    }

    // ---------------------------------------------------------------- Tokens

    @Override
    public AccessTokenInfo getNewApplicationAccessToken(AccessTokenRequest tokenRequest)
            throws APIManagementException {
        String clientId = tokenRequest.getClientId();
        String clientSecret = tokenRequest.getClientSecret();
        String grantType = StringUtils.defaultIfEmpty(tokenRequest.getGrantType(),
                CurityConstants.GRANT_TYPE_CLIENT_CREDENTIALS);
        List<NameValuePair> form = new ArrayList<>();
        form.add(new BasicNameValuePair(CurityConstants.GRANT_TYPE, grantType));
        String scope = join(tokenRequest.getScope());
        if (StringUtils.isNotEmpty(scope)) {
            form.add(new BasicNameValuePair(CurityConstants.SCOPE, scope));
        }
        HttpPost post = new HttpPost(requiredParam(APIConstants.KeyManager.TOKEN_ENDPOINT, "Token Endpoint"));
        post.setHeader(CurityConstants.AUTHORIZATION, basic(clientId, clientSecret));
        post.setEntity(new UrlEncodedFormEntity(form, StandardCharsets.UTF_8));
        JsonObject response = executeJson(post, "get an access token from Curity");

        AccessTokenInfo info = new AccessTokenInfo();
        info.setConsumerKey(clientId);
        info.setConsumerSecret(clientSecret);
        info.setAccessToken(str(response, CurityConstants.ACCESS_TOKEN));
        info.setValidityPeriod(response.has(CurityConstants.EXPIRES_IN)
                ? response.get(CurityConstants.EXPIRES_IN).getAsLong() : 0L);
        String grantedScope = str(response, CurityConstants.SCOPE);
        if (StringUtils.isNotEmpty(grantedScope)) {
            info.setScope(grantedScope.trim().split("\\s+"));
        } else if (tokenRequest.getScope() != null) {
            info.setScope(tokenRequest.getScope());
        }
        info.setTokenValid(true);
        return info;
    }

    @Override
    public String getNewApplicationConsumerSecret(AccessTokenRequest accessTokenRequest) {
        return null;
    }

    /**
     * Validates an opaque access token with Curity's introspection endpoint (RFC 7662). This is what lets the
     * gateway accept reference tokens from clients and pass a JWT (API Manager's backend JWT) to the backend.
     */
    @Override
    public AccessTokenInfo getTokenMetaData(String accessToken) throws APIManagementException {
        AccessTokenInfo tokenInfo = new AccessTokenInfo();
        tokenInfo.setAccessToken(accessToken);
        JsonObject r = introspect(accessToken);

        boolean active = r.has(CurityConstants.ACTIVE) && r.get(CurityConstants.ACTIVE).getAsBoolean();
        tokenInfo.setTokenValid(active);
        if (!active) {
            tokenInfo.setErrorcode(APIConstants.KeyValidationStatus.API_AUTH_INVALID_CREDENTIALS);
            return tokenInfo;
        }
        long iat = r.has(CurityConstants.IAT) ? r.get(CurityConstants.IAT).getAsLong() : 0L;
        long exp = r.has(CurityConstants.EXP) ? r.get(CurityConstants.EXP).getAsLong() : 0L;
        if (iat > 0 && exp > 0) {
            tokenInfo.setIssuedTime(iat * 1000L);
            tokenInfo.setValidityPeriod((exp - iat) * 1000L);
        }
        String consumerKey = str(r, CurityConstants.CLIENT_ID);
        tokenInfo.setConsumerKey(consumerKey);
        String user = StringUtils.defaultIfEmpty(str(r, CurityConstants.USERNAME), str(r, CurityConstants.SUB));
        tokenInfo.setEndUserName(user);
        tokenInfo.setApplicationToken(user == null || user.equals(consumerKey));
        String scope = str(r, CurityConstants.SCOPE);
        // Never leave the scopes null: APIM's scope check then fails with "Unclassified Authentication
        // Failure" (HTTP 500) instead of refusing the call for a missing scope (HTTP 403).
        tokenInfo.setScope(StringUtils.isNotEmpty(scope) ? scope.trim().split("\\s+") : new String[0]);
        tokenInfo.addParameter(CurityConstants.ISS, str(r, CurityConstants.ISS));
        tokenInfo.addParameter(CurityConstants.JTI, str(r, CurityConstants.JTI));
        return tokenInfo;
    }

    @Override
    public AccessTokenRequest buildAccessTokenRequestFromOAuthApp(OAuthApplicationInfo oAuthApplication,
                                                                  AccessTokenRequest tokenRequest)
            throws APIManagementException {
        if (oAuthApplication == null) {
            return tokenRequest;
        }
        if (tokenRequest == null) {
            tokenRequest = new AccessTokenRequest();
        }
        if (oAuthApplication.getClientId() == null) {
            throw new APIManagementException("Consumer key is missing for application "
                    + oAuthApplication.getClientName());
        }
        tokenRequest.setClientId(oAuthApplication.getClientId());
        tokenRequest.setClientSecret(oAuthApplication.getClientSecret());
        Object scopes = oAuthApplication.getParameter(CurityConstants.TOKEN_SCOPE);
        if (scopes instanceof String[]) {
            tokenRequest.setScope((String[]) scopes);
        } else if (scopes instanceof String) {
            tokenRequest.setScope(((String) scopes).split("[,\\s]+"));
        }
        Object validity = oAuthApplication.getParameter(ApplicationConstants.VALIDITY_PERIOD);
        if (validity != null) {
            tokenRequest.setValidityPeriod(Long.parseLong(validity.toString()));
        }
        Object grantType = oAuthApplication.getParameter(CurityConstants.TOKEN_GRANT_TYPE);
        if (grantType != null) {
            tokenRequest.setGrantType(grantType.toString());
        }
        return tokenRequest;
    }

    @Override
    public KeyManagerConfiguration getKeyManagerConfiguration() {
        return configuration;
    }

    @Override
    public String getType() {
        return CurityConstants.CURITY_TYPE;
    }

    @Override
    public OAuthApplicationInfo buildFromJSON(String s) {
        return null;
    }

    @Override
    public OAuthApplicationInfo updateApplicationOwner(OAuthAppRequest appInfoDTO, String owner) {
        return appInfoDTO.getOAuthApplicationInfo();
    }

    // ---------------------------------------------------------------- Not used: scopes stay in Curity

    @Override
    public boolean registerNewResource(API api, Map resourceAttributes) {
        return true;
    }

    @Override
    public Map getResourceByApiId(String apiId) {
        return null;
    }

    @Override
    public boolean updateRegisteredResource(API api, Map resourceAttributes) {
        return true;
    }

    @Override
    public void deleteRegisteredResourceByAPIId(String apiID) {
    }

    @Override
    public void deleteMappedApplication(String consumerKey) {
    }

    @Override
    public Set<String> getActiveTokensByConsumerKey(String consumerKey) {
        return Collections.emptySet();
    }

    @Override
    public AccessTokenInfo getAccessTokenByConsumerKey(String consumerKey) {
        return null;
    }

    @Override
    public Map<String, Set<Scope>> getScopesForAPIS(String apiIdsString) {
        return null;
    }

    @Override
    public void registerScope(Scope scope) {
    }

    @Override
    public Scope getScopeByName(String name) {
        return null;
    }

    @Override
    public Map<String, Scope> getAllScopes() {
        return null;
    }

    @Override
    public void attachResourceScopes(API api, Set<URITemplate> uriTemplates) {
    }

    @Override
    public void updateResourceScopes(API api, Set<String> oldLocalScopeKeys, Set<Scope> newLocalScopes,
                                     Set<URITemplate> oldURITemplates, Set<URITemplate> newURITemplates) {
    }

    @Override
    public void detachResourceScopes(API api, Set<URITemplate> uriTemplates) {
    }

    @Override
    public void deleteScope(String scopeName) {
    }

    @Override
    public void updateScope(Scope scope) {
    }

    @Override
    public boolean isScopeExists(String scopeName) {
        return false;
    }

    @Override
    public void validateScopes(Set<Scope> scopes) {
    }

    // ---------------------------------------------------------------- Helpers

    private JsonObject toRegistrationRequest(OAuthApplicationInfo appInfo, boolean create) {
        JsonObject req = new JsonObject();
        String name = appInfo.getClientName();
        String keyType = (String) appInfo.getParameter(ApplicationConstants.APP_KEY_TYPE);
        String owner = (String) appInfo.getParameter(ApplicationConstants.OAUTH_CLIENT_USERNAME);
        if (create && name != null && keyType != null) {
            String prefix = owner == null ? "" : owner.replaceAll("[^A-Za-z0-9._-]", "_") + "_";
            name = prefix + name + "_" + keyType;
        }
        if (name != null) {
            req.addProperty(CurityConstants.CLIENT_NAME, name);
        }
        Object grants = appInfo.getParameter(APIConstants.JSON_GRANT_TYPES);
        if (grants instanceof String && StringUtils.isNotBlank((String) grants)) {
            req.add(CurityConstants.GRANT_TYPES, toArray(((String) grants).split("[,\\s]+")));
        }
        if (StringUtils.isNotBlank(appInfo.getCallBackURL())) {
            req.add(CurityConstants.REDIRECT_URIS, toArray(appInfo.getCallBackURL().split(",")));
        }
        Map<String, Object> extra = additionalProperties(appInfo);
        String scope = extra.get(CurityConstants.APP_SCOPES) == null ? null
                : extra.get(CurityConstants.APP_SCOPES).toString().trim();
        if (StringUtils.isEmpty(scope)) {
            scope = param(CurityConstants.DEFAULT_APP_SCOPES);
        }
        if (StringUtils.isNotBlank(scope)) {
            req.addProperty(CurityConstants.SCOPE, scope.trim());
        }
        Object authMethod = extra.get(CurityConstants.TOKEN_ENDPOINT_AUTH_METHOD);
        req.addProperty(CurityConstants.TOKEN_ENDPOINT_AUTH_METHOD,
                authMethod == null ? "client_secret_basic" : authMethod.toString());
        return req;
    }

    private OAuthApplicationInfo toOAuthApplicationInfo(JsonObject r, OAuthApplicationInfo request) {
        OAuthApplicationInfo info = new OAuthApplicationInfo();
        info.setClientId(str(r, CurityConstants.CLIENT_ID));
        info.setClientSecret(str(r, CurityConstants.CLIENT_SECRET));
        String name = StringUtils.defaultIfEmpty(str(r, CurityConstants.CLIENT_NAME),
                request == null ? null : request.getClientName());
        info.setClientName(name);
        info.addParameter(ApplicationConstants.OAUTH_CLIENT_NAME, name);
        List<String> redirects = list(r, CurityConstants.REDIRECT_URIS);
        if (!redirects.isEmpty()) {
            info.setCallBackURL(String.join(",", redirects));
        }
        List<String> grants = list(r, CurityConstants.GRANT_TYPES);
        if (!grants.isEmpty()) {
            info.addParameter(APIConstants.JSON_GRANT_TYPES, String.join(" ", grants));
        }
        Map<String, Object> extra = new HashMap<>();
        String scope = str(r, CurityConstants.SCOPE);
        if (scope != null) {
            extra.put(CurityConstants.APP_SCOPES, scope);
        }
        String authMethod = str(r, CurityConstants.TOKEN_ENDPOINT_AUTH_METHOD);
        if (authMethod != null) {
            extra.put(CurityConstants.TOKEN_ENDPOINT_AUTH_METHOD, authMethod);
        }
        info.addParameter(APIConstants.JSON_ADDITIONAL_PROPERTIES, extra);
        return info;
    }

    private void rememberRegistration(JsonObject response) {
        String clientId = str(response, CurityConstants.CLIENT_ID);
        String rat = str(response, CurityConstants.REGISTRATION_ACCESS_TOKEN);
        String uri = str(response, CurityConstants.REGISTRATION_CLIENT_URI);
        if (clientId == null || rat == null) {
            return;
        }
        if (uri == null) {
            Map<String, String> old = registrationStore.get(clientId);
            uri = old != null ? old.get(CurityConstants.REGISTRATION_CLIENT_URI)
                    : StringUtils.removeEnd(param(APIConstants.KeyManager.CLIENT_REGISTRATION_ENDPOINT), "/")
                    + "/" + clientId;
        }
        JsonObject metadata = response.deepCopy();
        metadata.remove(CurityConstants.CLIENT_SECRET);
        metadata.remove(CurityConstants.REGISTRATION_ACCESS_TOKEN);
        registrationStore.put(clientId, rat, uri, metadata.toString());
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> additionalProperties(OAuthApplicationInfo appInfo) {
        Object p = appInfo.getParameter(APIConstants.JSON_ADDITIONAL_PROPERTIES);
        if (p instanceof Map) {
            return (Map<String, Object>) p;
        }
        if (p instanceof String && StringUtils.isNotBlank((String) p)) {
            try {
                Map<String, Object> m = GSON.fromJson((String) p, Map.class);
                return m == null ? Collections.emptyMap() : m;
            } catch (RuntimeException e) {
                log.warn("Ignoring unreadable additional properties: " + e.getMessage());
            }
        }
        return Collections.emptyMap();
    }

    /** Introspection fields that describe the token itself; everything else Curity returns is a claim. */
    private static final Set<String> TOKEN_FIELDS = new HashSet<>(Arrays.asList(
            "active", "client_id", "username", "token_type", "exp", "iat", "nbf", "sub", "aud", "iss", "jti",
            "purpose", "delegationId", "client_type"));

    /**
     * Claims for the backend JWT (X-JWT-Assertion). With {@code [apim.jwt] enable_user_claims = true}, APIM's
     * backend JWT generator calls this for tokens of an external key manager and passes the access token. The
     * token is introspected at Curity and every claim that is not a token field (custom claims added in Curity,
     * plus scope) is returned, so values set in Curity reach the backend inside the gateway-signed JWT.
     */
    @Override
    public Map<String, String> getUserClaims(String username, Map<String, Object> properties)
            throws APIManagementException {
        Map<String, String> claims = new HashMap<>();
        Object token = properties == null ? null : properties.get(CurityConstants.PROP_ACCESS_TOKEN);
        if (!(token instanceof String) || StringUtils.isEmpty((String) token)) {
            return claims;
        }
        JsonObject r = introspect((String) token);
        if (!(r.has(CurityConstants.ACTIVE) && r.get(CurityConstants.ACTIVE).getAsBoolean())) {
            return claims;
        }
        for (Map.Entry<String, JsonElement> e : r.entrySet()) {
            JsonElement v = e.getValue();
            if (TOKEN_FIELDS.contains(e.getKey()) || v == null || v.isJsonNull()) {
                continue;
            }
            claims.put(e.getKey(), v.isJsonPrimitive() ? v.getAsString() : v.toString());
        }
        if (log.isDebugEnabled()) {
            log.debug("Curity claims for the backend JWT: " + claims.keySet());
        }
        return claims;
    }

    private JsonObject introspect(String accessToken) throws APIManagementException {
        List<NameValuePair> form = new ArrayList<>();
        form.add(new BasicNameValuePair(CurityConstants.TOKEN, accessToken));
        form.add(new BasicNameValuePair(CurityConstants.TOKEN_TYPE_HINT, CurityConstants.ACCESS_TOKEN));
        HttpPost post = new HttpPost(requiredParam(APIConstants.KeyManager.INTROSPECTION_ENDPOINT,
                "Introspection Endpoint"));
        post.setHeader(CurityConstants.AUTHORIZATION,
                basic(param(CurityConstants.CLIENT_ID), param(CurityConstants.CLIENT_SECRET)));
        post.setEntity(new UrlEncodedFormEntity(form, StandardCharsets.UTF_8));
        return executeJson(post, "introspect a token at Curity");
    }

    /**
     * A fresh token for every registration, never a cached one: Curity drops issued tokens when the container
     * restarts or the token-service profile is reconfigured, and a cached token then fails DCR with 401
     * invalid_token until it expires. Registrations are rare, so the extra token call is cheap.
     */
    private String dcrAccessToken() throws APIManagementException {
        List<NameValuePair> form = new ArrayList<>();
        form.add(new BasicNameValuePair(CurityConstants.GRANT_TYPE, CurityConstants.GRANT_TYPE_CLIENT_CREDENTIALS));
        form.add(new BasicNameValuePair(CurityConstants.SCOPE, String.join(" ", dcrScopes)));
        HttpPost post = new HttpPost(requiredParam(APIConstants.KeyManager.TOKEN_ENDPOINT, "Token Endpoint"));
        post.setHeader(CurityConstants.AUTHORIZATION,
                basic(param(CurityConstants.CLIENT_ID), param(CurityConstants.CLIENT_SECRET)));
        post.setEntity(new UrlEncodedFormEntity(form, StandardCharsets.UTF_8));
        String token = str(executeJson(post, "get a client registration token"), CurityConstants.ACCESS_TOKEN);
        if (StringUtils.isEmpty(token)) {
            throw new APIManagementException("Could not get a token with scope '" + String.join(" ", dcrScopes)
                    + "' from Curity for client registration. Check the API Manager client in Curity.");
        }
        return token;
    }

    private JsonObject executeJson(HttpRequestBase request, String what) throws APIManagementException {
        request.setHeader("Accept", CurityConstants.APPLICATION_JSON);
        String body = execute(request, what);
        if (StringUtils.isBlank(body)) {
            return new JsonObject();
        }
        JsonElement e = JsonParser.parseString(body);
        if (!e.isJsonObject()) {
            throw new APIManagementException("Unexpected response from Curity while trying to " + what);
        }
        return e.getAsJsonObject();
    }

    private String execute(HttpRequestBase request, String what) throws APIManagementException {
        try (CloseableHttpClient client = HttpClientBuilder.create().useSystemProperties().build();
             CloseableHttpResponse response = client.execute(request)) {
            int status = response.getStatusLine().getStatusCode();
            HttpEntity entity = response.getEntity();
            String body = entity == null ? null : EntityUtils.toString(entity, StandardCharsets.UTF_8);
            if (status < 200 || status >= 300) {
                String msg = "Curity returned HTTP " + status + " while trying to " + what
                        + (body == null ? "" : ": " + body);
                log.error(msg);
                throw new APIManagementException(msg);
            }
            if (log.isDebugEnabled()) {
                log.debug("Curity call OK (" + status + "): " + what);
            }
            return body;
        } catch (IOException e) {
            String msg = "Could not reach Curity while trying to " + what + ": " + e.getMessage();
            log.error(msg, e);
            throw new APIManagementException(msg, e);
        }
    }

    private String param(String name) {
        Object v = configuration == null ? null : configuration.getParameter(name);
        return v == null ? null : v.toString();
    }

    private String requiredParam(String name, String label) throws APIManagementException {
        String v = param(name);
        if (StringUtils.isEmpty(v)) {
            throw new APIManagementException("Curity key manager: '" + label + "' is not configured");
        }
        return v;
    }

    private static String basic(String user, String password) {
        return CurityConstants.BASIC + Base64.getEncoder()
                .encodeToString((user + ":" + password).getBytes(StandardCharsets.UTF_8));
    }

    private static String str(JsonObject o, String member) {
        JsonElement e = o.get(member);
        return e == null || e.isJsonNull() ? null : e.getAsString();
    }

    private static List<String> list(JsonObject o, String member) {
        JsonElement e = o.get(member);
        List<String> out = new ArrayList<>();
        if (e != null && e.isJsonArray()) {
            for (JsonElement i : e.getAsJsonArray()) {
                out.add(i.getAsString());
            }
        } else if (e != null && e.isJsonPrimitive()) {
            out.addAll(Arrays.asList(e.getAsString().split("\\s+")));
        }
        return out;
    }

    private static JsonArray toArray(String[] values) {
        JsonArray a = new JsonArray();
        for (String v : values) {
            if (StringUtils.isNotBlank(v)) {
                a.add(v.trim());
            }
        }
        return a;
    }

    private static String join(String[] values) {
        return values == null ? null : String.join(" ", values).trim();
    }
}

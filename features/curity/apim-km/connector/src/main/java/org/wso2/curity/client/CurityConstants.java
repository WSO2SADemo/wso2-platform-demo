package org.wso2.curity.client;

/**
 * Constants for the Curity key manager connector.
 */
public final class CurityConstants {

    public static final String CURITY_TYPE = "Curity";
    public static final String CURITY_DISPLAY_NAME = "Curity Identity Server";

    // Connection configuration (Admin portal, "Connector Configurations")
    public static final String CLIENT_ID = "client_id";
    public static final String CLIENT_SECRET = "client_secret";
    public static final String DCR_SCOPE = "dcr_scope";
    public static final String DEFAULT_DCR_SCOPE = "dcr";
    public static final String DEFAULT_APP_SCOPES = "default_app_scopes";

    // Application configuration (Dev Portal, "Generate Keys")
    public static final String APP_SCOPES = "scope";
    public static final String TOKEN_ENDPOINT_AUTH_METHOD = "token_endpoint_auth_method";

    // OAuth / DCR (RFC 7591, RFC 7592) parameter names
    public static final String GRANT_TYPE = "grant_type";
    public static final String GRANT_TYPE_CLIENT_CREDENTIALS = "client_credentials";
    public static final String GRANT_TYPES = "grant_types";
    public static final String SCOPE = "scope";
    public static final String CLIENT_NAME = "client_name";
    public static final String REDIRECT_URIS = "redirect_uris";
    public static final String REGISTRATION_ACCESS_TOKEN = "registration_access_token";
    public static final String REGISTRATION_CLIENT_URI = "registration_client_uri";
    public static final String CLIENT_METADATA = "client_metadata";
    public static final String TOKEN = "token";
    public static final String TOKEN_TYPE_HINT = "token_type_hint";
    public static final String ACCESS_TOKEN = "access_token";
    public static final String EXPIRES_IN = "expires_in";

    // Introspection response members (RFC 7662)
    public static final String ACTIVE = "active";
    /** Key of the access token in the properties APIM passes to getUserClaims. */
    public static final String PROP_ACCESS_TOKEN = "accessToken";
    public static final String SUB = "sub";
    public static final String EXP = "exp";
    public static final String IAT = "iat";
    public static final String ISS = "iss";
    public static final String JTI = "jti";
    public static final String USERNAME = "username";

    // APIM token info parameter names
    public static final String TOKEN_SCOPE = "tokenScope";
    public static final String TOKEN_GRANT_TYPE = "tokenGrantType";

    public static final String AUTHORIZATION = "Authorization";
    public static final String BASIC = "Basic ";
    public static final String BEARER = "Bearer ";
    public static final String APPLICATION_JSON = "application/json";

    private CurityConstants() {
    }
}

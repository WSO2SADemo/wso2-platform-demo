// Shared by every use case's mock backend (same file in each; new packs get it from the insurance scaffold).
//
// What a backend does with the backend JWT that the WSO2 classic gateway sends in X-JWT-Assertion
// (APIM [apim.jwt] enable = true), e.g. after the gateway exchanged a Curity opaque token (phantom token pattern):
//   1. verify its signature against the gateway's public keys (JWKS): no shared secret, the keys stay at the gateway
//   2. read the claims the service needs (application, API, key type, end user, scope)
//   3. show that it used them: response header X-Verified-Caller, plus one log line per call
// Calls without the header are untouched. Nothing is enforced: an invalid JWT is logged and reported in the header,
// the call still goes through (in production a backend would reject it). Only claims are logged, never the token.
// Live view:  kubectl -n ballerina logs -f --tail=0 deploy/<pack>-backend-deployment | grep --line-buffered X-JWT-Assertion
import ballerina/http;
import ballerina/jwt;
import ballerina/log;

// The classic gateway's JWKS (same keys as https://aio.demo.choreolabs.com/jwks) and the backend JWT issuer.
configurable string gatewayJwksUrl = "https://aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:8243/jwks";
configurable string gatewayJwtIssuer = "wso2.org/products/am";

const string JWT_ASSERTION_HEADER = "X-JWT-Assertion";
const string VERIFIED_CALLER_HEADER = "X-Verified-Caller";
const string CALLER_CTX_KEY = "jwtAssertionCaller";
const string WSO2_CLAIMS = "http://wso2.org/claims/";

final jwt:ValidatorConfig gatewayJwtValidator = {
    issuer: gatewayJwtIssuer,
    clockSkew: 60,
    signatureConfig: {
        jwksConfig: {
            url: gatewayJwksUrl,
            // demo cluster: the gateway's certificate is not in this backend's trust store
            clientConfig: {secureSocket: {disable: true}}
        }
    }
};

# The interceptors a backend service engages (`createInterceptors()` in main.bal returns this).
public type JwtAssertionInterceptors [JwtAssertionVerifier, VerifiedCallerHeader];

public function jwtAssertionInterceptors() returns JwtAssertionInterceptors => [new, new];

service class JwtAssertionVerifier {
    *http:RequestInterceptor;

    resource function 'default [string... path](http:RequestContext ctx, http:Request req)
            returns http:NextService|error? {
        string|http:HeaderNotFoundError assertion = req.getHeader(JWT_ASSERTION_HEADER);
        if assertion is string {
            ctx.set(CALLER_CTX_KEY, checkJwtAssertion(assertion, req.method, req.rawPath));
        }
        return ctx.next();
    }
}

service class VerifiedCallerHeader {
    *http:ResponseInterceptor;

    remote function interceptResponse(http:RequestContext ctx, http:Response res) returns http:NextService|error? {
        if ctx.hasKey(CALLER_CTX_KEY) {
            string|error caller = ctx.getWithType(CALLER_CTX_KEY);
            if caller is string {
                res.setHeader(VERIFIED_CALLER_HEADER, caller);
            }
        }
        return ctx.next();
    }
}

# Verifies the backend JWT, logs its claims and returns the X-Verified-Caller value.
#
# + assertion - the X-JWT-Assertion value
# + method - HTTP method of the call (for the log line)
# + path - request path (for the log line)
# + return - the X-Verified-Caller header value
function checkJwtAssertion(string assertion, string method, string path) returns string {
    [jwt:Header, jwt:Payload]|jwt:Error decoded = jwt:decode(assertion);
    if decoded is jwt:Error {
        log:printWarn("X-JWT-Assertion received but not decodable", method = method, path = path, 'error = decoded);
        return "signature=unreadable";
    }
    [jwt:Header, jwt:Payload] [header, payload] = decoded;

    // 1. signature, issuer and expiry against the gateway's JWKS
    jwt:Payload|jwt:Error verified = jwt:validate(toBase64UrlSignature(assertion), gatewayJwtValidator);
    string signature = verified is jwt:Payload ? "verified" : "INVALID";

    // 2. the claims a service would use: APIM's own (http://wso2.org/claims/...: application, API, and with
    //    enable_user_claims also the app owner's local user claims) and the ones the gateway copied from the
    //    external key manager's token (e.g. Curity custom claims, scope), which arrive without that prefix
    map<anydata> wso2 = {};
    map<anydata> fromKeyManager = {};
    foreach [string, anydata] [k, v] in payload.entries() {
        if k.startsWith(WSO2_CLAIMS) {
            wso2[k.substring(WSO2_CLAIMS.length())] = v;
        } else if JWT_REGISTERED_CLAIMS.indexOf(k) is () {
            fromKeyManager[k] = v;
        }
    }
    string application = claim(wso2, "applicationname");
    string api = claim(wso2, "apiname");
    string keytype = claim(wso2, "keytype");
    string enduser = claim(wso2, "enduser");

    // 3. log line + response header
    if verified is jwt:Error {
        log:printWarn("X-JWT-Assertion from the API gateway: signature check FAILED", method = method, path = path,
                kid = header.kid, iss = payload.iss, application = application, api = api,
                keyManagerClaims = fromKeyManager.toJsonString(), 'error = verified);
    } else {
        log:printInfo("X-JWT-Assertion from the API gateway: signature verified (gateway JWKS)", method = method,
                path = path, alg = header.alg, kid = header.kid, iss = payload.iss, exp = payload.exp,
                application = application, api = api, keytype = keytype, enduser = enduser,
                subscriber = wso2["subscriber"], tier = wso2["tier"],
                keyManagerClaims = fromKeyManager.toJsonString(), claims = wso2.toJsonString());
    }
    string caller = string `application=${application}; api=${api}; keytype=${keytype}; enduser=${enduser}`;
    foreach [string, anydata] [k, v] in fromKeyManager.entries() {
        string val = v is string ? v : v.toJsonString();
        caller += string `; ${k}=${re `[;=\r\n]`.replaceAll(val, " ")}`;
    }
    return caller + string `; signature=${signature}`;
}

// Registered JWT claims (RFC 7519)
final string[] & readonly JWT_REGISTERED_CLAIMS = ["iss", "sub", "aud", "exp", "nbf", "iat", "jti"];

# APIM 4.7 (U14) encodes the backend JWT's signature in standard Base64 ('+', '/') even with
# `[apim.jwt] encoding = "base64url"` (header and payload are base64url). RFC 7515 JWT libraries reject that, so
# re-encode only the signature segment; the signature bytes, and so the verification, stay exactly the same.
#
# + assertion - the X-JWT-Assertion value
# + return - the same JWT with a base64url signature segment
function toBase64UrlSignature(string assertion) returns string {
    int? lastDot = assertion.lastIndexOf(".");
    if lastDot is () {
        return assertion;
    }
    string signature = assertion.substring(lastDot + 1);
    signature = re `\+`.replaceAll(signature, "-");
    signature = re `/`.replaceAll(signature, "_");
    signature = re `=`.replaceAll(signature, "");
    return assertion.substring(0, lastDot + 1) + signature;
}

function claim(map<anydata> claims, string name) returns string {
    anydata v = claims[name];
    return v is () ? "-" : v.toString();
}

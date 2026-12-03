import ballerina/http;
import ballerina/io;
import ballerina/time;
import wso2/icp.runtime.bridge as _;
// import ballerinax/wso2.apim.catalog as _;
// import ballerinax/moesif as _;

// Customer API listener on port 8082
listener http:Listener customerListener = check new http:Listener(8082);

// Agent API listener on port 8083
listener http:Listener agentListener = check new http:Listener(8083);

// Customer-facing API service
service http:InterceptableService /insurance/customer on customerListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Insurance customer service initialized on port 8082");
    }

    resource function get health() returns http:Ok {
        io:println("Health check received at /insurance/customer/health");
        return {body: {status: "UP"}};
    }

    // Get policy details by username
    resource function post policy(@http:Payload UsernameRequest request) returns PolicyResponse|ErrorResponse {
        string username = request.username;
        InsurancePolicy? policy = policyDatabase[username];

        if policy is () {
            return {message: "No policy found for username: " + username};
        }

        return {
            policyNumber: policy.policyNumber,
            policyType: policy.policyType,
            coverageAmount: policy.coverageAmount,
            premiumAmount: policy.premiumAmount,
            startDate: policy.startDate,
            endDate: policy.endDate,
            status: policy.status,
            organization: policy?.organization
        };
    }

    // Get claims list by username
    resource function post claims(@http:Payload UsernameRequest request) returns Claim[]|ErrorResponse {
        string username = request.username;
        InsurancePolicy? policy = policyDatabase[username];

        if policy is () {
            return {message: "No policy found for username: " + username};
        }

        Claim[]? userClaims = claimsDatabase[username];
        if userClaims is () {
            return [];
        }
        return userClaims;
    }

    // Submit a new claim
    resource function post claims/submit(@http:Payload ClaimSubmitRequest request) returns SuccessResponse|ErrorResponse {
        string username = request.username;
        InsurancePolicy? policy = policyDatabase[username];

        if policy is () {
            return { message: "No policy found for username: " + username };
        }

        if policy.status != "ACTIVE" {
            return {message: "Cannot submit claim. Policy status is: " + policy.status};
        }

        time:Utc currentTime = time:utcNow();
        string claimId = "CLM-" + currentTime[0].toString();

        Claim newClaim = {
            claimId: claimId,
            claimType: request.claimType,
            amount: request.amount,
            description: request.description,
            submittedDate: time:utcToString(currentTime).substring(0, 10),
            status: "PENDING"
        };

        Claim[]? existing = claimsDatabase[username];
        if existing is () {
            claimsDatabase[username] = [newClaim];
        } else {
            existing.push(newClaim);
        }

        return {message: "Claim " + claimId + " submitted successfully and is under review", success: true};
    }
}

// Agent-facing API service
service http:InterceptableService /insurance/agent on agentListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Insurance agent service initialized on port 8083");
    }

    resource function get health() returns http:Ok {
        return {body: {status: "UP"}};
    }

    // List all policies
    resource function get policies() returns InsurancePolicy[] {
        return policyDatabase.toArray();
    }

    // Update policy status
    resource function post policy/update(@http:Payload PolicyUpdateRequest request) returns SuccessResponse|ErrorResponse {
        string policyNumber = request.policyNumber;

        foreach string username in policyDatabase.keys() {
            InsurancePolicy? policy = policyDatabase[username];
            if policy is InsurancePolicy && policy.policyNumber == policyNumber {
                policy.status = request.status;
                policyDatabase[username] = policy;
                return {message: "Policy " + policyNumber + " updated to status: " + request.status, success: true};
            }
        }

        return {message: "Policy not found: " + policyNumber};
    }

    // List all claims across every policyholder, any status — PENDING
    // claims sorted first so the ones needing review surface immediately.
    resource function get claims() returns AgentClaim[] {
        AgentClaim[] pending = [];
        AgentClaim[] others = [];
        foreach string username in claimsDatabase.keys() {
            Claim[]? userClaims = claimsDatabase[username];
            if userClaims is Claim[] {
                foreach Claim c in userClaims {
                    AgentClaim agentClaim = {
                        username: username,
                        claimId: c.claimId,
                        claimType: c.claimType,
                        amount: c.amount,
                        description: c.description,
                        submittedDate: c.submittedDate,
                        status: c.status
                    };
                    if c.status == "PENDING" {
                        pending.push(agentClaim);
                    } else {
                        others.push(agentClaim);
                    }
                }
            }
        }
        foreach AgentClaim ac in others {
            pending.push(ac);
        }
        return pending;
    }

    // Update claim status
    resource function post claim/update(@http:Payload ClaimUpdateRequest request) returns SuccessResponse|ErrorResponse {
        string claimId = request.claimId;

        foreach string username in claimsDatabase.keys() {
            Claim[]? userClaims = claimsDatabase[username];
            if userClaims is Claim[] {
                foreach int i in 0 ..< userClaims.length() {
                    if userClaims[i].claimId == claimId {
                        userClaims[i].status = request.status;
                        claimsDatabase[username] = userClaims;
                        return {message: "Claim " + claimId + " updated to status: " + request.status, success: true};
                    }
                }
            }
        }

        return {message: "Claim not found: " + claimId};
    }
}

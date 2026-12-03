import ballerina/http;
import ballerina/io;
import ballerina/log;

// ICP runtime bridge re-enabled 2026-10-18 (ICP 2.1.0, bridge 2.0.0, Ballerina 2201.14.1);
// its [wso2.icp.runtime.bridge] table lives in Config.toml + the config-map (remove both together).
import wso2/icp.runtime.bridge as _;

// import ballerinax/wso2.apim.catalog as _;
// import ballerinax/moesif as _;

listener http:Listener insurance_agentListener = new (port = 9090);

// The non-OBO "AI Insurance Assistant" chat (POST /insurance_agent/chat,
// backed by an ai:Agent with AiInsuranceMcpToolkit — agents.bal/
// connections.bal) was removed 2026-09-06, along with its UI icon in both
// sample_ui_apps portals. The OBO-delegated chat (/insurance_obo/obo_chat,
// obo_service.bal) is the only chat flow left; this service now only
// carries a generic health check. insurance-agent-api-spec.yaml (the
// published InsuranceAgentChatAPI spec) still documents /insurance_agent/chat
// — left as-is rather than republished, same as the already-documented,
// never-implemented /insurance_agent/privilege_chat (see README.md).
service /insurance_agent on insurance_agentListener {

    function init() returns error? {
        log:printInfo("Initializing Insurance Agent Service");
    }

    resource function get health() returns http:Ok {
        io:println("Health check received at /insurance_agent/health");
        return {body: {status: "UP"}};
    }

}

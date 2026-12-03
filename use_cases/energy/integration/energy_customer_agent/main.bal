import ballerina/http;
import ballerina/io;
import ballerina/log;

// ICP runtime bridge re-enabled 2026-10-18 (ICP 2.1.0, bridge 2.0.0, Ballerina 2201.14.1);
// its [wso2.icp.runtime.bridge] table lives in Config.toml + the config-map (remove both together).
import wso2/icp.runtime.bridge as _;

// import ballerinax/wso2.apim.catalog as _;
// import ballerinax/moesif as _;

listener http:Listener energy_agentListener = new (port = 9090);

// The non-OBO "AI Energy Assistant" chat (POST /energy_agent/chat,
// backed by an ai:Agent with AiEnergyMcpToolkit — agents.bal/
// connections.bal) was removed 2026-09-06, along with its UI icon in both
// sample_ui_apps portals. The OBO-delegated chat (/energy_obo/obo_chat,
// obo_service.bal) is the only chat flow left; this service now only
// carries a generic health check. energy-agent-api-spec.yaml (the
// published EnergyAgentChatAPI spec) still documents /energy_agent/chat
// — left as-is rather than republished, same as the already-documented,
// never-implemented /energy_agent/privilege_chat (see README.md).
service /energy_agent on energy_agentListener {

    function init() returns error? {
        log:printInfo("Initializing Energy Agent Service");
    }

    resource function get health() returns http:Ok {
        io:println("Health check received at /energy_agent/health");
        return {body: {status: "UP"}};
    }

}

import ballerina/http;

// ICP runtime bridge re-enabled 2026-10-18 (ICP 2.1.0, bridge 2.0.0, Ballerina 2201.14.1);
// its [wso2.icp.runtime.bridge] table lives in Config.toml + the config-map (remove both together).
import wso2/icp.runtime.bridge as _;

// import ballerinax/wso2.apim.catalog as _;
// import ballerinax/moesif as _;

// Shared listener for every service in this package — guardrail_service.bal
// (chat/health) and policy_assistance_rag_service.bal (direct RAG query)
// both mount on this, same one-listener-many-services pattern as
// insurance_internal_agent.
listener http:Listener insurance_agentListener = new (port = 9090);

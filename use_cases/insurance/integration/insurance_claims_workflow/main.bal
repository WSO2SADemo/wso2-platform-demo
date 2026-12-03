// insurance_claims_workflow — durable insurance claims on WSO2 Integrator 5.1 (ballerina/workflow)
// running against Temporal (temporal-frontend.temporal.svc.cluster.local:7233, task queue
// INSURANCE_CLAIMS_TASK_QUEUE). Human tasks are decided in the ICP 2.1.0 task inbox by is740
// users mapped to the ICP roles ClaimsAdjuster / ClaimsFinance.
//
//   service.bal    customer REST API (/insurance_claims/...) via the Platform Gateway
//   functions.bal  activities + the standard `processClaim` workflow
//   db.bal         claim status projection in wso2-mysql (database insurance_claims)
//
// ICP runtime bridge: its [wso2.icp.runtime.bridge] table lives in Config.toml + the config-map
// (remove both together).
import wso2/icp.runtime.bridge as _;
// Workflow Management REST API (port 8234, API-key auth) — NOT exposed by any Service; used via
// `kubectl port-forward` for scripted end-to-end tests (complete human tasks, read graphs).
import ballerina/workflow.management.rest as _;

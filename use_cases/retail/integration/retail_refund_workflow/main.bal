// retail_refund_workflow — durable return refunds (Nordvik Studio) on WSO2 Integrator 5.1 (ballerina/workflow)
// running against Temporal (temporal-frontend.temporal.svc.cluster.local:7233, task queue
// RETAIL_REFUNDS_TASK_QUEUE). Refunds up to autoApproveLimit are paid automatically; larger ones
// become human tasks in the ICP 2.1.0 task inbox for is740 users mapped to the ICP roles
// ReturnsAgent / StoreFinance.
//
//   service.bal    customer REST API (/retail_refunds/...) via the Platform Gateway
//   functions.bal  activities + the standard `processRefund` workflow
//   agent.bal      the durable refunds AI agent (refundsAgent)
//   db.bal         refund status projection in wso2-mysql (database retail_refunds)
//
// ICP runtime bridge: its [wso2.icp.runtime.bridge] table lives in Config.toml + the config-map
// (remove both together).
import wso2/icp.runtime.bridge as _;
// Workflow Management REST API (port 8234, API-key auth) — NOT exposed by any Service; used via
// `kubectl port-forward` for scripted end-to-end tests (complete human tasks, read graphs).
import ballerina/workflow.management.rest as _;

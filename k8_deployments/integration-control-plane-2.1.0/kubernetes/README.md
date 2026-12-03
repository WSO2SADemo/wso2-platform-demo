# ICP 2.1.0 Kubernetes manifests

`deployment.yaml`, `service.yaml`, `issuer.yaml`, `cert.yaml` are copied unchanged from
https://github.com/wso2/integration-control-plane/tree/v2.1.0/kubernetes (byte-identical to the
2.0.0 ones; upstream `deployment.yaml` still says `image: wso2icp:2.0.0`).
`icp-config.yaml` is ours (sets `publicBaseUrl`).

Deploy with `scripts/deployment/06-deploy-icp.sh`, not by applying these directly: the script
sets the official image `wso2/wso2-integration-control-plane:2.1.0`, mounts the config, adds the
H2-database PVC + seeding init container, the bash entrypoint workaround, and the Nginx Ingress.
The upstream gateway/route/backend-tls-policy files (NGINX Gateway Fabric) are not used.

ICP 2.1.0 ships with WSO2 Integrator 5.1.0 (`k8_deployments/icp/wso2-integrator-5.1.0-icp-2.1.0.zip`)
and adds the durable-workflow views (Workflow integration type, Human Tasks).

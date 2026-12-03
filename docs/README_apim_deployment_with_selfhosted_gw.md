# WSO2 Full Platform on Kubernetes

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


Kubernetes deployment of WSO2 API Manager 4.7.0, Identity Server 7.3.0, Integration Control Plane 2.0.0, and Ballerina integrations — with Moesif analytics, IS 7 key manager, and a CI/CD pipeline.

Full article: https://rami-desilva.medium.com/kubernetes-deployment-of-wso2-api-manager-and-its-components-ballerina-and-identity-server-while-58c8817ba65b

---

## Component Versions

| Component | Version | Image |
|---|---|---|
| APIM All-in-One | 4.7.0 | `ramilu90/wso2am-aio-arm:4.7.0` |
| External / Internal Gateway | 4.7.0 | `ramilu90/wso2am-gw-arm:4.7.0` |
| Identity Server | 7.3.0 | `ramilu90/wso2is-arm:7.3.0` |
| Integration Control Plane | 2.0.0 | `wso2/wso2-integration-control-plane:2.0.0` (official, no build needed) |

---

## Prerequisites

### 1. Replace folder paths

Search and replace `/Users/ramindu/wso2/general_demo/demo_resources/` with the path where this repo is cloned.

### 2. Install Colima or connect to your K8s cluster

```bash
# Local (Colima / Rancher Desktop)
colima start --cpu 8 --memory 10 --disk 80 --kubernetes --dns 8.8.8.8

# AKS
az aks get-credentials --resource-group rg-wso2_poc-ramindus --name customer_ramindus_aks --overwrite-existing
```

### 3. Install Nginx Ingress

If running on Rancher Desktop, disable Traefik first: **Preferences → Kubernetes → uncheck Enable Traefik → Apply/Restart**.

```bash
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.progressDeadlineSeconds=600
```

**On AKS, GKE, EKS, or any other managed cloud Kubernetes**, add
`--set controller.service.externalTrafficPolicy=Local` to that command (or
`kubectl patch svc ingress-nginx-controller -n ingress-nginx -p '{"spec":{"externalTrafficPolicy":"Local"}}'`
after the fact). Without it, the cloud load balancer's health probe hits
nginx's default backend on `/` and gets a 404, which the LB counts as
unhealthy — so it silently drops **all** external traffic to the ingress,
even though every pod, Service, and NSG/firewall rule looks correctly
configured. See "Troubleshooting" below.

### 4. Create namespaces

```bash
for ns in iam apim-aio apim-gw selfhosted-gw databases ballerina icp cert-manager; do
  kubectl create namespace $ns
done
```

### 5. Build Docker images

#### ARM64 (Apple Silicon / ARM nodes)

```bash
cd image_builders/am-arm-image-builder-aio
docker build -t ramilu90/wso2am-aio-arm:4.7.0 .
docker push ramilu90/wso2am-aio-arm:4.7.0

cd image_builders/am-arm-image-builder-gateway
docker build -t ramilu90/wso2am-gw-arm:4.7.0 .
docker push ramilu90/wso2am-gw-arm:4.7.0

# Download the IS notification jar required for the APIM event interceptor (IS 7 key manager connector)
curl -L -o image_builders/is-arm-image-builder/wso2is.notification.event.handlers-2.1.3.jar \
  "https://github.com/wso2-extensions/identity-notification-push/releases/download/v2.1.3/wso2is.notification.event.handlers-2.1.3.jar"

cd image_builders/is-arm-image-builder
docker build -t ramilu90/wso2is-arm:7.3.0 .
docker push ramilu90/wso2is-arm:7.3.0

# ICP no longer needs a custom build — as of 2026-06-15, WSO2's official
# wso2/wso2-integration-control-plane:2.0.0 on Docker Hub is multi-arch
# (amd64 + arm64), so 06-deploy-icp.sh pulls it directly.
```

#### AMD64 (AKS / x86 nodes)

```bash
docker buildx create  # only needed once

cd image_builders/am-arm-image-builder-aio
docker buildx build --platform linux/amd64 -t ramilu90/wso2am-aio-amd64:4.7.0 --push .

cd image_builders/am-arm-image-builder-gateway
docker buildx build --platform linux/amd64 -t ramilu90/wso2am-gw-amd64:4.7.0 --push .

# Download notification jar first (if not already present)
curl -L -o image_builders/is-arm-image-builder/wso2is.notification.event.handlers-2.1.3.jar \
  "https://github.com/wso2-extensions/identity-notification-push/releases/download/v2.1.3/wso2is.notification.event.handlers-2.1.3.jar"

cd image_builders/is-arm-image-builder
docker buildx build --platform linux/amd64 -t ramilu90/wso2is-amd64:7.3.0 --push .

# ICP: no build needed here either — same official multi-arch image as above.
```

After building, get the digest (`sha256:...`) and update:
- `k8_deployments/am-all-in-one/aio-min.yaml` — `wso2.deployment.image.digest`
- `k8_deployments/kubernetes-is-7.3.0.1/values.yaml` — `deployment.image.digest`

---

## Infrastructure Setup

### Install MySQL

```bash
kubectl apply -f k8_deployments/am-is-database/mysql-deployment.yaml
```

Port-forward and create databases:

```bash
kubectl port-forward svc/wso2-mysql 3306:3306 -n databases
```

```sql
CREATE DATABASE WSO2AM_DB_460;
CREATE DATABASE WSO2AM_SHARED_DB_460;
ALTER DATABASE WSO2AM_DB_460 CHARACTER SET latin1;
ALTER DATABASE WSO2AM_SHARED_DB_460 CHARACTER SET latin1;
CREATE USER IF NOT EXISTS 'wso2carbon'@'%' IDENTIFIED BY 'wso2carbon';
GRANT ALL PRIVILEGES ON WSO2AM_DB_460.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2AM_SHARED_DB_460.* TO 'wso2carbon'@'%';

CREATE DATABASE WSO2_SHARED_DB_720;
CREATE DATABASE WSO2_IDENTITY_DB_720;
CREATE DATABASE AGENT_DB_720;
ALTER DATABASE WSO2_IDENTITY_DB_720 CHARACTER SET latin1;
ALTER DATABASE WSO2_SHARED_DB_720 CHARACTER SET latin1;
ALTER DATABASE AGENT_DB_720 CHARACTER SET latin1;
GRANT ALL PRIVILEGES ON WSO2_SHARED_DB_720.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON WSO2_IDENTITY_DB_720.* TO 'wso2carbon'@'%';
GRANT ALL PRIVILEGES ON AGENT_DB_720.* TO 'wso2carbon'@'%';
FLUSH PRIVILEGES;
```

Run DB scripts from the WSO2 AM 4.7.0 / IS 7.3.0 product distributions. These distributions are ~1GB product zips and are **not part of this repo** — they must already be extracted somewhere on your machine (e.g. downloaded from the WSO2 site/GitHub releases and unzipped).

**APIM:** use `scripts/deployment/load-am-dbscripts.sh` instead of running the commands by hand. It looks for a local `wso2am-4.7.0` distribution in a few default locations:
- `~/wso2/products/wso2am-4.7.0`
- `~/wso2/general_demo/wso2am-4.7.0`
- `wso2am-4.7.0` next to the repo root

```bash
./scripts/deployment/load-am-dbscripts.sh
```

If none of the default paths contain a `dbscripts/` folder, the script prompts for the distribution path instead of failing:

```
Could not find a WSO2 API Manager 4.7.0 distribution (with dbscripts/) in:
  - ~/wso2/products/wso2am-4.7.0
  - ~/wso2/general_demo/wso2am-4.7.0
  - <repo-root>/wso2am-4.7.0

Enter the path to your local wso2am-4.7.0 distribution:
```

**IS** — nothing to do by hand: `./scripts/deployment/02-deploy-is.sh` creates `WSO2_SHARED_DB_720`,
`WSO2_IDENTITY_DB_720` and `AGENT_DB_720`, grants `wso2carbon`, and loads the 7.3.0 schema once (skipped
if already present). Schema source: `~/wso2/products/wso2is-7.3.0/dbscripts` (override with `IS_DIST=`),
else extracted from the IS image. Mapping, for reference:

```bash
# WSO2_SHARED_DB_720   <- dbscripts/mysql.sql                       (60 tables; REG_ASSOCIATIONS is commented out upstream)
# WSO2_IDENTITY_DB_720 <- dbscripts/identity/mysql.sql + consent/mysql.sql   (162 + 10; the consent datasource points here)
# AGENT_DB_720         <- dbscripts/identity/agent/mysql.sql        (4)
```

### Network configuration

Get the Nginx Ingress external IP:

```bash
kubectl get svc -n ingress-nginx
```

Add to `/etc/hosts`:

```
127.0.0.1 is.demo.choreolabs.com aio.demo.choreolabs.com gw.demo.choreolabs.com extgw.demo.choreolabs.com icp.demo.choreolabs.com
```

> **Why `127.0.0.1` actually works (Colima/Lima only):** these hostnames
> resolving to `127.0.0.1` isn't pointing at a route to the cluster's own
> network (`192.168.5.1`, the LoadBalancer EXTERNAL-IP, is generally **not**
> reachable directly from the host at all — confirmed live, `curl`/`ping`
> to it both hang from the Mac). It works because Colima runs on Lima,
> which **automatically forwards every TCP port a process inside the VM
> listens on straight to `127.0.0.1:<same port>` on the host**, over an SSH
> multiplexed session (look for `ssh: .../colima/ssh.sock [mux]` in `ps
> aux`, LISTENing on 443/8443/9443/etc. via `lsof -nP -iTCP:<port>
> -sTCP:LISTEN`). This is why a stray `kubectl port-forward` on one of
> these same ports is dangerous, not just redundant — see "Troubleshooting"
> below.

On a local/bare-metal machine, patch Nginx with your IP(s):

```bash
kubectl patch svc ingress-nginx-controller -n ingress-nginx --type='json' \
  -p='[{"op":"replace","path":"/spec/externalIPs","value":["192.168.1.171","192.168.5.1"]}]'
```

On AKS, annotate for health probe:

```bash
kubectl annotate svc ingress-nginx-controller -n ingress-nginx \
  service.beta.kubernetes.io/azure-load-balancer-health-probe-request-path=/healthz
```

Update the Nginx ClusterIP in `scripts/deployment/coredns-custom.yaml` (used by CoreDNS so pods can resolve `*.demo.choreolabs.com`):

```bash
kubectl get svc ingress-nginx-controller -n ingress-nginx
# Copy the CLUSTER-IP and update coredns-custom.yaml
```

---

## Deployment — Step by Step

Run scripts in order from the repo root.

### Step 1 — Secrets, keystores, CoreDNS

```bash
./scripts/deployment/01-create-secrets-and-core-dns.sh
```

This script:
- Runs `generic_keystores_secrets/apim/new_keys/key_gen.sh` — generates `wso2carbon.jks` with SANs covering all internal service FQDNs (`aio.demo.choreolabs.com`, `is.demo.choreolabs.com`, `gw.demo.choreolabs.com`, `*.apim-aio.svc.cluster.local`, `*.apim-gw.svc.cluster.local`, etc.) and deploys keystores to `apim-aio`, `apim-cp`, `apim-gw` namespaces
- Runs `generic_keystores_secrets/integration/key_gen.sh` — generates Ballerina `keystore.p12` / `truststore.p12` (imports `wso2carbon.crt` as `control-cert` so Ballerina services can call APIM over HTTPS)
- Applies CoreDNS config so in-cluster pods resolve `*.demo.choreolabs.com`
- Applies APIM secrets (Moesif key, etc.)

> **Important:** The `wso2carbon.crt` generated here is imported into the Ballerina truststore. If you regenerate keys, always re-run `generic_keystores_secrets/integration/key_gen.sh` and redeploy the `ballerina-integration-secret`.

### Step 2 — Identity Server

```bash
./scripts/deployment/02-deploy-is.sh
```

Deploys WSO2 IS 7.3.0 into the `iam` namespace (`https://is.demo.choreolabs.com`, console `/console`, `admin`/`admin`).
Idempotent (`helm upgrade --install`). In order, it:

1. Creates the three MySQL databases and loads the schema (see *Install MySQL*).
2. Syncs `iam/wso2is-keystore-secret` from `generic_keystores_secrets/apim/new_keys` whenever it differs
   (and restarts IS). A stale copy from an older `key_gen.sh` run once made IS serve a cert APIM didn't
   trust (`curl` verify=18 from the APIM pod).
3. Creates the ingress TLS secret `iam/is-tls` if missing (step 15 later swaps in the mkcert cert).
4. Installs the chart, then patches the Service with an extra port **443 → 9443**.
5. Points **in-cluster** `is.demo.choreolabs.com` at the IS Service ClusterIP by patching the live `coredns-custom`
   ConfigMap (the repo's `coredns-custom.yaml` holds AKS IPs, so it is not applied here). Inside the
   cluster, APIM and the gateways therefore reach IS directly and see its `wso2carbon` cert, which APIM's
   truststore already trusts. From the Mac, `is.demo.choreolabs.com` still goes through the ingress with the
   browser-trusted mkcert cert. Same pattern as `ai.gw.demo.choreolabs.com` / `platform.gw.demo.choreolabs.com`.
6. Runs step 15 (if mkcert is set up), so `https://is.demo.choreolabs.com` is trusted in the browser.

Resources are trimmed to fit the 10 GiB colima VM (1.5 GB heap, 1.5Gi request / 3Gi limit), and the
image is pulled `IfNotPresent`. TOTP is enabled (`deploymentToml.totp.enabled: true`), because
InsurancePortalApp's login has a TOTP second step.

Key configs in `k8_deployments/kubernetes-is-7.3.0.1/confs/deployment.toml` (per the APIM docs for an IS 7 key manager):

- `authorize_all_scopes = true` — required for IS 7 key manager connector
- `[[resource.access_control]]` for `/scim2/Me` — allows APIM to fetch user info
- `[[event_listener]]` for `ApimOauthEventInterceptor` — notifies APIM on token revocation at `https://aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:9443/internal/data/v1/notify`

IS uses `ramilu90/wso2is-arm:7.3.0` which includes:
- `wso2is.notification.event.handlers-2.1.3.jar` in `repository/components/dropins/` — required for the APIM event interceptor
- `mysql-connector-j-8.4.0.jar` in `repository/components/lib/`

### Step 2.1 — (optional) Identity Server 7.4.0-SNAPSHOT

Run this step only after Step 2 and `setup-is-identity-resources.sh`, because it copies 7.3.0's data.

```bash
# ramilu90/wso2is-arm:7.4.0-SNAPSHOT is pulled from Docker Hub; rebuild (image_builders/is-arm-image-builder/Dockerfile.is740) only to change it
generic_keystores_secrets/is740/key_gen.sh
./scripts/deployment/02.1-deploy-is740.sh
# /etc/hosts (sudo): copy the lines from scripts/deployment/etc-hosts.wso2-demo, with your ngrok domain
# (ngrok hostname background: docs/README_is740_deployment.md, "Update 2026-10-04/06")
./scripts/wso2_component_configurations/switch-identity-provider.sh is740
```

What the step sets up:

- **Deployment:** IS 7.4.0 runs as release `wso2is740` in `iam` at `https://is740.demo.choreolabs.com`.
- **Databases:** `WSO2_SHARED_DB_is740`, `WSO2_IDENTITY_DB_is740` and `AGENT_DB_is740` are copies of
  the `_720` DBs. The hostname is rewritten, the 7.3.0 → 7.4.0 schema delta is applied, and the
  result is verified against a fresh 7.4.0 schema.
- **Same data:** users, apps (same client IDs and secrets), agents and orgs are the same as on 7.3.0.
- **TLS:** IS 7.4.0 serves its own TLS cert (SAN `is740.demo.choreolabs.com`), which 02.1 imports into APIM's
  live truststore. This restarts APIM.
- **Key managers:** the APIM key manager is `WSO2IS740`. The gateways trust it as key manager
  `WSO2IS740`.
- **One IS at a time:** the switch scales the other IS to 0 and disables its key manager.

Details: [README_is740_deployment.md](README_is740_deployment.md).

### Step 3 — APIM All-in-One

```bash
./scripts/deployment/03-deploy-apim-aio.sh
```

Deploys APIM 4.7.0 AIO into `apim-aio`. This script also creates the custom Nginx Ingress for `aio.demo.choreolabs.com`:

| Path prefix | Backend port | Purpose |
|---|---|---|
| `/publisher`, `/devportal`, `/admin`, `/carbon` | 9443 | Management portals |
| `/oauth2`, `/api/am`, `/services`, `/keymanager-operations` | 9443 | Token endpoint + REST APIs |
| `/authenticationendpoint`, `/accountrecoveryendpoint`, `/commonauth` | 9443 | Login/auth flows |
| `/oidc`, `/logincontext`, `/internal` | 9443 | OIDC + internal notifications |
| `/` (catch-all) | 8243 | API gateway — all API invocations |

> **Critical:** `kubernetes.ingress.management.hostname: "aio.demo.choreolabs.com"` must remain set in `aio-min.yaml` even with `enabled: false`. The Helm chart uses this value for the `hostname` in `deployment.toml` — which sets the token issuer URL and JWKS endpoint. If missing, APIM defaults to `am.demo.choreolabs.com` and all JWT validation fails.

Supported gateway types (`aio-min.yaml`):
```yaml
wso2:
  apim:
    configurations:
      gatewayType: "Regular,APK,AWS,Azure,Kong,Envoy,APIPlatform"
```

### Step 4 — Update truststores with ingress certs

> Before this step, ensure `/etc/hosts` maps `aio.demo.choreolabs.com` and `is.demo.choreolabs.com` to the Nginx IP.

```bash
./scripts/deployment/04-update-truststores-with-ingress-certs.sh
```

Fetches live TLS certs from the `aio.demo.choreolabs.com` and `is.demo.choreolabs.com` ingresses and imports them into the APIM/IS client truststores so the gateway can call the control plane over HTTPS. Restart IS and APIM AIO after this step.

> APIM → IS calls (the key manager's DCR, introspection, JWKS, and API-resource/role requests) no longer
> depend on this step. In-cluster `is.demo.choreolabs.com` resolves to the IS Service, not the ingress (Step 2), and
> IS serves the same `wso2carbon` cert APIM already trusts.

### Step 5 — External Gateway (optional)

```bash
./scripts/deployment/05-deploy-gateways.sh
```

Deploys the external gateway into `apim-gw`. Skip if using AIO's built-in gateway only.

### Step 5.1 — Platform (Self-Hosted) Gateway (optional)

```bash
./scripts/deployment/05.1-deploy-platform-gateways.sh
```

Deploys the Envoy-based platform gateway into `selfhosted-gw` using WSO2's Gateway Helm Chart `1.2.2` (pulled live from `oci://ghcr.io/wso2/api-platform/helm-charts/gateway`). The script prompts for:
- **Gateway registration token** — generate in **APIM Admin Portal → Gateways → Add WSO2 Gateways → Platform Gateway**. Defaults to `credentials.json`'s `platformGateway.registrationToken` if present (`Enter` to reuse).
- **Moesif key** (optional) — defaults to `credentials.json`'s `APIPlatformMoesif.key` if present.

> **The Moesif key alone doesn't enable analytics — `platform-gw-min.yaml`
> also needs a `gateway.config.analytics`/`gateway.config.collector` block,
> which was missing entirely until this was found and fixed.** Confirmed
> live: `apim-selfhosted-gw-config`'s rendered `config.toml` had zero
> `analytics`/`collector`/`moesif` occurrences even with the Moesif key set
> via `--set gateway.gatewayRuntime.deployment.env.moesifKey=...` above — the
> chart's `gateway-config.yaml` ConfigMap template (verified against the
> actually-deployed 1.2.2 chart via `helm pull`, not any older vendored
> source) only emits `[analytics]`/`[collector]` when those keys are set in
> values. `MOESIF_KEY` is only read inside the Moesif publisher's
> constructor, which is never called without an `[analytics]` block — so the
> key did nothing on its own. `platform-gw-min.yaml` now sets
> `gateway.config.analytics.enabled: true` (with a placeholder
> `publishers.moesif.application_id` — required non-empty for config
> validation, but the real value always comes from `MOESIF_KEY` at runtime)
> plus `gateway.config.collector` (`request_headers`/`response_headers`/
> `server.mode: "uds"`), matching the current schema documented at
> `docs/api-gateway/1.2.0/analytics/moesif-analytics/` — this chart version
> also still accepts the older, deprecated `analytics.grpc_event_server`/
> `access_logs_service` keys, but `collector`/`collector.server` is what the
> docs say to use going forward. Applied via `helm upgrade platform-gw ... -f
> platform-gw-min.yaml --reuse-values` (reuses the release's already-stored
> registration token/Moesif key, no need to re-enter either). Confirmed live
> afterward: `[analytics]`/`[collector]` present in the ConfigMap, and
> `apim-selfhosted-gw-gateway-runtime`'s logs show `"Moesif publisher added"`
> on startup with 0 restarts.

The gateway connects to APIM via WebSocket at `wss://aio.demo.choreolabs.com/...`. Register it in APIM with:
```
https://apim-selfhosted-gw-gateway-runtime.selfhosted-gw.svc.cluster.local:8443
```

> **Naming:** `platform-gw-min.yaml` sets `fullnameOverride: "apim-selfhosted-gw"`. The chart's service template always appends `-gateway-runtime` to the fullname (`{{ fullname }}-gateway-runtime`), so the actual runtime Service — and the cert-manager `Certificate` SAN covering it — is `apim-selfhosted-gw-gateway-runtime`, not `apim-selfhosted-gw` alone. Use the full name above when registering the gateway.

cert-manager (`v1.19.1`, installed via its Helm OCI chart) is required and installed automatically by the script.

Chart `1.2.x` is fail-closed on at-rest encryption: the script generates a one-time AES-256 key on first run and stores it as the `platform-gw-encryption-keys` secret. Re-running the script to upgrade an existing deployment leaves that secret untouched — deleting/regenerating it would make anything already encrypted with the old key unreadable.

> **Client-facing (data-plane, port 8443) TLS cert:** the chart has no
> values key for this at all — its bundled default listener cert is
> self-generated internally with a hardcoded SAN matching only the internal
> Service FQDN, and (confirmed live) regenerates on its own even without a
> pod restart, silently invalidating any browser cert-trust exception
> already granted for it. The script now applies a real, stable
> cert-manager `Certificate` for it instead
> (`scripts/deployment/platform-gw-runtime-cert.yaml`, reusing the same
> self-signed Issuer the chart's own controller cert creates), wired in via
> `gateway.config.router.downstream_tls.cert_path`/`key_path` +
> `extraVolumes`/`extraVolumeMounts` on **both** `controller.deployment`
> and `gatewayRuntime.deployment` in `platform-gw-min.yaml` — the
> controller reads the file itself to build the listener config it pushes
> to gateway-runtime's Envoy via xDS, so it needs the mount too, not just
> gateway-runtime. On a genuinely fresh cluster (the Issuer doesn't exist
> until this same script's first `helm upgrade` creates it), this step
> skips gracefully with a note to re-run the script once. Its SAN covers
> both the internal FQDN and `platform.gw.demo.choreolabs.com` — see "Network
> configuration" above and `use_cases/insurance/README.md`'s Step 17 for
> the live incident (cert warnings → CORS error → this fix) that found all
> of this. If you want browser-facing access under that hostname rather
> than just in-cluster/`kubectl port-forward` access, add its ClusterIP to
> `scripts/deployment/coredns-custom.yaml` (own dedicated entry, same
> pattern as `ai.gw.demo.choreolabs.com` — this Service isn't fronted by
> ingress-nginx) and a matching `/etc/hosts` entry on the client machine.

### Step 6 — Integration Control Plane

```bash
./scripts/deployment/06-deploy-icp.sh
```

Deploys ICP 2.0.0 into the `icp` namespace. Key behaviours:
- Uses the official `wso2/wso2-integration-control-plane:2.0.0` (Docker Hub, multi-arch — confirmed arm64 as of 2026-06-15). Confirmed against both the WSO2 GitHub `integration-control-plane` repo (v2.0.0 is still the latest stable tag; the vendored `kubernetes/` manifests here are byte-identical to that release) and Docker Hub's tag listing — no newer stable release exists.
- Mounts `k8_deployments/integration-control-plane-2.0.0/kubernetes/icp-config.yaml` as `conf/deployment.toml` so the frontend writes `https://icp.demo.choreolabs.com` (not `localhost`) into `www/config.json`. Mount path is `/home/wso2carbon/wso2-integration-control-plane-2.0.0/conf/deployment.toml` — the official image's user (`wso2carbon`) and install dir name differ from the old custom `ramilu90/wso2icp-arm` image (`wso2`, `...-2.0.0-SNAPSHOT`).
- **Overrides the container command.** The official image's `docker-entrypoint.sh` runs `sh bin/icp.sh` (POSIX `sh`/dash), but `icp.sh` uses bash array syntax (`JAVA_OPTS=()`) and crash-loops under dash with `Syntax error: "(" unexpected`. The script's patch replicates the entrypoint's config-copy step but invokes `icp.sh` with `bash` instead — this looks like a genuine bug in the 2.0.0 image, not something specific to this cluster.
- Extracts ICP's self-signed cert on port **9446** and imports it into the Ballerina truststore
- Recreates `ballerina-integration-secret` with the updated truststore
- Restarts all Ballerina deployments

> **ICP port reference:** port 9446 = web console + GraphQL + observability, port 9445 = runtime API (used by Ballerina integrations), port 9449 = OpenSearch.

**Both insurance integrations are connected as of 2026-09-08.** A project
"Insurance" (`insurance`) with two integrations — `insurance-customer-agent`
and `insurance-internal-agent` — was created via ICP's GraphQL API
(`createProject`/`createComponent`/`createOrgSecret` mutations against
`https://icp.demo.choreolabs.com/graphql`, authenticated with the default `admin`/`admin`
login), scoped to the built-in `dev` environment. Each integration's
`main.bal` has `import wso2/icp.runtime.bridge as _;`, and each
`config-map-insurance_*.yaml` (+ local `Config.toml`) carries its own
`[wso2.icp.runtime.bridge]` block:
```toml
[wso2.icp.runtime.bridge]
environment = "dev"
project     = "insurance"
integration = "insurance-customer-agent"   # or insurance-internal-agent
runtime     = "insurance-customer-agent-1" # or insurance-internal-agent-1
secret      = "<generated via createOrgSecret, one-time-displayed — see ICP console to rotate>"
serverUrl   = "https://icp-service.icp.svc.cluster.local:9445"
```
The secret is a `wso2/icp.runtime.bridge` module configurable, not one of
this project's own — same reasoning as `ballerinax.amp`'s `apiKey` above, it
goes directly in the (gitignored) ConfigMap rather than through
`cloud.secret.envs`. `enableSSL` is left at its default `false`, so the
bridge doesn't need the ICP self-signed cert trusted (the truststore import
above happens anyway, as belt-and-suspenders). Both runtimes confirmed
`status: RUNNING` with live heartbeats via ICP's `runtimes(componentId: ...)`
GraphQL query after redeploying with `use_cases/insurance/scripts/12-...sh`
and `13-...sh`.

Access ICP at `https://icp.demo.choreolabs.com`.

---

### Step 15 — Trusted browser TLS (optional, mkcert)

Run last. Replaces the self-signed ingress certs (`aio`, `is`, `icp`, `aiworkspace`, `apiportal`, the sample UI
apps) and the Platform Gateway's `:8443` data-plane cert with one mkcert-signed wildcard so browsers stop
demanding `thisisunsafe`:

```bash
brew install mkcert jq
mkcert -install        # once; needs your admin password; then restart Chrome
./scripts/deployment/15-setup-trusted-ingress-tls.sh [apply|status|revert]
```

Re-run it after re-running steps 3, 5.1, 6 or the AI Workspace / API Portal scripts (they re-create their
self-signed cert). `02-deploy-is.sh` calls it for you. It restarts the Platform Gateway (controller scale 0 → 1, then re-runs the insurance
use case's `02.3-deploy-apis-to-platform-gw.sh` so routes and clusters are regenerated). Not covered:
`ai.gw.demo.choreolabs.com:18443` (its cert is pinned by the Ballerina truststore). Full write-up:
`use_cases/insurance/README.md` Step 31.

## IS 7 as Key Manager — Post-Deployment Setup

Scripted end to end. Run these after Step 2 (IS) and Step 3 (APIM), **in this order**:

```bash
# 1. Users, apps, roles, agents, orgs in IS (a mirror of the Asgardeo org) -> credentials.json "IdentityServer"
./scripts/wso2_component_configurations/setup-is-identity-resources.sh
# 2. Register IS as APIM key manager "WSO2IS7" (type WSO2-IS-7, enabled)
./scripts/wso2_component_configurations/configure-is-key-manager.sh
```

**`setup-is-identity-resources.sh`** uses only IS REST APIs. It uses `admin:admin` once, to create
`fullflowManagementApp`: an M2M app authorized for the same 17 management APIs as Asgardeo's
`fullflowManagementApp`. Everything else runs on that app's `client_credentials` token. It creates:

- **Apps** (same grant types, callbacks, CORS, PKCE, token type, app-native auth and claims as in Asgardeo):
  InsurancePortalApp, InsuranceAgentServiceApp, InsuranceInternalAgentServiceApp, InsuranceGuardrailApp,
  InsuranceB2BPortalApp, InsuranceB2BProvisioner, API-Portal, AI-Workspace.
- **Identities:** 5 users, 3 groups, 3 SCIM2 agents.
- **Roles:** 12, each scoped to its application, with the same group, user and agent bindings.
- **Orgs:** the B2B orgs *Best Car Mart* / *Acme Logistics*, with their partner users.
- **Login:**
  - InsurancePortalApp: username/password, then TOTP. Google is not mirrored; it needs your own Google OAuth client.
  - B2B apps: IS adds its organization-login step automatically when the apps are shared.
- **Branding:** app-level for InsurancePortalApp, and per organization.

It is idempotent: re-running changes nothing.

**Scope layout requirement.** APIM's *shared* scopes (`user_action`, `update_policy`, `list_policies`,
`insurance_agent_ops`) must live in the IS API resource **`User-defined-oauth2-resource`**. That is where
the WSO2-IS-7 connector looks them up. If one is missing, the connector throws a NullPointerException in
`validateScopes` on **every** API publish/update, for every API and every key manager, so publishing fails
with HTTP 500. IS scope names are unique per tenant, so these scopes cannot also sit in another resource.
The IS layout therefore differs from Asgardeo's on purpose:

- There is no `insurance-combined-api` in IS.
- `mcp://insurance-mcp` keeps only `insurance_agent_list_policies`.

The setup script creates this layout, and migrates an older install into it.

**`configure-is-key-manager.sh`** registers the key manager through the Admin REST API with the doc's
values: all URLs under `https://is.demo.choreolabs.com`, UserInfo = `/scim2/Me`, JWKS certificates, and Basic auth as
the IS admin. Two things to know:

- **Top-level endpoint fields.** It sends the endpoint URLs as the (deprecated) top-level fields
  `tokenEndpoint`, `clientRegistrationEndpoint`, and so on. APIM 4.7 accepts an `endpoints[]` array but
  silently drops it.
- **Pre-flight check.** It enables the key manager only if every APIM shared scope exists in
  `User-defined-oauth2-resource`. Otherwise it registers the key manager disabled and warns.
  `KM_ENABLED=false` forces disabled.

**Verify** (done 2026-09-26):

1. In the DevPortal, generate keys with key manager *WSO2 Identity Server 7*. APIM creates the OAuth client
   in IS via DCR.
2. Get a token from IS with those keys.
3. Call a subscribed API on `aio.demo.choreolabs.com`. Expect **200**.
4. Re-publish an API, e.g. re-run `use_cases/insurance/scripts/02.3-deploy-apis-to-platform-gw.sh`. It must
   succeed with the IS key manager enabled.

Tokens have `iss: https://is.demo.choreolabs.com/oauth2/token` and are validated with IS's JWKS. The Platform Gateway
trusts IS independently, via the `WSO2IS` key manager entry in `scripts/deployment/platform-gw-min.yaml`.

---

## Choosing the identity provider (Asgardeo or IS) — one setting

`credentials.json` → `identityProvider.active`, read by every script through `scripts/lib/idp.sh`. To flip
the whole demo (AI Workspace and API Portal logins, the sample UIs, the agents and their OBO consent, and
the DevPortal key mappings):

```bash
./scripts/wso2_component_configurations/switch-identity-provider.sh is    # or asgardeo
```

APIM key managers, the Platform Gateway and the AI Gateway trust both IdPs permanently. Full write-up:
`use_cases/insurance/README.md` Step 32, section "Switching the whole demo between Asgardeo and IS".

## Asgardeo as a Third-Party Key Manager — Post-Deployment Setup

To have APIM trust tokens issued by an Asgardeo org (not just its own
Resident Key Manager or IS), register Asgardeo as a third-party Key
Manager:

```bash
./scripts/wso2_component_configurations/configure-asgardeo-key-manager.sh
```

Requires `credentials.json` to already have an `Asgardeo` block (a
management M2M app's `org`/`clientId`/`clientSecret` — see any of the
`scripts/wso2_component_configurations/setup_*_asgardeo_app.sh` scripts'
own header comments for the exact JSON shape and how that block gets
populated) and APIM reachable at `https://aio.demo.choreolabs.com` with `admin:admin`.

What it provisions, idempotently:

1. `apimManagementApp` in Asgardeo — an M2M (`client_credentials`)
   application APIM's Asgardeo connector uses to call Asgardeo's own
   management APIs (DCR, API Resource Management, SCIM2 Roles).
2. Authorizes that app for the OAuth DCR API, SCIM2 Roles API, and API
   Resource Management API (the TENANT-scoped variant of each — the doc
   warns this is a common mistake since the ORGANIZATION-scoped `/o/...`
   variant shares the same display name).
3. The `APIM_GLOBAL_SCOPES` API Resource in Asgardeo — an empty container
   APIM's connector mirrors every APIM scope into, once this Key Manager
   exists and the scope's owning API/MCP Server is (re)saved.
4. Registers Asgardeo as a Key Manager (`type: Asgardeo`, JWKS-based) in
   APIM, pointed at all of the above.

The script's own header comments explain where the exact field names came
from (the connector's `additionalProperties`/`endpoints` schema isn't
fully documented — some of it came from decompiling
`asgardeo.key.manager_1.0.0.jar`, some from the authoritative
`GET /api/am/admin/v4/settings` response, not from the product doc alone).

After this script, propagating a specific scope to Asgardeo and wiring it
into an application/role is still use-case-specific manual/scripted work
— see `use_cases/insurance/README.md`'s Key Manager section for a worked
example (including why a plain scope re-save doesn't always trigger
propagation).

### Deliberately registered WITHOUT token/DCR/introspection endpoints (2026-09-26)

APIM 4.7 persists a key manager's endpoints only from the (deprecated) top-level fields
(`tokenEndpoint`, `clientRegistrationEndpoint`, and so on). The `endpoints[]` array this script sends is
accepted with 201 and then dropped. So the live `AsgardeoKM` has no token, DCR, introspection, revoke,
userinfo or authorize endpoints. That is **kept on purpose**:

- **What we tried:** setting the top-level fields made the Asgardeo connector sync APIM scopes into
  Asgardeo on every API publish.
- **What broke:** one of those `PATCH` calls hung for about 15 minutes inside APIM. It left a registry/Solr
  lock behind ("Unable to lock doc"), and **all** API publishing failed until APIM was restarted.
- **The fix:** the change was reverted (row restored, APIM restarted).

What this means:
- Asgardeo tokens are still validated fine (issuer + JWKS).
- DevPortal key generation against Asgardeo is not available.
- Scope propagation to Asgardeo remains the manual "direct push" documented in `use_cases/insurance/README.md`.

Don't add the top-level fields back without a plan for that hang.

### Known bug: invalid AES key length blocks registration with "Error while encrypting values"

Registration (both via this script's REST call and the Admin Portal's own
"Add Key Manager" UI — confirmed identical, not a REST-vs-UI issue) can
fail with:

```
ERROR {org.wso2.carbon.apimgt.rest.api.util.exception.GlobalThrowableMapper} - Error while encrypting values
```

Root cause: `wso2.apim.configurations.encryption.key` in `aio-min.yaml`
must be exactly 64 hex characters (AES-256) or 48 hex characters
(AES-192) — `SymmetricKeyInternalCryptoProvider` hex-decodes only those
two lengths; any other length is used as raw UTF-8 bytes directly as the
AES key, and AES requires exactly 16/24/32 raw bytes. A short/arbitrary
key (e.g. the placeholder `"wso2carbonencrypt"`, 18 characters) throws
`InvalidKeyException` specifically when a Key Manager's
`additionalProperties` masking (a `mask: true` field, e.g.
`mgmt_client_secret`) tries to encrypt a value — other secrets in a
default deployment are unaffected since `secureVaultEnabled` is false and
those are stored as plaintext, not routed through this encryption path.

**Fix**: set a real AES-256 key —

```bash
openssl rand -hex 32
```

— into `k8_deployments/am-all-in-one/aio-min.yaml`'s
`wso2.apim.configurations.encryption.key`, then
`helm upgrade aio ... -f aio-min.yaml --wait --timeout=500s` (AIO's own
probes have `initialDelaySeconds: 180`, so a shorter `--wait` timeout can
report a false-negative "Progress deadline exceeded" even when the
rollout actually succeeded — worth double-checking pod health manually if
that happens rather than assuming the deploy failed). Before changing the
key on an existing deployment, check `IDN_OAUTH_CONSUMER_APPS` in the APIM
database for what else might be affected — in practice this is usually
just APIM's own internal management-console OAuth apps
(`apim_admin_portal`, `rest_api_import_export_admin`, `apim_publisher`),
none of which go through this masking-encryption path.

---

## APIM Config Notes

### Moesif analytics — 4.7.0 breaking change

In 4.7.0 the gateway Helm chart changed `env` (array, supports `valueFrom`) to `envs` (map, literal values only). The Moesif key is now a literal in `gw-min.yaml` / `ext-gw-min.yaml`:

```yaml
wso2:
  deployment:
    envs:
      MOESIF_KEY_ENV_VAR: "<your-moesif-key>"
  moesifAnalytics:
    enabled: true
    key: "$env{MOESIF_KEY_ENV_VAR}"
    send_headers: false
```

The Moesif API key is stored in `generic_keystores_secrets/apim/secrets_and_configs/apim-secrets.yaml`.

### Default gateway environment

The AIO's built-in Default gateway is configured in `aio-min.yaml` to point to itself:

```yaml
gateway:
  environments:
  - name: "Default"
    gatewayType: "Regular"
    serviceName: "aio-wso2am-all-in-one-am-service"
    servicePort: 9443
    httpHostname: "aio.demo.choreolabs.com"
```

API invocations go to `https://aio.demo.choreolabs.com/<context>/<version>/<resource>` (Nginx routes to port 8243 internally).

---

## Ballerina Integration Config

### Service catalog registration

Each Ballerina backend registers its APIs with APIM via the service catalog. Configure in the deployment ConfigMap:

```toml
[ballerinax.wso2.apim.catalog]
serviceUrl   = "https://aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:9443/api/am/service-catalog/v1"
tokenUrl     = "https://aio-wso2am-all-in-one-am-service.apim-aio.svc.cluster.local:9443/oauth2/token"
username     = "admin"
password     = "admin"
clientId     = "<client-id>"
clientSecret = "<client-secret>"
```

> The internal service URL is used (not `aio.demo.choreolabs.com`) to avoid Nginx and for direct pod-to-pod communication. The `wso2carbon.crt` cert covering `*.apim-aio.svc.cluster.local` is imported into the Ballerina truststore by `generic_keystores_secrets/integration/key_gen.sh`.

### ICP runtime bridge

```toml
[wso2.icp.runtime.bridge]
environment = "dev"
project     = "<project-name>"
integration = "<integration-name>"
runtime     = "<runtime-id>"
secret      = "<secret-from-icp-dashboard>"
serverUrl   = "https://icp-service.icp.svc.cluster.local:9445"
```

Register the runtime in **ICP → Runtimes → Add Runtime** to get the `secret` value.

### Keystore mount

Ballerina pods mount `ballerina-integration-secret` at `/home/ballerina/bre/security/`:

```yaml
volumeMounts:
- name: keystore-vol
  mountPath: /home/ballerina/bre/security
  readOnly: true
volumes:
- name: keystore-vol
  secret:
    secretName: ballerina-integration-secret
```

This secret contains `keystore.p12`, `truststore.p12`, `ballerinaKeystore.p12`, `ballerinaTruststore.p12`.

### Deploy a Ballerina backend (ARM64)

```bash
cd mock_backends/bank_backend
bash arm64-deploy.sh
```

---

## Mock Backends

### Bank Backend

Ballerina service with two listeners:

| Listener | Port | Service path |
|---|---|---|
| Customer API | 8080 | `/bank/customer` |
| Employee API | 8081 | `/bank/employee` |

**Customer API endpoints (`POST` on each):**

| Path | Request | Description |
|---|---|---|
| `/account` | `{ "username": "string" }` | Get account details (balances, account number, status) |
| `/transfer` | `{ "username", "fromAccount", "toAccount", "amount" }` | Transfer between `savings` ↔ `current`. Updates balances in-memory. |
| `/transactions` | `{ "username": "string" }` | Get transaction history |
| `/contact` | `{ "username": "string" }` | Get contact info (email, phone, address) |
| `/contact/update` | `{ "username", "email?", "phone?", "address?" }` | Update contact info |
| `/loan/apply` | `{ "username", "loanType", "amount", "termMonths", "purpose" }` | Apply for loan — auto-approves if savings ≥ 20% of loan amount |

**Employee API endpoints:**

| Path | Method | Description |
|---|---|---|
| `/accounts` | `GET` | List all accounts |
| `/account/delete` | `POST` `{ "username" }` | Delete account |

OpenAPI specs: `mock_backends/bank_backend/bank_customer_openapi.yaml` and `bank_employee_openapi.yaml`

> Account state is in-memory — resets on pod restart. Initial accounts are seeded in `data_mappings.bal`.

Deploy:
```bash
cd mock_backends/bank_backend
bash arm64-deploy.sh
```

---

## Sample UI Apps

React + Vite applications using `@asgardeo/react` (IS 7 OIDC).

### IS Application Setup

For each portal, create an OAuth2 application in IS:

1. Go to **IS Console** → `https://is.demo.choreolabs.com/console`
2. **Applications → New Application → Standard-Based Application → OAuth 2.0**
3. Allowed grant types: `Authorization Code`, `Refresh Token`
4. Callback URL: `http://localhost:3000`
5. Add the required scopes (see per-portal notes below)
6. Copy the **Client ID** and **Client Secret**

### Banking Customer Portal

**Location:** `sample_ui_apps/banking/bank-customer-portal/`

**Features:** Account overview (savings + current balances), fund transfers, transaction history, contact info edit, loan application, premier benefits section.

**Required scopes in IS app:** `openid profile email phone address ordinary_external_api_scope view_premier_facilities`

Configure `.env`:
```
VITE_IS_BASE_URL=https://is.demo.choreolabs.com
VITE_IS_CLIENT_ID=<client-id-from-is>
VITE_IS_CLIENT_SECRET=<client-secret-from-is>
VITE_CUSTOMER_API_BASE=https://aio.demo.choreolabs.com/bankcustomerapi/1.0.0
```

Run:
```bash
cd sample_ui_apps/banking/bank-customer-portal
npm install
npm run dev   # http://localhost:3000
```

The portal calls the gateway at `VITE_CUSTOMER_API_BASE`. In APIM, publish the **Bank Customer** API with context `/bankcustomerapi` and subscribe the IS application.

> `view_premier_facilities` scope in the access token shows the Premier Member badge and benefits section. Grant this scope in IS to premium users.

### Insurance use case

Moved to its own use-case folder: `use_cases/insurance/` (UI apps, mock
backend, and Ballerina integrations — previously scattered across
`sample_ui_apps/insurance/`, `mock_backends/insurance_backend/`, and
`apim-integration-artefacts/integrations/`). Full setup, architecture, and
deployment log: [`use_cases/insurance/README.md`](../use_cases/insurance/README.md).

---

## CI/CD Pipeline

CI workflows are in `.github/workflows/` (`*-ci.yml` for integrations, `*_api.yaml` for APIs). Each integration has a `deploy.sh`.

Ensure production/sandbox endpoints in API projects use the internal service URL, e.g.:
```
http://bank-backend.ballerina.svc.cluster.local:8080/bank/customer
```

---

## Troubleshooting

### Browser shows a certificate warning / needs `thisisunsafe` on every `*.demo.choreolabs.com` URL

Expected with the default self-signed certs. Run `scripts/deployment/15-setup-trusted-ingress-tls.sh`
(Step 15 above) after a one-time `mkcert -install`. If a Platform Gateway call from the UI starts
returning `503 cluster_not_found` after any gateway restart, re-run
`use_cases/insurance/scripts/02.3-deploy-apis-to-platform-gw.sh`; if `platform_gw` shows INACTIVE in APIM's
Admin portal, scale `apim-selfhosted-gw-controller` to 0 and back to 1 (don't rolling-restart it).

### JWT validation fails — `am.demo.choreolabs.com` in JWKS error

`deployment.toml` is using the wrong hostname. Ensure `aio-min.yaml` has:
```yaml
kubernetes:
  ingress:
    management:
      enabled: false
      hostname: "aio.demo.choreolabs.com"   # ← must be set even when ingress is disabled
```
Then `helm upgrade` and restart.

### `certificate_unknown` on APIM service catalog calls

The Ballerina truststore is missing the APIM cert. Run:
```bash
keytool -importcert -alias control-cert \
  -file generic_keystores_secrets/apim/new_keys/wso2carbon.crt \
  -keystore generic_keystores_secrets/integration/truststore.p12 \
  -storetype PKCS12 -storepass ballerina -noprompt

kubectl delete secret ballerina-integration-secret -n ballerina --ignore-not-found=true
kubectl create secret generic ballerina-integration-secret \
  --from-file=keystore.p12=generic_keystores_secrets/integration/keystore.p12 \
  --from-file=truststore.p12=generic_keystores_secrets/integration/truststore.p12 \
  --from-file=ballerinaKeystore.p12=generic_keystores_secrets/integration/keystore.p12 \
  --from-file=ballerinaTruststore.p12=generic_keystores_secrets/integration/truststore.p12 \
  -n ballerina
kubectl rollout restart deployment -n ballerina
```

### ICP frontend shows `localhost:9446` in browser

The `conf/deployment.toml` ConfigMap is not mounted. Apply it and patch the deployment:
```bash
kubectl apply -f k8_deployments/integration-control-plane-2.0.0/kubernetes/icp-config.yaml
kubectl patch deployment icp-deployment -n icp --type=strategic -p '{
  "spec": {"template": {"spec": {
    "volumes": [{"name": "icp-config-vol", "configMap": {"name": "icp-config"}}],
    "containers": [{"name": "icp-container", "volumeMounts": [{
      "name": "icp-config-vol",
      "mountPath": "/home/wso2/wso2-integration-control-plane-2.0.0-SNAPSHOT/conf/deployment.toml",
      "subPath": "deployment.toml"
    }]}]
  }}}'
kubectl rollout restart deployment/icp-deployment -n icp
```

### Platform Gateway shows `INACTIVE` in Admin Portal despite a healthy connection

First rule out DNS: the gateway controller dials the control plane at `wss://aio.demo.choreolabs.com/...` from *inside* the cluster, so `aio.demo.choreolabs.com` must resolve there, not just from your laptop's `/etc/hosts`. Check the **live** `coredns-custom` ConfigMap (not the `*-coredns-custom.yaml` files in `scripts/deployment/` other than `coredns-custom.yaml` itself — `local-coredns-custom.yaml`, `aks-coredns-custom.yaml`, and `aks-prod-coredns-custom.yaml` are reference templates for other environments and are never `kubectl apply`'d by any script):

```bash
kubectl get configmap coredns-custom -n kube-system -o jsonpath='{.data.wso2\.server}'
kubectl run dns-test --image=busybox:1.36 --rm -i --restart=Never --command -- nslookup aio.demo.choreolabs.com
```

If `aio.demo.choreolabs.com` doesn't resolve to the Nginx ingress ClusterIP, the IP baked into `coredns-custom.yaml` is stale — get the current one and reapply:
```bash
kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.clusterIP}'
# update the IP in scripts/deployment/coredns-custom.yaml, then:
kubectl apply -f scripts/deployment/coredns-custom.yaml
kubectl rollout restart deployment coredns -n kube-system
```

If DNS already resolves correctly and the controller logs (`kubectl logs -n selfhosted-gw deploy/apim-selfhosted-gw-controller`) show `Control plane connection established` with no errors, the cause is more likely a stale-connection race on APIM's side: `kubectl rollout restart` starts the new controller pod before the old one's WebSocket fully closes, and APIM's gateway registry can log `established` then a *later* `closed` from the outgoing old connection, flipping the gateway to `INACTIVE` even though the new connection is healthy. Confirm by grepping the AIO pod's logs for `GatewayConnectEndpoint` and checking the order of `established`/`closed` events for the gateway's `gatewayId`. Fix by cycling the controller pod with a full stop instead of a rolling restart, so there's no overlap:
```bash
kubectl scale deployment apim-selfhosted-gw-controller -n selfhosted-gw --replicas=0
kubectl wait --for=delete pod -l app.kubernetes.io/component=controller -n selfhosted-gw --timeout=60s
kubectl scale deployment apim-selfhosted-gw-controller -n selfhosted-gw --replicas=1
```
Then refresh Admin Portal → Gateways.

### A `*.demo.choreolabs.com` hostname on the host machine hits the wrong backend, or requests seem to hang/behave inconsistently

Check for a **stray `kubectl port-forward` left running on the same host
port** (443, 8443, 9443, 18443, and any other port a `*.demo.choreolabs.com` hostname
uses). As explained in "Network configuration" above, these hostnames
already work from the host via Lima's own automatic port forwarding
(Colima → Lima, one SSH-multiplexed tunnel per listening guest port) — a
manual `kubectl port-forward ... <port>:<port>` binds `127.0.0.1:<port>`
too, and macOS lets both sockets coexist (Lima's is bound to the wildcard
address, the manual one to the specific address), with the more specific
one winning. The result: every request to that hostname/port silently
goes through your leftover manual tunnel — whatever namespace/Service/pod
*that* happened to be forwarding to — instead of the real path, without
any error to indicate it. Confirmed live: an `apim-selfhosted-gw-gateway-
runtime` port-forward left running from earlier debugging shadowed
`platform.gw.demo.choreolabs.com:8443` for a whole session (see
`use_cases/insurance/README.md`'s Step 17 for the full account) — harmless
that time only because both happened to point at the same Service.

```bash
# Find what's actually listening on a given host port
lsof -nP -iTCP:8443 -sTCP:LISTEN
# If it's a `kubectl` process (not `ssh: .../colima/ssh.sock [mux]`), kill it
kill <pid>
```

Make it a habit: kill every `kubectl port-forward` you start for one-off
debugging as soon as you're done with it, especially on ports also used by
a `*.demo.choreolabs.com` hostname.

### Nginx Ingress unreachable from outside the cluster on AKS/GKE/EKS (times out, not refused)

Symptom: `curl`/browser to the ingress LoadBalancer's external IP (or a
`*.demo.choreolabs.com` host pointed at it) hangs and times out, even though:
- the ingress-nginx pod is `Running`/`Ready`,
- curling its `ClusterIP` from inside the cluster works fine,
- the cloud firewall/NSG has an explicit allow rule for 80/443 to that exact
  IP, and the load balancer/rules/backend pool all show as provisioned.

Root cause: the cloud load balancer's health probe (Azure Standard LB,
GCP/AWS equivalents) defaults to `GET /` on the Service's NodePort and only
counts a bare `200` as healthy. nginx's default backend returns `404` for
any request without a matching `Host` header — which is what an untargeted
probe looks like — so **every** backend is marked unhealthy and the LB
silently drops all inbound traffic. This looks exactly like a firewall
block but isn't one; NSG/security-group rules can be perfectly correct and
this still happens. Confirmed on AKS via the Load Balancer's
`DipAvailability` Azure Monitor metric sitting at `0.0` while the NSG,
LB rules, and probe config all checked out.

Fix — set the Service to route probes through kube-proxy's dedicated
health-check port instead of nginx's own `/`:

```bash
kubectl patch svc ingress-nginx-controller -n ingress-nginx \
  -p '{"spec":{"externalTrafficPolicy":"Local"}}'
```

The cloud provider's controller reconciles the load balancer's probe
automatically within seconds (on AKS the probe path becomes `/healthz` on
`spec.healthCheckNodePort`) — no need to touch the NSG/firewall or LB rules
directly. Bake this in at install time instead of hitting it later — see
"Install Nginx Ingress" above. (Alternative fix if you need to keep
`externalTrafficPolicy: Cluster` — e.g. to preserve even load spreading
across all nodes — is the annotation
`service.beta.kubernetes.io/azure-load-balancer-health-probe-request-path: /healthz`
on the Service instead, Azure-specific.)

### Regenerating keystores

If you need to regenerate keystores (e.g. after adding new service hostnames):

```bash
cd generic_keystores_secrets/apim/new_keys && bash key_gen.sh    # regenerates + deploys to apim-aio/apim-gw/apim-cp
bash generic_keystores_secrets/integration/key_gen.sh                           # regenerates Ballerina truststore
kubectl rollout restart deployment -n apim-aio
kubectl rollout restart deployment -n iam
kubectl rollout restart deployment -n ballerina
```

The `key_gen.sh` cert covers these SANs: `is.demo.choreolabs.com`, `aio.demo.choreolabs.com`, `gw.demo.choreolabs.com`, `extgw.demo.choreolabs.com`, `cp.demo.choreolabs.com`, `localhost`, and all internal K8s FQDNs for `apim-aio`, `apim-cp`, `apim-gw` namespaces.

# APIM classic gateway + Curity demo (feature `apim/externalKM-gateway-demo`)

A 60-minute demo of WSO2 API Manager 4.7 with the classic gateway and Curity Identity Server as the authorization
server, on the energy use case. Every file the demo shows or runs is in this folder, or listed below when another
feature owns it.

- **Demo script (run sheet):** https://claude.ai/artifact/QFRGjeF49cDh5rXZfGvQGA (private; ask the owner for access)
- **Solution diagram:** [docs/solution-architecture.png](docs/solution-architecture.png)
- **One diagram per demo part:** [Part 1](docs/part1-build-and-publish.png) · [Part 2](docs/part2-developer-onboarding.png) ·
  [Part 3](docs/part3-keys-and-first-call.png) · [Part 4](docs/part4-phantom-token.png) ·
  [Part 5 validation](docs/part5a-gateway-validation.png) · [Part 5.4 rate limiting](docs/part5b-rate-limiting.png) ·
  [Part 6](docs/part6-automation.png) · [Part 7](docs/part7-config-and-platform.png)

![Solution architecture](docs/solution-architecture.png)

## Capabilities shown

| # | Capability | How it is shown | Files |
|---|---|---|---|
| 1 | Admin portal tour | Key managers (Curity), rate-limit policies, deny policies, workflows, settings | (UI) |
| 2 | Build and publish an API from an OpenAPI file | Publisher: basic info and visibility, runtime and key managers, resources, deployments, lifecycle | `api/partner-tariff-api.yaml` |
| 3 | Developer onboarding | Self sign-up with admin approval; internal vs external developers see different APIs | `devportal-roles/` |
| 4 | Curity as the key manager | Dev Portal Generate Keys registers the app in Curity (DCR); client credentials and authorization code | `../../curity/apim-km/` |
| 5 | First call with Curity tokens | Token from Curity, API call, call without a token | `invoke-partner-api.sh` |
| 6 | Phantom token | Opaque Curity token → gateway introspection → gateway-signed backend JWT with Curity claims (`partner_tier`); the backend verifies it with the gateway JWKS and returns `X-Verified-Caller`; change the claim in Curity and see it at the backend | `demo-ui/` (tab "Phantom token") |
| 7 | Validation at the gateway | Custom policy (required header), regex (SQL injection), JSON threat protection, schema validation, deny policy, 404/405 | `policies/`, `demo-ui/` (tab "Validation, Rate limiting & Monitoring") |
| 8 | Fine-grained authorization with OPA | Employee may not update a contract, manager may; live ALLOW/DENY log. **Send Access Token must be ON** | `opa/` |
| 9 | Custom rate limiting | Siddhi custom policy per application per minute; burst on the demo page | `custom-ratelimit.sh`, `demo-ui/` |
| 10 | Monitoring | Moesif API analytics: https://www.moesif.com/wrap/app/86:712-150:2023/moesif-basic/app/analytics/apis | (Moesif) |
| 11 | Automation | apictl imports an API project from Git, deploys and publishes it; revert script | `apictl/` |
| 12 | Kubernetes deployment | Helm values of APIM and of the Curity add-on | `../../../k8_deployments/am-all-in-one/aio-min.yaml`, `../../curity/apim-km/apim/helm-values.yaml` |
| 13 | AI Gateway (if time permits) | Energy AI gateway flows of the use case (scale the energy agents and workflow back up first) | `../../../use_cases/energy/` |

## Folder layout

| Path | Part of the demo | What it is |
|---|---|---|
| `api/partner-tariff-api.yaml` | Build an API | OpenAPI file imported in the Publisher (PartnerTariffAPI, context `/partnertariffapi`) |
| `invoke-partner-api.sh` | First call | Paste CLIENT_KEY / CLIENT_SECRET (Dev Portal, Curity keys): token, API call, call without token |
| `policies/validateRequiredHeader_v1.j2`, `.yaml` | Validation | Custom common policy Validate Required Header |
| `opa/energy.rego`, `reload.sh`, `watch.sh`, `watch_format.py` | OPA | The rule (update only with `update_contract`), load it into OPA, live ALLOW/DENY |
| `opa/demo-prep.sh` | prep | OPA start state: `scopes-off`/`scopes-on`, `attach`/`detach`, `status` |
| `reset-demo.sh` | After the demo / a rehearsal | Puts everything back to the start state: removes the APIs, apps, users and policies the demo adds, OPA detached, claim silver, Desktop keys emptied, and one clean revision per demo API (APIM keeps at most 5) |
| `custom-ratelimit.sh` | prep / fallback | Siddhi custom policy PerAppPerMinute: `create`/`delete`/`show` |
| `apictl/onboard-api.sh`, `offboard-api.sh`, `EnergyOutageStatusAPI/` | Automation | apictl import + deploy + publish of an API project, and the revert |
| `demo-ui/` | Phantom token, Validation, Rate limiting | Demo page https://curity-demo.demo.choreolabs.com: `deploy.sh energy` / `undeploy.sh` ([README](demo-ui/README.md)) |
| `devportal-roles/` | Onboarding (prep) | Users `dev_int` / `dev_ext`, visibility by role, self sign-up with approval ([README](devportal-roles/README.md)) |
| `docs/solution-architecture.png` | Architecture slide | Solution diagram |
| `docs/part1-…png` to `docs/part7-…png` | Each part | One flow diagram per demo part (same as in the demo script) |
| `copy-to-desktop.sh` | Before the demo | Stages the artefacts in `/Users/ramindu/Desktop/DemoResources` |

## Used from other features (not moved: they are shared add-ons)

| Path | Part | What it is |
|---|---|---|
| `features/curity/apim-km/` | Key manager, phantom token | Curity key manager connector (source in `connector/`), `enable.sh` / `disable.sh`, `test.sh`, `set-claim.sh` |
| `features/curity/portal-login/` | Employee portal login | Login via Curity on the employee portal; `usecases/energy.json` → `demoUi` configures the demo page |
| `use_cases/energy/mock_energy_backend/jwt_assertion_log.bal` | Phantom token | Backend interceptor: verifies `X-JWT-Assertion` with the gateway JWKS, logs it, adds `X-Verified-Caller` |
| `k8_deployments/am-all-in-one/aio-min.yaml` | Kubernetes | APIM Helm values of this environment |

## Before a demo

```bash
R=/Users/ramindu/wso2/general_demo/demo_resources/k8-artefacts-apim-bi-elk
$R/features/curity/apim-km/enable.sh                                      # once
$R/features/apim/externalKM-gateway-demo/demo-ui/deploy.sh energy
$R/features/apim/externalKM-gateway-demo/devportal-roles/apply.sh EnergyCustomerAPI,PartnerTariffAPI
$R/features/apim/externalKM-gateway-demo/devportal-roles/self-signup.sh enable
$R/features/apim/externalKM-gateway-demo/copy-to-desktop.sh                   # artefacts -> ~/Desktop/DemoResources
```

The demo script uses the `/Users/ramindu/Desktop/DemoResources/...` copies for everything viewers see. Prep, fallback
and reset scripts run from this folder (they need the repo's `credentials.json`).

Requirements: energy use case deployed; OPA as the docker container `opa` on port 8181; `apictl` on the PATH with
environment `aio`.

## On the Desktop

`/Users/ramindu/Desktop/DemoResources` after `copy-to-desktop.sh`:

| File | Part | What it is |
|---|---|---|
| `solution-architecture.png` | Architecture | Solution diagram |
| `diagrams/part1-…png` to `part7-…png` | Each part | One flow diagram per demo part |
| `partner-tariff-api.yaml` | Build an API | OpenAPI file for the Publisher import |
| `invoke-partner-api.sh` | First call | Paste the consumer key and secret at the top, run it; empty them after the demo |
| `policies/validateRequiredHeader_v1.j2`, `.yaml` | Validation | Custom policy template and spec (Add New Policy) |
| `opa/energy.rego`, `opa/reload.sh` | OPA | The rule; `reload.sh` loads this `energy.rego` into OPA (edit it here) |
| `opa/watch.sh`, `opa/watch_format.py` | OPA | Live ALLOW/DENY lines |
| `apictl/onboard-api.sh`, `apictl/offboard-api.sh`, `apictl/EnergyOutageStatusAPI/` | Automation | Onboard the API project, and revert |
| `curity-connector/` | Key manager | Source of the Curity key manager connector |
| `config/aio-min.yaml`, `config/apim-km-helm-values.yaml` | Kubernetes | APIM Helm values |

Demo script: https://claude.ai/artifact/QFRGjeF49cDh5rXZfGvQGA

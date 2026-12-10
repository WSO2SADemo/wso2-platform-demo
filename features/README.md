# Features (add-ons)

Optional capabilities you plug into the running platform for a specific demo and unplug afterwards.
They are **not** part of the industry use-case packs (`use_cases/<id>/`): a pack must work without any feature,
and scaffolding a new pack (`scripts/usecase/new-usecase.py`) never copies feature wiring.

## Contract

Each feature lives in `features/<product>/<feature>/` and has:

| File | Purpose |
|---|---|
| `README.md` | What it shows, prerequisites, what it changes where, known limits |
| `enable.sh` | Plug in and configure. Idempotent; backs up anything it edits (`~/k8s-backups/`) |
| `disable.sh` | Remove everything `enable.sh` added, and nothing else |
| `test.sh` | End-to-end check that prints PASS/FAIL |

Rules:
- Secrets go in `credentials.json` under the product's section, never in the feature folder.
- Kubernetes objects a feature creates carry the label `feature=<product>-<feature>`, so `disable.sh` can find them.
- Changes to shared releases (APIM, gateways) go through `helm upgrade --reuse-values -f <feature values>` with a
  matching `*-off.yaml`, not through hand-edited live objects.

## Catalogue

| Feature | What | Status |
|---|---|---|
| [apim/externalKM-gateway-demo](apim/externalKM-gateway-demo/README.md) | APIM 4.7 classic gateway + Curity demo bundle: demo page (`demo-ui/`), Dev Portal roles and self sign-up (`devportal-roles/`), OpenAPI, invoke script, custom policy, OPA rule, Siddhi rate limit, apictl onboarding, solution diagram, and `copy-to-desktop.sh` for ~/Desktop/DemoResources. Needs `curity/apim-km` | 2026-11-26 |
| [curity/apim-km](curity/apim-km/README.md) | Curity as an APIM key manager (DCR, opaque tokens + introspection, backend JWT) | live 2026-11-23 |
| [curity/portal-login](curity/portal-login/README.md) | "Login via Curity" on a pack's employee portal (per pack: `enable.sh <pack>`) | insurance, energy (2026-11-25) |
| [agent-manager/integrator-a2a](agent-manager/integrator-a2a/README.md) | Agent Manager: WSO2 Integrator (Ballerina) chat agent hands returns/claims/refunds to a Python A2A 1.0 specialist through the AMP gateway; one code base for retail, insurance, energy, tax (`SCENARIO=`), per-agent tool allowlists, kill switch via Suspend. `run-local.sh` + `test.sh` | local PASS retail/tax 2026-12-07; AMP Cloud deploy pending |

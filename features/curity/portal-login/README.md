# Curity login for a pack's employee portal (feature `curity/portal-login`)

Each pack's employee portal has an optional **"Login to workspace via Curity"** button (`src/auth/curityAuth.js`,
handled before the IS SDK mounts). This feature makes Curity accept that login for one pack, so the portal
calls the pack's `Platform<Pack>InternalAPI` on the Platform Gateway with a **Curity** access token instead of an
IS one. The gateway accepts it because Curity is one of its JWT key managers (`scripts/deployment/platform-gw-min.yaml`),
and the API's jwt-auth enforces the same scopes as in IS mode.

```bash
features/curity/portal-login/enable.sh energy     # Curity: scopes, client, CORS, role->scope procedures
features/curity/portal-login/test.sh energy       # Curity + Platform GW checks (the pack must be deployed)
features/curity/portal-login/disable.sh energy
```

Per-pack values are in [usecases/](usecases/), one file per pack. Add a file there to enable another pack:
`clientId`, `clientName`, `portalHost`, `scopes` (each with its required roles), and the `testRequest`
(scope + API path). The packs themselves keep no Curity configuration.

**The button only appears when the feature is enabled for the pack.** Each pack's `scripts/06-deploy-sample-ui-apps.sh`
writes `VITE_CURITY_ENABLED=true|false` into the employee portal's `.env` from `credentials.json` →
`Curity.portalLogin.enabled`. Vite compiles the flag in, so after `enable.sh` / `disable.sh` you rebuild the pack's
UIs with `scripts/usecase/deploy-usecase.sh <pack> --only ui-apps --reuse-images`, or wait for its next deploy.
New packs scaffolded from insurance inherit this, so their button stays hidden until the feature is enabled. Enabled packs and their clients are
recorded in `credentials.json` → `Curity.portalLogin`.

## Both gateways

The employee portal's gateway toggle also applies in Curity mode. **Platform GW:** Curity is a jwt-auth key manager,
so nothing else is needed. **Classic GW** (needs the APIM key manager from [../apim-km](../apim-km/README.md)):
`enable.sh` creates the Dev Portal app `<Client>App` (for example `EnergyEmployeePortalCurityApp`). The portal's
Curity client is mapped as its PRODUCTION key and `platform-gw-demo-client` as its SANDBOX key (used by
`test.sh`), and the app is subscribed to the descriptor's `classicApis`. The role procedures and
`apim-km-client-credentials` put a `client_id` claim in every Curity access token. The APIM key manager's
consumer-key claim is `client_id`, and without it the classic gateway answers 403 / 900908.

## What `enable.sh <pack>` changes in Curity (RESTCONF, backup in `~/k8s-backups/` first)

- **Scopes:** the pack's scopes on profile `token-service`.
- **Client `<pack>-employee-portal-curity`:** public, code + PKCE, audience `platform-gw`, username-password
  login, redirect `https://<portal>/curity-callback`, post-logout `https://<portal>/`. The client is written
  as a whole, so old redirect URIs disappear.
- **CORS:** the portal origin on `default-zone/allowed-origins-for-cors`.
- **Static client:** the pack's scopes on `platform-gw-demo-client`, used by `test.sh` and API demos.
- **Role procedures:** `portal-role-scopes-code` / `-refresh` (authorization-code and refresh flows) are rebuilt
  from every enabled pack's scope → role map. A scope is kept only if the user's `roles` claim has a matching
  role. They replace the hand-made `insurance-role-scopes-*` from 2026-11-10.

**Users** are shared by all packs: `emp@insu.com` (role `employee`) and `manager@insu.com` (role `manager`).
The password is in `credentials.json` → `Curity.demoUsers`. The employee gets the list scope and the manager
also gets the update scope.

## Packs

| Pack | Client | Scopes (roles) | API |
|---|---|---|---|
| insurance | `insurance-employee-portal-curity` | list_policies (employee, manager), update_policy (manager) | The portal's Curity mode calls `DemoInsuranceInternalAPI` (Sigholm demo, hand-made). Set `VITE_CURITY_API_BASE` to use the pack API |
| tax | — (not enabled; button hidden) | — | — |
| energy | `energy-employee-portal-curity` | list_contracts (employee, manager), update_contract (manager) | `PlatformEnergyInternalAPI` (portal `config.curity.apiBase` = `agentApiBase`) |

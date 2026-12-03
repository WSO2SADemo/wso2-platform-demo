# Dev Portal views by role (feature `apim/externalKM-gateway-demo/devportal-roles`)

Internal and external developers see different APIs in the APIM Developer Portal, and external developers can sign
themselves up, with an admin approving each account.

| Script | What it does |
|---|---|
| `apply.sh <ExternalAPI>[,...]` | Roles `internal` / `external` and users `dev_int` / `dev_ext` (password: `credentials.json` → `devPortalUsers.password`). Named APIs → visible to role `external` (+ admin); every other published API and MCP server → role `internal` (+ admin) |
| `revert.sh` | Every published API / MCP server back to PUBLIC (users and roles kept) |
| `self-signup.sh enable\|disable` | Registry `workflow-extensions.xml`: UserSignUp executor Approval / Simple; tenant-conf `SelfSignUp.SignUpRoles` = `[Internal/subscriber, external]` / `[Internal/subscriber]` |
| `users.sh` | Runs inside the APIM pod (piped in by `apply.sh`): roles and users through the Carbon admin service `RemoteUserStoreManagerService` (APIM has no SCIM2) |

```bash
features/apim/externalKM-gateway-demo/devportal-roles/apply.sh EnergyCustomerAPI,PartnerTariffAPI
features/apim/externalKM-gateway-demo/devportal-roles/self-signup.sh enable
```

By hand (what a demo shows): Carbon console https://aio.demo.choreolabs.com/carbon → Registry → Browse →
`/_system/governance/apimgt/applicationdata/workflow-extensions.xml`; Admin portal https://aio.demo.choreolabs.com/admin
→ Settings → Advanced → `"SelfSignUp"`; approvals in Admin portal → Tasks → User Creation.

Notes: visibility is a Dev Portal setting only, gateway calls are not affected. A newly published API is PUBLIC until
`apply.sh` runs again (name it if it is external). Admin stays in every visible-roles list so setup scripts that
subscribe as admin keep working.

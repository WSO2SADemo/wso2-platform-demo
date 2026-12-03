# Insurance use case — Asgardeo authorization model

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


Customer/employee/manager scope model, live and fully automated as of
2026-09-05 (scripts `02.1`/`02.2`/`02.3`, plus `04` for the Asgardeo side).
Replaced the old two-tier ordinary/privilege model (deleted live from
Asgardeo on 2026-09-04).

```mermaid
flowchart BT
    AGENT["insurance-agent (SCIM2 Agent)"]
    SAM["sam@gmail.com"]
    EMP["emp@insu.demo.choreolabs.com"]
    MAN["manager@insu.demo.choreolabs.com"]

    CG["insu_customer"]
    EG["insu_employee"]
    MG["insu_manager"]

    CR["insu_customer_role<br/>user_action<br/>audience: InsurancePortalApp"]
    ER["insu_employee_role<br/>list_policies<br/>audience: InsurancePortalApp"]
    MR["insu_manager_role<br/>update_policy<br/>audience: InsurancePortalApp"]
    AR["organisation_insurance_agent_role<br/>insurance_agent_ops<br/>audience: InsuranceAgentServiceApp"]
    CR_OBO["insu_customer_obo_role<br/>user_action<br/>audience: InsuranceAgentServiceApp"]
    MR_OBO["insu_manager_obo_role<br/>update_policy<br/>audience: InsuranceAgentServiceApp"]

    SAM --> CG --> CR
    EMP --> EG --> ER
    MAN --> MG --> MR
    MAN --> EG
    AGENT --> AR
    CG -.->|OBO delegated token| CR_OBO
    MG -.->|OBO delegated token| MR_OBO

    subgraph SCOPES["Asgardeo API Resources"]
        direction TB
        CIA["insurance-combined-api<br/>user_action, list_policies, update_policy"]
        IMCP["insurance-mcp<br/>insurance_agent_ops"]
    end

    subgraph AIO["APIM AIO (script 02.1)"]
        direction TB
        CUST["InsuranceCustomerAPI<br/>getClaims/getPolicy/submitClaim → user_action"]
        INT["InsuranceInternalAPI<br/>listPolicies → list_policies<br/>updatePolicyStatus → update_policy"]
        MCP1["InsuranceMcp (MCP proxy)<br/>getClaims/getPolicy/listAllPolicies → insurance_agent_ops<br/>submitClaim → user_action<br/>updatePolicyStatus → update_policy"]
    end

    subgraph PGW["Platform Gateway / platform-gw (script 02.3)"]
        direction TB
        PCUST["PlatformInsuranceCustomerAPI<br/>same mapping as InsuranceCustomerAPI<br/>secured via jwt-auth policy (Asgardeo key manager)"]
        PINT["PlatformInsuranceInternalAPI<br/>same mapping as InsuranceInternalAPI<br/>secured via jwt-auth policy (Asgardeo key manager)"]
    end

    subgraph AIGW["AI Gateway / onprem-ai-gw (script 02.2)"]
        direction TB
        CEMS["CustomerEmployeeMcpServer<br/>same 5-tool mapping as InsuranceMcp<br/>secured via mcp-auth + mcp-authz"]
    end

    CR ==>|user_action| CUST
    ER ==>|list_policies| INT
    MR ==>|update_policy| INT

    CIA -.->|scopes| AIO
    CIA -.->|scopes| PGW
    IMCP -.->|scopes| AIO
    IMCP -.->|scopes| AIGW

    linkStyle 10 stroke:#4fa3e3,stroke-width:2px
    linkStyle 11 stroke:#2e7d32,stroke-width:2px
    linkStyle 12 stroke:#c2185b,stroke-width:2px
    linkStyle 13 stroke:#888,stroke-width:1.5px,stroke-dasharray: 4 3
    linkStyle 14 stroke:#888,stroke-width:1.5px,stroke-dasharray: 4 3
    linkStyle 15 stroke:#888,stroke-width:1.5px,stroke-dasharray: 4 3
    linkStyle 16 stroke:#888,stroke-width:1.5px,stroke-dasharray: 4 3
```

## Notes

- **Federated (Google/JIT) users don't pick up these role bindings** — found
  2026-09-21. A user JIT-provisioned by the Google social connection can sit
  in `insu_customer` (SCIM confirms) yet its token still has no `user_action`,
  whereas a local user in the same group does. Use a local user with the same
  email (JIT off / link by email). See README Step 30.
  **On IS (2026-09-26)** the same symptom showed up with a *linked* account: the
  association existed, but the app still issued the token to the federated identity
  (`sub` = a federated user ID, scope `email internal_login openid profile`). IS needs both
  JIT `associateLocalUser` with lookup `email` → `http://wso2.org/claims/username` AND
  the app's `useMappedLocalSubject: true`. `setup-is-identity-resources.sh` sets both.

- **Every role's audience MUST be `"application"` (bound to the specific
  consuming app), NOT `"organization"`** — found live 2026-09-06.
  Organization-audience roles (what all 4 roles here originally used) never
  surface their permission in a real end-user or Agent token's `scope`
  claim, no matter how correctly the user/Agent is bound — confirmed two
  ways: a real customer-portal login came back with `scope: "email
  internal_login openid profile"` (no `user_action`) despite
  `sam@gmail.com` being correctly in `insu_customer` group ->
  `insu_customer_role` -> `user_action` permission; and the agent's own
  direct-mode self-auth token came back with NO scope claim at all,
  despite `organisation_insurance_agent_role` correctly showing on
  `GET /scim2/Agents/{id}`. Organization audience only ever worked for the
  M2M management app's own `client_credentials` tokens (`scripts/04-...sh`
  itself, `internal_*` scopes) — that's a fundamentally different token
  context from a customer/agent logging into a business-facing app, and is
  what made the org-audience pattern look correct for so long.
  `insu_customer_role`/`insu_employee_role`/`insu_manager_role`'s audience
  is `InsurancePortalApp` (the app real users log into); this is *why*
  `scripts/06-...sh` provisions them, not `scripts/04-...sh` — that app
  doesn't exist until script 06 creates it, and organization-audience
  roles no longer being an option means there's no way to create these 3
  roles before InsurancePortalApp exists.
  `organisation_insurance_agent_role`'s audience is
  `InsuranceAgentServiceApp` (the app the agent itself authenticates
  against), so it stays in `scripts/04-...sh`, which owns that app.
- **A single user can need the SAME scope bound to TWO different audiences,
  for two different token-issuance contexts** — found live 2026-09-07.
  `sam@gmail.com` needs `user_action` both when logging into
  `InsurancePortalApp` directly (customer portal login — `insu_customer_role`)
  AND when the agent performs the OBO delegated exchange on her behalf
  (`obo_flow.bal`'s `generateOBOAuthUrl()`, which runs against
  `InsuranceAgentServiceApp` since that's the app doing the exchange, not
  `InsurancePortalApp`). A real OBO consent round-trip came back with
  `scope: "openid"` only — `insu_customer_role` was correctly bound to
  `sam@gmail.com` via `insu_customer` group, but to the wrong audience for
  *this* token issuance. Fixed with two new roles,
  `insu_customer_obo_role`/`insu_manager_obo_role` — same groups
  (`insu_customer`/`insu_manager`), same permissions
  (`user_action`/`update_policy`), audience `InsuranceAgentServiceApp`
  instead. Confirmed fixed via a live test role before promoting it into
  `scripts/04-...sh`: the next OBO consent came back with
  `"scope": "openid user_action"`. No `insu_employee_obo_role` — the OBO
  consent URL only ever requests `user_action`/`update_policy`, never
  `list_policies`.
- `insurance-agent` (the SCIM2 Agent identity used by `insurance_agent`'s
  own MCP toolkit) and `InsuranceAgentServiceApp` (renamed from
  `insuranceServiceApp`) are kept from before the 2026-09-04 wipe —
  Asgardeo never returns a secret via GET for a SCIM2 Agent's password
  (Application client secrets are a separate story — see
  `scripts/09-...sh`'s header), so deleting either loses
  `agentSecret`/`serviceAppClientSecret` permanently.
- `organisation_insurance_agent_role` is bound directly to `insurance-agent`
  (not a group — Agents aren't group members) via the Role's `users` SCIM
  attribute, which also accepts Agent ids since Agents share the user store
  internally. Requires the `internal_role_mgt_users_update` scope on the
  management app's token — `internal_role_mgt_permissions_update`/
  `groups_update` are not enough and fail with a generic 403.
- `InsuranceCustomerAPI`/`InsuranceInternalAPI`/`InsuranceMcp` and their
  Platform-prefixed counterparts are separate APIM objects with the same
  backend and the same scope mapping — kept separate because they're
  deployed to different gateways (`Default` vs `platform-gw`) with
  different enforcement mechanisms (classic `operations[].scopes` on
  `Default`; the `jwt-auth` policy's `parameters.scopes.anyOf` on
  `platform-gw`, which does not honor the classic fields at all).
- **The internal agent's own self-auth token (`acquireAgentToken()` in
  `insurance_internal_agent/obo_flow.bal`) was missing
  `insurance_agent_list_policies` from its scope request** — found live
  2026-09-09: `organisation_insurance_internal_agent_role` grants both
  `insurance_agent_ops` and `insurance_agent_list_policies`, but the
  request only asked for `scope=openid insurance_agent_ops`, so every
  `listAllPolicies`/`getAllClaims` tool call kept failing even though the
  role binding was correct — the *same* "role grants it but the token
  never asked for it" pattern documented repeatedly above, recurring on a
  fourth token (after the customer/employee/manager portal logins and the
  OBO exchange tokens). Fixed by adding `insurance_agent_list_policies` to
  that scope request; confirmed live via a real `listAllPolicies`-backed
  chat query returning genuine policy data, and by decoding the returned
  `agent_token`'s `scope` claim.
- **`manager@insu.demo.choreolabs.com` is a member of BOTH `insu_employee` and
  `insu_manager`** (added 2026-09-08) — a manager should still see/use
  everything an employee can (e.g. `list_policies`-gated views/tools like
  the employee portal's Claim Status panel) on top of their own
  `update_policy`-gated actions, and group membership (not a role
  hierarchy) is how that's modeled here: dual membership means their
  token's `scope` claim carries both `list_policies` (via
  `insu_employee_role`) and `update_policy` (via `insu_manager_role`).
  `scripts/04-...sh`'s `ensure_group_member()` adds this membership if
  missing and self-heals it on every re-run (unlike
  `create_group_if_missing()`, which only seeds members at group-creation
  time) — needed because `insu_employee` already existed with just
  `emp@insu.demo.choreolabs.com` from earlier runs before this was added. Requires the
  management token to carry `internal_group_mgt_update` (added to
  `MGMT_SCOPES` alongside this change) — `internal_group_mgt_create`/
  `_view` alone 403 on the SCIM2 `PATCH .../Groups/{id}` call this uses.

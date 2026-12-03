---
name: icp-integration-registration
description: Whenever a new Ballerina integration/project is created or scaffolded in this repo (a new use_cases/*/integration/<name>/ directory with its own main.bal + Ballerina.toml, or any other new Ballerina package meant to run as its own deployment) — register it with the Integration Control Plane (ICP) AND with WSO2 Agent Manager (AMP tracing), not just build/deploy it. Use this before considering a new Ballerina integration "done", and before assuming ICP's Runtimes view or Agent Manager's trace view will show something that was never wired up.
---

# ICP + Agent Manager integration registration

This repo standardizes on registering every Ballerina integration with two
control planes — not an optional add-on done once for the insurance use
case, but a step every new integration goes through:

- **ICP (Integration Control Plane)** — a monitored runtime, for
  logs/metrics/lifecycle. See `docs/README_apim_deployment_with_selfhosted_gw.md`'s
  Step 6 section and [[project_icp_deployment.md]] in memory for how ICP
  itself got deployed and how the first two integrations
  (`insurance_customer_agent`, `insurance_internal_agent`) were wired in.
- **WSO2 Agent Manager (AMP)** — an Externally-Hosted Agent, for
  OpenTelemetry `gen_ai.*` trace observability. See
  `use_cases/insurance/README.md`'s Step 18 section and
  [[project_agent_manager_integration.md]] in memory for how this was set
  up and why each integration gets its **own** agent registration rather
  than sharing one.

## The rule: ICP

**Whenever a new Ballerina integration is created in this repo** (a fresh
`use_cases/<use-case>/integration/<name>/` package with its own `main.bal` +
`Ballerina.toml`, meant to run as its own deployment) — before treating it
as finished, register it with ICP:

```bash
scripts/wso2_component_configurations/configure-icp-integration.sh \
  <path-to-the-new-bal-project-dir> \
  <icp-project-handler> "<ICP project display name>" \
  <icp-integration-name> \
  [icp-environment=dev] \
  [path-to-its-config-map-*.yaml, if it deploys via that ConfigMap pattern] \
  [runtime-name, default '<icp-integration-name>-1']
```

This talks to ICP's GraphQL API directly (`createProject` /
`createComponent` / `createOrgSecret`) — reuses an existing ICP project if
one with that handler already exists (e.g. pass `insurance`/`Insurance`
again for another integration in the same use case), creates the
integration/component if missing, and generates a runtime secret. It then
wires `wso2/icp.runtime.bridge` into the project itself:
- Adds `import wso2/icp.runtime.bridge as _;` to `main.bal`
- Adds `remoteManagement=true` under `[build-options]` in `Ballerina.toml`
- Writes a `[wso2.icp.runtime.bridge]` block into `Config.toml` (and the
  given `config-map-*.yaml`'s `BAL_CONFIG_DATA`, if one is passed) — secret
  included in plaintext there, same precedent as the Agent Manager API key
  (`[ballerina.otel]` `tracesExporterHeaders`, formerly `ballerinax.amp`'s `apiKey`)
  in those same files: it's a third-party module configurable, not one of
  the project's own `config.bal` configurables, so it can't ride the
  `cloud.secret.envs`/k8s-Secret pattern.

It's idempotent and safe to re-run — project/component/secret get cached in
`credentials.json`'s `ICP` block and reused rather than recreated or
rotated.

**Versions and gotchas (as of 2026-10-18, ICP 2.1.0):**
- Build with **Ballerina 2201.14.1**. The bridge that resolves is
  `wso2/icp.runtime.bridge` 2.0.0, which requires 2201.14. Bridge 1.0.2 is
  the last version for 2201.13.
- **A commented-out bridge import fools the script.** Its "already imports"
  check matches `// import wso2/icp.runtime.bridge as _;` too, so uncomment
  the line by hand first.
- **Removing the import also means removing its config.** If you comment the
  import out, also remove the `[wso2.icp.runtime.bridge]` table from both
  `Config.toml` and the config-map. Ballerina treats an unconsumed config
  table as a FATAL startup error.
- **Don't use `ballerinax/amp` on 2201.14.** It crashes the pod with
  `NoClassDefFoundError ... OkHttpExporterBuilder`. Agent Manager tracing
  uses `import ballerina/otel as _;` instead, which
  `configure-agent-manager-integration.sh` configures.
- **Make sure the pushed image is fresh.** After `bal build`, rebuild it
  explicitly with `docker build -t <image> target/docker/<name>/` and check
  the digest changed before pushing. On 2026-10-18 a stale image (same
  digest) got pushed and redeployed.
- **Agents and the relay mount `ballerina-integration-secret`.** It holds
  only `truststore.p12`, and its `icp-backend` alias matches ICP 2.1.0's
  certificate (same default cert as 2.0.0). Nothing reads a keystore.

**After running it, rebuild and redeploy** the integration (however that
project normally builds/deploys — `bal build` + a docker push + a
`kubectl rollout restart`, following whatever pattern that use case's own
deploy script uses, e.g. `use_cases/insurance/scripts/12-...sh`/`13-...sh`)
so the bridge actually takes effect — editing the source files alone doesn't
register anything live.

## The rule: Agent Manager (AMP) tracing

**Also register the new integration as its own Externally-Hosted Agent in
WSO2 Agent Manager** — never share one agent registration across multiple
integrations (that was tried for the insurance use case's original combined
`insurance_agent` package, and undone on 2026-09-09 by deleting the shared
registration and creating one agent per split integration instead, so
traces from each integration show up separately rather than mixed under
one identity).

Unlike ICP, **the registration step itself is manual** — Agent Manager
Cloud requires an interactive OAuth console login that can't be scripted
here, and the tracing API key it generates is shown exactly once. Do this
once per new integration:

1. Console (`credentials.json`'s `AgentManager.consoleUrl`) -> Projects ->
   **insurance** (or the relevant project) -> **+ Add Agent** ->
   Externally-Hosted Agent. Name it exactly the same as the integration
   directory name, e.g. `insurance_customer_agent`.
2. In the **Setup Agent** panel, pick a Token Duration and click
   **Generate**. Copy `AMP_OTEL_ENDPOINT` and `AMP_AGENT_API_KEY`
   immediately — the console will not show the key again.
3. Add both to `credentials.json` under
   `agentManagerCredentials.<agent-name>`:
   ```json
   "agentManagerCredentials": {
     "<agent-name>": {
       "AMP_OTEL_ENDPOINT": "...",
       "AMP_AGENT_API_KEY": "..."
     }
   }
   ```

Then run the sync script — this part **is** automated and idempotent, safe
to call on every build/deploy:

```bash
scripts/wso2_component_configurations/configure-agent-manager-integration.sh \
  <path-to-the-new-bal-project-dir> <agent-name> \
  [path-to-its-config-map-*.yaml, if it deploys via that ConfigMap pattern]
```

It reads `credentials.json`'s `agentManagerCredentials.<agent-name>`, strips
the trailing `/v1/traces` from the console's endpoint and re-appends it
explicitly, and derives `service.name` from the agent name. Since 2026-10-18
it writes `ballerina/otel` config into `Config.toml` (and the given
config-map): `tracingProvider = "otel"`, plus `[ballerina.otel]` with
`tracesProtocol = "http/protobuf"`, `tracesEndpoint = "<endpoint>/v1/traces"`
and `tracesExporterHeaders = "x-amp-api-key=<key>"`, plus
`[ballerina.otel.tracesResourceAttributes]` with `"service.name"`. It also
migrates away any old `[ballerinax.amp]` block. The integration must
`import ballerina/otel as _;`, not `ballerinax/amp`, which crashes on
Ballerina 2201.14. It fails loudly, without creating or falling back to any
other key, if `credentials.json` has no entry for that agent name yet, so
steps 1-3 above have to happen first.

**Since 2026-11-25, tracing is OFF by default.** The script writes
`tracingEnabled` from `credentials.json AgentManager.tracingEnabled` (default
false), and sets `heartbeatInterval = 60` in the agent's
`[wso2.icp.runtime.bridge]` block. Reason: the ICP bridge's heartbeat is traced
(5 spans every 10 s per agent), which used up the SaaS span quota. A registered
agent therefore shows no traces until someone runs
`scripts/usecase/agent-tracing.sh on`. Tell the user to do that before an
Agent Manager demo and `off` afterwards. Don't "fix" missing traces by
hard-coding `tracingEnabled = true`. Only agents matching
`AgentManager.tracedAgents` (default `["*_customer_agent"]`) ever trace; the
internal (employee) and guardrail agents always stay off. See `use_cases/insurance/TODO.md` (2026-11-25).

For an integration that deploys via one of the existing per-use-case deploy
scripts, wire this in as its own step right before the `bal build` step —
see `use_cases/insurance/scripts/12-deploy-integration-insurance-customer-agent.sh`
/ `13-deploy-integration-insurance-internal-agent.sh`'s "Step 2b" for the
pattern to copy.

## Prerequisites

**ICP:**
- ICP must already be deployed and reachable at `credentials.json`'s
  `ICP.baseUrl` (defaults to `https://icp.demo.choreolabs.com`) — run
  `scripts/deployment/06-deploy-icp.sh` first if `kubectl get pods -n icp`
  shows nothing.
- The target environment (`dev` by default) must already exist in ICP —
  `dev`/`prod` are built in; a custom one needs creating from the ICP
  console first (Environments → + Create).

**Agent Manager:**
- The target AM project (e.g. `insurance`) must already exist in the
  console — this skill doesn't create AM projects, only agents within one.
- `credentials.json` must have an `agentManagerCredentials.<agent-name>`
  entry (see above) before the sync script will do anything.

## Verify it worked

**ICP** — don't rely on the integration's own logs, the bridge doesn't log
anything informative there even when it's working correctly (confirmed
live: no "ICP agent initialized..." line ever appeared despite the runtime
showing up fine in ICP). Query ICP directly instead:

```bash
TOKEN=$(curl -sk -X POST https://icp.demo.choreolabs.com/auth/login -H "Content-Type: application/json" -d '{"username":"admin","password":"admin"}' | python3 -c "import json,sys; print(json.load(sys.stdin)['token'])")
curl -sk https://icp.demo.choreolabs.com/graphql -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"query":"query { runtimes(componentId: \"<component-id-from-the-scripts-output>\") { runtimeName status lastHeartbeat } }"}'
```

`status: "RUNNING"` with a recent `lastHeartbeat` confirms it end to end —
same check as used to confirm `insurance_customer_agent`/
`insurance_internal_agent` after their own registration.

**Agent Manager** — send a real request through the deployed integration,
then check that agent's own trace list in the console (Projects -> insurance
-> Agents -> `<agent-name>` -> Observability -> Traces). There's no
equivalent GraphQL/REST shortcut confirmed for this yet — the console trace
view is the only verification path checked so far.

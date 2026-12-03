---
name: platform-gw-restart-fix
description: Whenever a Platform Gateway call (platform.gw.demo.choreolabs.com:8443, any /platforminsurance*/ API, e.g. the employee/customer portal) returns 503 Service Unavailable, or after ANY colima restart / node restart / selfhosted-gw pod restart, run scripts/deployment/fix-platform-gw-after-restart.sh. Use this before investigating pods (they will look healthy) and before re-diagnosing "cluster_not_found" from scratch.
---

# Platform Gateway 503 `cluster_not_found` after a restart

## Symptom

- Browser/portal call such as
  `GET https://platform.gw.demo.choreolabs.com:8443/platforminsuranceinternalapi/1.0.1/insurance/agent/policies`
  returns **503 Service Unavailable**.
- All pods are `Running`. Unauthenticated calls still return 401, so it looks healthy.
- The runtime's access log shows `"respCd":503,"respCdDtl":"cluster_not_found"`:
  ```bash
  kubectl -n selfhosted-gw logs deploy/apim-selfhosted-gw-gateway-runtime --since=10m | grep '^\[rtr\]' | grep cluster_not_found
  ```

## Trigger

Happens after **every cold start** of the selfhosted-gw pods, most commonly a
`colima stop`/`colima start`. It also happens after a node restart, an OOM
kill, `helm upgrade`, or `kubectl rollout restart`. It does NOT affect ai-gw
the same way, because its APIs have an empty `default_upstream_cluster`.

## Cause

This is a bug in gateway-controller 1.2.0. On a cold start the controller
rebuilds its xDS snapshot from SQLite and gives Envoy clusters named
`cluster_http_<host>_<port>`. Meanwhile the policy engine routes through the
`x-target-upstream` header to `upstream_main_<host>_<port>` /
`upstream_sandbox_...`, so no request can find its cluster. **Restarting the
controller does not help**, because it takes the same cold-start path.

## Fix (one command)

```bash
scripts/deployment/fix-platform-gw-after-restart.sh
```

The script:
1. Compares Envoy's clusters (`:9901/clusters`) with the policy engine's
   `default_upstream_cluster` names (`:9002/config_dump`) and prints any
   that are missing.
2. If they don't match, it port-forwards the controller (`admin:admin`)
   and PUTs one stored API back unchanged
   (`/api/management/v1/rest-apis/<name>`, with `status` removed). The
   controller then regenerates the whole snapshot with the correct
   `upstream_*` names for all six Platform* APIs.
3. Waits until the names match, then checks the active use case's no-auth canary
   (`platformGateway.canary` in `use_cases/<credentials.json useCase.active>/usecase.json`;
   insurance: `.../platforminsuranceaigwrelayapi/1.0.0/insurance_ai_gw_relay/health`),
   which must return 200. With no use case active it only runs the consistency check
   (`USECASE_ACTIVE=` forces that mode).

It is idempotent: when nothing is wrong it just reports that the names
agree. Pass `--force` to re-PUT anyway. If it still fails, fall back to the
active use case's `platformGateway.redeployStep` (insurance:
`use_cases/insurance/scripts/02.3-deploy-apis-to-platform-gw.sh`, which
redeploys its APIs from APIM and takes about a minute).

## After running it

- If the canary reports **TLS verification failed** (or a HAR shows status 0
  `net::ERR_CERT_AUTHORITY_INVALID` on platform.gw.demo.choreolabs.com:8443), a
  `helm upgrade` of platform-gw has put back the self-signed cert. Run
  `scripts/deployment/15-setup-trusted-ingress-tls.sh apply`. Never
  re-check the canary with `curl -k`, because that hides this problem.

- Confirm with a **positive-path** check: the canary returns 200, or the
  browser call returns `200` and the `[rtr]` log shows `via_upstream`. A
  401 check alone can never show this bug.
- If ai-gw also misbehaves after the same restart (for example a retired
  scope is still enforced), run
  `use_cases/insurance/scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh`.
  That is a different, related "declared != running config" gotcha (see
  the `project-status` skill).
- An OBO agent pod (internal-agent/customer-agent) may crash-loop briefly
  at boot with `Connection refused is.demo.choreolabs.com` while IS is still
  starting. It self-heals and is unrelated to this bug.

History: hit on 2026-09-07, 09-08, 09-23, 09-29 and 10-01. See
use_cases/insurance/README.md Step 17 and commit b0a259c.

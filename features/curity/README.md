# Curity Identity Server (add-on)

Curity IdSvr 11.6.0 runs as a plain Docker container `curity` on the colima VM, not as a Kubernetes workload.
It uses host port **8444** (8443 is taken by the Platform GW) and admin port 6749, and is reachable as
`https://curity.demo.choreolabs.com:8444`. Its configuration lives in the container filesystem: restarting the
container keeps it, but `docker rm` loses it, so `docker commit` a snapshot first. Admin access and all
client secrets are in `credentials.json` → `Curity`.

The trial licence expires on 2026-12-04 (renewed 2026-11-19). To renew it, PUT the new key to
`base:processing/license-key` over RESTCONF, restart the container, then run
`scripts/deployment/fix-platform-gw-after-restart.sh`.

## 1. Platform Gateway key manager (live since 2026-11-10, unchanged)

- `scripts/deployment/platform-gw-min.yaml`: `Curity` jwtauth key manager (issuer + JWKS)
- `scripts/deployment/coredns-custom.yaml`: `curity.demo.choreolabs.com` → node IP
- Curity clients: `platform-gw-demo-client` (client_credentials, JWT, scopes `list_policies`/`update_policy`)
  and `insurance-employee-portal-curity` (code+PKCE)
- Employee-portal "Login to workspace via Curity", per pack: [portal-login/](portal-login/README.md)
  (`enable.sh <pack>`). Enabled for insurance and energy. Other packs (tax) hide the button.

## 2. APIM key manager connector → [apim-km/](apim-km/README.md)

Curity as a key manager in WSO2 API Manager 4.7, for the classic gateway and the Dev Portal: DCR for
Generate Keys, introspection for opaque tokens, and a backend JWT (phantom token pattern).
`apim-km/enable.sh` / `disable.sh` / `test.sh <pack>`.

## 3. Demo page → [apim/externalKM-gateway-demo/demo-ui](../apim/externalKM-gateway-demo/demo-ui/README.md)

https://curity-demo.demo.choreolabs.com: phantom token step by step (curl per step, backend log of
`X-JWT-Assertion`) and Curity JWTs on the Platform gateway. `features/apim/externalKM-gateway-demo/demo-ui/deploy.sh <pack>` / `undeploy.sh`.

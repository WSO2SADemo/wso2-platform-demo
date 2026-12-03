# WSO2 Identity Server images (arm64)

| Image | Dockerfile | Source of the product pack |
|---|---|---|
| `ramilu90/wso2is-arm:7.3.0` | `Dockerfile` | downloads `wso2is-7.3.0.zip` from GitHub releases |
| `ramilu90/wso2is-arm:7.4.0-SNAPSHOT` (pushed to Docker Hub 2026-11-18) | `Dockerfile.is740` (+ `Dockerfile.is740.dockerignore`) | the local pack `wso2is-7.4.0-SNAPSHOT/` (gitignored, ~940 MB) |

Both images add `mysql-connector-j-8.4.0.jar`, `dnsjava` and
`wso2is.notification.event.handlers-2.1.3.jar`. The handlers JAR is needed for IS as an APIM key
manager.

```bash
docker build -t ramilu90/wso2is-arm:7.3.0 .
docker build -f Dockerfile.is740 -t ramilu90/wso2is-arm:7.4.0-SNAPSHOT .   # needs the 7.3.0 image locally
docker push ramilu90/wso2is-arm:7.4.0-SNAPSHOT                              # after a rebuild, so fresh clusters get it
```

The 7.4.0 image fixes up the snapshot, which had been run as a local server. The pack directory
itself is never modified:

- The `.dockerignore` excludes the snapshot's runtime state (H2 DBs, logs, tmp, pid, backup, ngrok
  helper).
- The pristine local-registry H2 file `WSO2CARBON_DB.mv.db` is copied from the 7.3.0 image.
- Event-publisher passwords are reset to `encrypted="false"` / `admin`.

Deployed by `scripts/deployment/02-deploy-is.sh` (7.3.0) and `scripts/deployment/02.1-deploy-is740.sh`
(7.4.0). See `docs/README_is740_deployment.md`.

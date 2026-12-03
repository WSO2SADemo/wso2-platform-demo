---
name: colima-switch-to-default
description: Whenever the user says "run/switch default in colima", "switch back to default", "start colima for this project", or otherwise asks to bring the WSO2 demo's colima `default` profile back up (typically from the `tuition` profile) — stop tuition, start default, fix contexts, wait for the demo pods, run the Platform GW restart fix, and test pod DNS. Use this before running `colima start` by hand, and never leave tuition and default running at the same time.
---

# Switch Colima to the `default` profile (WSO2 demo)

Run this only when the user asks for it, e.g. "please run/switch default in colima to run this project".

**Why only one profile at a time:** this Mac has 16 GiB RAM. `default` is 8 CPU / 11 GiB and `tuition` is 8 CPU / 6 GiB (k3s), which adds up to 17 GiB. Running both makes the host swap heavily, so CoreDNS and other liveness probes time out. Pods then lose DNS, which looks like "no internet", and the WSO2 pods restart in a loop.

## Steps

1. Run `colima list`. If `tuition` is Running, stop it with `colima stop tuition`. If `openchoreo` is Running, stop it too.
2. Start default with `colima start default`.
3. Check that `kubectl config current-context` and `docker context show` both print `colima`. If not, run:
   ```bash
   kubectl config use-context colima && docker context use colima
   ```
4. Wait for CoreDNS (`kubectl -n kube-system get pods -l k8s-app=kube-dns`), then for the demo pods (`kubectl get pods -A`):
   - APIM AIO (watch for the APIM DB startup race on a CPU-starved colima; if APIM crash-loops while MySQL is still starting, restart APIM once MySQL is ready)
   - IS (is740; only one IS runs at a time)
   - AI Gateway
   - Platform Gateway
   - the insurance integrations

   Report anything stuck in CrashLoopBackOff or Pending. Pods scaled to 0 on purpose, such as ICP, are not failures.
5. Run `scripts/deployment/fix-platform-gw-after-restart.sh`, because Platform GW returns 503 `cluster_not_found` after every colima restart (see skill `platform-gw-restart-fix`).
6. Test pod DNS/internet:
   ```bash
   kubectl run dnstest --rm -i --image=busybox --restart=Never -- nslookup google.com
   ```
   If it fails, check whether the host is swapping (`vm_stat | grep -i swap`), make sure no other colima profile is running, then run `kubectl -n kube-system rollout restart deploy/coredns`.
7. Report the final `colima list` and the overall pod status.

## Reverse direction (to tuition), only when asked

Run `colima stop default`, then `colima start tuition`. Check that both contexts are `colima-tuition`, wait for CoreDNS, and run the same dnstest.

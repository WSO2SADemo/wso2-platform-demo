#!/bin/bash
# coredns_map_host <hostname> <namespace> <service>
#
# Point <hostname> at <service>'s ClusterIP in CoreDNS (choreolabs.server hosts block), in BOTH the live
# kube-system/coredns-custom ConfigMap and scripts/deployment/coredns-custom.yaml, then restart CoreDNS only
# if something changed. Used by 05.1 (platform.gw) and 13 (ai.gw): a fresh cluster gives each gateway Service
# a new ClusterIP, and the file still carries the previous cluster's, so in-cluster callers (agents, relay)
# would resolve the gateway to a dead IP. Idempotent. Source this file, then call the function.

coredns_map_host() {
  local host=$1 ns=$2 svc=$3 ip file live_json new_json
  file="$(cd "$(dirname "${BASH_SOURCE[0]}")/../deployment" && pwd)/coredns-custom.yaml"
  ip=$(kubectl get svc "$svc" -n "$ns" -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
  [[ -n "$ip" ]] || { echo "[WARN]  CoreDNS: service $ns/$svc not found — $host not updated" >&2; return 0; }

  # repo file: replace the IP on the line that maps exactly this host (keeps any trailing comment)
  if grep -qE "^[[:space:]]+[0-9.]+[[:space:]]+${host//./\\.}([[:space:]]|$)" "$file"; then
    sed -i.bak -E "s/^([[:space:]]+)[0-9.]+([[:space:]]+${host//./\\.})([[:space:]]|$)/\1${ip}\2\3/" "$file" && rm -f "$file.bak"
  fi

  live_json=$(kubectl get cm coredns-custom -n kube-system -o json 2>/dev/null) || {
    echo "[WARN]  CoreDNS: coredns-custom ConfigMap missing (run 01 first) — $host not updated" >&2; return 0; }
  new_json=$(python3 -c '
import json, re, sys
cm = json.loads(sys.argv[1]); host, ip = sys.argv[2], sys.argv[3]
block = cm["data"].get("choreolabs.server", "")
pat = re.compile(r"^(\s+)[0-9.]+(\s+" + re.escape(host) + r")(\s|$)", re.M)
if pat.search(block):
    block2 = pat.sub(lambda m: m.group(1) + ip + m.group(2) + m.group(3), block)
else:   # add before the hosts block fallthrough
    block2 = re.sub(r"^(\s+)fallthrough", lambda m: m.group(1) + ip + " " + host + "\n" + m.group(0), block, count=1, flags=re.M)
if block2 == block: print(""); sys.exit()
cm["data"]["choreolabs.server"] = block2
for k in ("resourceVersion", "uid", "creationTimestamp", "managedFields"): cm["metadata"].pop(k, None)
print(json.dumps(cm))' "$live_json" "$host" "$ip")
  if [[ -z "$new_json" ]]; then
    echo "[OK]    CoreDNS already maps $host -> $ip" >&2; return 0
  fi
  echo "$new_json" | kubectl apply -f - >/dev/null
  kubectl rollout restart deployment coredns -n kube-system >/dev/null
  kubectl rollout status deployment coredns -n kube-system --timeout=90s >/dev/null
  echo "[OK]    CoreDNS: $host -> $ip ($ns/$svc)" >&2
}

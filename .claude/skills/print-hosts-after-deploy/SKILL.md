---
name: print-hosts-after-deploy
description: Whenever a deployment in this repo adds, changes, or could add a *.demo.choreolabs.com hostname (a new sample UI app's Ingress, a new gateway, a new integration's chat API host, etc.), print the FULL current /etc/hosts line(s) covering the relevant IP — read live from /etc/hosts, not reconstructed from memory or from a deploy script's own (often partial) printed hint. Use this at the end of any deployment task in this repo, not just when explicitly asked for a URL.
---

# Print full /etc/hosts entry after deploying

## The rule

After any deployment in this repo that touches a `*.demo.choreolabs.com` hostname —
a new sample UI app's Ingress, a newly published API's gateway host, a new
integration's UI, anything reachable via one of these local hostnames —
**read the live `/etc/hosts` file and print the complete line(s) that
cover the relevant IP**, not just the newly-added hostname.

```bash
grep -n "demo.choreolabs.com" /etc/hosts
```

Print the whole matching line verbatim (IP + every hostname on it), so the
user has one copy-pasteable line covering everything, not a partial
reconstruction. Do this even if you personally added the new hostname to
that line — the file can (and does) change from other sessions/tools
between when you last touched it and when you report the URL, so re-read
it fresh each time rather than trusting what you last wrote.

## Why this matters

A deploy script's own printed "add this to /etc/hosts" hint is usually
scoped only to the hostnames *that script* manages (e.g.
`06-deploy-sample-ui-apps.sh` only prints the 3 sample-UI-app hostnames it
owns) — it does NOT reflect the actual, complete live line, which
typically carries many more hostnames accumulated from other deployment
scripts across this repo (gateways, control planes, other use cases'
apps). Reconstructing "the line to add" from a script's own partial hint,
or from what you remember writing earlier in the conversation, produces
an incomplete or stale answer. Confirmed live 2026-09-09: after deploying
`ai_ui_guardrail_app_insurance`, the script's own hint said to add
`insurance-customer.demo.choreolabs.com insurance-employee.demo.choreolabs.com
insurance-guardrail.demo.choreolabs.com` to `127.0.0.1` — the ACTUAL live line the
user already had (and needed reconfirmed complete) also carried
`platform.gw.demo.choreolabs.com`, `selfhosted-gw.demo.choreolabs.com`, `aio.demo.choreolabs.com`,
`envoygw.demo.choreolabs.com`, `kgw.demo.choreolabs.com`, `extgw.demo.choreolabs.com`, `icp.demo.choreolabs.com`,
`gw.demo.choreolabs.com`, `cp.demo.choreolabs.com`, `is.demo.choreolabs.com`, `is740.demo.choreolabs.com` (IS 7.4.0, added 2026-10-03; legacy name), the **is740 public ngrok domain** (`credentials.json → ngrok.domain`, since 2026-10-04: on the 127.0.0.1 line AND its own `::1` line, because it exists in public DNS with AAAA records), `gov-id.demo.choreolabs.com` and `vc-verifier.demo.choreolabs.com` (verifiable credentials, 2026-10-05), `aiworkspace.demo.choreolabs.com`,
`apiportal.demo.choreolabs.com`, `ai.gw.demo.choreolabs.com` — none of which the script's hint
mentioned, because they belong to other deploy scripts.

## What NOT to do

- Don't hardcode or memorize "the" `/etc/hosts` line in a memory file or
  this skill and reuse it later — it changes as new apps/gateways are
  deployed across sessions. Always re-read live.
- Don't just print the new hostname in isolation ("add
  `insurance-guardrail.demo.choreolabs.com`") — that forces the user to go find and
  merge it into their existing line by hand. Print the full line so a
  single copy-paste replaces it.
- This repo's sessions generally don't have passwordless `sudo`, so you
  usually can't edit `/etc/hosts` yourself (`sudo sed -i ...` will prompt
  for a password with no TTY to answer it) — printing the full line for
  the user to paste themselves is the actual deliverable here, not a
  failed attempt to edit the file directly.
- If the user says the browser still shows a certificate warning on these hosts (or asks how to stop
  typing `thisisunsafe`), that's `scripts/deployment/15-setup-trusted-ingress-tls.sh` +
  a one-time `mkcert -install` the user must run themselves (admin password) — not a hosts-file
  problem. It covers every hostname above except `ai.gw.demo.choreolabs.com:18443`.

## Use-case packs (2026-11-20)

`scripts/usecase/print-hosts.sh [<id>|--all]` prints the platform line from
`scripts/deployment/etc-hosts.wso2-demo` plus each use case's manifest `hosts`, and lists the names
the live `/etc/hosts` does not map yet. A new use case's hostnames belong in its `usecase.json`
`hosts`, never in the platform line.

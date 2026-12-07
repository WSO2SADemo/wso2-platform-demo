#!/usr/bin/env bash
# deploy-usecase.sh <usecase-id> [--from <step>] [--only <step>] [--list] [--reuse-images]
#
# Runs the use case's deploy.steps from use_cases/<id>/usecase.json in order, on top of the shared
# platform (which must already be installed). Each step's output goes to
# ${TMPDIR:-/tmp}/usecase-<id>-<step>.log; "stdin" is piped to the step's interactive prompts.
# A failing step stops the run (unless the step is "optional") — fix it and resume with --from <step>.
# Steps with "requires": "icp" are skipped while ICP is scaled to 0. At the end the smoke checks run
# and credentials.json useCase.active is set to <id>.
#   --reuse-images  (or REUSE_IMAGES=1) skip a Docker/bal image build whose inputs are unchanged since the
#                   last build and whose image is still local (scripts/lib/build-cache.sh) — a redeploy
#                   then spends its time on configuration, not builds
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id> [--from step] [--only step] [--list]}; shift
FROM=""; ONLY=""; LIST=0
while [[ $# -gt 0 ]]; do case $1 in --from) FROM=$2; shift 2;; --only) ONLY=$2; shift 2;; --list) LIST=1; shift;; --reuse-images) export REUSE_IMAGES=1; shift;; *) fail "unknown arg $1";; esac; done
M=$(uc_manifest "$UC")
N=$(jq '.deploy.steps|length' "$M")
if [[ $LIST == 1 ]]; then jq -r '.deploy.steps|to_entries[]|"\(.key+1). \(.value.name)\t\(.value.run)\(if .value.optional then "  (optional)" else "" end)"' "$M"; exit 0; fi

cd "$ROOT_DIR"
# useCase.active is only set at the end (and teardown clears it): steps that look up "the active use case"
# (15-setup-trusted-ingress-tls.sh, fix-platform-gw-after-restart.sh) read USECASE_ACTIVE first
export USECASE_ACTIVE="$UC"
# gitignored per-integration Config.toml / config-map / secret YAMLs: create the missing ones from the pack's *.tmpl
python3 "$ROOT_DIR/scripts/usecase/render-local-config.py" "$UC" || exit 1
echo "================================================"
echo "  Deploy use case '$UC' ($N steps)$([[ "${REUSE_IMAGES:-0}" == 1 ]] && echo ", reusing unchanged images")"
echo "================================================"
# login-page hero image: when the use case has none, log the filled image-generation prompt (never fails)
[[ -z "$ONLY" ]] && "$UC_LIB_DIR/hero-image-prompt.sh" "$UC" --check
started=$([[ -z "$FROM" ]] && echo 1 || echo 0)
for (( i=0; i<N; i++ )); do
  s=$(jq -c ".deploy.steps[$i]" "$M"); name=$(jq -r .name <<<"$s"); run=$(jq -r .run <<<"$s")
  [[ "$name" == "$FROM" ]] && started=1
  [[ $started == 1 ]] || continue
  [[ -n "$ONLY" && "$name" != "$ONLY" ]] && continue
  opt=$(jq -r '.optional // false' <<<"$s"); req=$(jq -r '.requires // empty' <<<"$s")
  if [[ "$req" == icp ]] && ! icp_up; then warn "[$((i+1))/$N] $name skipped — ICP is not running"; continue; fi
  lf="${TMPDIR:-/tmp}/usecase-$UC-$name.log"
  log "[$((i+1))/$N] $name  ($run)  log: $lf"
  if jq -e 'has("stdin")' <<<"$s" >/dev/null; then
    # jq -j keeps the trailing newline ($(...) would strip it, and `read` then hits EOF and fails silently)
    jq -j .stdin <<<"$s" | bash -c "$run" >"$lf" 2>&1; rc=$?
  else bash -c "$run" </dev/null >"$lf" 2>&1; rc=$?; fi
  if [[ $rc == 0 ]]; then ok "$name"
  elif [[ $opt == true ]]; then warn "$name failed (optional) — last lines:"; tail -5 "$lf" >&2
  else echo "[ERROR] $name failed (exit $rc) — last lines:" >&2; tail -20 "$lf" >&2
       echo "Fix it, then resume: $0 $UC --from $name" >&2; exit 1; fi
done

[[ -n "$ONLY" ]] && exit 0
uc_set_active "$UC"; ok "credentials.json useCase.active = $UC"
# site_passwords.json (repo root, git-ignored): URL + logins of every platform and use-case site
python3 "$ROOT_DIR/scripts/usecase/generate-site-passwords.py" "$UC" || warn "site_passwords.json not regenerated"
log "Smoke checks"
for c in $(jq -r '.deploy.smoke // [] | .[] | @base64' "$M"); do
  cmd=$(base64 -d <<<"$c"); log "→ $cmd"; bash -c "$cmd" 2>&1 | tail -6
done
echo "================================================"
echo "  '$UC' deployed. Hosts: $(jq -r '.hosts|join(" ")' "$M")"
echo "================================================"
# What a person still has to do (hosts, TOTP, consent, wallet, ICP tasks, Agent Manager, Devant, Claude Code session)
python3 "$ROOT_DIR/scripts/usecase/print-manual-steps.py" "$UC" || warn "manual steps not printed (scripts/usecase/print-manual-steps.py $UC)"

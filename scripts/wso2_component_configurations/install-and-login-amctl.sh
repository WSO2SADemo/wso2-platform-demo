#!/usr/bin/env bash
# install-and-login-amctl.sh
#
# Installs `amctl` (the WSO2 Agent Manager CLI) if it isn't already on PATH,
# then runs an INTERACTIVE `amctl login` against Agent Manager Cloud. This
# opens a browser window for the user to sign in — it cannot be completed
# unattended, unlike everything else this repo automates.
#
# Why this is worth automating even though the login step itself needs a
# human: `amctl login` persists its session to ~/.amctl/config.yaml (an
# OAuth session, presumably refreshable) once completed. Every subsequent
# `amctl` command — agent list/create, and (once available) evaluation
# monitor create/update/delete — can then run non-interactively from other
# scripts without asking for a client-id/client-secret or a browser again,
# as long as that session stays valid. This script is the one-time (or
# occasional re-auth) bootstrap step; monitor/evaluator automation is
# layered on top of it separately.
#
# Idempotent:
#   - Install phase: skipped if `amctl` is already on PATH.
#   - Login phase: skipped if `amctl project list` already succeeds against
#     a live session (no repeat browser popups on every re-run).
#
# Usage:
#   ./install-and-login-amctl.sh [amp-console-url]
#
# Requires: curl. Opens a browser for the login step (macOS: `open`, or
# amctl prints the URL to copy manually if no browser can be opened — see
# its own troubleshooting output).
#
# KNOWN BLOCKER as of 2026-09-11, confirmed reproducible: `amctl login`
# fails immediately with
#   fetch protected-resource metadata: GET
#   https://console.agent-manager.cloud.wso2.com/.well-known/oauth-protected-resource:
#   status 403
# before it ever opens a browser. Root cause (confirmed via direct curl):
# console.agent-manager.cloud.wso2.com sits behind an AWS WAF
# (server: awselb/2.0) that 403s plain non-browser HTTP clients — a bare
# `curl` request gets 403 on both this endpoint and /api/v1/healthz; the
# identical request with a real browser User-Agent gets 200. amctl's own
# Go HTTP client hits this same rule on its metadata-discovery call, so
# login fails on every network this was tried from, not just this
# environment. This is a WSO2 Agent Manager Cloud product-side issue
# (amctl needs a browser-like UA on that call, or the WAF needs an
# amctl-specific allowlist) — do NOT "fix" it here by spoofing amctl's
# User-Agent to slip past someone else's WAF/bot-control; that's a call
# for the Agent Manager team, not this repo. Until it's fixed upstream,
# this script will keep failing at Phase 2 — evaluator/monitor setup for
# the insurance use case's three agents stays a manual AMP Console
# click-through (see use_cases/insurance/README.md Step 18/19 area and
# TODO.md) rather than amctl/REST-API automation.

set -euo pipefail

log()  { echo "[INFO]  $*" >&2; }
ok()   { echo "[OK]    $*" >&2; }
warn() { echo "[WARN]  $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

AMP_URL="${1:-https://console.agent-manager.cloud.wso2.com}"

echo "================================================"
echo "  Install + login: amctl (WSO2 Agent Manager CLI)"
echo "  AMP URL: $AMP_URL"
echo "================================================"

# ─── Phase 1: install amctl if missing ───────────────────────────────────────
# The install script may put the binary in ~/.local/bin, which is not
# guaranteed to be on PATH for a non-login/non-interactive shell (e.g. this
# script run from an agent tool) even if the user's own shell rc adds it.
# So: add the common install dirs to PATH for the rest of THIS script run
# regardless, and separately tell the user to make it permanent.
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"

log "Phase 1: Checking for amctl on PATH"
if command -v amctl >/dev/null 2>&1; then
  ok "amctl already installed: $(amctl version 2>&1 | head -1)"
else
  log "amctl not found — installing via the official install script"
  curl -fsSL https://wso2.github.io/agent-manager/install.sh | sh
  export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
  command -v amctl >/dev/null 2>&1 || fail "amctl install script finished but amctl is still not on PATH — check the script's own output above for its actual install dir."
  ok "Installed: $(amctl version 2>&1 | head -1)"
  SHELL_RC="$HOME/.$(basename "${SHELL:-zsh}")rc"
  if ! grep -q '.local/bin' "$SHELL_RC" 2>/dev/null; then
    warn "amctl was installed to ~/.local/bin, which isn't on your shell's permanent PATH yet."
    warn "Add this to $SHELL_RC to use amctl directly in new terminals:"
    warn "  export PATH=\"\$HOME/.local/bin:\$PATH\""
  fi
fi

# ─── Phase 2: log in (interactive, browser-based) ────────────────────────────
log "Phase 2: Checking for an existing, still-valid amctl session"
if amctl project list >/dev/null 2>&1; then
  ok "Already logged in and session is valid — skipping login."
else
  log "No valid session found. Starting interactive login against $AMP_URL"
  echo ""
  echo ">>> A browser window should open now. Sign in, then return here."
  echo ">>> If no browser opens (e.g. over SSH), amctl will print a URL —"
  echo ">>> open it manually in a browser on this machine and complete sign-in."
  echo ""
  amctl login --url "$AMP_URL" || fail "amctl login did not complete successfully. Re-run this script once the login issue is resolved."
  ok "Login completed."
fi

# ─── Phase 3: verify ──────────────────────────────────────────────────────────
log "Phase 3: Verifying the session"
echo ""
echo "--- amctl project list ---"
amctl project list || fail "Session appears invalid — 'amctl project list' failed right after login."
echo ""
echo "--- amctl agent list ---"
amctl agent list || warn "'amctl agent list' failed — check you're pointed at the right project (amctl project select, if amctl supports it) before relying on agent automation."

echo ""
echo "================================================"
echo "  Done. amctl is installed and logged in."
echo "  Session stored at: ~/.amctl/config.yaml"
echo ""
echo "  Next: any script driving 'amctl agent ...' or evaluation"
echo "  monitor/evaluator commands can now run non-interactively as"
echo "  long as this session stays valid. Re-run this script if a"
echo "  later automated step starts failing with an auth error."
echo "================================================"

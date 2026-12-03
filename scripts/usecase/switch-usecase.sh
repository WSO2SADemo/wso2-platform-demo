#!/usr/bin/env bash
# switch-usecase.sh <target-usecase-id> [--yes] [--reuse-images]
#
# Switches the demo from the active use case (credentials.json useCase.active) to <target>:
#   1. teardown-usecase.sh <active>   (REST APIs; exports the AI Workspace project first)
#   2. deploy-usecase.sh <target>     (sets useCase.active = <target> when done)
# Only one use case is deployed at a time. Without --yes it asks for confirmation, because the active
# demo is offline until the target is deployed.
#   switch-usecase.sh insurance                  # redeploy insurance (teardown skipped if it isn't active)
#   FORCE_TEARDOWN=1 switch-usecase.sh insurance # tear insurance down and redeploy it (round trip)
#   --reuse-images: passed to deploy-usecase.sh (skip unchanged image builds)
#   After the teardown the old pack's Docker images are removed (remove-usecase-images.sh); KEEP_IMAGES=1 keeps them.
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
TARGET=${1:?usage: $0 <target-usecase-id> [--yes] [--reuse-images]}; shift; YES=""; DEPLOY_ARGS=()
for a in "$@"; do case $a in --yes) YES=--yes;; --reuse-images) DEPLOY_ARGS+=(--reuse-images);; *) fail "unknown arg $a";; esac; done
uc_manifest "$TARGET" >/dev/null
# Login-page hero image gate (checked BEFORE the teardown, so a missing image never takes the live demo offline).
# Without the WebP the IS login page silently falls back to the palette gradient. ALLOW_NO_HERO=1 skips this.
HERO="$ROOT_DIR/use_cases/$TARGET/branding/login-hero.webp"
if [[ "${ALLOW_NO_HERO:-0}" != 1 ]]; then
  [[ -f "$HERO" ]] || fail "no login hero image for '$TARGET' (use_cases/$TARGET/branding/login-hero.webp).
  Get the prompt:  scripts/usecase/hero-image-prompt.sh $TARGET
  Save the image as use_cases/$TARGET/branding/login-hero.jpg, then:
  cwebp -q 50 -resize 1200 0 use_cases/$TARGET/branding/login-hero.jpg -o use_cases/$TARGET/branding/login-hero.webp
  (or ALLOW_NO_HERO=1 to deploy with the plain gradient)"
  (( $(wc -c < "$HERO") <= 28000 )) || fail "login-hero.webp is $(( $(wc -c < "$HERO") / 1024 )) KB; it must be <= 28 KB (IS caps the login page at ~50 KB). Re-run cwebp with a lower -q / -resize."
fi
ACTIVE=$(uc_active || true)
echo "Active use case: ${ACTIVE:-<none>}   target: $TARGET"
if [[ "$YES" != --yes ]]; then
  read -r -p "This removes '${ACTIVE:-nothing}' and deploys '$TARGET'. Continue? [y/N] " a; [[ $a =~ ^[yY] ]] || exit 1
fi
if [[ -n "$ACTIVE" && ( "$ACTIVE" != "$TARGET" || "${FORCE_TEARDOWN:-0}" == 1 ) ]]; then
  "$UC_LIB_DIR/teardown-usecase.sh" "$ACTIVE" || fail "teardown of $ACTIVE had errors — fix and re-run before deploying $TARGET"
  # The target's images are rebuilt by its deploy anyway; the old pack's images only fill the disk.
  if [[ "${KEEP_IMAGES:-}" != 1 && "$ACTIVE" != "$TARGET" ]]; then
    "$UC_LIB_DIR/remove-usecase-images.sh" "$ACTIVE" || echo "[WARN]  could not remove all images of $ACTIVE (continuing)"
  fi
fi
exec "$UC_LIB_DIR/deploy-usecase.sh" "$TARGET" ${DEPLOY_ARGS[@]+"${DEPLOY_ARGS[@]}"}

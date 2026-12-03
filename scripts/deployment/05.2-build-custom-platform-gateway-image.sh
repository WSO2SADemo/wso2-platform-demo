#!/bin/bash
# ========================================
# Build the custom Platform Gateway (selfhosted-gw) images that platform-gw-min.yaml deploys.
#
# Why custom (2026-11-11, Sigholm demo Act 3): the Publisher lists the Policy Hub policy
# "Validate Request with OPA" (opa-policy) for the Platform gateway, but the stock 1.2.0 images
# don't include it. Deploying an API that uses it FAILS on the gateway ("policy 'opa-policy'
# major version 'v0' not found in loaded policy definitions") while the Publisher still shows
# the revision as deployed, and the gateway keeps its previous config.
# k8_deployments/platform-gw-custom-build/build.yaml = the stock 1.2.1 policy set, every policy
# pinned to the exact version the official 1.2.1 image ships, plus opa-policy v0.1.0 (1.2.0 until 2026-12-01).
#
# Output (local Docker only, never pushed — colima's Docker IS k3s's image store):
#   wso2demo/platform-gw-opa-gateway-controller:1.2.1
#   wso2demo/platform-gw-opa-gateway-runtime:1.2.1
# Helm values then need gateway.controller.image / gateway.gatewayRuntime.image -> these,
# pullPolicy IfNotPresent, and gateway.config.controller.policies.definitions_path: /app/policies
# (the builder writes stock + custom definitions there; ./default-policies has the stock set only).
#
# Same gotchas as 13a-build-custom-ai-gateway-image.sh (Go module download stalls -> retried;
# never pass --platform to ap).
#
# Usage: 05.2-build-custom-platform-gateway-image.sh [--force]   (skips if both images exist)
# ========================================
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD_DIR="$ROOT_DIR/k8_deployments/platform-gw-custom-build"
AP_VERSION="v0.9.1"
AP_DIR="${AP_DIR:-$HOME/.wso2ap/bin}"
AP="$AP_DIR/ap"
IMAGE_NAME="platform-gw-opa"
IMAGE_REPO="wso2demo"
IMAGE_TAG="1.2.1"   # 2026-12-01: aligned with the AI Gateway (was 1.2.0)
MAX_ATTEMPTS=5

images_present() {
  docker image inspect "$IMAGE_REPO/$IMAGE_NAME-gateway-controller:$IMAGE_TAG" >/dev/null 2>&1 &&
  docker image inspect "$IMAGE_REPO/$IMAGE_NAME-gateway-runtime:$IMAGE_TAG" >/dev/null 2>&1
}

if [[ "$1" != "--force" ]] && images_present; then
  echo "[OK]    Custom Platform Gateway images already present locally — skipping build (--force to rebuild)."
  exit 0
fi

if [[ ! -x "$AP" ]]; then
  echo "[INFO]  Installing ap CLI $AP_VERSION into $AP_DIR"
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) PKG="ap-darwin-arm64-$AP_VERSION" ;;
    Darwin-x86_64) PKG="ap-darwin-amd64-$AP_VERSION" ;;
    Linux-x86_64) PKG="ap-linux-amd64-$AP_VERSION" ;;
    Linux-aarch64) PKG="ap-linux-arm64-$AP_VERSION" ;;
    *) echo "[ERROR] Unsupported platform $(uname -s)-$(uname -m)"; exit 1 ;;
  esac
  TMP=$(mktemp -d)
  curl -sfL -o "$TMP/ap.zip" "https://github.com/wso2/api-platform/releases/download/ap%2F$AP_VERSION/$PKG.zip"
  unzip -q -o "$TMP/ap.zip" -d "$TMP"
  mkdir -p "$AP_DIR"
  mv "$(find "$TMP" -name ap -type f | head -1)" "$AP"
  chmod +x "$AP"
  rm -rf "$TMP"
fi
"$AP" version

OUT_DIR=$(mktemp -d)
for i in $(seq 1 $MAX_ATTEMPTS); do
  echo "[INFO]  Build attempt $i/$MAX_ATTEMPTS (takes ~5-10 min)"
  if "$AP" gateway image build --name "$IMAGE_NAME" --repository "$IMAGE_REPO" \
      --path "$BUILD_DIR" --output-dir "$OUT_DIR" > "$OUT_DIR/build-$i.log" 2>&1; then
    tail -6 "$OUT_DIR/build-$i.log"
    images_present || { echo "[ERROR] ap reported success but the images are missing"; exit 1; }
    echo "[OK]    Built $IMAGE_REPO/$IMAGE_NAME-gateway-{controller,runtime}:$IMAGE_TAG"
    rm -rf "$OUT_DIR"
    exit 0
  fi
  LOG=$(ls -t "$HOME"/.wso2ap/.tmp/logs/*.log 2>/dev/null | head -1)
  echo "[WARN]  Attempt $i failed: $(grep -m1 ERROR "$LOG" 2>/dev/null | cut -c1-220)"
done
echo "[ERROR] Build failed $MAX_ATTEMPTS times — see $OUT_DIR and ~/.wso2ap/.tmp/logs/"
exit 1

#!/bin/bash
# ========================================
# Build the custom AI Gateway images (controller + runtime) that 13-deploy-ai-gateway.sh deploys.
#
# Why custom: the LLM routing policies semantic-model-routing, time-based-model-routing,
# cost-based-model-routing and intelligent-model-routing exist in the Policy Hub, but no published
# gateway image includes them (checked 2026-10-21: 1.2.0, 1.2.1, 2026.09.24 and the main-* dev
# builds). k8_deployments/ai-gw-custom-build/build.yaml = the stock 1.2.1 policy set, every policy
# pinned to the exact version the official 1.2.1 image ships, plus those four.
#
# Output (local Docker only, never pushed — colima's Docker IS k3s's image store):
#   wso2demo/ai-gw-routing-gateway-controller:1.2.1
#   wso2demo/ai-gw-routing-gateway-runtime:1.2.1
#
# Gotchas hit building this:
#   - The builder container re-downloads all ~58 Go modules every run, and an occasional ~10 s
#     proxy.golang.org stall trips its per-module timeout ("timed out while running 'go mod
#     download'"), on a different module each time. Not a policy problem: retried up to 5 times.
#   - Do NOT pass --platform: ap then builds with buildx and tries to PUSH to docker.io/<repository>
#     instead of loading the image locally.
#
# Usage: 13a-build-custom-ai-gateway-image.sh [--force]   (skips if both images already exist)
# ========================================
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD_DIR="$ROOT_DIR/k8_deployments/ai-gw-custom-build"
AP_VERSION="v0.9.1"
AP_DIR="${AP_DIR:-$HOME/.wso2ap/bin}"
AP="$AP_DIR/ap"
IMAGE_NAME="ai-gw-routing"
IMAGE_REPO="wso2demo"
IMAGE_TAG="1.2.1"
MAX_ATTEMPTS=5

images_present() {
  docker image inspect "$IMAGE_REPO/$IMAGE_NAME-gateway-controller:$IMAGE_TAG" >/dev/null 2>&1 &&
  docker image inspect "$IMAGE_REPO/$IMAGE_NAME-gateway-runtime:$IMAGE_TAG" >/dev/null 2>&1
}

if [[ "$1" != "--force" ]] && images_present; then
  echo "[OK]    Custom AI Gateway images already present locally — skipping build (--force to rebuild)."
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

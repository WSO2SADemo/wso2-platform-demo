#!/bin/bash
set -e

# ========================================
# Build and push the WSO2 ICP Docker image (ARM64)
#
# Image:   ramilu90/wso2icp-arm:2.0.0
# Source:  k8_deployments/integration-control-plane-2.0.0/
# Target:  linux/arm64 (Apple Silicon / ARM nodes)
#
# The build context is the full ICP source tree — the Dockerfile is kept here
# in this directory and passed via -f. Keep it in sync with the source repo's
# Dockerfile at k8_deployments/integration-control-plane-2.0.0/Dockerfile.
# ========================================

export PATH="$HOME/.rd/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ICP_SOURCE_DIR="$ROOT_DIR/k8_deployments/integration-control-plane-2.0.0"

IMAGE_NAME="ramilu90/wso2icp-arm"
IMAGE_TAG="2.0.0"

# ── Preflight ─────────────────────────────────────────────────────────────────
if [ ! -d "$ICP_SOURCE_DIR" ]; then
  echo "ERROR: ICP source not found at $ICP_SOURCE_DIR"
  exit 1
fi

for required in gradlew icp_server frontend www conf distribution build.gradle; do
  if [ ! -e "$ICP_SOURCE_DIR/$required" ]; then
    echo "ERROR: Required source item missing: $ICP_SOURCE_DIR/$required"
    exit 1
  fi
done

echo "================================================"
echo "  WSO2 ICP ARM Image Builder"
echo "  Image:   $IMAGE_NAME:$IMAGE_TAG"
echo "  Context: $ICP_SOURCE_DIR"
echo "  Platform: linux/arm64"
echo "================================================"
echo ""

# ── Build + Push ──────────────────────────────────────────────────────────────
# Native arm64 build — no cross-compilation needed on Apple Silicon.
# -f   : use the Dockerfile from this image_builder directory
# --push : push directly to Docker Hub after build
docker build \
  --no-cache \
  -f "$ICP_SOURCE_DIR/Dockerfile" \
  -t "$IMAGE_NAME:$IMAGE_TAG" \
  "$ICP_SOURCE_DIR"

docker push "$IMAGE_NAME:$IMAGE_TAG"

echo ""
echo "================================================"
echo "  Done! Image pushed: $IMAGE_NAME:$IMAGE_TAG"
echo ""
echo "  Update k8s deployment if needed:"
echo "    kubectl set image deployment/icp-deployment icp-container=$IMAGE_NAME:$IMAGE_TAG -n icp"
echo "    kubectl rollout restart deployment/icp-deployment -n icp"
echo "================================================"

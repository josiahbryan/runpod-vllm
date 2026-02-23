#!/bin/bash
# Build and push the vLLM Docker image for RunPod.
#
# Usage:
#   ./build-and-push.sh                    # build + push as josiahbryan/vllm-fixed:latest
#   ./build-and-push.sh --tag v1.0         # also tag as josiahbryan/vllm-fixed:v1.0
#   ./build-and-push.sh --repo myuser/img  # custom repo name
#   ./build-and-push.sh --build-only       # build without pushing

set -euo pipefail

REPO="josiahbryan/vllm-fixed"
TAG=""
BUILD_ONLY=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --repo) REPO="$2"; shift 2 ;;
        --tag) TAG="$2"; shift 2 ;;
        --build-only) BUILD_ONLY=true; shift ;;
        *) echo "Unknown arg: $1"; exit 1 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== Building ${REPO}:latest ==="
echo "Platform: linux/amd64 (required for RunPod/Kubernetes)"
echo ""

docker build \
    --platform linux/amd64 \
    -t "${REPO}:latest" \
    ${TAG:+-t "${REPO}:${TAG}"} \
    "$SCRIPT_DIR"

echo ""
echo "=== Build complete ==="
echo "  Image: ${REPO}:latest"
if [[ -n "$TAG" ]]; then
    echo "  Tag:   ${REPO}:${TAG}"
fi

if $BUILD_ONLY; then
    echo ""
    echo "Skipping push (--build-only)."
    exit 0
fi

echo ""
echo "=== Pushing to Docker Hub ==="
docker push "${REPO}:latest"
if [[ -n "$TAG" ]]; then
    docker push "${REPO}:${TAG}"
fi

echo ""
echo "=== Done ==="
echo "Image pushed: ${REPO}:latest"
if [[ -n "$TAG" ]]; then
    echo "Image pushed: ${REPO}:${TAG}"
fi

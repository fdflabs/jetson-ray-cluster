#!/usr/bin/env bash
# Builds the Jetson Ray worker image on the Jetson and loads it into k3s's containerd
# (k3s does not see Docker's images). Run on the Jetson after join.sh --jetson.
# Usage: sudo ./build-jetson-image.sh
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
RAY_VERSION=${RAY_VERSION:-2.60.1}
BASE_IMAGE=${BASE_IMAGE:-dustynv/pytorch:2.7-r36.4.0}
TAG=jetson-ray:$RAY_VERSION
cd "$(dirname "$0")/../image/jetson"

command -v docker >/dev/null || { echo "docker is required to build the image" >&2; exit 1; }
command -v k3s >/dev/null || { echo "k3s not installed: run join.sh --jetson first" >&2; exit 1; }

docker build --build-arg BASE_IMAGE="$BASE_IMAGE" --build-arg RAY_VERSION="$RAY_VERSION" -t "$TAG" .
docker save "$TAG" | k3s ctr -n k8s.io images import -
k3s ctr -n k8s.io images ls -q | grep -q "docker.io/library/$TAG" \
  || { echo "image import into k3s failed" >&2; exit 1; }
echo "$TAG is available to k3s on this node"

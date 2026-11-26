#!/usr/bin/env bash
# End-to-end proof that the cluster works. Run on the server node (where kubectl lives),
# from the repo root: ./check.sh
# Checks: every k3s node Ready, every Ray pod Running, CPU work lands on every worker group,
# the Jetson GPU runs PyTorch CUDA, and the Pi -> Jetson pipeline completes.
set -euo pipefail
cd "$(dirname "$0")"
export KUBECONFIG=${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
NS=ray
fail() { echo "FAIL: $*" >&2; exit 1; }

echo "== k3s nodes"
kubectl get nodes -o wide | cut -c1-110
kubectl get nodes --no-headers | awk '$2 != "Ready" {bad=1} END {exit bad}' || fail "a node is not Ready"
kubectl get nodes -l accelerator=jetson --no-headers | grep -q . || fail "no node labelled accelerator=jetson"

echo "== Ray pods"
kubectl -n "$NS" get pods -o wide | cut -c1-110
kubectl -n "$NS" get pods --no-headers | awk '$3 != "Running" {bad=1} END {exit bad}' || fail "a Ray pod is not Running"
head=$(kubectl -n "$NS" get pods -l ray.io/node-type=head -o name | head -1)
[ -n "$head" ] || fail "no Ray head pod"

for f in examples/*.py; do kubectl -n "$NS" cp "$f" "${head#pod/}:/tmp/$(basename "$f")"; done
for ex in versions spread gpu_check pipeline; do
  echo "== $ex"
  kubectl -n "$NS" exec "$head" -- python "/tmp/$ex.py" || fail "$ex"
done
echo "== ALL CHECKS PASSED"

#!/usr/bin/env bash
# Joins this machine to the cluster as a k3s agent.
# Usage: sudo K3S_TOKEN=<token> ./join.sh <server IP> <this node's fixed IP> [--jetson]
#   --jetson  for an NVIDIA Jetson: names the node, labels it accelerator=jetson and taints it so
#             only pods that ask for the Jetson land there (protects whatever else it runs).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
SERVER_IP=${1:?usage: sudo K3S_TOKEN=... $0 <server-ip> <node-ip> [--jetson]}
NODE_IP=${2:?usage: sudo K3S_TOKEN=... $0 <server-ip> <node-ip> [--jetson]}
ROLE=${3:-}
: "${K3S_TOKEN:?set K3S_TOKEN (from the server: sudo cat /var/lib/rancher/k3s/server/node-token)}"
K3S_VERSION=${K3S_VERSION:-v1.37.2+k3s1}

grep -qw memory /sys/fs/cgroup/cgroup.controllers \
  || { echo "memory cgroup is off: on a Pi run prep-pi.sh and reboot first" >&2; exit 1; }
ip -4 -o addr | grep -qw "$NODE_IP" \
  || { echo "$NODE_IP is not an address of this machine" >&2; exit 1; }
curl -sk -o /dev/null --max-time 5 "https://$SERVER_IP:6443/" \
  || { echo "cannot reach the k3s server at $SERVER_IP:6443" >&2; exit 1; }

mkdir -p /etc/rancher/k3s
[ -f /etc/rancher/k3s/config.yaml ] && cp /etc/rancher/k3s/config.yaml "/etc/rancher/k3s/config.yaml.bak-$(date +%Y%m%d%H%M%S)"
# Pods resolve outside names through CoreDNS, which forwards to the resolv.conf kubelet hands
# it when its pod starts. A board that boots onto a fallback network (hotspot, second Wi-Fi)
# freezes that network's DNS server into CoreDNS, and pods can no longer resolve anything
# once the board moves back. A fixed upstream list avoids that; set UPSTREAM_DNS to override.
UPSTREAM_DNS=${UPSTREAM_DNS:-"1.1.1.1 8.8.8.8"}
: > /etc/rancher/k3s/resolv.conf
for ns in $UPSTREAM_DNS; do echo "nameserver $ns" >> /etc/rancher/k3s/resolv.conf; done
printf 'node-ip: %s\nresolv-conf: /etc/rancher/k3s/resolv.conf\n' "$NODE_IP" > /etc/rancher/k3s/config.yaml

case "$ROLE" in
  "") ;;
  --jetson)
    [ -f /etc/nv_tegra_release ] || { echo "--jetson given but this is not a Jetson" >&2; exit 1; }
    # k3s only registers the "nvidia" containerd runtime if this binary exists at install time.
    command -v nvidia-container-runtime >/dev/null \
      || { echo "nvidia-container-runtime missing: sudo apt install nvidia-container-toolkit" >&2; exit 1; }
    cat >> /etc/rancher/k3s/config.yaml <<CFG
node-name: ${NODE_NAME:-jetson}
node-label:
  - accelerator=jetson
node-taint:
  - accelerator=jetson:NoSchedule
CFG
    ;;
  *) echo "unknown option: $ROLE" >&2; exit 1 ;;
esac

k3s_install() {
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" \
    K3S_URL="https://$SERVER_IP:6443" K3S_TOKEN="$K3S_TOKEN" sh -s - agent
}
# The installer downloads ~75 MB from GitHub; home links drop that often enough to retry.
for attempt in 1 2 3; do
  k3s_install && break
  [ "$attempt" -eq 3 ] && { echo "k3s install failed 3 times" >&2; exit 1; }
  echo "k3s install failed (attempt $attempt), retrying in 15s" >&2; sleep 15
done

if [ "$ROLE" = --jetson ]; then
  grep -q "runtimes.'nvidia'" /var/lib/rancher/k3s/agent/etc/containerd/config.toml 2>/dev/null \
    || sleep 10
  grep -q "runtimes.'nvidia'" /var/lib/rancher/k3s/agent/etc/containerd/config.toml \
    || { echo "k3s did not register the nvidia runtime" >&2; exit 1; }
  echo "nvidia runtime registered with k3s containerd"
fi
echo "joined; check from the server with: kubectl get nodes"

#!/usr/bin/env bash
# Installs the cluster "brain" on one Pi: k3s server + Helm + the KubeRay operator.
# Usage: sudo ./install-server.sh <this node's fixed IP>
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0 <node-ip>" >&2; exit 1; }
NODE_IP=${1:?usage: sudo $0 <this-node-ip>}
K3S_VERSION=${K3S_VERSION:-v1.37.2+k3s1}
HELM_VERSION=${HELM_VERSION:-v3.22.1}
KUBERAY_VERSION=${KUBERAY_VERSION:-1.7.3}

grep -qw memory /sys/fs/cgroup/cgroup.controllers \
  || { echo "memory cgroup is off: run prep-pi.sh and reboot first" >&2; exit 1; }
ip -4 -o addr | grep -qw "$NODE_IP" \
  || { echo "$NODE_IP is not an address of this machine" >&2; exit 1; }

mkdir -p /etc/rancher/k3s
[ -f /etc/rancher/k3s/config.yaml ] && cp /etc/rancher/k3s/config.yaml "/etc/rancher/k3s/config.yaml.bak-$(date +%Y%m%d%H%M%S)"
# Pods resolve outside names through CoreDNS, which forwards to the resolv.conf kubelet hands
# it when its pod starts. A board that boots onto a fallback network (hotspot, second Wi-Fi)
# freezes that network's DNS server into CoreDNS, and pods can no longer resolve anything
# once the board moves back. A fixed upstream list avoids that; set UPSTREAM_DNS to override.
UPSTREAM_DNS=${UPSTREAM_DNS:-"1.1.1.1 8.8.8.8"}
: > /etc/rancher/k3s/resolv.conf
for ns in $UPSTREAM_DNS; do echo "nameserver $ns" >> /etc/rancher/k3s/resolv.conf; done
# node-ip pins the address k3s advertises; without it a DHCP change breaks every agent.
# disable-network-policy: the stock Jetson (L4T) kernel lacks the iptables physdev match
# (CONFIG_NETFILTER_XT_MATCH_PHYSDEV unset), so k3s's network-policy controller fails every
# sync on a Jetson node. Trade-off: Kubernetes NetworkPolicy objects are not enforced.
cat > /etc/rancher/k3s/config.yaml <<CFG
node-ip: $NODE_IP
write-kubeconfig-mode: "0644"
disable-network-policy: true
resolv-conf: /etc/rancher/k3s/resolv.conf
CFG

k3s_install() { curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -s - server; }
# The installer downloads ~75 MB from GitHub; home links drop that often enough to retry.
for attempt in 1 2 3; do
  k3s_install && break
  [ "$attempt" -eq 3 ] && { echo "k3s install failed 3 times" >&2; exit 1; }
  echo "k3s install failed (attempt $attempt), retrying in 15s" >&2; sleep 15
done
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
for _ in $(seq 1 60); do kubectl get nodes 2>/dev/null | grep -q ' Ready' && break; sleep 3; done
kubectl get nodes | grep -q ' Ready' || { echo "k3s server did not become Ready" >&2; exit 1; }

if ! command -v helm >/dev/null; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
    | DESIRED_VERSION="$HELM_VERSION" bash
fi
helm repo add kuberay https://ray-project.github.io/kuberay-helm/ >/dev/null 2>&1 || true
helm repo update kuberay >/dev/null
helm upgrade --install kuberay-operator kuberay/kuberay-operator --version "$KUBERAY_VERSION" \
  --namespace kuberay --create-namespace --wait --timeout 10m

echo
echo "server ready at https://$NODE_IP:6443"
echo "join token (keep it secret): sudo cat /var/lib/rancher/k3s/server/node-token"

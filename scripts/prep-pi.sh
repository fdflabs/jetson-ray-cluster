#!/usr/bin/env bash
# Prepares a Raspberry Pi (Raspberry Pi OS bookworm/trixie, 64-bit) to run k3s.
# Idempotent: safe to run again.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }

CMDLINE=/boot/firmware/cmdline.txt
[ -f "$CMDLINE" ] || { echo "$CMDLINE not found; is this Raspberry Pi OS?" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "64-bit OS required (uname -m is $(uname -m))" >&2; exit 1; }

reboot_needed=0

# The Raspberry Pi kernel boots with the memory cgroup disabled; k3s refuses to start without it.
if grep -qw cgroup_enable=memory "$CMDLINE"; then
  echo "memory cgroup: already enabled in $CMDLINE"
else
  cp "$CMDLINE" "$CMDLINE.bak-$(date +%Y%m%d%H%M%S)"
  sed -i '1 s/$/ cgroup_memory=1 cgroup_enable=memory/' "$CMDLINE"
  echo "memory cgroup: enabled in $CMDLINE (backup saved next to it)"
  reboot_needed=1
fi

# Wi-Fi power save delays packets to an idle Pi long enough that the Ray head declares its
# worker dead ("GCS failed to check the health of this node for 5 times") and it restarts.
if command -v nmcli >/dev/null; then
  while IFS= read -r line; do
    type=${line##*:}
    name=${line%:*}
    name=${name//\\:/:}
    [ "$type" = 802-11-wireless ] || continue
    nmcli con modify "$name" 802-11-wireless.powersave 2
    echo "wifi power save: off for profile '$name' (applies on next connect)"
  done < <(nmcli -t -f NAME,TYPE con show)
fi
if command -v iw >/dev/null && iw dev wlan0 info >/dev/null 2>&1; then
  iw dev wlan0 set power_save off && echo "wifi power save: off now on wlan0"
fi

if [ "$reboot_needed" -eq 1 ]; then
  echo "REBOOT REQUIRED before installing k3s: sudo reboot"
else
  echo "ready for k3s"
fi

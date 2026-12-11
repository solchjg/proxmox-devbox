#!/usr/bin/env bash
# diagnose-network.sh - read-only check of the Proxmox host for the common
# causes of unreliable networking and DNS listed in docs/build.md
# (Troubleshooting). Changes nothing. Run as root on the Proxmox host.
set -uo pipefail

section() { printf '\n== %s\n' "$1"; }
warn() { printf 'WARN: %s\n' "$1"; }

section "Bridges and addresses"
ip -br addr show | grep -E '^(vmbr|nic|en|wl)' || true

section "Routes"
ip route

section "/etc/resolv.conf"
cat /etc/resolv.conf

section "/etc/network/interfaces"
cat /etc/network/interfaces

section "Host addresses on bridges"
for br in $(ip -br link show type bridge | awk '{print $1}'); do
  addr=$(ip -4 -br addr show dev "$br" | awk '{print $3}')
  echo "$br: ${addr:-none}"
done
if ip -4 -br addr show dev vmbr0 2>/dev/null | grep -q '[0-9]'; then
  warn "vmbr0 (WAN) has a host address: expected in development mode; in travel mode the host bypasses pfSense and is exposed on the outside network"
fi

section "Guests: name, NICs, onboot, status"
if command -v qm >/dev/null; then
  for id in $(qm list | awk 'NR>1 {print $1}'); do
    status=$(qm status "$id" | awk '{print $2}')
    echo "-- VM $id ($status)"
    qm config "$id" | grep -E '^(name|net[0-9]+|onboot|startup|usb[0-9]+):' || true
  done
  section "Duplicate MAC addresses across VMs"
  for id in $(qm list | awk 'NR>1 {print $1}'); do
    qm config "$id" | grep -oiE '([0-9a-f]{2}:){5}[0-9a-f]{2}' | sed "s/$/ VM$id/"
  done | sort -f | awk '{m=tolower($1); c[m]++; v[m]=v[m]" "$2} END {for (m in c) if (c[m]>1) print "WARN: MAC " m " used by" v[m]}'
  section "pfSense VMs set to start at boot"
  for id in $(qm list | awk 'NR>1 {print $1}'); do
    cfg=$(qm config "$id")
    if grep -qi '^name:.*pfsense' <<<"$cfg" && grep -q '^onboot: 1' <<<"$cfg"; then
      echo "VM $id"
    fi
  done
else
  echo "qm not found: not a Proxmox host?"
fi

section "Neighbours on vmbr1 (two MACs for one IP means a conflict)"
ip neigh show dev vmbr1 2>/dev/null || true

section "DNS test from the host"
for name in deb.debian.org github.com; do
  if getent hosts "$name" >/dev/null; then echo "$name: ok"; else warn "$name does not resolve"; fi
done

#!/usr/bin/env bash
# host-network.sh - set up the Proxmox host's network for the devbox layout:
#   vmbr0 = WAN on the USB adapter, no host address (pfSense WAN only)
#   vmbr1 = LAN on the onboard port, host 10.100.0.2, gateway and DNS = pfSense
#   vmbr2 = optional isolated test LAN, no port, no host address
#
# Without --apply it prints what it would write and checks the current state;
# nothing changes. With --apply, run as root from the Proxmox console or from a
# machine on the LAN port: the host stops taking an address on the WAN side.
set -euo pipefail

WAN_PORT="enx70886b8181f2"   # USB adapter (by MAC-based name, stable on any USB port)
LAN_PORT="nic0"              # onboard Intel I219-V
HOST_IP="10.100.0.2/24"
GATEWAY="10.100.0.1"         # pfSense LAN
PFSENSE_VMID=""
WITH_VMBR2=0
APPLY=0
FORCE=0
PIN_NAME=""
TARGET="/etc/network/interfaces"
RESOLV="/etc/resolv.conf"

usage() {
  cat <<EOF
Usage: $0 [options]
  --wan PORT          WAN bridge port (default $WAN_PORT)
  --lan PORT          LAN bridge port (default $LAN_PORT)
  --host-ip CIDR      host address on vmbr1 (default $HOST_IP)
  --gateway IP        pfSense LAN address: host gateway and DNS (default $GATEWAY)
  --vmbr2             add vmbr2, an isolated bridge with no host address
  --pfsense VMID      give that VM a virtio NIC on vmbr1 if it has none
  --pin NAME          pin the WAN port to NAME (e.g. nic1) with
                      pve-network-interface-pinning; takes effect after a reboot
  --apply             make the changes (otherwise only print and check)
  --force             apply even if the gateway does not answer on vmbr1
  --target FILE       interfaces file (default $TARGET)
  -h, --help          this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --wan) WAN_PORT="$2"; shift 2 ;;
    --lan) LAN_PORT="$2"; shift 2 ;;
    --host-ip) HOST_IP="$2"; shift 2 ;;
    --gateway) GATEWAY="$2"; shift 2 ;;
    --vmbr2) WITH_VMBR2=1; shift ;;
    --pfsense) PFSENSE_VMID="$2"; shift 2 ;;
    --pin) PIN_NAME="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --force) FORCE=1; shift ;;
    --target) TARGET="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

die() { echo "ERROR: $*" >&2; exit 2; }
note() { echo ">> $*"; }
warn() { echo "WARN: $*"; }

[ "$WAN_PORT" != "$LAN_PORT" ] || die "WAN and LAN must be different ports"
[[ "$HOST_IP" == */* ]] || die "--host-ip needs a prefix, e.g. 10.100.0.2/24"
[ "${HOST_IP%/*}" != "$GATEWAY" ] || die "the host must not take the gateway's address ($GATEWAY)"
[ -z "$PFSENSE_VMID" ] || [[ "$PFSENSE_VMID" =~ ^[0-9]+$ ]] || die "--pfsense needs a VM ID"
[ -z "$PIN_NAME" ] || [[ "$PIN_NAME" =~ ^[a-z][a-z0-9]{0,14}$ ]] || die "--pin needs a short interface name, e.g. nic1"

render() {
  cat <<EOF
# network interface settings; written by proxmox-devbox scripts/host-network.sh
# vmbr0 deliberately has no host address: only pfSense's WAN lives there.

auto lo
iface lo inet loopback

iface $LAN_PORT inet manual
#Onboard NIC

iface $WAN_PORT inet manual
#USB NIC

auto vmbr0
iface vmbr0 inet manual
        bridge-ports $WAN_PORT
        bridge-stp off
        bridge-fd 0
#VM WAN

auto vmbr1
iface vmbr1 inet static
        address $HOST_IP
        gateway $GATEWAY
        bridge-ports $LAN_PORT
        bridge-stp off
        bridge-fd 0
#VM LAN
EOF
  if [ "$WITH_VMBR2" = 1 ]; then
    cat <<EOF

auto vmbr2
iface vmbr2 inet manual
        bridge-ports none
        bridge-stp off
        bridge-fd 0
#Isolated test LAN
EOF
  fi
  cat <<EOF

source /etc/network/interfaces.d/*
EOF
}

render_resolv() {
  echo "nameserver $GATEWAY"
}

# Bridges the generated file defines.
bridges() { echo vmbr0 vmbr1; [ "$WITH_VMBR2" = 1 ] && echo vmbr2; return 0; }

# VM NICs on bridges this layout does not have: those VMs would start without a network.
check_vm_bridges() {
  command -v qm >/dev/null || return 0
  local have id line br
  have=" $(bridges | tr '\n' ' ')"
  for id in $(qm list | awk 'NR>1 {print $1}'); do
    while read -r line; do
      br=$(sed -n 's/.*bridge=\([^,]*\).*/\1/p' <<<"$line")
      [ -n "$br" ] || continue
      if [[ "$have" != *" $br "* ]]; then
        warn "VM $id ${line%%:*} is on $br, which this layout does not have. Fix: qm set $id --${line%%:*} $(sed "s/^[^ ]* //; s/bridge=$br/bridge=vmbr1/" <<<"$line")"
      fi
    done < <(qm config "$id" | grep -E '^net[0-9]+:')
  done
}

# Give pfSense a LAN NIC on vmbr1 if it has none.
ensure_pfsense_lan() {
  [ -n "$PFSENSE_VMID" ] || return 0
  command -v qm >/dev/null || { warn "qm not found; skipping the pfSense NIC"; return 0; }
  local cfg n
  cfg=$(qm config "$PFSENSE_VMID") || die "VM $PFSENSE_VMID not found"
  if grep -qE '^net[0-9]+:.*bridge=vmbr1(,|$)' <<<"$cfg"; then
    note "VM $PFSENSE_VMID already has a NIC on vmbr1"
    return 0
  fi
  n=0
  while grep -q "^net$n:" <<<"$cfg"; do n=$((n + 1)); done
  if [ "$APPLY" = 1 ]; then
    qm set "$PFSENSE_VMID" "--net$n" "virtio,bridge=vmbr1"
    note "Added net$n (virtio, vmbr1) to VM $PFSENSE_VMID. In pfSense, assign the new vtnet as LAN $GATEWAY/${HOST_IP#*/} with its DHCP server on."
  else
    note "Would add net$n (virtio, vmbr1) to VM $PFSENSE_VMID"
  fi
}

gateway_answers() {
  ping -c 2 -W 1 -I vmbr1 "$GATEWAY" >/dev/null 2>&1
}

pin_wan() {
  [ -n "$PIN_NAME" ] || return 0
  command -v pve-network-interface-pinning >/dev/null || { warn "pve-network-interface-pinning not found; not pinning"; return 0; }
  if [ "$APPLY" = 1 ]; then
    pve-network-interface-pinning generate --interface "$WAN_PORT" --target-name "$PIN_NAME"
    note "Pinned $WAN_PORT as $PIN_NAME. Reboot, then rerun this script with --wan $PIN_NAME."
  else
    note "Would pin $WAN_PORT as $PIN_NAME (pve-network-interface-pinning, effective after a reboot)"
  fi
}

if [ "$APPLY" = 0 ]; then
  render
  echo
  echo "# $RESOLV"
  render_resolv
  echo
  check_vm_bridges
  ensure_pfsense_lan
  pin_wan
  exit 0
fi

[ "$(id -u)" = 0 ] || die "--apply needs root"
for port in "$WAN_PORT" "$LAN_PORT"; do
  ip link show "$port" >/dev/null 2>&1 || die "port $port not found (ip link)"
done

ensure_pfsense_lan
if ! gateway_answers; then
  if [ "$FORCE" = 1 ]; then
    warn "$GATEWAY does not answer on vmbr1; applying anyway (--force)"
  else
    die "$GATEWAY (pfSense LAN) does not answer on vmbr1. Give pfSense a LAN NIC (--pfsense VMID), assign it in pfSense, then rerun. The host's WAN address is left as it is."
  fi
fi

stamp=$(date +%Y%m%d-%H%M%S)
cp -a "$TARGET" "$TARGET.$stamp.bak"
render > "$TARGET"
note "Wrote $TARGET (old file: $TARGET.$stamp.bak)"
if command -v ifreload >/dev/null; then ifreload -a; note "Applied with ifreload -a"; fi
cp -a "$RESOLV" "$RESOLV.$stamp.bak" 2>/dev/null || true
render_resolv > "$RESOLV"
note "Wrote $RESOLV: nameserver $GATEWAY"
check_vm_bridges
pin_wan

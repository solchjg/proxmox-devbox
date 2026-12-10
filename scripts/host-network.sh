#!/usr/bin/env bash
# host-network.sh - write the Proxmox host's /etc/network/interfaces for the
# devbox layout: vmbr0 = WAN (no host IP, pfSense only), vmbr1 = LAN (host
# management IP, pfSense LAN, Kubuntu), optional vmbr2 = isolated test LAN.
#
# Prints the file by default. With --apply it backs up the current file,
# writes the new one and runs `ifreload -a`. Run as root on the Proxmox host,
# from the console or the LAN side: applying it drops any session that uses
# the host's old WAN address.
set -euo pipefail

WAN_PORT="nic1"            # USB or Thunderbolt adapter
LAN_PORT="nic0"            # onboard Intel I219-V
HOST_IP="10.100.0.2/24"
GATEWAY="10.100.0.1"       # pfSense LAN
WITH_VMBR2=0
APPLY=0
TARGET="/etc/network/interfaces"

usage() {
  cat <<EOF
Usage: $0 [options]
  --wan PORT        WAN bridge port (default $WAN_PORT)
  --lan PORT        LAN bridge port (default $LAN_PORT)
  --host-ip CIDR    host address on vmbr1 (default $HOST_IP)
  --gateway IP      host gateway, the pfSense LAN address (default $GATEWAY)
  --vmbr2           add vmbr2, an isolated bridge with no host IP and no port
  --apply           back up $TARGET, write it and run ifreload -a
  --target FILE     file to write with --apply (default $TARGET)
  -h, --help        this help
Without --apply the file is printed and nothing changes.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --wan) WAN_PORT="$2"; shift 2 ;;
    --lan) LAN_PORT="$2"; shift 2 ;;
    --host-ip) HOST_IP="$2"; shift 2 ;;
    --gateway) GATEWAY="$2"; shift 2 ;;
    --vmbr2) WITH_VMBR2=1; shift ;;
    --apply) APPLY=1; shift ;;
    --target) TARGET="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ "$WAN_PORT" != "$LAN_PORT" ] || { echo "WAN and LAN must be different ports" >&2; exit 2; }
[[ "$HOST_IP" == */* ]] || { echo "--host-ip needs a prefix, e.g. 10.100.0.2/24" >&2; exit 2; }
[ "${HOST_IP%/*}" != "$GATEWAY" ] || { echo "The host must not take the gateway's address ($GATEWAY)" >&2; exit 2; }

render() {
  cat <<EOF
# Written by proxmox-devbox scripts/host-network.sh
auto lo
iface lo inet loopback

iface $LAN_PORT inet manual

iface $WAN_PORT inet manual

# WAN: pfSense only, no host address
auto vmbr0
iface vmbr0 inet manual
    bridge-ports $WAN_PORT
    bridge-stp off
    bridge-fd 0

# LAN: host management, pfSense LAN, Kubuntu
auto vmbr1
iface vmbr1 inet static
    address $HOST_IP
    gateway $GATEWAY
    bridge-ports $LAN_PORT
    bridge-stp off
    bridge-fd 0
EOF
  if [ "$WITH_VMBR2" = 1 ]; then
    cat <<EOF

# Isolated test LAN: pfSense OPT only, no host address
auto vmbr2
iface vmbr2 inet manual
    bridge-ports none
    bridge-stp off
    bridge-fd 0
EOF
  fi
}

if [ "$APPLY" = 0 ]; then
  render
  exit 0
fi

[ "$(id -u)" = 0 ] || { echo "--apply needs root" >&2; exit 1; }
backup="$TARGET.$(date +%Y%m%d-%H%M%S).bak"
cp -a "$TARGET" "$backup"
render > "$TARGET"
echo "Backed up the old file to $backup"
if command -v ifreload >/dev/null; then
  ifreload -a
  echo "Applied. Set /etc/resolv.conf to 'nameserver $GATEWAY' if it still names another server."
else
  echo "ifreload not found; reboot or run it to apply."
fi

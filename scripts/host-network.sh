#!/usr/bin/env bash
# host-network.sh - write the Proxmox host's network for the devbox layout:
#   vmbr0 = WAN on the USB adapter, no host address (pfSense WAN only)
#   vmbr1 = LAN on the onboard port, host 10.100.0.2, gateway and DNS = pfSense
#   vmbr2 = optional isolated test LAN, no port, no host address
#
# Development mode (--wan-ip or --wan-dhcp) keeps a host address on vmbr0 so the
# Proxmox UI and SSH stay reachable from the network the WAN port is plugged
# into; vmbr1 then has no gateway and the host routes and resolves on the WAN
# side. Use it while building, and only on a trusted network: the host is
# exposed to whatever vmbr0 is plugged into. Travel mode (no --wan-* options)
# needs pfSense running and answering on vmbr1.
#
# Without --apply it prints what it would write and checks the current state;
# nothing changes. With --apply, run as root from the Proxmox console: the
# host's address may move to another port.
set -euo pipefail

WAN_PORT=""                  # USB adapter, e.g. enx001122334455 (see ip -br link)
LAN_PORT=""                  # onboard port; found in $NET_SYS unless --lan is given
HOST_IP="10.100.0.2/24"
GATEWAY="10.100.0.1"         # pfSense LAN
WITH_VMBR2=0
VMBR2_PORT=""                # --vmbr2-port: vmbr2 on a physical port (a DMZ)
VMBR2_IP=""                  # --vmbr2-ip: host address on vmbr2 (default none)
APPLY=0
FORCE=0
REBOOT=0
PIN_NAME=""
WAN_DHCP=0                   # with --wan-ip: development mode; neither: travel mode
WAN_IP=""
WAN_GW=""
WAN_DNS=""
TARGET="/etc/network/interfaces"
RESOLV="/etc/resolv.conf"
NET_SYS="${NET_SYS:-/sys/class/net}"   # tests point this at a fake tree

usage() {
  cat <<EOF
Usage: $0 --wan PORT [options]
  --wan PORT          WAN bridge port: the USB adapter (required; see ip -br link)
  --lan PORT          LAN bridge port (default: the one wired port that is not
                      USB; its name varies: nic0, eno1, enp0s31f6...)
  --host-ip CIDR      host address on vmbr1 (default $HOST_IP)
  --gateway IP        pfSense LAN address: host gateway and DNS (default $GATEWAY)
  --wan-ip CIDR       development: host address on vmbr0 (e.g. 192.168.1.50/24);
                      kept by Proxmox GUI edits. Needs --wan-gateway and --dns
  --wan-gateway IP    development: host gateway on the WAN side
  --dns IP            development: host DNS server (e.g. the home router)
  --wan-dhcp          development: host takes a DHCP address on vmbr0
                      (a Proxmox GUI network edit turns this off again)
  --vmbr2             add vmbr2, an isolated bridge with no host address
  --vmbr2-port PORT   put vmbr2 on a physical port instead (a DMZ, e.g. a spare
                      USB adapter such as nic0); implies --vmbr2
  --vmbr2-ip CIDR     give the host an address on vmbr2 (e.g. 10.100.10.2/24);
                      leave it out to keep the host unreachable from vmbr2
  --pin NAME          pin the WAN port to NAME (e.g. nic1) with
                      pve-network-interface-pinning; takes effect after a reboot
  --apply             make the changes (otherwise only print and check)
  --force             apply travel mode even if pfSense does not answer on vmbr1
  --reboot            with --apply: reboot the host when done
  --target FILE       interfaces file (default $TARGET)
  -h, --help          this help
EOF
}

die() { echo "ERROR: $*" >&2; exit 2; }
note() { echo ">> $*"; }
warn() { echo "WARN: $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --wan|--lan|--host-ip|--gateway|--wan-ip|--wan-gateway|--dns|--pin|--target|--vmbr2-port|--vmbr2-ip)
      [ $# -ge 2 ] || die "$1 needs a value (see --help)" ;;
  esac
  case "$1" in
    --wan) WAN_PORT="$2"; shift 2 ;;
    --lan) LAN_PORT="$2"; shift 2 ;;
    --host-ip) HOST_IP="$2"; shift 2 ;;
    --gateway) GATEWAY="$2"; shift 2 ;;
    --wan-ip) WAN_IP="$2"; shift 2 ;;
    --wan-gateway) WAN_GW="$2"; shift 2 ;;
    --dns) WAN_DNS="$2"; shift 2 ;;
    --wan-dhcp) WAN_DHCP=1; shift ;;
    --vmbr2) WITH_VMBR2=1; shift ;;
    --vmbr2-port) WITH_VMBR2=1; VMBR2_PORT="$2"; shift 2 ;;
    --vmbr2-ip) WITH_VMBR2=1; VMBR2_IP="$2"; shift 2 ;;
    --pin) PIN_NAME="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --force) FORCE=1; shift ;;
    --reboot) REBOOT=1; shift ;;
    --target) TARGET="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# An IPv4 address, or with $2 = cidr an address with a /1-/32 prefix.
is_ipv4() {
  local ip="$1" re='^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$' i p
  if [ "${2:-}" = cidr ]; then
    [[ "$ip" == */* ]] || return 1
    p="${ip#*/}"; ip="${ip%/*}"
    if ! [[ "$p" =~ ^[0-9]{1,2}$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 32 ]; then return 1; fi
  fi
  [[ "$ip" =~ $re ]] || return 1
  for i in 1 2 3 4; do [ "${BASH_REMATCH[$i]}" -le 255 ] || return 1; done
}

[ -n "$WAN_PORT" ] || die "--wan PORT is required in every mode, e.g. --wan enx001122334455 --wan-dhcp. PORT is the USB adapter's name from ip -br link$(ip -br link 2>/dev/null | awk '$1 ~ /^enx/ {printf "; found: %s", $1}')"
# Wired ports in $NET_SYS, one per line as "NAME usb" or "NAME onboard".
# Virtual devices (bridges, taps, lo) have no device link; Wi-Fi is left out.
wired_ports() {
  local d name path
  for d in "$NET_SYS"/*; do
    [ -e "$d/device" ] && [ ! -e "$d/wireless" ] && [ ! -e "$d/phy80211" ] || continue
    name="${d##*/}"
    path="$(readlink -f "$d/device")"
    case "$path" in */usb[0-9]*) echo "$name usb" ;; *) echo "$name onboard" ;; esac
  done
}
port_kind() { wired_ports | awk -v p="$1" '$1 == p {print $2}'; }
have_sysfs() { [ -n "$(wired_ports)" ]; }

if [ -z "$LAN_PORT" ]; then
  have_sysfs || die "--lan PORT is needed here: no wired ports found in $NET_SYS"
  onboard="$(wired_ports | awk -v w="$WAN_PORT" -v d="$VMBR2_PORT" '$2 == "onboard" && $1 != w && $1 != d {print $1}')"
  case "$(wc -w <<<"$onboard")" in
    1) LAN_PORT="$onboard"; note "LAN port: $LAN_PORT (the onboard port; set another with --lan)" ;;
    0) die "no onboard port found for the LAN; give one with --lan PORT. Ports: $(wired_ports | tr '\n' ' ')" ;;
    *) die "more than one onboard port ($(paste -sd" " <<<"$onboard")); choose the LAN one with --lan PORT" ;;
  esac
fi
[ "$WAN_PORT" != "$LAN_PORT" ] || die "WAN and LAN must be different ports"
if [ -n "$VMBR2_PORT" ]; then
  [ "$VMBR2_PORT" != "$WAN_PORT" ] && [ "$VMBR2_PORT" != "$LAN_PORT" ] \
    || die "--vmbr2-port must be a third port, not the WAN ($WAN_PORT) or LAN ($LAN_PORT) one"
fi
if [ -n "$VMBR2_IP" ]; then
  is_ipv4 "$VMBR2_IP" cidr || die "--vmbr2-ip needs an address with a prefix, e.g. 10.100.10.2/24"
  [ "${VMBR2_IP%/*}" != "${HOST_IP%/*}" ] || die "--vmbr2-ip must differ from the host's LAN address"
fi
if have_sysfs; then
  for port in "$WAN_PORT" "$LAN_PORT" ${VMBR2_PORT:+"$VMBR2_PORT"}; do
    [ -n "$(port_kind "$port")" ] || warn "port $port not found. Wired ports: $(wired_ports | tr '\n' ' ')"
  done
  [ "$(port_kind "$LAN_PORT")" != usb ] || warn "LAN port $LAN_PORT is a USB adapter; the LAN normally goes on the onboard port"
  [ "$(port_kind "$WAN_PORT")" != onboard ] || warn "WAN port $WAN_PORT is an onboard port; the WAN normally goes on the USB adapter"
fi
is_ipv4 "$HOST_IP" cidr || die "--host-ip needs an address with a prefix, e.g. 10.100.0.2/24"
is_ipv4 "$GATEWAY" || die "--gateway needs an IPv4 address"
[ "${HOST_IP%/*}" != "$GATEWAY" ] || die "the host must not take the gateway's address ($GATEWAY)"
[ -z "$WAN_IP" ] || [ "$WAN_DHCP" = 0 ] || die "use --wan-ip or --wan-dhcp, not both"
if [ -n "$WAN_IP" ]; then
  WAN_MODE="static"
  is_ipv4 "$WAN_IP" cidr || die "--wan-ip needs an address with a prefix, e.g. 192.168.1.50/24"
  [ -n "$WAN_GW" ] || die "--wan-ip needs --wan-gateway"
  [ -n "$WAN_DNS" ] || die "--wan-ip needs --dns"
  [ "${WAN_IP%/*}" != "$WAN_GW" ] || die "the host must not take the WAN gateway's address ($WAN_GW)"
elif [ "$WAN_DHCP" = 1 ]; then
  WAN_MODE="dhcp"
  [ -z "$WAN_GW" ] || die "--wan-gateway does not go with --wan-dhcp: DHCP sets the gateway"
else
  WAN_MODE="none"
  [ -z "$WAN_GW$WAN_DNS" ] || die "--wan-gateway and --dns need --wan-ip or --wan-dhcp (development mode)"
fi
[ -z "$WAN_GW" ] || is_ipv4 "$WAN_GW" || die "--wan-gateway needs an IPv4 address"
[ -z "$WAN_DNS" ] || is_ipv4 "$WAN_DNS" || die "--dns needs an IPv4 address"
[ -z "$PIN_NAME" ] || [[ "$PIN_NAME" =~ ^[a-z][a-z0-9]{0,14}$ ]] || die "--pin needs a short interface name, e.g. nic1"

render() {
  cat <<EOF
# network interface settings; written by proxmox-devbox scripts/host-network.sh
EOF
  case "$WAN_MODE" in
    none) echo "# vmbr0 deliberately has no host address: only pfSense's WAN lives there." ;;
    *)    echo "# Development mode: the host is reachable on vmbr0; trusted networks only." ;;
  esac
  cat <<EOF

auto lo
iface lo inet loopback

iface $LAN_PORT inet manual
#Onboard NIC

iface $WAN_PORT inet manual
#USB NIC
EOF
  [ -z "$VMBR2_PORT" ] || printf '\niface %s inet manual\n#DMZ NIC\n' "$VMBR2_PORT"
  cat <<EOF

auto vmbr0
EOF
  case "$WAN_MODE" in
    none)   echo "iface vmbr0 inet manual" ;;
    dhcp)   echo "iface vmbr0 inet dhcp" ;;
    static) printf 'iface vmbr0 inet static\n        address %s\n        gateway %s\n' "$WAN_IP" "$WAN_GW" ;;
  esac
  cat <<EOF
        bridge-ports $WAN_PORT
        bridge-stp off
        bridge-fd 0
#VM WAN

auto vmbr1
iface vmbr1 inet static
        address $HOST_IP
EOF
  # One default route only: the LAN side when travelling, the WAN side in development.
  [ "$WAN_MODE" != none ] || echo "        gateway $GATEWAY"
  cat <<EOF
        bridge-ports $LAN_PORT
        bridge-stp off
        bridge-fd 0
#VM LAN
EOF
  if [ "$WITH_VMBR2" = 1 ]; then
    echo
    echo "auto vmbr2"
    # No gateway here: the host's one default route stays on vmbr0 or vmbr1.
    if [ -n "$VMBR2_IP" ]; then
      printf 'iface vmbr2 inet static\n        address %s\n' "$VMBR2_IP"
    else
      echo "iface vmbr2 inet manual"
    fi
    cat <<EOF
        bridge-ports ${VMBR2_PORT:-none}
        bridge-stp off
        bridge-fd 0
EOF
    if [ -n "$VMBR2_PORT" ]; then echo "#DMZ"; else echo "#Isolated test LAN"; fi
  fi
  cat <<EOF

source /etc/network/interfaces.d/*
EOF
}

render_resolv() {
  case "$WAN_MODE" in
    none)   echo "nameserver $GATEWAY" ;;
    static) echo "nameserver $WAN_DNS" ;;
    dhcp)   [ -z "$WAN_DNS" ] || echo "nameserver $WAN_DNS" ;;   # none given: DHCP sets it (not written)
  esac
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

gateway_answers() {
  ping -c 2 -W 1 -I vmbr1 "$GATEWAY" >/dev/null 2>&1
}

# Wait up to $1 seconds for an IPv4 address on vmbr0.
wan_address() {
  local i addr
  for ((i = 0; i < $1; i++)); do
    addr=$(ip -4 -br addr show dev vmbr0 2>/dev/null | awk '{print $3}')
    [ -z "$addr" ] || { echo "$addr"; return 0; }
    sleep 1
  done
  return 1
}

# ifreload does not always start DHCP on a bridge that was static: restart
# vmbr0 if no lease arrives, and say to reboot if that does not help either.
ensure_dhcp() {
  local addr
  if addr=$(wan_address 20); then note "vmbr0 has $addr from DHCP"; return 0; fi
  note "No DHCP address on vmbr0 yet; restarting vmbr0"
  ifdown vmbr0 || true
  ifup vmbr0 || true
  if addr=$(wan_address 30); then note "vmbr0 has $addr from DHCP"; return 0; fi
  warn "vmbr0 still has no DHCP address. Reboot to finish: reboot (or rerun with --reboot)"
  return 1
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
  resolv="$(render_resolv)"
  echo "${resolv:-# unchanged: DHCP sets it}"
  echo
  check_vm_bridges
  pin_wan
  [ "$REBOOT" = 0 ] || note "Would reboot after applying (--reboot)"
  exit 0
fi

[ "$(id -u)" = 0 ] || die "--apply needs root"
for port in "$WAN_PORT" "$LAN_PORT" ${VMBR2_PORT:+"$VMBR2_PORT"}; do
  ip link show "$port" >/dev/null 2>&1 || die "port $port not found (ip link)"
done

if [ "$WAN_MODE" = none ] && ! gateway_answers; then
  if [ "$FORCE" = 1 ]; then
    warn "$GATEWAY does not answer on vmbr1; applying anyway (--force)"
  else
    die "$GATEWAY (pfSense LAN) does not answer on vmbr1, so travel mode would leave the host offline. Finish the pfSense step of docs/build.md first, or use development mode (--wan-ip or --wan-dhcp). Nothing was changed."
  fi
fi

stamp=$(date +%Y%m%d-%H%M%S)
cp -a "$TARGET" "$TARGET.$stamp.bak"
render > "$TARGET"
note "Wrote $TARGET (old file: $TARGET.$stamp.bak)"
reloaded=0
if command -v ifreload >/dev/null && ifreload -a; then
  reloaded=1
  note "Applied with ifreload -a"
fi
resolv="$(render_resolv)"
if [ -n "$resolv" ]; then
  cp -a "$RESOLV" "$RESOLV.$stamp.bak" 2>/dev/null || true
  echo "$resolv" > "$RESOLV"
  note "Wrote $RESOLV: $resolv"
fi
check_vm_bridges
pin_wan
if [ "$REBOOT" = 1 ]; then
  note "Rebooting (--reboot)"
  reboot
elif [ "$reloaded" = 0 ]; then
  warn "ifreload -a did not run or failed. Reboot to finish: reboot"
elif [ "$WAN_MODE" = dhcp ]; then
  ensure_dhcp || true
fi

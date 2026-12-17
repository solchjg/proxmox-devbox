#!/usr/bin/env bash
# pin-nics.sh - give the host's ports the same names on every devbox:
#   nic0 = LAN, the onboard port      (vmbr1)
#   nic1 = WAN, the USB adapter       (vmbr0)
#   nic2 = DMZ, an optional second USB adapter (vmbr2, with --dmz)
#
# It uses Proxmox VE 9's pve-network-interface-pinning, which also renames the
# ports in /etc/network/interfaces. New names take effect after a reboot.
#
# The tool refuses a name that a port still has, so a swap (pve-dev had nic0 on
# a USB adapter and eno1 onboard) takes more than one round: pin, reboot, rerun
# the command this script prints. It says when every port has its name.
#
# Without --apply it prints the round's commands and changes nothing. With
# --apply, run as root from the Proxmox console.
set -euo pipefail

LAN_PORT=""
WAN_PORT=""
DMZ_PORT=""
APPLY=0
NET_SYS="${NET_SYS:-/sys/class/net}"   # tests point this at a fake tree
PIN_TOOL="pve-network-interface-pinning"

usage() {
  cat <<EOF
Usage: $0 [--lan PORT] [--wan PORT] [--dmz PORT] [--apply]
  --lan PORT   port to name nic0 (default: the one wired port that is not USB)
  --wan PORT   port to name nic1 (default: the one USB adapter, or nic1 if
               it already has that name)
  --dmz PORT   port to name nic2 (default: none; e.g. a second USB adapter)
  --apply      pin the ports (otherwise only print what this round would do)
  -h, --help   this help
Ports are names from ip -br link. After --apply, reboot and rerun the command
this script prints, until it says every port has its name.
EOF
}

die() { echo "ERROR: $*" >&2; exit 2; }
note() { echo ">> $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --lan|--wan|--dmz) [ $# -ge 2 ] || die "$1 needs a value (see --help)" ;;
  esac
  case "$1" in
    --lan) LAN_PORT="$2"; shift 2 ;;
    --wan) WAN_PORT="$2"; shift 2 ;;
    --dmz) DMZ_PORT="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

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
# Any device with this name, wired or not: the pinning tool refuses those names.
name_taken() { [ -e "$NET_SYS/$1" ]; }
ports_list() { wired_ports | awk '{printf "%s%s (%s)", (NR > 1 ? ", " : ""), $1, $2}'; }

[ -n "$(wired_ports)" ] || die "no wired ports found in $NET_SYS"

# One port of KIND that is not already chosen, or empty if there is not exactly one.
only_port() {
  local kind="$1" found
  found="$(wired_ports | awk -v k="$kind" -v a="$LAN_PORT" -v b="$WAN_PORT" -v c="$DMZ_PORT" \
    '$2 == k && $1 != a && $1 != b && $1 != c {print $1}')"
  [ "$(wc -w <<<"$found")" = 1 ] && echo "$found"
  return 0
}

if [ -z "$WAN_PORT" ]; then
  if [ "$(port_kind nic1)" = usb ] && [ "$LAN_PORT" != nic1 ] && [ "$DMZ_PORT" != nic1 ]; then
    WAN_PORT=nic1
  else
    WAN_PORT="$(only_port usb)"
    [ -n "$WAN_PORT" ] || die "can't tell which port is the WAN: give it with --wan PORT. Ports: $(ports_list)"
  fi
  note "WAN port: $WAN_PORT (set another with --wan)"
fi
if [ -z "$LAN_PORT" ]; then
  LAN_PORT="$(only_port onboard)"
  [ -n "$LAN_PORT" ] || die "can't tell which port is the LAN: give it with --lan PORT. Ports: $(ports_list)"
  note "LAN port: $LAN_PORT (set another with --lan)"
fi

for p in "$LAN_PORT" "$WAN_PORT" ${DMZ_PORT:+"$DMZ_PORT"}; do
  [ -n "$(port_kind "$p")" ] || die "port $p not found. Ports: $(ports_list)"
done
[ "$LAN_PORT" != "$WAN_PORT" ] || die "LAN and WAN must be different ports"
[ -z "$DMZ_PORT" ] || { [ "$DMZ_PORT" != "$LAN_PORT" ] && [ "$DMZ_PORT" != "$WAN_PORT" ]; } \
  || die "--dmz must be a third port, not the LAN ($LAN_PORT) or WAN ($WAN_PORT) one"

# The plan: parallel lists of port and target name.
ports=("$LAN_PORT" "$WAN_PORT")
targets=(nic0 nic1)
roles=(LAN WAN)
if [ -n "$DMZ_PORT" ]; then ports+=("$DMZ_PORT"); targets+=(nic2); roles+=(DMZ); fi

# A port outside the plan that holds one of the names has to be named by hand.
for t in "${targets[@]}"; do
  name_taken "$t" || continue
  case " ${ports[*]} " in *" $t "*) continue ;; esac
  die "$t is taken by a port this script was not asked to name. Give it a role (--lan, --wan or --dmz $t) or pin it to another name first: $PIN_TOOL generate --interface $t --target-name nic3"
done

# This round: every port whose name is free now. A name still held by another
# port in the plan waits for the next round; if every rename waits (a swap),
# move one port to a spare name to break the cycle.
round=()     # "PORT TARGET" pairs to pin now
pending=0
next=("${ports[@]}")   # each port's name after this round's reboot
for i in "${!ports[@]}"; do
  p="${ports[$i]}" t="${targets[$i]}"
  [ "$p" != "$t" ] || continue
  pending=1
  if ! name_taken "$t"; then
    round+=("$p $t"); next[i]="$t"
  fi
done

if [ "$pending" = 0 ]; then
  note "Every port has its name: $(for i in "${!ports[@]}"; do printf '%s %s  ' "${targets[$i]}" "${roles[$i]}"; done)"
  echo "Next: bash scripts/host-network.sh --wan nic1 ...${DMZ_PORT:+ --vmbr2-port nic2} (see docs/build.md)"
  exit 0
fi

if [ "${#round[@]}" = 0 ]; then
  spare=""
  for n in 9 8 7 6 5 4 3; do name_taken "nic$n" || { spare="nic$n"; break; }; done
  [ -n "$spare" ] || die "no spare nicN name to break the swap with"
  round+=("${ports[0]} $spare"); next[0]="$spare"
  note "${ports[0]} and another port want each other's names; moving ${ports[0]} to $spare for one round"
fi

for pair in "${round[@]}"; do
  note "${pair% *} -> ${pair#* }"
done
cmd="bash $0 --lan ${next[0]} --wan ${next[1]}${DMZ_PORT:+ --dmz ${next[2]:-}}"

if [ "$APPLY" = 0 ]; then
  for pair in "${round[@]}"; do
    echo "$PIN_TOOL generate --interface ${pair% *} --target-name ${pair#* }"
  done
  echo
  note "Dry run: nothing changed. Add --apply to pin, then reboot and run: $cmd"
  exit 0
fi

[ "$(id -u)" = 0 ] || die "--apply needs root"
command -v "$PIN_TOOL" >/dev/null || die "$PIN_TOOL not found: it comes with Proxmox VE 9"
for pair in "${round[@]}"; do
  "$PIN_TOOL" generate --interface "${pair% *}" --target-name "${pair#* }" \
    || die "$PIN_TOOL failed for ${pair% *}; stopped there (pins made before it stay). Check /etc/network/interfaces before rebooting"
done
note "Pinned. Check that /etc/network/interfaces uses the new names, then reboot:"
grep -nE 'bridge-ports|^iface' /etc/network/interfaces 2>/dev/null || true
note "After the reboot, run: $cmd"

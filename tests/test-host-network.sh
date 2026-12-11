#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are eval'd strings that read these variables
# Checks scripts/host-network.sh without touching the machine: the generated
# file, the argument checks, and (with a stub qm) the VM checks of a dry run.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
script="$here/scripts/host-network.sh"
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

stubs="$(mktemp -d)"
trap 'rm -rf "$stubs"' EXIT
# A qm with a Kubuntu VM, a pfSense VM and one VM on a bridge the layout lacks.
cat > "$stubs/qm" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "list ")   printf '      VMID NAME\n       100 Kubuntu\n       300 Kubuntu-Dev\n       500 VM-pfsense\n' ;;
  "config 100") echo "name: Kubuntu"; echo "net0: e1000=BC:24:11:CD:20:E4,bridge=vmbr1,firewall=1" ;;
  "config 300") echo "name: Kubuntu-Dev"; echo "net0: e1000=BC:24:11:99:F5:E5,bridge=vmbr2,firewall=1" ;;
  "config 500") echo "name: VM-pfsense"; echo "net0: virtio=BC:24:11:72:96:BF,bridge=vmbr0,firewall=1" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$stubs/qm"
wan="enx001122334455"
run() { PATH="$stubs:$PATH" bash "$script" --wan "$wan" "$@"; }

out="$(run)"
vmbr0="$(awk '/^iface vmbr0/,/^#VM WAN/' <<<"$out")"
vmbr1="$(awk '/^iface vmbr1/,/^#VM LAN/' <<<"$out")"
check "vmbr0 is manual with no address" '[[ "$vmbr0" == *"inet manual"* && "$vmbr0" != *address* && "$vmbr0" != *dhcp* ]]'
check "vmbr0 uses the USB adapter" '[[ "$vmbr0" == *"bridge-ports $wan"* ]]'
check "vmbr1 has the host address" '[[ "$vmbr1" == *"address 10.100.0.2/24"* ]]'
check "vmbr1 routes via pfSense" '[[ "$vmbr1" == *"gateway 10.100.0.1"* ]]'
check "vmbr1 uses nic0" '[[ "$vmbr1" == *"bridge-ports nic0"* ]]'
check "keeps the interfaces.d source line" '[[ "$out" == *"source /etc/network/interfaces.d/*"* ]]'
check "DNS is pfSense" '[[ "$out" == *"nameserver 10.100.0.1"* ]]'
check "no vmbr2 by default" '[[ "$out" != *"iface vmbr2"* ]]'
check "flags the VM on the missing vmbr2" '[[ "$out" == *"VM 300 net0 is on vmbr2"* && "$out" == *"qm set 300 --net0 e1000=BC:24:11:99:F5:E5,bridge=vmbr1,firewall=1"* ]]'
check "does not flag VMs on vmbr0 or vmbr1" '[[ "$out" != *"VM 100"* && "$out" != *"VM 500 net0"* ]]'

out2="$(run --vmbr2)"
vmbr2="$(awk '/^iface vmbr2/,/^#Isolated/' <<<"$out2")"
check "--vmbr2 adds an isolated bridge" '[[ "$vmbr2" == *"bridge-ports none"* && "$vmbr2" != *address* ]]'
check "--vmbr2 stops flagging VM 300" '[[ "$out2" != *"VM 300"* ]]'

out4="$(run --pin nic1)"
check "dry run plans the pin" '[[ "$out4" == *"pin $wan as nic1"* || "$out4" == *"not pinning"* ]]'

check "host on the gateway address is refused" '! run --host-ip 10.100.0.1/24 >/dev/null 2>&1'
check "same WAN and LAN port is refused" '! run --wan nic0 >/dev/null 2>&1'
check "address without prefix is refused" '! run --host-ip 10.100.0.2 >/dev/null 2>&1'
check "missing --wan is refused with an example" '[[ "$(PATH="$stubs:$PATH" bash "$script" --wan-dhcp 2>&1)" == *"--wan PORT is required in every mode, e.g. --wan enx"* ]]'

dev="$(run --wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 --dns 192.168.1.53)"
dvmbr0="$(awk '/^iface vmbr0/,/^#VM WAN/' <<<"$dev")"
dvmbr1="$(awk '/^iface vmbr1/,/^#VM LAN/' <<<"$dev")"
check "dev static: vmbr0 has the WAN address and gateway" '[[ "$dvmbr0" == *"inet static"* && "$dvmbr0" == *"address 192.168.1.50/24"* && "$dvmbr0" == *"gateway 192.168.1.1"* ]]'
check "dev static: vmbr1 has no gateway (one default route)" '[[ "$dvmbr1" == *"address 10.100.0.2/24"* && "$dvmbr1" != *gateway* ]]'
check "dev static: DNS is the given server" '[[ "$dev" == *"nameserver 192.168.1.53"* && "$dev" != *"nameserver 10.100.0.1"* ]]'
dhcp="$(run --wan-dhcp)"
check "dev dhcp: vmbr0 is dhcp" '[[ "$(awk "/^iface vmbr0/,/^#VM WAN/" <<<"$dhcp")" == *"inet dhcp"* ]]'
check "dev dhcp: resolv.conf left to DHCP" '[[ "$dhcp" != *nameserver* ]]'
check "dev static without gateway is refused" '! run --wan-ip 192.168.1.50/24 --dns 192.168.1.53 >/dev/null 2>&1'
check "dev static without DNS is refused" '! run --wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 >/dev/null 2>&1'
dev_args=(--wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 --dns 192.168.1.53)
check "--wan-ip then --wan-dhcp is refused" '! run "${dev_args[@]}" --wan-dhcp >/dev/null 2>&1'
check "--wan-dhcp then --wan-ip is refused" '! run --wan-dhcp "${dev_args[@]}" >/dev/null 2>&1'
check "--dns without a development mode is refused" '! run --dns 192.168.1.53 >/dev/null 2>&1'
check "--wan-gateway without a development mode is refused" '! run --wan-gateway 192.168.1.1 >/dev/null 2>&1'
check "--wan-gateway with --wan-dhcp is refused" '! run --wan-dhcp --wan-gateway 192.168.1.1 >/dev/null 2>&1'
check "dev dhcp with --dns writes that DNS" '[[ "$(run --wan-dhcp --dns 192.168.1.53)" == *"nameserver 192.168.1.53"* ]]'
check "missing value is a usage error" 'run --wan-ip >/dev/null 2>&1; [ $? = 2 ] && [[ "$(run --pin 2>&1)" == *"--pin needs a value"* ]]'
check "bad WAN gateway is refused" '! run --wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.300 --dns 192.168.1.53 >/dev/null 2>&1'
check "bad DNS is refused" '! run --wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 --dns home >/dev/null 2>&1'
check "WAN prefix out of range is refused" '! run --wan-ip 192.168.1.50/33 --wan-gateway 192.168.1.1 --dns 192.168.1.53 >/dev/null 2>&1'
check "host on the WAN gateway address is refused" '! run --wan-ip 192.168.1.1/24 --wan-gateway 192.168.1.1 --dns 192.168.1.53 >/dev/null 2>&1'
check "bad LAN gateway is refused" '! run --gateway pfsense >/dev/null 2>&1'
check "dry run with --reboot only says it would reboot" '[[ "$(run --wan-dhcp --reboot)" == *"Would reboot after applying"* ]]'

# --apply in DHCP mode, with stubs for root, ip, ifupdown2 and reboot. vmbr0 has
# a lease once $state/lease exists; ifup creates it only if $state/ifup-leases does.
astubs="$stubs/apply"
state="$stubs/state"
mkdir -p "$astubs" "$state"
printf '#!/usr/bin/env bash\necho 0\n' > "$astubs/id"
printf '#!/usr/bin/env bash\n[[ "$*" == *addr* ]] || exit 0\nif [ -e "%s/lease" ]; then echo "vmbr0 UP 192.168.1.77/24"; else echo "vmbr0 DOWN"; fi\n' "$state" > "$astubs/ip"
printf '#!/usr/bin/env bash\necho "ifup $*" >> "%s/log"\n[ ! -e "%s/ifup-leases" ] || touch "%s/lease"\n' "$state" "$state" "$state" > "$astubs/ifup"
for c in ifreload ifdown reboot; do printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/log"\n' "$c" "$state" > "$astubs/$c"; done
printf '#!/usr/bin/env bash\nexit 0\n' > "$astubs/sleep"
chmod +x "$astubs"/*
# apply [lease] [ifup-leases] [--reboot]
apply() {
  local extra=() f
  rm -f "$state"/*; touch "$stubs/interfaces" "$state/log"
  for f in "$@"; do
    case "$f" in lease|ifup-leases) touch "$state/$f" ;; *) extra+=("$f") ;; esac
  done
  PATH="$astubs:$stubs:$PATH" bash "$script" --wan "$wan" --wan-dhcp --apply \
    --target "$stubs/interfaces" "${extra[@]}" 2>&1 || true
}
a1="$(apply lease)"
check "apply dhcp: lease right away, no restart" '[[ "$a1" == *"vmbr0 has 192.168.1.77/24 from DHCP"* && "$a1" != *restarting* ]]'
check "apply dhcp: writes the interfaces file and reloads" '[[ "$(cat "$stubs/interfaces")" == *"iface vmbr0 inet dhcp"* && "$(cat "$state/log")" == *"ifreload -a"* ]]'
a2="$(apply ifup-leases)"
check "apply dhcp: no lease, restarts vmbr0, then gets one" '[[ "$a2" == *"restarting vmbr0"* && "$(cat "$state/log")" == *"ifdown vmbr0"*"ifup vmbr0"* && "$a2" == *"vmbr0 has 192.168.1.77/24 from DHCP"* ]]'
a3="$(apply)"
check "apply dhcp: still no lease, says to reboot" '[[ "$a3" == *"Reboot to finish"* && "$(cat "$state/log")" != *reboot* ]]'
a4="$(apply --reboot)"
check "apply with --reboot reboots and skips the wait" '[[ "$(cat "$state/log")" == *"ifreload -a"*"reboot "* && "$a4" == *"Rebooting (--reboot)"* && "$a4" != *restarting* ]]'

exit "$fail"

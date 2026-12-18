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
# Fake /sys/class/net trees: mk_net DIR NAME:KIND... (KIND onboard, usb, wifi or virtual).
mk_net() {
  local dir="$1" spec name kind; shift
  mkdir -p "$dir/devices/pci0000:00" "$dir/devices/pci0000:00/usb2/2-1"
  for spec in "$@"; do
    name="${spec%%:*}"; kind="${spec#*:}"
    mkdir -p "$dir/net/$name"
    case "$kind" in
      onboard) mkdir -p "$dir/devices/pci0000:00/$name"; ln -s "$dir/devices/pci0000:00/$name" "$dir/net/$name/device" ;;
      usb)     mkdir -p "$dir/devices/pci0000:00/usb2/2-1/$name"; ln -s "$dir/devices/pci0000:00/usb2/2-1/$name" "$dir/net/$name/device" ;;
      wifi)    mkdir -p "$dir/devices/pci0000:00/$name" "$dir/net/$name/wireless"; ln -s "$dir/devices/pci0000:00/$name" "$dir/net/$name/device" ;;
    esac
  done
}
# The default machine: onboard nic0, USB adapter enx001122334455.
mk_net "$stubs/sys" lo:virtual nic0:onboard enx001122334455:usb vmbr0:virtual
# pve-dev as found: onboard eno1, pinned USB adapters nic0 and nic1, Wi-Fi.
mk_net "$stubs/pvedev" lo:virtual eno1:onboard nic0:usb nic1:usb wlp2s0:wifi vmbr0:virtual tap500i0:virtual
# Two onboard ports.
mk_net "$stubs/two" eno1:onboard eno2:onboard enx001122334455:usb
export NET_SYS="$stubs/sys/net"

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

check "--pin points at pin-nics.sh" '[[ "$(run --pin nic1 2>&1 || true)" == *"moved to scripts/pin-nics.sh"* ]]'

check "host on the gateway address is refused" '! run --host-ip 10.100.0.1/24 >/dev/null 2>&1'
check "same WAN and LAN port is refused" '! run --wan nic0 >/dev/null 2>&1'
check "address without prefix is refused" '! run --host-ip 10.100.0.2 >/dev/null 2>&1'
pd="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan nic1 --wan-dhcp 2>&1)"
check "pve-dev: LAN goes on onboard eno1, not USB nic0" '[[ "$(awk "/^iface vmbr1/,/^#VM LAN/" <<<"$pd")" == *"bridge-ports eno1"* && "$pd" == *"LAN port: eno1"* ]]'
check "pve-dev: no port warnings" '[[ "$pd" != *"WARN: port"* && "$pd" != *"is a USB adapter"* ]]'
pdu="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan nic1 --lan nic0 --wan-dhcp 2>&1)"
check "pve-dev: --lan on a USB adapter warns" '[[ "$pdu" == *"LAN port nic0 is a USB adapter"* ]]'
pdo="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan eno1 --lan nic1 --wan-dhcp 2>&1)"
check "pve-dev: WAN on the onboard port warns" '[[ "$pdo" == *"WAN port eno1 is an onboard port"* ]]'
pdm="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan nic9 --wan-dhcp 2>&1)"
check "unknown port warns with the list" '[[ "$pdm" == *"WARN: port nic9 not found"* && "$pdm" == *"eno1 onboard"* ]]'
check "two onboard ports need --lan" '[[ "$(NET_SYS="$stubs/two/net" PATH="$stubs:$PATH" bash "$script" --wan enx001122334455 2>&1)" == *"more than one onboard port (eno1 eno2)"* ]]'
check "two onboard ports: --lan picks one" '[[ "$(NET_SYS="$stubs/two/net" PATH="$stubs:$PATH" bash "$script" --wan enx001122334455 --lan eno2 2>&1)" == *"bridge-ports eno2"* ]]'
check "no sysfs needs --lan" '[[ "$(NET_SYS="$stubs/none" PATH="$stubs:$PATH" bash "$script" --wan enx001122334455 2>&1)" == *"--lan PORT is needed here"* ]]'
dmz="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan nic1 --wan-dhcp --vmbr2-port nic0 2>&1)"
dvmbr2="$(awk '/^iface vmbr2/,/^#DMZ$/' <<<"$dmz")"
check "--vmbr2-port: vmbr2 is a DMZ on nic0, no host address" '[[ "$dvmbr2" == *"inet manual"* && "$dvmbr2" == *"bridge-ports nic0"* && "$dvmbr2" != *address* && "$dmz" == *"#DMZ"* ]]'
check "--vmbr2-port: the port gets a stanza" '[[ "$dmz" == *$'"'"'iface nic0 inet manual\n#DMZ NIC'"'"'* ]]'
check "--vmbr2-port: LAN still on eno1, no warnings" '[[ "$(awk "/^iface vmbr1/,/^#VM LAN/" <<<"$dmz")" == *"bridge-ports eno1"* && "$dmz" != *WARN* ]]'
dmzip="$(NET_SYS="$stubs/pvedev/net" PATH="$stubs:$PATH" bash "$script" --wan nic1 --wan-dhcp --vmbr2-port nic0 --vmbr2-ip 10.100.10.2/24 2>&1)"
check "--vmbr2-ip: static address, no gateway" '[[ "$(awk "/^iface vmbr2/,/^#DMZ$/" <<<"$dmzip")" == *"inet static"*"address 10.100.10.2/24"* && "$(awk "/^iface vmbr2/,/^#DMZ$/" <<<"$dmzip")" != *gateway* ]]'
check "--vmbr2-ip alone: isolated bridge with an address" '[[ "$(run --vmbr2-ip 10.100.10.2/24)" == *"address 10.100.10.2/24"*"bridge-ports none"*"#Isolated test LAN"* ]]'
check "--vmbr2-port on the WAN port is refused" '! NET_SYS="$stubs/pvedev/net" bash "$script" --wan nic1 --vmbr2-port nic1 >/dev/null 2>&1'
check "--vmbr2-port on the LAN port is refused" '! NET_SYS="$stubs/pvedev/net" bash "$script" --wan nic1 --vmbr2-port eno1 >/dev/null 2>&1'
check "--vmbr2-ip without a prefix is refused" '! run --vmbr2-ip 10.100.10.2 >/dev/null 2>&1'
check "--vmbr2-port with a missing port warns" '[[ "$(NET_SYS="$stubs/pvedev/net" bash "$script" --wan nic1 --vmbr2-port nic7 2>&1)" == *"WARN: port nic7 not found"* ]]'
check "--vmbr2-port needs a value" '[[ "$(run --vmbr2-port 2>&1)" == *"--vmbr2-port needs a value"* ]]'
check "dhcp dry run says resolv.conf is left to DHCP" '[[ "$pd" == *"# unchanged: DHCP sets it"* ]]'
check "missing --wan without nic1 is refused with a hint" '[[ "$(PATH="$stubs:$PATH" bash "$script" --wan-dhcp 2>&1)" == *"no nic1 here, so give the WAN port"*"pin-nics.sh"* ]]'
mk_net "$stubs/pinned" lo:virtual nic0:onboard nic1:usb nic2:usb vmbr0:virtual
outp="$(NET_SYS="$stubs/pinned/net" PATH="$stubs:$PATH" bash "$script" --wan-dhcp --vmbr2-port nic2)"
check "pinned box: WAN defaults to nic1" '[[ "$outp" == *"WAN port: nic1"* && "$(awk "/^iface vmbr0/,/^#VM WAN/" <<<"$outp")" == *"bridge-ports nic1"* ]]'
check "pinned box: LAN is nic0, DMZ nic2" '[[ "$(awk "/^iface vmbr1/,/^#VM LAN/" <<<"$outp")" == *"bridge-ports nic0"* && "$(awk "/^iface vmbr2/,/^#DMZ$/" <<<"$outp")" == *"bridge-ports nic2"* ]]'
tgt="$stubs/ifaces"; echo "old" > "$tgt"; echo "pending" > "$tgt.new"
check "interfaces.new pending: dry run warns" '[[ "$(run --target "$tgt")" == *"WARN: $tgt.new has changes waiting for a reboot"* ]]'
check "interfaces.new pending: --apply refuses and changes nothing" 'e="$(run --target "$tgt" --apply 2>&1)"; [ $? = 2 ] && [[ "$e" == *"Reboot first"* ]] && [ "$(cat "$tgt")" = old ]'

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
check "missing value is a usage error" 'run --wan-ip >/dev/null 2>&1; [ $? = 2 ] && [[ "$(run --lan 2>&1)" == *"--lan needs a value"* ]]'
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

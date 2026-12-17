#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are eval'd strings that read these variables
# Checks scripts/pin-nics.sh against fake /sys/class/net trees: which ports it
# picks, the order of renames, and (with stub id and pinning tool) --apply.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
script="$here/scripts/pin-nics.sh"
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

stubs="$(mktemp -d)"
trap 'rm -rf "$stubs"' EXIT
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
# The second box: onboard nic0, two unpinned USB adapters, Wi-Fi.
mk_net "$stubs/second" lo:virtual nic0:onboard enx70886b8181f2:usb enx9c69d3d64d6f:usb wlp58s0:wifi vmbr0:virtual
# pve-dev: onboard eno1, USB nic0 (UGREEN, DMZ) and nic1 (Cable Matters, WAN).
mk_net "$stubs/pvedev" lo:virtual eno1:onboard nic0:usb nic1:usb wlp2s0:wifi vmbr0:virtual
# pve-dev after round 1: the UGREEN is nic2.
mk_net "$stubs/pvedev2" lo:virtual eno1:onboard nic2:usb nic1:usb wlp2s0:wifi
# Done: all three names in place.
mk_net "$stubs/named" lo:virtual nic0:onboard nic1:usb nic2:usb
# A swap: onboard is nic1, USB is nic0.
mk_net "$stubs/swap" nic1:onboard nic0:usb
# A fresh install with one adapter.
mk_net "$stubs/fresh" enp0s31f6:onboard enx001122334455:usb
# Two onboard ports.
mk_net "$stubs/two" eno1:onboard eno2:onboard enx001122334455:usb

# Stubs for --apply: root, and a pinning tool that logs its arguments.
cat > "$stubs/id" <<'EOF'
#!/usr/bin/env bash
echo 0
EOF
cat > "$stubs/pve-network-interface-pinning" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$stubs/pins.log"
EOF
chmod +x "$stubs/id" "$stubs/pve-network-interface-pinning"

run() { local tree="$1"; shift; NET_SYS="$stubs/$tree/net" bash "$script" "$@"; }

out="$(run second --dmz enx9c69d3d64d6f)"
check "second box: LAN stays nic0" '[[ "$out" == *"LAN port: nic0"* && "$out" != *"--interface nic0 "* ]]'
check "second box: WAN is the other USB adapter" '[[ "$out" == *"WAN port: enx70886b8181f2"* ]]'
check "second box: pins WAN to nic1" '[[ "$out" == *"generate --interface enx70886b8181f2 --target-name nic1"* ]]'
check "second box: pins DMZ to nic2" '[[ "$out" == *"generate --interface enx9c69d3d64d6f --target-name nic2"* ]]'
check "second box: next command uses the new names" '[[ "$out" == *"--lan nic0 --wan nic1 --dmz nic2"* ]]'
check "second box: two USB adapters and no --dmz need --wan" '[[ "$(run second 2>&1 || true)" == *"give it with --wan"* ]]'

out="$(run pvedev --dmz nic0)"
check "pve-dev round 1: WAN nic1 already named" '[[ "$out" == *"WAN port: nic1"* && "$out" != *"--interface nic1 "* ]]'
check "pve-dev round 1: UGREEN moves to nic2" '[[ "$out" == *"generate --interface nic0 --target-name nic2"* ]]'
check "pve-dev round 1: eno1 waits for nic0" '[[ "$out" != *"--interface eno1"* ]]'
check "pve-dev round 1: next is --lan eno1 --wan nic1 --dmz nic2" '[[ "$out" == *"--lan eno1 --wan nic1 --dmz nic2"* ]]'
out="$(run pvedev2 --lan eno1 --wan nic1 --dmz nic2)"
check "pve-dev round 2: eno1 becomes nic0" '[[ "$out" == *"generate --interface eno1 --target-name nic0"* ]]'
check "pve-dev round 2: nothing else" '[ "$(grep -c "generate --interface" <<<"$out")" = 1 ]'

out="$(run named --dmz nic2)"
check "all named: says so and pins nothing" '[[ "$out" == *"Every port has its name"* && "$out" != *generate* ]]'
check "all named: points at host-network.sh" '[[ "$out" == *"--wan nic1"*"--vmbr2-port nic2"* ]]'

out="$(run swap --lan nic1 --wan nic0)"
check "swap: breaks the cycle with a spare name" '[[ "$out" == *"generate --interface nic1 --target-name nic9"* ]]'
check "swap: next round starts from the spare" '[[ "$out" == *"--lan nic9 --wan nic0"* ]]'

out="$(run fresh)"
check "fresh install: finds both ports" '[[ "$out" == *"LAN port: enp0s31f6"* && "$out" == *"WAN port: enx001122334455"* ]]'
check "fresh install: pins both" '[[ "$out" == *"enp0s31f6 --target-name nic0"* && "$out" == *"enx001122334455 --target-name nic1"* ]]'

mk_net "$stubs/stray3" eno1:onboard enx001122334455:usb enx66:usb nic2:usb
check "nic2 held outside the plan is reported" 'e="$(run stray3 --wan enx001122334455 --dmz enx66 2>&1 || true)"; [[ "$e" == *"nic2 is taken by a port this script was not asked to name"* ]]'
check "two onboard ports need --lan" '[[ "$(run two 2>&1 || true)" == *"give it with --lan"* ]]'
check "missing port is refused" '[[ "$(run fresh --dmz enx999 2>&1 || true)" == *"port enx999 not found"* ]]'
check "same port twice is refused" '[[ "$(run fresh --lan enx001122334455 --wan enx001122334455 2>&1 || true)" == *"different ports"* ]]'
check "missing value is a usage error" 'run fresh --dmz >/dev/null 2>&1; [ $? = 2 ]'
check "dry run changes nothing" '[[ "$(run fresh)" == *"Dry run: nothing changed"* ]]'

rm -f "$stubs/pins.log"
out="$(PATH="$stubs:$PATH" run pvedev --dmz nic0 --apply)"
check "apply runs only this round's pins" '[ "$(cat "$stubs/pins.log")" = "generate --interface nic0 --target-name nic2" ]'
check "apply says to reboot and what to run next" '[[ "$out" == *"reboot"* && "$out" == *"--lan eno1 --wan nic1 --dmz nic2"* ]]'

exit "$fail"

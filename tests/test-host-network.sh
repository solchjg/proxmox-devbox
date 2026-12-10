#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are eval'd strings that read these variables
# Checks scripts/host-network.sh: the WAN bridge never gets a host address,
# the host never takes the gateway's address, and --vmbr2 adds an isolated bridge.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
script="$here/scripts/host-network.sh"
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

out="$(bash "$script")"
vmbr0="$(awk '/^iface vmbr0/,/^$/' <<<"$out")"
vmbr1="$(awk '/^iface vmbr1/,/^$/' <<<"$out")"
check "vmbr0 is manual with no address" '[[ "$vmbr0" == *"inet manual"* && "$vmbr0" != *address* ]]'
check "vmbr0 uses nic1" '[[ "$vmbr0" == *"bridge-ports nic1"* ]]'
check "vmbr1 has the host address" '[[ "$vmbr1" == *"address 10.100.0.2/24"* ]]'
check "vmbr1 routes via pfSense" '[[ "$vmbr1" == *"gateway 10.100.0.1"* ]]'
check "vmbr1 uses nic0" '[[ "$vmbr1" == *"bridge-ports nic0"* ]]'
check "no vmbr2 by default" '[[ "$out" != *vmbr2* ]]'

out2="$(bash "$script" --vmbr2)"
vmbr2="$(awk '/^iface vmbr2/,/^$/' <<<"$out2")"
check "--vmbr2 adds an isolated bridge" '[[ "$vmbr2" == *"bridge-ports none"* && "$vmbr2" != *address* ]]'

check "host on the gateway address is refused" '! bash "$script" --host-ip 10.100.0.1/24 >/dev/null 2>&1'
check "same WAN and LAN port is refused" '! bash "$script" --wan nic0 >/dev/null 2>&1'
check "address without prefix is refused" '! bash "$script" --host-ip 10.100.0.2 >/dev/null 2>&1'

exit "$fail"

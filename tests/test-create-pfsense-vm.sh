#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are eval'd strings that read these variables
# Checks scripts/create-pfsense-vm.sh without touching the machine: the qm
# command of a dry run and the argument checks.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
script="$here/scripts/create-pfsense-vm.sh"
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

stubs="$(mktemp -d)"
trap 'rm -rf "$stubs"' EXIT
# A host with one Kubuntu VM and next free ID 101.
cat > "$stubs/qm" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "list ")   printf '      VMID NAME\n       100 Kubuntu\n' ;;
  "config 100") echo "name: Kubuntu"; echo "net0: virtio=BC:24:11:00:00:01,bridge=vmbr1" ;;
  *) exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho 101\n' > "$stubs/pvesh"
chmod +x "$stubs/qm" "$stubs/pvesh"
cfg="$stubs/no-storage.cfg"   # absent: no storage check, as off a Proxmox host
run() { PATH="$stubs:$PATH" STORAGE_CFG="$cfg" bash "$script" "$@"; }

out="$(run)"
check "uses the next free VM ID" '[[ "$out" == "qm create 101 "* ]]'
check "WAN NIC on vmbr0, LAN NIC on vmbr1" '[[ "$out" == *"--net0 virtio\\,bridge=vmbr0"* && "$out" == *"--net1 virtio\\,bridge=vmbr1"* ]]'
check "no vmbr2 NIC by default" '[[ "$out" != *vmbr2* ]]'
check "1 core, 2 GB, 16 GB disk on local-lvm" '[[ "$out" == *"--cores 1 "* && "$out" == *"--memory 2048 "* && "$out" == *"--scsi0 local-lvm:16 "* ]]'
check "QEMU guest agent on" '[[ "$out" == *"--agent enabled=1 "* ]]'
check "starts first at boot" '[[ "$out" == *"--onboot 1 --startup order=1"* ]]'
check "boots from disk without an ISO" '[[ "$out" == *"--boot order=scsi0"* && "$out" != *ide2* ]]'
check "no warning without another pfSense VM" '[[ "$out" != *WARN* ]]'

out2="$(run --vmid 200 --iso local:iso/netgate-installer-amd64.iso --vmbr2 --storage fast)"
check "--vmid is used" '[[ "$out2" == "qm create 200 "* ]]'
check "--iso attaches the installer and boots it after the disk" '[[ "$out2" == *"--ide2 local:iso/netgate-installer-amd64.iso\\,media=cdrom"* && "$out2" == *"order=scsi0\\;ide2"* ]]'
check "--vmbr2 adds OPT1 on vmbr2" '[[ "$out2" == *"--net2 virtio\\,bridge=vmbr2"* ]]'
check "--storage is used" '[[ "$out2" == *"--scsi0 fast:16 "* ]]'

# Storage checks: an ext4 install's storages (local has no VM disks), plus a
# ZFS pool, a directory on ZFS and an ext4 directory that holds VM disks.
cfg="$stubs/storage.cfg"
cat > "$cfg" <<'EOF'
dir: local
	path /var/lib/vz
	content iso,vztmpl,backup

lvmthin: local-lvm
	thinpool data
	vgname pve
	content rootdir,images

zfspool: tank
	pool tank
	content images

dir: zdir
	path /tank/dir
	content images

dir: data
	path /mnt/data
	content images,iso
EOF
cat > "$stubs/findmnt" <<'EOF'
#!/usr/bin/env bash
case "${*: -1}" in /tank/*) echo zfs ;; *) echo ext4 ;; esac
EOF
chmod +x "$stubs/findmnt"
# A host with vmbr0 and vmbr1 but no vmbr2, as after host-network.sh without --vmbr2.
cat > "$stubs/ip" <<'EOF2'
#!/usr/bin/env bash
case "$*" in *vmbr0*|*vmbr1*) exit 0 ;; *) exit 1 ;; esac
EOF2
chmod +x "$stubs/ip"
check "local-lvm (the default) passes" '[[ "$(run)" != *WARN* ]]'
check "ext4 directory storage with VM disks passes" '[[ "$(run --storage data)" != *WARN* ]]'
check "local without VM disks is flagged" '[[ "$(run --storage local)" == *"storage local does not hold VM disks (content: iso,vztmpl,backup)"* ]]'
check "ZFS pool storage is flagged" '[[ "$(run --storage tank)" == *"storage tank is on ZFS"* ]]'
check "directory storage on ZFS is flagged" '[[ "$(run --storage zdir)" == *"storage zdir is on ZFS"* ]]'
check "unknown storage is flagged" '[[ "$(run --storage nope)" == *"storage nope is not in"* ]]'

# ISO checks: local holds one uploaded installer.
cat > "$stubs/pvesm" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "list local" ] || exit 1
printf 'Volid                                   Format  Type  Size VMID\n'
printf 'local:iso/netgate-installer-amd64.iso   iso     iso   1000\n'
EOF
chmod +x "$stubs/pvesm"
iso=netgate-installer-amd64.iso
check "ISO on local that exists passes" '[[ "$(run --iso "local:iso/$iso")" != *WARN* ]]'
check "ISO on local-lvm is flagged with the fix" '[[ "$(run --iso "local-lvm:iso/$iso")" == *"storage local-lvm does not hold ISO images"*"--iso local:iso/$iso"* ]]'
check "missing ISO file is flagged with what is there" '[[ "$(run --iso local:iso/other.iso)" == *"local:iso/other.iso not found. ISOs on local: local:iso/$iso"* ]]'
check "ISO on an unknown storage is flagged" '[[ "$(run --iso "nope:iso/$iso")" == *"ISO storage nope is not in"* ]]'
rm "$stubs/pvesm"
check "existing vmbr0 and vmbr1 pass" '[[ "$(run)" != *"bridge"*"not found"* ]]'
check "missing vmbr2 says to rerun host-network.sh with --vmbr2" '[[ "$(run --vmbr2)" == *"bridge vmbr2 not found. Add it: rerun scripts/host-network.sh with the options you used before plus --vmbr2 --apply"* ]]'
rm "$stubs/ip"
cfg="$stubs/no-storage.cfg"

cat > "$stubs/qm" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "list ")   printf '      VMID NAME\n       100 pfSense-old\n' ;;
  "config 100") echo "name: pfSense-old" ;;
  *) exit 1 ;;
esac
EOF
check "warns about an existing pfSense VM" '[[ "$(run)" == *"VM 100 is already a pfSense VM"* ]]'

check "VM ID below 100 is refused" '! run --vmid 99 >/dev/null 2>&1'
check "non-numeric VM ID is refused" '! run --vmid abc >/dev/null 2>&1'
check "ISO that is not a volume ID is refused" '! run --iso /tmp/pfsense.iso >/dev/null 2>&1'
check "missing value is a usage error" '! run --iso >/dev/null 2>&1'
check "unknown option is refused" '! run --bogus >/dev/null 2>&1'

exit "$fail"

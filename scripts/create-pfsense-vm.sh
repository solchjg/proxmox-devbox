#!/usr/bin/env bash
# create-pfsense-vm.sh - create the devbox's pfSense CE VM with the settings in
# docs/pfsense.md: WAN NIC on vmbr0, LAN NIC on vmbr1 (and OPT1 on vmbr2 with
# --vmbr2), starts first at boot, QEMU guest agent on. Its disk goes on ext4
# storage: pfSense's own ZFS on a ZFS-backed disk writes to it constantly. It
# only creates the VM; install pfSense from the ISO in the VM's console.
#
# Without --apply it prints the qm command and checks; nothing changes.
set -euo pipefail

VMID=""
NAME="pfsense"
STORAGE="local"              # the installer's ext4 directory storage
STORAGE_CFG="${STORAGE_CFG:-/etc/pve/storage.cfg}"
DISK_GB=16
MEMORY_MB=2048
CORES=1
ISO=""
WITH_VMBR2=0
APPLY=0

usage() {
  cat <<EOF
Usage: $0 [options]
  --vmid ID           VM ID (default: the next free ID)
  --name NAME         VM name (default $NAME)
  --storage STORAGE   disk storage, on ext4 and not ZFS (default $STORAGE)
  --iso VOLID         installer ISO, e.g. local:iso/netgate-installer-amd64.iso
                      (without it, attach the ISO later in the Proxmox GUI)
  --vmbr2             add a third NIC on vmbr2 (OPT1, isolated test LAN)
  --apply             create the VM (otherwise only print and check)
  -h, --help          this help
EOF
}

die() { echo "ERROR: $*" >&2; exit 2; }
note() { echo ">> $*"; }
warn() { echo "WARN: $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --vmid|--name|--storage|--iso)
      [ $# -ge 2 ] || die "$1 needs a value (see --help)" ;;
  esac
  case "$1" in
    --vmid) VMID="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --storage) STORAGE="$2"; shift 2 ;;
    --iso) ISO="$2"; shift 2 ;;
    --vmbr2) WITH_VMBR2=1; shift ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$VMID" ]; then
  if command -v pvesh >/dev/null; then VMID=$(pvesh get /cluster/nextid); else VMID=100; fi
fi
if ! [[ "$VMID" =~ ^[0-9]+$ ]] || [ "$VMID" -lt 100 ]; then die "--vmid needs a number of 100 or more"; fi
[[ "$NAME" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || die "--name needs a DNS-style name, e.g. pfsense"
[ -z "$ISO" ] || [[ "$ISO" == *:iso/* ]] || die "--iso needs a volume ID like local:iso/FILE.iso"

bridges=(vmbr0 vmbr1)
[ "$WITH_VMBR2" = 0 ] || bridges+=(vmbr2)

cmd=(qm create "$VMID" --name "$NAME" --ostype other
     --machine q35 --bios seabios --cpu host --cores "$CORES" --memory "$MEMORY_MB"
     --scsihw virtio-scsi-single --scsi0 "$STORAGE:$DISK_GB,format=raw"
     --agent enabled=1 --onboot 1 --startup order=1)
for i in "${!bridges[@]}"; do cmd+=("--net$i" "virtio,bridge=${bridges[$i]}"); done
if [ -n "$ISO" ]; then
  cmd+=(--ide2 "$ISO,media=cdrom" --boot "order=scsi0;ide2")
else
  cmd+=(--boot order=scsi0)
fi

# Another pfSense VM on the same bridges would be a second DHCP server and gateway.
other_pfsense() {
  command -v qm >/dev/null || return 0
  local id
  for id in $(qm list | awk 'NR>1 {print $1}'); do
    if qm config "$id" | grep -qi '^name:.*pfsense'; then
      warn "VM $id is already a pfSense VM. Keep only one running on these bridges."
    fi
  done
}

# The storage's filesystem: zfs, ext4, ... ; empty off a Proxmox host.
storage_fs() {
  [ -r "$STORAGE_CFG" ] || return 0
  local type path
  type=$(awk -v s="$STORAGE" '$1 ~ /:$/ && $2 == s {sub(/:$/, "", $1); print $1; exit}' "$STORAGE_CFG")
  case "$type" in
    "") echo missing ;;
    zfspool) echo zfs ;;
    dir)
      path=$(awk -v s="$STORAGE" '$1 ~ /:$/ {cur = ($2 == s)} cur && $1 == "path" {print $2; exit}' "$STORAGE_CFG")
      findmnt -no FSTYPE -T "$path" 2>/dev/null || echo unknown ;;
    *) echo "$type" ;;
  esac
}

# pfSense's ZFS on a ZFS-backed disk writes constantly, even with RAM disks.
check_storage() {
  local fs
  fs=$(storage_fs)
  case "$fs" in
    ""|ext4) return 0 ;;
    missing) warn "storage $STORAGE is not in $STORAGE_CFG"; return 1 ;;
    zfs) warn "storage $STORAGE is on ZFS: pfSense's own ZFS on top of it writes to the disk constantly. Use ext4 storage (install Proxmox with ext4; its 'local' storage)."; return 1 ;;
    *) warn "storage $STORAGE is $fs, not ext4 as docs/pfsense.md assumes"; return 0 ;;
  esac
}

if [ "$APPLY" = 0 ]; then
  printf '%q ' "${cmd[@]}"; echo
  check_storage || true
  other_pfsense
  exit 0
fi

[ "$(id -u)" = 0 ] || die "--apply needs root"
command -v qm >/dev/null || die "qm not found: run this on the Proxmox host"
! qm status "$VMID" >/dev/null 2>&1 || die "VM $VMID already exists; pick another --vmid"
for br in "${bridges[@]}"; do
  ip link show "$br" >/dev/null 2>&1 || die "bridge $br not found: run scripts/host-network.sh first"
done
check_storage || die "pick ext4 storage with --storage"
other_pfsense
"${cmd[@]}"
note "Created VM $VMID ($NAME). Next: docs/pfsense.md, Install. Install the guest agent in pfSense before rebooting the host."

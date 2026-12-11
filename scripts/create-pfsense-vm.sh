#!/usr/bin/env bash
# create-pfsense-vm.sh - create the devbox's pfSense CE VM with the settings in
# docs/pfsense.md: WAN NIC on vmbr0, LAN NIC on vmbr1 (and OPT1 on vmbr2 with
# --vmbr2), starts first at boot, QEMU guest agent on. Its disk goes on storage
# that is not ZFS (local-lvm on an ext4 install): pfSense's own ZFS on a
# ZFS-backed disk writes to it constantly. It only creates the VM; install
# pfSense from the ISO in the VM's console.
#
# Without --apply it prints the qm command and checks; nothing changes.
set -euo pipefail

VMID=""
NAME="pfsense"
STORAGE="local-lvm"          # an ext4 install's LVM-thin storage for VM disks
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
  --storage STORAGE   disk storage for VM images, not ZFS (default $STORAGE)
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
     --scsihw virtio-scsi-single --scsi0 "$STORAGE:$DISK_GB"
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

# storage_get NAME KEY: a storage's setting in storage.cfg, KEY = type (dir,
# lvmthin, zfspool, ...) or a key inside its block (path, content).
storage_get() {
  if [ "$2" = type ]; then
    awk -v s="$1" '$1 ~ /:$/ && $2 == s {sub(/:$/, "", $1); print $1; exit}' "$STORAGE_CFG"
  else
    awk -v s="$1" -v k="$2" '$1 ~ /:$/ {cur = ($2 == s)} cur && $1 == k {print $2; exit}' "$STORAGE_CFG"
  fi
}

# The ISO's storage must hold ISOs (local does, local-lvm doesn't), and the
# file must be there. Skipped off a Proxmox host.
check_iso() {
  [ -n "$ISO" ] && [ -r "$STORAGE_CFG" ] || return 0
  local s="${ISO%%:*}" content found
  if [ -z "$(storage_get "$s" type)" ]; then
    warn "ISO storage $s is not in $STORAGE_CFG"; return 1
  fi
  content=$(storage_get "$s" content)
  if [ -n "$content" ] && [[ ",$content," != *,iso,* ]]; then
    warn "storage $s does not hold ISO images (content: $content). Uploaded ISOs are on local: --iso local:iso/${ISO#*:iso/}"
    return 1
  fi
  command -v pvesm >/dev/null || return 0
  found=$(pvesm list "$s" --content iso 2>/dev/null | awk 'NR > 1 {print $1}')
  if ! grep -qxF "$ISO" <<<"$found"; then
    warn "$ISO not found. ISOs on $s: ${found//$'\n'/ }"
    return 1
  fi
}

# The storage must hold VM disks, and not on ZFS: pfSense's ZFS on a ZFS-backed
# disk writes constantly, even with RAM disks. Skipped off a Proxmox host.
check_storage() {
  [ -r "$STORAGE_CFG" ] || return 0
  local type content
  type=$(storage_get "$STORAGE" type)
  if [ -z "$type" ]; then
    warn "storage $STORAGE is not in $STORAGE_CFG"; return 1
  fi
  if [ "$type" = zfspool ] || { [ "$type" = dir ] && [ "$(findmnt -no FSTYPE -T "$(storage_get "$STORAGE" path)" 2>/dev/null)" = zfs ]; }; then
    warn "storage $STORAGE is on ZFS: pfSense's own ZFS on top of it writes to the disk constantly. Install Proxmox with ext4 and use its local-lvm storage."
    return 1
  fi
  content=$(storage_get "$STORAGE" content)
  if [ -n "$content" ] && [[ ",$content," != *,images,* ]]; then
    warn "storage $STORAGE does not hold VM disks (content: $content). Use local-lvm, or add Disk image to its content in Datacenter > Storage."
    return 1
  fi
}

# The bridges the NICs go on must exist; vmbr2 only does if host-network.sh
# ran with --vmbr2.
check_bridges() {
  local br ok=0
  for br in "${bridges[@]}"; do
    ip link show "$br" >/dev/null 2>&1 && continue
    ok=1
    if [ "$br" = vmbr2 ]; then
      warn "bridge vmbr2 not found. Add it: rerun scripts/host-network.sh with the options you used before plus --vmbr2 --apply"
    else
      warn "bridge $br not found: run scripts/host-network.sh first"
    fi
  done
  return "$ok"
}

if [ "$APPLY" = 0 ]; then
  printf '%q ' "${cmd[@]}"; echo
  [ ! -r "$STORAGE_CFG" ] || check_bridges || true   # only on a Proxmox host
  check_storage || true
  check_iso || true
  other_pfsense
  exit 0
fi

[ "$(id -u)" = 0 ] || die "--apply needs root"
command -v qm >/dev/null || die "qm not found: run this on the Proxmox host"
! qm status "$VMID" >/dev/null 2>&1 || die "VM $VMID already exists; pick another --vmid"
check_bridges || die "missing bridge; nothing was created"
check_storage || die "pick another storage with --storage"
check_iso || die "fix --iso; nothing was created"
other_pfsense
"${cmd[@]}"
note "Created VM $VMID ($NAME). Next: docs/pfsense.md, Install. Install the guest agent in pfSense before rebooting the host."

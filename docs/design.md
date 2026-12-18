# Design

The decisions behind the build in [`build.md`](build.md), and the values the
scripts assume.

## Goals

- **Portable.** The box works the same at home, in a hotel or on a phone
  hotspot. Everything behind pfSense keeps its addresses wherever the box is.
- **One way in.** Only pfSense sits on the outside network. The Proxmox host
  and the dev VM are on the LAN behind it, so they aren't exposed on hotel or
  conference networks.
- **Reliable DNS.** The host and all guests resolve through pfSense, which
  forwards over TLS to public resolvers. DNS doesn't depend on whatever network
  the box is plugged into.

## Hardware

Any mini PC that runs Proxmox VE 9 works if it has:

- one onboard Ethernet port (the LAN side)
- a USB 3 port for a gigabit USB Ethernet adapter (the WAN side)
- VT-x, plus VT-d if you want to pass PCI devices through
- 16 GB RAM at least; 24 GB or more leaves room for a second guest
- a 256 GB SSD at least

Optional: a second USB adapter for the DMZ (`vmbr2`), and a travel router in
access point mode for Wi-Fi on the LAN (see [Wi-Fi on the LAN](#wi-fi-on-the-lan)).

### Reference build

An Intel NUC7i7BNH: Core i7-7567U (2 cores, 4 threads), 24 GB RAM (32 GB max),
one Intel I219-V port, four USB 3.0 ports, one Thunderbolt 3 port, Intel 8265
Wi-Fi, and an Intel PTT firmware TPM 2.0.

## Network

| Bridge | Port | Host address | Guests |
| --- | --- | --- | --- |
| `vmbr0` WAN | `nic1`: the USB adapter | none (travel) or one on the outside network (development) | pfSense WAN (DHCP) |
| `vmbr1` LAN | `nic0`: the onboard port | 10.100.0.2/24, gateway 10.100.0.1 (travel) | pfSense LAN 10.100.0.1, dev VM (DHCP), anything on the onboard port |
| `vmbr2` (optional) | none (isolated), or `nic2`, a second USB adapter, as a DMZ (`--vmbr2-port nic2`) | none, unless `--vmbr2-ip` | pfSense OPT1 10.100.100.1, test boards or DMZ devices |

`scripts/pin-nics.sh` gives the ports these names, the same on every box, so
commands, configs and notes carry over from one box to another.
`scripts/host-network.sh` writes the layout. In travel mode the host has
exactly one default route, through pfSense, and uses pfSense for DNS. In
development mode it routes and resolves on the outside network instead, and
`vmbr1` has no gateway. Either way there is only one default route.

pfSense owns `.1` on every bridge. The host never takes a `.1` address, so it
never clashes with pfSense.

### Wi-Fi on the LAN

For laptops and phones, plug a small travel router set to **access point**
mode into the onboard port (`nic0`, `vmbr1`). In that mode it bridges its
Wi-Fi to the cable and runs no DHCP server of its own, so Wi-Fi clients get
10.100.0.x addresses from pfSense and sit on the same LAN as the dev VMs. On
GL.iNet routers the uplink in access point mode is the WAN port. Tested with
a GL.iNet GL-SFT1200 in development mode.

The router's own admin page also gets its address from pfSense; give it a
static mapping in pfSense's DHCP server so it's easy to find. In travel mode
this Wi-Fi is also how you reach the Proxmox UI at `https://10.100.0.2:8006`
without a cable.

## Storage

Install Proxmox with **ext4**, not ZFS. That gives `local` (a directory for
ISOs and backups) and `local-lvm` (LVM-thin, for VM disks). pfSense's disk
goes on `local-lvm`. pfSense installs on ZFS by default, and ZFS
inside a VM on ZFS-backed Proxmox storage writes to the SSD constantly. That
happens even with pfSense's logs on RAM disks and the RAM disks saved only
once an hour. `create-pfsense-vm.sh` refuses ZFS-backed storage.

## Guests

| Guest | vCPU | RAM | Disk | Start order |
| --- | --- | --- | --- | --- |
| Proxmox host | all | about 3 GB | 50 GB root | |
| pfSense CE (one VM) | 1 | 2 GB | 16 GB on `local-lvm` | 1 |
| Kubuntu 26.04 dev VM | 4, type `host` | 16 GB | 200 GB | 2 |

Keep exactly one pfSense VM on these bridges: a second one is a second DHCP
server and gateway.

## Later

- **Encryption at rest.** Reinstall the host as Debian 13 with LUKS, then add
  Proxmox VE on top. `dropbear-initramfs` lets you unlock it over SSH on the LAN
  port. Back up both VMs first and restore them afterwards.
- **Backups.** `vzdump` to a USB disk, or Proxmox Backup Server at home.
- **Remote access.** Tailscale on pfSense (see [`pfsense.md`](pfsense.md)).

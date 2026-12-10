# Devbox plan

The full plan, with the network diagram and sources, is the
[Portable Proxmox secure dev box plan](https://claude.ai/artifact/TzNvpKcEkivD95VQ2E5mRX).
This file keeps the decisions the scripts depend on.

## Hardware

Intel NUC7i7BNH (`pve-dev`): Core i7-7567U (2 cores, 4 threads), 24 GB RAM
(32 GB max), one Intel I219-V port, 4 USB 3.0, one Thunderbolt 3, Intel 8265
Wi-Fi, Intel PTT firmware TPM 2.0.

## Network

| Bridge | Port | Host address | Guests |
| --- | --- | --- | --- |
| `vmbr0` WAN | USB adapter (`enx70886b8181f2`, or pinned as `nic1`) | none | pfSense WAN (DHCP) |
| `vmbr1` LAN | onboard I219-V (`nic0`) | 10.100.0.2/24, gateway 10.100.0.1 | pfSense LAN 10.100.0.1, Kubuntu (DHCP) |
| `vmbr2` (optional) | none | none | pfSense OPT1 10.100.10.1, isolated test boards |

`scripts/host-network.sh` writes this layout. The host's DNS is pfSense only.

## Guests

| Guest | vCPU | RAM | Disk |
| --- | --- | --- | --- |
| Proxmox host | all | 3 GB reserved | 50 GB root |
| pfSense CE 2.9.1 (one VM) | 1 | 2 GB | 16 GB |
| Kubuntu 26.04 (one VM) | 4, type `host` | 16 GB | 200 GB |

## Known causes of the unreliable networking and DNS

Confirmed on `pve-dev` on Dec 10, 2026; `scripts/diagnose-network.sh` checks them.

1. pfSense (VM 500) has only a WAN NIC (`vmbr0`), no LAN NIC: nothing answers
   10.100.0.1 on `vmbr1`, so the LAN has no gateway, DHCP or DNS, and the host
   had to take a DHCP address on `vmbr0` to reach the internet.
2. `vmbr0` set to DHCP on the host, and the host's DNS a home server (192.168.2.237):
   the host bypasses pfSense and loses DNS away from home. The Proxmox GUI cannot
   express DHCP, so any GUI edit turns it off again.
3. Kubuntu-Dev (VM 300) on `vmbr2`, which no longer exists.

Found earlier on the network page:

1. Host addresses on `vmbr1` (10.100.0.1) and `vmbr2` (10.100.10.1), clashing with
   pfSense if it uses the same .1 addresses.
2. A static host address on `vmbr0` (192.168.2.242, gateway 192.168.2.1): the host
   bypasses pfSense, breaks away from home and is exposed on the outside network.
3. Three pfSense VMs (200, 201, 500); two running at once means two DHCP servers and gateways.
4. Two Kubuntu VMs (100, 300), possibly on different bridges.
5. Hardware checksum offload on pfSense's virtio NICs (see `docs/pfsense.md`).

## Build steps

1. Fix the network on the current install: back up pfSense 500's config, run
   `scripts/host-network.sh --pfsense 500 --apply` (twice, see the README), apply
   `docs/pfsense.md`, move or remove the VMs it flags.
2. Add the WAN adapter; test at home and on a phone hotspot.
3. Rebuild Kubuntu with `lubuntu-vm.sh` (Kubuntu flavor) and
   `Claude_Code_Lubuntu_Deployer.sh`; add ESP-IDF v6.0.2; pass a board through.
4. Later: back up both VMs, reinstall the host as Debian 13 with LUKS plus Proxmox VE 9.3
   (`dropbear-initramfs` unlock on the onboard port), restore.
5. Later: Tailscale on pfSense and at home; Proxmox Backup Server at home.

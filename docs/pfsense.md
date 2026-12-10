# pfSense CE on the devbox

pfSense CE 2.9.1 runs as the only VM on the WAN bridge. Keep exactly one pfSense
VM; a second copy on the same bridges runs a second DHCP server and gateway.

## VM

| Setting | Value |
| --- | --- |
| Machine, BIOS | q35, OVMF (UEFI) or SeaBIOS |
| CPU | 1 vCPU, type `host` |
| RAM | 2 GB |
| Disk | 16 GB, VirtIO SCSI |
| net0 | virtio on `vmbr0` (WAN) |
| net1 | virtio on `vmbr1` (LAN) |
| net2 (optional) | virtio on `vmbr2` (isolated test LAN) |
| Start | `onboot=1`, startup order 1; the Kubuntu VM order 2 |

## Interfaces

| Interface | Address | Notes |
| --- | --- | --- |
| WAN (vtnet0) | DHCP | Block private networks and bogons on; no inbound rules |
| LAN (vtnet1) | 10.100.0.1/24 | DHCP server 10.100.0.100 to .199; the host is static at 10.100.0.2 |
| OPT1 (vtnet2) | 10.100.10.1/24 | Only if `vmbr2` exists; block access to LAN |

## Settings that keep DNS reliable

1. **System > Advanced > Networking:** tick *Disable hardware checksum offload*,
   then reboot. With virtio NICs and offload on, UDP between VMs on the same host
   can carry bad checksums and DNS replies are dropped.
2. **Services > DNS Resolver:** enabled on LAN (and OPT1), *Enable Forwarding
   Mode* on, *Use SSL/TLS for outgoing DNS Queries to Forwarding Servers* on.
3. **System > General Setup:** DNS servers 9.9.9.9 (TLS hostname `dns.quad9.net`)
   and 1.1.1.1 (`cloudflare-dns.com`); untick *Allow DNS server list to be
   overridden by DHCP/PPP on WAN*.
4. **DHCP server on LAN:** DNS server 10.100.0.1 (pfSense itself), so every guest
   uses pfSense, wherever the box is.
5. **Captive portals:** if a hotel login page won't load, temporarily add the
   hotel's DNS (Status > Interfaces shows it on WAN) until you have logged in.

## Admin access

The web UI and SSH listen on LAN only. Back up the config after each change:
Diagnostics > Backup & Restore, or AutoConfigBackup.

## Optional: Tailscale home

Install the Tailscale package, log in, accept the home subnet route
(192.168.2.0/24 for the testbench). For a kill switch, route LAN through the
home exit node and add a block rule from LAN to WAN below it.

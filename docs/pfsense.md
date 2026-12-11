# pfSense CE on the devbox

pfSense CE runs as the only VM on the WAN bridge. It is the LAN's gateway,
DHCP server and DNS resolver. Keep exactly one pfSense VM: a second copy on
the same bridges runs a second DHCP server and gateway.

## Install

1. Upload the pfSense CE installer ISO to the host: in the Proxmox GUI,
   **local > ISO Images > Upload**.
2. Create the VM. Do a dry run first, then add `--apply`:

   ```bash
   bash scripts/create-pfsense-vm.sh --iso local:iso/FILE.iso
   bash scripts/create-pfsense-vm.sh --iso local:iso/FILE.iso --apply
   ```

   Add `--vmbr2` for the isolated test LAN, and `--vmid ID` for a specific
   VM ID. It prints the VM ID it used.
3. Start the VM, open its **Console**, and install with the defaults. The
   current CE installer downloads pfSense while it installs, so the WAN needs
   internet. It has internet in development mode.
4. After the reboot, detach the ISO: `qm set VMID --ide2 none`.
5. On the pfSense console menu:
   - **1) Assign Interfaces:** WAN `vtnet0`, LAN `vtnet1`, and OPT1 `vtnet2` if
     you added `vmbr2`.
   - **2) Set interface IP address:** LAN 10.100.0.1/24, DHCP server on, range
     10.100.0.100 to 10.100.0.199.

## Reach the web UI

The web UI listens on LAN only. While the host is in development mode, tunnel
through it from any machine on your home network:

```bash
ssh -L 8443:10.100.0.1:443 root@192.168.1.50
```

Then open `https://localhost:8443`. A laptop on the onboard port works too: it
gets an address from pfSense, and the UI is at `https://10.100.0.1`.

## VM

`create-pfsense-vm.sh` uses these settings:

| Setting | Value |
| --- | --- |
| Machine, BIOS | q35, SeaBIOS |
| CPU | 1 vCPU, type `host` |
| RAM | 2 GB |
| Disk | 16 GB, VirtIO SCSI |
| net0 | virtio on `vmbr0` (WAN) |
| net1 | virtio on `vmbr1` (LAN) |
| net2 (optional) | virtio on `vmbr2` (isolated test LAN) |
| Start | `onboot=1`, startup order 1; the dev VM order 2 |

## Interfaces

| Interface | Address | Notes |
| --- | --- | --- |
| WAN (vtnet0) | DHCP | Block private networks and bogons on; no inbound rules |
| LAN (vtnet1) | 10.100.0.1/24 | DHCP server 10.100.0.100 to .199; the host is static at 10.100.0.2 |
| OPT1 (vtnet2) | 10.100.10.1/24 | Only if `vmbr2` exists; block access to LAN |

On a home network the WAN's *Block private networks* rule blocks nothing you
need: it only blocks inbound traffic.

## DNS settings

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

## Backups

Back up the config after each change: Diagnostics > Backup & Restore, or
AutoConfigBackup.

## Optional: Tailscale

Install the Tailscale package and log in. To reach a network at home, accept
the subnet route that a Tailscale node there advertises. For a kill switch,
route LAN through a home exit node and add a block rule from LAN to WAN below
it.

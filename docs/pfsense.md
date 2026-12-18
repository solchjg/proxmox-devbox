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

   Add `--vmbr2` for the isolated test LAN or DMZ on `vmbr2`, and `--vmid ID` for a specific
   VM ID. The disk goes on `local-lvm`. The script refuses ZFS-backed storage
   (see [`design.md`](design.md#storage)) and storage that doesn't hold VM
   disks, such as `local`.
3. Start the VM, open its **Console**, and install with the defaults. The
   current CE installer downloads pfSense while it installs, so the WAN needs
   internet. It has internet in development mode.
4. After the reboot, detach the ISO: `qm set VMID --ide2 none`.
5. On the pfSense console menu:
   - **1) Assign Interfaces:** WAN `vtnet0`, LAN `vtnet1`, and OPT1 `vtnet2` if
     you added `vmbr2`.
   - **2) Set interface IP address:** LAN 10.100.0.1/24, DHCP server on, range
     10.100.0.100 to 10.100.0.199.
6. Install the QEMU guest agent (next section) before you reboot the host.

## QEMU guest agent

The VM has the guest agent enabled, so Proxmox shuts pfSense down through it.
Without the agent running inside pfSense, a host reboot or shutdown hangs on
this VM. From the pfSense console, choose **8) Shell**. That shell is tcsh,
which doesn't handle the `<<'EOF'` blocks below, so start `sh` first:

```sh
sh
```

Then run:

```sh
pkg install -y qemu-guest-agent
cat >> /etc/rc.conf.local <<'EOF'
qemu_guest_agent_enable="YES"
qemu_guest_agent_flags="-d -v -l /var/log/qemu-ga.log"
EOF
cat > /usr/local/etc/rc.d/qemu-agent.sh <<'EOF'
#!/bin/sh
sleep 3
service qemu-guest-agent start
EOF
chmod +x /usr/local/etc/rc.d/qemu-agent.sh
service qemu-guest-agent start
exit
```

If you pasted these into tcsh and every line got a `?` prompt, press Ctrl-C.
tcsh was still waiting for the first block to end, so nothing was written.
Then run `sh` and paste them again.

Check it from the host with `qm agent VMID ping`. That command prints nothing
when the agent answers. Run the check again after each pfSense upgrade.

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
| Disk | 16 GB, VirtIO SCSI, on `local-lvm` (not ZFS) |
| QEMU guest agent | enabled |
| net0 | virtio on `vmbr0` (WAN) |
| net1 | virtio on `vmbr1` (LAN) |
| net2 (optional) | virtio on `vmbr2` (isolated test LAN or DMZ) |
| Start | `onboot=1`, startup order 1; the dev VM order 2 |

## Interfaces

| Interface | Address | Notes |
| --- | --- | --- |
| WAN (vtnet0) | DHCP | Block private networks and bogons on; no inbound rules |
| LAN (vtnet1) | 10.100.0.1/24 | DHCP server 10.100.0.100 to .199; the host is static at 10.100.0.2 |
| OPT1 (vtnet2) | 10.100.100.1/24, or another unused subnet | Only if `vmbr2` exists; the host's `--vmbr2-ip`, if set, goes in the same subnet; block access to LAN (and to the host's `--vmbr2-ip`, if set) |

On a home network the WAN's *Block private networks* rule blocks nothing you
need: it only blocks inbound traffic.

## Fewer disk writes

**System > Advanced > Miscellaneous:** tick *Use RAM Disks* and set the
periodic RRD, DHCP leases and log backups to 1 hour. This keeps logs and
graphs in memory and writes them out once an hour. It only reduces writes
enough when the VM's disk is not on ZFS storage.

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

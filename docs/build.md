# Build guide

From a bare mini PC to a working devbox. Do the steps in order. The box stays
on your home network in **development mode** until step 6, so you can reach
the Proxmox UI from any machine on that network while you build.
[`design.md`](design.md) explains the layout.

The examples use a home network of 192.168.1.0/24 with its router at
192.168.1.1, and 192.168.1.50 for the Proxmox host. Use your own values.

## What you need

- The mini PC (see [`design.md`](design.md#hardware)) and a gigabit USB 3
  Ethernet adapter
- A USB stick with the [Proxmox VE 9 installer](https://www.proxmox.com/en/downloads)
- The pfSense CE installer ISO, from [pfsense.org](https://www.pfsense.org/download/)
- A free address on your home network for the host, preferably reserved on
  your router
- Optional: a laptop with an Ethernet port, for the LAN port in step 6
- Optional: a second USB adapter for a DMZ, and a travel router in access
  point mode for Wi-Fi on the LAN (see
  [`design.md`](design.md#wi-fi-on-the-lan))

## 1. Install Proxmox VE

1. Plug the **onboard** port into your home network and boot the installer.
2. Target disk, **Options**: filesystem **ext4** (the default), not ZFS.
   pfSense uses ZFS itself, and ZFS on ZFS writes to the SSD constantly (see
   [`design.md`](design.md#storage)).
3. Management interface: the onboard port. Address 192.168.1.50/24, gateway
   and DNS 192.168.1.1. Write these down: step 3 uses them.
4. If the installer offers to pin network interface names, accept. The names
   it picks vary from box to box; step 3 renames the ports to the same names
   on every box.
5. After the reboot, open `https://192.168.1.50:8006`, set up the package
   repositories you use (the no-subscription repository if you have no
   subscription), and update: `apt update && apt full-upgrade`.

## 2. Get this repo onto the host

In the host's shell (the web UI's **Shell**, or SSH):

```bash
apt install -y git
git clone https://github.com/solchjg/proxmox-devbox.git ~/proxmox-devbox
cd ~/proxmox-devbox
```

Update it later with `git -C ~/proxmox-devbox pull`.

## 3. Host network in development mode

### Name the ports

Every devbox uses the same port names:

| Name | Port | Bridge |
| --- | --- | --- |
| `nic0` | onboard port, LAN | `vmbr1` |
| `nic1` | USB adapter, WAN | `vmbr0` |
| `nic2` | second USB adapter, DMZ (optional) | `vmbr2` |

Plug the USB adapter(s) into the host, leave their cables out for now, and
list the ports. A USB adapter's name starts with `enx` followed by its MAC
address, which is printed on its label or box:

```bash
ip -br link
```

Do a dry run of `pin-nics.sh`. It finds the onboard port and a single USB
adapter by itself; with two adapters, say which is the DMZ with `--dmz`:

```bash
bash scripts/pin-nics.sh --dmz enx66778899aabb
```

It prints the `pve-network-interface-pinning` commands for this round, and
the old pin files it will set aside (renamed to `*.link.<date>.bak`, which
systemd ignores). Expect some of these:

- **The port's own old pin.** The Proxmox installer pins ports, and so do
  other tools: ProxMenux writes `/etc/systemd/network/10-proxmenux-NAME.link`,
  which would win over the new pin because pin files are read in filename
  order. The pinning tool also refuses to re-pin a port that has a pin.
- **A pin that holds the new name but matches no wired port here.** Either
  the hardware isn't plugged in (pins can come along with a moved disk or a
  restored backup), or it's the Wi-Fi card: pins only rename wired ports, so a
  pin with the Wi-Fi's MAC does nothing except block its name.

Other pins are left alone. Run it again with `--apply` and answer `y` to the
tool's question. It shows the renamed config waiting in
`/etc/network/interfaces.new`, which Proxmox applies at the next boot: check
the `bridge-ports` lines, then `reboot`. Then run the command it printed. If a
name was still in use (for example the installer named a USB adapter `nic0`),
that run does the next round; repeat until it says every port has its name.
`ip -br link` then shows `nic0`, `nic1` and `nic2`.

To undo a round before rebooting, rename the `.bak` files back, and delete
`/etc/network/interfaces.new` and the new `50-pmx-*.link` files in
`/usr/local/lib/systemd/network/`.

### Development mode

[`examples.md`](examples.md) shows a complete box: the commands for both
modes with `nic0`, `nic1` and `nic2`, and the files they write.

Do a dry run. It prints the new `/etc/network/interfaces` and changes nothing.
It uses `nic1` for the WAN and `nic0` for the LAN:

```bash
bash scripts/host-network.sh \
     --wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 --dns 192.168.1.1
```

Then, **at the console** (a keyboard and screen on the host), move the home
network cable from the onboard port to the USB adapter, and run the same
command with `--apply`. The host's address moves to the USB adapter, and the
host is back at 192.168.1.50. `--apply` reloads the network with
`ifreload -a`. If that fails, it says so: reboot to finish, or add `--reboot`
to reboot right after applying.

Options:

- `--vmbr2` adds the isolated test bridge, with no port.
- `--vmbr2-port nic2` puts `vmbr2` on the second USB adapter instead, as a
  DMZ for test boards or other devices. `--vmbr2-ip 10.100.100.2/24` also gives the host an
  address there; leave it out so DMZ devices can't reach the host. The DMZ
  can use any unused subnet: keep pfSense's OPT1 and `--vmbr2-ip` in the same
  one.
- `--wan-dhcp` takes a DHCP address instead. It replaces `--wan-ip`,
  `--wan-gateway` and `--dns`:

  ```bash
  bash scripts/host-network.sh --wan-dhcp
  ```

  With `--apply`, the script waits for a lease on `vmbr0`. If none arrives, it
  restarts `vmbr0` (`ifdown`/`ifup`), and if there is still none, it tells you
  to reboot. A network edit in the Proxmox GUI turns DHCP off again, so a
  static address is safer.
- `--wan PORT` and `--lan PORT` choose other ports, if you skipped
  `pin-nics.sh`.

## 4. pfSense VM

Follow [`pfsense.md`](pfsense.md). In short: upload the ISO, run
`scripts/create-pfsense-vm.sh`, install pfSense, assign WAN and LAN, install
the QEMU guest agent, and apply the disk-write and DNS settings. When you're
done, both of these answer from the host:

```bash
ping -c 2 -I vmbr1 10.100.0.1
qm agent VMID ping && echo agent ok
```

## 5. Kubuntu dev VM

[`ubuntu-proxmox-vm-install`](https://github.com/solchjg/ubuntu-proxmox-vm-install)
builds the VM. Run it on the host:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/solchjg/ubuntu-proxmox-vm-install/main/ubuntu-vm.sh)"
```

Pick **Kubuntu** (or **Ubuntu** or **Lubuntu**: the same steps work for all
three), then **advanced**, and set: bridge `vmbr1`, CPU type `host`,
4 cores, 16 GB RAM and a 200 GB disk (or what fits your hardware). The VM gets
its address from pfSense. Make it start after pfSense:

```bash
qm set VMID --onboot 1 --startup order=2
```

Inside the VM, set up Claude Code, Claude Desktop and the dev tools with
[`claude-code-install-scripts`](https://github.com/solchjg/claude-code-install-scripts):

```bash
git clone https://github.com/solchjg/claude-code-install-scripts.git
sudo bash claude-code-install-scripts/Claude_Code_Lubuntu_Deployer.sh
```

It's written for Lubuntu and also runs on Kubuntu and Ubuntu 26.04, with a
warning that the desktop isn't LXQt. Remote desktop (RDP, port 3389) is xrdp on
Lubuntu and Kubuntu, and GNOME Remote Desktop on Ubuntu, where you log in twice:
once as the RDP user, then at the Ubuntu login screen.

To give the VM a USB dev board, find it with `lsusb` on the host and pass it
through:

```bash
qm set VMID --usb0 host=VENDOR:PRODUCT
```

## 6. Travel mode

Rerun `host-network.sh` without the development options, from the console or
from a laptop on the onboard (LAN) port:

```bash
bash scripts/host-network.sh --apply
```

The script first checks that pfSense answers on `vmbr1`, and changes nothing
if it doesn't. Afterwards the host has no address on the outside network. It
is at `https://10.100.0.2:8006` from the LAN port, and reaches the internet
through pfSense.

With a DMZ, keep the same `--vmbr2-port` and `--vmbr2-ip` options as in
development mode (see [`examples.md`](examples.md#travel-mode)). Test it on
your home network and on a phone hotspot. To go back to development
mode, rerun the step 3 command.

## Troubleshooting

Run the read-only check and look for `WARN` lines:

```bash
bash scripts/diagnose-network.sh
```

Common causes of unreliable networking and DNS:

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Travel mode refuses to apply | pfSense has no LAN NIC on `vmbr1`, or LAN isn't assigned | [`pfsense.md`](pfsense.md), Install |
| DNS fails away from home | The host's DNS is a server on the home network | Travel mode (DNS is pfSense) |
| DNS replies dropped between VMs | Hardware checksum offload on in pfSense | [`pfsense.md`](pfsense.md), DNS settings |
| Two DHCP servers, address conflicts | Two pfSense VMs running, or the host on a `.1` address | Keep one pfSense; rerun `host-network.sh` |
| A VM has no network | Its NIC is on a bridge that doesn't exist | `host-network.sh` prints the `qm set` that fixes it |
| `pin-nics.sh` or `host-network.sh` says changes are waiting for a reboot | A pin round, or a Proxmox GUI edit, left `/etc/network/interfaces.new` | Reboot, then rerun; or drop the GUI edit with **Revert** |
| `pin-nics.sh --apply` stops: "already exists" | A pin the script didn't expect | `grep -r Name= /usr/local/lib/systemd/network /etc/systemd/network` shows every pin and its MAC |
| GUI network edit broke the WAN | `vmbr0` was DHCP; the GUI can't keep DHCP | Development mode with `--wan-ip` |
| Constant SSD writes, even with RAM disks | pfSense's ZFS on ZFS-backed Proxmox storage | Proxmox on ext4, pfSense's disk on `local-lvm` ([`design.md`](design.md#storage)) |
| Host reboot or shutdown hangs on pfSense | QEMU guest agent not installed in pfSense | [`pfsense.md`](pfsense.md), QEMU guest agent |

# Example: one box, both modes

This is the configuration both test boxes run, with every command and the
`/etc/network/interfaces` it writes. Copy the commands as they are if your box
uses the same ports and addresses.

## Ports and addresses

| Port | Hardware | Bridge | Host address | pfSense |
| --- | --- | --- | --- | --- |
| `nic1` | USB adapter, plugged into the outside network | `vmbr0` WAN | DHCP in development mode, none in travel mode | WAN (vtnet0), DHCP |
| `nic0` | onboard port | `vmbr1` LAN | 10.100.0.2/24 | LAN (vtnet1), 10.100.0.1/24, DHCP server .100 to .199 |
| `nic2` | second USB adapter | `vmbr2` DMZ | 10.100.100.2/24 | OPT1 (vtnet2), 10.100.100.1/24 |

The ports got these names from `pin-nics.sh` (build guide step 3). Check them:

```bash
bash scripts/pin-nics.sh --dmz nic2
```

It should say `Every port has its name`. A travel router in access point
mode on `nic0` gives Wi-Fi on the LAN (see
[`design.md`](design.md#wi-fi-on-the-lan)).

Run every command below from `~/proxmox-devbox` on the host. Each one first
prints what it would write and changes nothing; add `--apply` to make the
change, **at the console**, since the host's address can move.

## Development mode

The host takes a DHCP address on `vmbr0` from the outside network, so the
Proxmox UI and SSH work from there. Use it only on a network you trust.

```bash
bash scripts/host-network.sh --wan-dhcp --vmbr2-port nic2 --vmbr2-ip 10.100.100.2/24
```

It writes:

```text
# network interface settings; written by proxmox-devbox scripts/host-network.sh
# Development mode: the host is reachable on vmbr0; trusted networks only.

auto lo
iface lo inet loopback

iface nic0 inet manual
#Onboard NIC

iface nic1 inet manual
#USB NIC

iface nic2 inet manual
#DMZ NIC

auto vmbr0
iface vmbr0 inet dhcp
        bridge-ports nic1
        bridge-stp off
        bridge-fd 0
#VM WAN

auto vmbr1
iface vmbr1 inet static
        address 10.100.0.2/24
        bridge-ports nic0
        bridge-stp off
        bridge-fd 0
#VM LAN

auto vmbr2
iface vmbr2 inet static
        address 10.100.100.2/24
        bridge-ports nic2
        bridge-stp off
        bridge-fd 0
#DMZ

source /etc/network/interfaces.d/*
```

`/etc/resolv.conf` is left to DHCP. `vmbr1` has no gateway: the host's one
default route is the outside network's. The Proxmox UI is at the address the
outside network's DHCP server gives `vmbr0` (`ip -4 -br addr show vmbr0`
shows it), and at `https://10.100.0.2:8006` from the LAN.

For a fixed address instead of DHCP, replace `--wan-dhcp` with
`--wan-ip 192.168.1.50/24 --wan-gateway 192.168.1.1 --dns 192.168.1.1`, using
your own network's values.

## Travel mode

The host has no address on the outside network; only pfSense's WAN is there.
The host routes and resolves through pfSense. Use it on any network.

pfSense must be running and answering at 10.100.0.1 first: the script checks,
and changes nothing if it doesn't.

```bash
bash scripts/host-network.sh --vmbr2-port nic2 --vmbr2-ip 10.100.100.2/24
```

It writes the same file with two differences:

```diff
-# Development mode: the host is reachable on vmbr0; trusted networks only.
+# vmbr0 deliberately has no host address: only pfSense's WAN lives there.
@@
 auto vmbr0
-iface vmbr0 inet dhcp
+iface vmbr0 inet manual
         bridge-ports nic1
@@
 iface vmbr1 inet static
         address 10.100.0.2/24
+        gateway 10.100.0.1
         bridge-ports nic0
```

and sets `/etc/resolv.conf` to:

```text
nameserver 10.100.0.1
```

The Proxmox UI is then at `https://10.100.0.2:8006`, from the onboard port or
the access point's Wi-Fi.

## Switching

Rerun the other mode's command with `--apply`. Both keep `vmbr1` and `vmbr2`
the same, so pfSense and the VMs don't notice; only the host's own address and
route change.

To leave the DMZ off the host, drop `--vmbr2-ip 10.100.100.2/24` from either
command: `vmbr2` stays on `nic2` for pfSense and the DMZ devices, and the host
has no address there.

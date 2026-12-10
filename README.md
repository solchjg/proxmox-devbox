# proxmox-devbox

A standalone, portable development box: Proxmox VE 9.3 on an Intel NUC7i7BNH,
with one pfSense CE VM as the only guest on the outside network and one Kubuntu
26.04 VM for Claude Desktop, Claude Code and ESP-IDF behind it.

```
outside network ── USB NIC ── vmbr0 (no host IP) ── pfSense ── vmbr1 (LAN 10.100.0.0/24)
                                                                 ├─ host 10.100.0.2
                                                                 ├─ Kubuntu VM (DHCP)
                                                                 └─ onboard port: laptop, Pi, AP
```

## Contents

| Path | What |
| --- | --- |
| [`docs/plan.md`](docs/plan.md) | The plan: hardware, network, budget, encryption, backups, build steps |
| [`docs/pfsense.md`](docs/pfsense.md) | pfSense VM settings and the config that keeps DNS reliable |
| [`scripts/diagnose-network.sh`](scripts/diagnose-network.sh) | Read-only check of the host for the known network and DNS faults |
| [`scripts/host-network.sh`](scripts/host-network.sh) | Writes the host's `/etc/network/interfaces` (prints it unless `--apply`) |
| [`tests/test-host-network.sh`](tests/test-host-network.sh) | Checks the generated network file |

The Kubuntu VM and its tools come from two existing repos:

- [`solchjg/lubuntu-proxmox-vm-install`](https://github.com/solchjg/lubuntu-proxmox-vm-install)
  builds the VM (`lubuntu-vm.sh`; a Kubuntu flavor option is planned there).
- [`solchjg/claude-code-install-scripts`](https://github.com/solchjg/claude-code-install-scripts)
  provisions it (`Claude_Code_Lubuntu_Deployer.sh` runs on Kubuntu 26.04 with one warning).

## Quick start on the Proxmox host

```bash
git clone https://github.com/solchjg/proxmox-devbox.git && cd proxmox-devbox
bash scripts/diagnose-network.sh              # read-only; look for WARN lines
bash scripts/host-network.sh --pfsense 500    # dry run: prints the files and the plan
bash scripts/host-network.sh --pfsense 500 --apply
```

The first `--apply` gives pfSense a LAN NIC on `vmbr1` and stops: assign it in
pfSense (Interfaces > Assignments, LAN 10.100.0.1/24, DHCP server on), then run
the same command again. The second run checks that 10.100.0.1 answers, backs up
and rewrites `/etc/network/interfaces` and `/etc/resolv.conf`, and reloads the
network. Run it from the console or a machine on the LAN port. It also lists VM
NICs on bridges that no longer exist, with the `qm set` that fixes each.

### Development mode: Proxmox on the WAN side

While the box sits on the home LAN, keep the host reachable there:

```bash
bash scripts/host-network.sh --pfsense 500 \
     --wan-ip 192.168.2.242/24 --wan-gateway 192.168.2.1 --dns 192.168.2.237 --apply
```

The host keeps 192.168.2.242 on `vmbr0` (a static address, which Proxmox GUI edits
keep; `--wan-dhcp` works too, but a GUI network edit turns DHCP off again), routes
and resolves on the home LAN, and still has 10.100.0.2 on `vmbr1`, without a
gateway there. pfSense, Kubuntu and the LAN are unchanged. A DHCP reservation for
the adapter's MAC on the home router keeps .242 free. Before travelling, rerun
without the `--wan-*` options so the host disappears from the outside network.

In travel mode `vmbr0` gets no host address on purpose, so the Proxmox GUI can edit the network
without breaking anything: the host reaches the internet through pfSense.

## Checks

```bash
shellcheck scripts/*.sh tests/*.sh
bash tests/test-host-network.sh
```

CI runs both on every push.

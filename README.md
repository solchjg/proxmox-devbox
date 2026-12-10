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
bash scripts/diagnose-network.sh            # read-only; look for WARN lines
bash scripts/host-network.sh                # review the file it would write
bash scripts/host-network.sh --apply        # from the console or the LAN side
```

`--apply` backs up the current file first. Run it from the console or a machine on
the LAN port: it removes the host's address from the WAN bridge.

## Checks

```bash
shellcheck scripts/*.sh tests/*.sh
bash tests/test-host-network.sh
```

CI runs both on every push.

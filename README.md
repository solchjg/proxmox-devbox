# proxmox-devbox

Build a portable development box: Proxmox VE 9 on a mini PC, with a pfSense CE
VM as the only guest on the outside network and a Kubuntu 26.04 VM for Claude
Desktop, Claude Code and embedded work behind it. Plug it into home, a hotel or
a phone hotspot, and everything behind pfSense works the same.

```
outside network ── USB NIC ── vmbr0 (no host IP) ── pfSense ── vmbr1 (LAN 10.100.0.0/24)
                                                                 ├─ host 10.100.0.2
                                                                 ├─ Kubuntu VM (DHCP)
                                                                 └─ onboard port: laptop, Pi, AP
```

## Build it

The [build guide](docs/build.md) goes from a bare mini PC to a working box:

1. Install Proxmox VE on the onboard port.
2. Clone this repo on the host.
3. Name the ports (`pin-nics.sh`), run `host-network.sh` in development mode, and move the home network to the USB adapter.
4. Create and set up pfSense (`create-pfsense-vm.sh`, then [`pfsense.md`](docs/pfsense.md)).
5. Build the Kubuntu VM on `vmbr1` and set up its dev tools.
6. Switch to travel mode.

## Development and travel modes

| | Development | Travel |
| --- | --- | --- |
| Host on the outside network | yes, e.g. 192.168.1.50 | no |
| Host's route and DNS | outside network | pfSense |
| Proxmox UI | from the outside network | from the LAN port, `https://10.100.0.2:8006` |
| Use on | your own trusted network, while building | any network |

Switch with `scripts/host-network.sh`: with the `--wan-ip` options for
development mode, or without them for travel mode. pfSense and the VMs behind
it are the same in both modes.

## Contents

| Path | What |
| --- | --- |
| [`docs/build.md`](docs/build.md) | Step-by-step build, and troubleshooting |
| [`docs/examples.md`](docs/examples.md) | A worked example: the commands and files for development and travel mode with `nic0`/`nic1`/`nic2` |
| [`docs/design.md`](docs/design.md) | Goals, hardware, network layout and guest sizing |
| [`docs/pfsense.md`](docs/pfsense.md) | Installing pfSense and the settings that keep DNS reliable |
| [`scripts/pin-nics.sh`](scripts/pin-nics.sh) | Names the ports `nic0` (LAN), `nic1` (WAN) and `nic2` (DMZ), the same on every box (prints the commands unless `--apply`) |
| [`scripts/host-network.sh`](scripts/host-network.sh) | Writes the host's `/etc/network/interfaces` (prints it unless `--apply`) |
| [`scripts/create-pfsense-vm.sh`](scripts/create-pfsense-vm.sh) | Creates the pfSense VM with its WAN and LAN NICs (prints the command unless `--apply`) |
| [`scripts/diagnose-network.sh`](scripts/diagnose-network.sh) | Read-only check of the host for common network and DNS faults |
| [`tests/`](tests) | Checks of the scripts' output and options, without a Proxmox host |

The dev VM comes from two companion repos:

- [`ubuntu-proxmox-vm-install`](https://github.com/solchjg/ubuntu-proxmox-vm-install)
  builds an Ubuntu, Lubuntu or Kubuntu 26.04 VM from the Ubuntu cloud image.
- [`claude-code-install-scripts`](https://github.com/solchjg/claude-code-install-scripts)
  sets up Claude Code, Claude Desktop and the dev tools in it.

## Checks

```bash
shellcheck scripts/*.sh tests/*.sh
for t in tests/test-*.sh; do bash "$t"; done
```

CI runs both on every push.

## License

[MIT](LICENSE)

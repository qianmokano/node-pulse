# NodePulse

[![CI](https://github.com/qianmokano/node-pulse/actions/workflows/ci.yml/badge.svg)](https://github.com/qianmokano/node-pulse/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

Keep an eye on your remote machines from the macOS menu bar. NodePulse is a native SwiftUI app that
streams live metrics from `pulse-agent`, a small Rust daemon running on each Linux or macOS machine.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/nodes-en-dark.webp">
    <img src="docs/images/nodes-en-light.webp" width="32%" alt="Node list in the menu bar panel">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/overview-en-dark.webp">
    <img src="docs/images/overview-en-light.webp" width="32%" alt="Node details with CPU and memory charts">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/docker-en-dark.webp">
    <img src="docs/images/docker-en-light.webp" width="32%" alt="Docker containers of a node">
  </picture>
</p>

## Features

- CPU, memory, disk, network, temperature and power at a glance, with charts of the last few minutes
- Detail tabs for GPU and sensors, Docker containers, and top processes
- Connects over Tailscale, a LAN address, or an SSH tunnel managed by the app
- Finds nodes from your Tailscale peers
- Alerts for high CPU, a nearly full disk, and unhealthy containers
- Automatic updates powered by Sparkle, with manual checks in Settings
- Tokens are stored in the macOS Keychain

The app is available in English, Simplified Chinese and Traditional Chinese. It follows the system language
unless you choose another one in Settings.

## Requirements

| Component | Requirement |
|---|---|
| App | macOS 27 or later on Apple Silicon; Xcode 27 or its command line tools only to build it yourself |
| Agent | Linux with systemd, or macOS on Apple Silicon; stable Rust to build |

The app is available as a signed and notarized download. The agent is built from source.

## Install

### 1. Agent, on each machine you want to monitor

```sh
git clone https://github.com/qianmokano/node-pulse.git
cd node-pulse/agent
cargo build --release
```

On macOS (installs a LaunchAgent, no root needed; it runs only while that user is logged in to the
desktop, so turn on automatic login on a Mac without a screen):

```sh
./deploy/launchd/install-macos.sh target/release/pulse-agent
```

On Linux (installs a systemd service running as a dedicated `pulse-agent` user):

```sh
sudo ./deploy/systemd/install-linux.sh target/release/pulse-agent
```

The installer generates a random token on first install and keeps an existing configuration on
upgrade. You will need the `token` value from the configuration file when adding the node:

- macOS: `~/.config/pulse-agent/config.toml`
- Linux: `/etc/pulse-agent/config.toml`

If Docker is installed, the Linux installer adds `pulse-agent` to the `docker` group so it can read
container status. That group is equivalent to root access on the machine. If you do not need container
metrics, install without it; this also revokes the access of an existing installation, and later upgrades
keep the choice (`PULSE_DOCKER=1` turns it back on):

```sh
sudo PULSE_DOCKER=0 ./deploy/systemd/install-linux.sh target/release/pulse-agent
```

### 2. App, on your Mac

1. Download `NodePulse-<version>.zip` from the
   [latest release](https://github.com/qianmokano/node-pulse/releases/latest) and unzip it.
2. Move `NodePulse.app` to your Applications folder and open it. It appears in the menu bar, not in the
   Dock.
3. Open Settings from the menu bar panel and add a node with its token and one of these connections:

| Connection | Address to enter | Needs |
|---|---|---|
| Tailscale | Tailscale IP or MagicDNS name | Tailscale on both machines. You can also import nodes from your Tailscale peers. |
| Direct | URL, such as `http://192.168.1.10:9199` | An agent that listens on that address, see [LAN access](#lan-access) |
| SSH tunnel | SSH host, or an alias from `~/.ssh/config` | Key-based login that works without a prompt. Connect once in a terminal first to accept the host key. |

To build the app yourself instead:

```sh
cd node-pulse/macos
./scripts/package-app.sh
open dist/NodePulse.app
```

A self-built app is signed ad hoc, so macOS may ask for Keychain access again after each rebuild.

## Configuration

Edit the configuration file shown above, then [restart the agent](#managing-the-agent). For a commented
example, run `~/.local/bin/pulse-agent print-config` on macOS or `pulse-agent print-config` on Linux. To
check your changes first, run `pulse-agent check-config --config <file>` in the same way. The main options are:

| Option | Default | Description |
|---|---|---|
| `listen` | `auto-tailscale` | Tailscale IP plus `127.0.0.1`. Without Tailscale only `127.0.0.1`, until Tailscale comes up. Also accepts `address:port`. |
| `port` | `9199` | Port used with `auto-tailscale` |
| `token` | required | Bearer token, at least 16 characters |
| `allow_all_interfaces` | `false` | Must be `true` to listen on `0.0.0.0` or `[::]` |
| `fast_interval_secs` | `2` | CPU, memory, network, GPU, temperature and power |
| `slow_interval_secs` | `5` | Disks, containers and processes |
| `docker_socket` | auto-detected | Docker Unix socket path |

### LAN access

By default the agent cannot be reached from the LAN. Set `listen` to the machine's own LAN address, and
give the machine a fixed IP so that the address stays valid:

```toml
listen = "192.168.1.10:9199"
```

The agent then listens on that address only, so Tailscale and SSH tunnel connections to it stop working.
The token and metrics cross the LAN unencrypted, so do this only on a network you trust.

## Managing the agent

| | macOS | Linux |
|---|---|---|
| Restart | `launchctl kickstart -k gui/$(id -u)/com.kano.pulse-agent` | `sudo systemctl restart pulse-agent` |
| Logs | `~/Library/Logs/pulse-agent/` | `journalctl -u pulse-agent` |

**Upgrade:** the app updates itself, but the agent does not. In your clone of the repository, run
`git pull`, then build and run the installer again as in [Install](#install). Your configuration is kept.

**Uninstall on macOS:**

```sh
launchctl bootout gui/$(id -u)/com.kano.pulse-agent
rm ~/Library/LaunchAgents/com.kano.pulse-agent.plist ~/.local/bin/pulse-agent
rm -r ~/.config/pulse-agent ~/Library/Logs/pulse-agent
```

**Uninstall on Linux:**

```sh
sudo systemctl disable --now pulse-agent
sudo rm /etc/systemd/system/pulse-agent.service /usr/local/bin/pulse-agent
sudo rm -r /etc/pulse-agent
sudo systemctl daemon-reload
sudo userdel pulse-agent
```

## Security

The agent speaks plain HTTP. Use it over Tailscale or an SSH tunnel, or directly on a LAN you trust, and do
not expose its port to the internet. All endpoints except `/v1/health` require the token. See [SECURITY.md](SECURITY.md).

## Metric availability

- **Power on Apple Silicon** is the draw of the whole machine, read from undocumented system sensors
  that a macOS update could change. CPU and Neural Engine power appear only when macOS refreshes
  those counters often enough, so they are hidden on many machines.
- **GPU on Linux** supports NVIDIA only and needs `nvidia-smi`.
- **Intel Macs** report no GPU, temperature or power metrics.

## Repository layout

- `agent/`: the Rust daemon and its installers
- `macos/`: the SwiftUI app
- `protocol/`: JSON schema, checked by the agent tests, and fixtures shared by both test suites

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)

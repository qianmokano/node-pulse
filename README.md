# NodePulse

[![CI](https://github.com/qianmokano/node-pulse/actions/workflows/ci.yml/badge.svg)](https://github.com/qianmokano/node-pulse/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

Keep an eye on your remote machines from the macOS menu bar. NodePulse is a native SwiftUI app that
streams live metrics from `pulse-agent`, a small Rust daemon running on each Linux or macOS machine.

## Features

- CPU, memory, disk, network, temperature and power at a glance, with charts of the last few minutes
- Detail tabs for GPU and sensors, Docker containers, and top processes
- Connects over Tailscale, a LAN address, or an SSH tunnel managed by the app
- Finds nodes from your Tailscale peers
- Alerts for high CPU, a nearly full disk, and unhealthy containers
- One-click SSH in your default terminal
- Automatic updates powered by Sparkle, with manual checks in Settings
- Tokens are stored in the macOS Keychain

The app interface is currently in Simplified Chinese only.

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
container status. That group is equivalent to root access on the machine; remove the user from it if
you do not need container metrics.

### 2. App, on your Mac

1. Download `NodePulse-<version>.zip` from the
   [latest release](https://github.com/qianmokano/node-pulse/releases/latest) and unzip it.
2. Move `NodePulse.app` to your Applications folder and open it. It appears in the menu bar, not in the
   Dock.
3. Open Settings from the menu bar panel and add a node with its address and token.

To build the app yourself instead:

```sh
cd node-pulse/macos
./scripts/package-app.sh
open dist/NodePulse.app
```

A self-built app is signed ad hoc, so macOS may ask for Keychain access again after each rebuild.

## Configuration

Run `pulse-agent print-config` for a commented example. The main options are:

| Option | Default | Description |
|---|---|---|
| `listen` | `auto-tailscale` | Tailscale IP plus `127.0.0.1`. Without Tailscale only `127.0.0.1`, until Tailscale comes up. Also accepts `address:port`. |
| `port` | `9199` | Port used with `auto-tailscale` |
| `token` | required | Bearer token, at least 16 characters |
| `allow_all_interfaces` | `false` | Must be `true` to listen on `0.0.0.0` or `[::]` |
| `fast_interval_secs` | `2` | CPU, memory, network, GPU, temperature and power |
| `slow_interval_secs` | `5` | Disks, containers and processes |
| `docker_socket` | auto-detected | Docker Unix socket path |

## Security

The agent speaks plain HTTP. Use it over Tailscale or an SSH tunnel, and do not expose its port to the
internet. All endpoints except `/v1/health` require the token. See [SECURITY.md](SECURITY.md).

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

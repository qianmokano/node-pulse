# NodePulse

A lightweight macOS menu bar remote machine monitor powered by a native SwiftUI client and a low-overhead Rust telemetry daemon (`pulse-agent`).

## Architecture

- **`protocol/`**: Versioned JSON telemetry contract (`v1`) and golden fixtures shared across Rust and Swift tests.
- **`agent/`**: Lightweight Rust daemon (`pulse-agent`) running on Linux and macOS (including Apple Silicon). By default it binds to the local Tailscale IP (`100.64.0.0/10`) and to `127.0.0.1` (for SSH tunnel forwarding), or only to `127.0.0.1` when Tailscale is not detected, with constant-time Bearer token auth and SSE streaming.
- **`macos/`**: Native Swift 6 + SwiftUI menu bar app (`NodePulse.app`) with multi-node glanceable cards, 15-minute sparklines, GPU/Thermal/Docker/Top-Process detail tabs, Tailscale peer discovery, managed SSH tunnels, Keychain token storage, and one-click SSH via iTerm2.

## Quick Start

### 1. Run `pulse-agent` locally

```sh
cd agent
cargo run -- token-gen
PULSE_TOKEN="<your-token>" cargo run -- run --listen 127.0.0.1:9199
```

### 2. Build and run `NodePulse` on macOS

```sh
cd macos
swift test
./scripts/package-app.sh
open dist/NodePulse.app
```

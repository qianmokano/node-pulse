# Security

## Reporting a vulnerability

Please do not open a public issue. Use **Report a vulnerability** on the repository's
[Security tab](https://github.com/qianmokano/node-pulse/security) and include the affected version and
the steps to reproduce it. Fixes are made on the latest version only.

## What to know before deploying

- The agent serves plain HTTP. Tailscale or an SSH tunnel must provide encryption.
- By default the agent listens only on the Tailscale IP and `127.0.0.1`. Listening on all interfaces
  requires `allow_all_interfaces = true` and should be paired with a firewall.
- Anyone with the token can read host details, container names, and process command lines, which may
  themselves contain secrets.
- `/v1/health` is public and reveals the agent version.
- On Linux the installer adds the agent user to the `docker` group when that group exists. Membership
  is equivalent to root access. Install with `PULSE_DOCKER=0` to prevent this.

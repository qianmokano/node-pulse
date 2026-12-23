# Changelog

The agent and the app are versioned separately.

## App (unreleased)

- Added an app icon and a matching menu bar and panel icon.
- SSH now opens in the system's default terminal unless you pick one in Settings. Added Otty.
- The panel now fits its content. Quit moved from the footer to the gear menu.
- Normal metrics are now neutral, so only high values stand out in orange or red.
- The CPU chart on each card is labeled and scales to its recent peak.
- Fixed the SSH button failing with a syntax error when iTerm2 is installed as `iTerm.app`.
- Error messages no longer show a green check mark, and stay visible longer.

## Agent 0.1.2

- Fixed metrics staying frozen at the values collected when the agent started.
- Added live whole-machine power on Apple Silicon.
- CPU and Neural Engine power are hidden when macOS does not refresh them often enough, instead of
  showing 0 W.
- Fixed GPU power being counted twice on some chips.

## Agent 0.1.1

- `auto-tailscale` now also listens on `127.0.0.1`, for SSH tunnels.
- The agent now stops promptly while clients are connected.

## App 0.1.0

- Initial version, together with agent 0.1.0.

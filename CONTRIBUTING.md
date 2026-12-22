# Contributing

Bug reports and pull requests are welcome, in English or Chinese. For larger changes, please open an
issue first so we can agree on the approach.

## Checks

Run the checks for the part you changed. CI runs the same ones.

```sh
cd agent
make check
make test
```

```sh
cd macos
swift test
```

The app needs macOS 27 and Xcode 27. The agent builds on Linux and macOS.

## Changing the protocol

The agent and the app may run different versions, so only add optional fields to `v1`. Update these
together:

- `protocol/schema-v1.json` and `protocol/fixtures/`
- `agent/src/model.rs`
- `macos/Sources/NodePulseCore/Models/TelemetrySnapshot.swift`

## Pull requests

- Keep each pull request to one topic, and add a test for bug fixes where possible.
- Use a short commit prefix such as `feat:`, `fix:` or `docs:`.
- Add user-visible changes to `CHANGELOG.md`.
- Do not include real hostnames, IP addresses or tokens in code, fixtures or screenshots. Use
  `192.0.2.x`, `203.0.113.x` or made-up names.

Contributions are licensed under the [MIT License](LICENSE).

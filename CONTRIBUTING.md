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

## Releasing the app

Maintainers only. The [Release app](.github/workflows/release-app.yml) workflow signs the app with a
Developer ID certificate, notarizes it and publishes a GitHub release. It needs these repository
secrets:

| Secret | Value |
|---|---|
| `MACOS_CERTIFICATE_P12` | Developer ID Application certificate and key, exported as `.p12` and base64 encoded |
| `MACOS_CERTIFICATE_PASSWORD` | Password of the `.p12` file |
| `NOTARY_KEY_P8` | Contents of an App Store Connect team API key (`.p8`) |
| `NOTARY_KEY_ID` | Key ID of that API key |
| `NOTARY_ISSUER_ID` | Issuer ID shown above the list of API keys |

1. Set `CFBundleShortVersionString` in `macos/Resources/Info.plist.template`, increase
   `CFBundleVersion`, and update `CHANGELOG.md`.
2. Run the workflow manually from the Actions tab. This signs and notarizes the app but only stores it
   as a workflow artifact.
3. Push a matching tag, such as `app-v0.1.0`, to publish the release.

Contributions are licensed under the [MIT License](LICENSE).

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

## Changing the app icon

Edit `macos/Resources/AppIcon.icon` in Icon Composer, run `macos/scripts/build-icon.sh`, and commit the
updated files in `macos/Resources/Compiled/`. If the shape changes, update `NodePulseMark.swift` too.

## Pull requests

- Keep each pull request to one topic, and add a test for bug fixes where possible.
- Use a short commit prefix such as `feat:`, `fix:` or `docs:`.
- Add user-visible changes to `CHANGELOG.md`.
- Do not include real hostnames, IP addresses or tokens in code, fixtures or screenshots. Use
  `192.0.2.x`, `203.0.113.x` or made-up names.

## Releasing the app

Maintainers only. Releases are built on a maintainer's Mac, because GitHub's macOS 27 runners are often
unavailable. You need:

- A Developer ID Application certificate in your keychain
- An App Store Connect team API key, saved once under the profile name the script expects:

  ```sh
  xcrun notarytool store-credentials nodepulse-notary --key AuthKey_ID.p8 --key-id ID --issuer ISSUER_ID
  ```

1. Set `CFBundleShortVersionString` in `macos/Resources/Info.plist.template`, increase
   `CFBundleVersion`, and update `CHANGELOG.md`. Push the change to `main`.
2. Run `macos/scripts/release-app.sh` to sign and notarize the app without publishing it.
3. Run `macos/scripts/release-app.sh --publish` to build it again and create the GitHub release.

Contributions are licensed under the [MIT License](LICENSE).

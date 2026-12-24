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

## Changing app text

The app is available in Simplified Chinese, Traditional Chinese and English. The Simplified Chinese text
in the source code is the key; the translations are in `macos/Resources/Localizable.xcstrings`, which you
can edit in Xcode.

- SwiftUI localizes literals passed to views such as `Text("…")`. Anywhere a `String` is expected, write
  `String(localized: "…")`.
- Add every new text to the catalog in all three languages. `swift test` fails if one is missing.
- `swift run` always shows Simplified Chinese. To see a translation, run `./scripts/package-app.sh`, open
  `dist/NodePulse.app` and choose the language in Settings.
- To add a language, also add it to `LanguageController.supported` and to `LocalizationTests`.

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
- A Sparkle EdDSA signing key in your login keychain. Generate it once after building the app:

  ```sh
  cd macos
  swift build
  ./.build/artifacts/sparkle/Sparkle/bin/generate_keys
  ```

  Put the printed public key into `SUPublicEDKey` in `macos/Resources/Info.plist.template`.
  Keep the private key in the keychain and never commit or export it.

1. Set `CFBundleShortVersionString` in `macos/Resources/Info.plist.template`, increase
   `CFBundleVersion`, and update `CHANGELOG.md`. Push the change to `main`.
2. Run `macos/scripts/release-app.sh` to sign and notarize the app without publishing it.
3. Run `macos/scripts/release-app.sh --publish` to build it again and create the GitHub release.

The app updates itself with [Sparkle](https://sparkle-project.org). It reads
`https://github.com/qianmokano/node-pulse/releases/latest/download/appcast.xml`, so every release
uploads an `appcast.xml` generated from `macos/build/sparkle/`. That folder keeps the archives used to
build the feed and is not committed. `CFBundleVersion` must increase with each release for Sparkle to
offer the update.

Contributions are licensed under the [MIT License](LICENSE).

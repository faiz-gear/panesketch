# Sparkle update integration

PaneSketch uses Sparkle 2.11.0 in the app-only `PaneSketchUpdateInfrastructure` target. The Application target owns a framework-neutral update settings port. CLI and test-host targets do not load Sparkle.

## Runtime behavior

- A release package may set `PANESKETCH_SPARKLE_FEED_URL` and `PANESKETCH_SPARKLE_PUBLIC_ED_KEY` together. Supplying only one is a packaging error.
- The feed must use HTTPS and the Base64 EdDSA public key must decode to exactly 32 bytes. The app composition root fails closed when either setting is absent or invalid. In that case it injects an unavailable implementation and does not construct a Sparkle controller.
- The controller is created with `startingUpdater: false`. It starts only after the user turns on automatic checks or selects Check for Updates. Automatic checks are explicitly off by default in the app bundle.
- Configured release packages require signed appcast metadata and a matching app bundle identifier. `SUPublicEDKey` separately verifies the signed update archive. Neither a TLS feed nor an appcast signature replaces archive signature verification.
- Update requests include ordinary network metadata such as the request IP address. PaneSketch adds no window title, process identity, display topology or workspace data to an update request.
- Offline window management and layout files remain available without an update feed.

## Local candidate status

The current local package has no production feed URL or update key. Its settings show updates as unavailable. This is deliberate and does not count as V09 update-chain validation. Do not invent a production endpoint or key to make the UI appear active.

The package embeds the complete signed `Sparkle.framework`, including its version symlinks and XPC services, under `Contents/Frameworks`. It records the framework hash in the build manifest and includes Sparkle's MIT license notice. Release checks inspect `otool -L`, app runpaths, the CLI helper's load commands and the embedded framework signature.

## Test and production separation

Any future local update-chain test must use a separate bundle identifier, HTTPS test feed, test-only EdDSA key, test archive and isolated signing identity. Keep the test private key outside source control and keep production feed/key material out of CI pull-request jobs, ordinary tests and screenshots. Test evidence must cover valid signatures, wrong keys, changed signed metadata, a modified archive and bundle-identifier mismatch. A test key cannot be used by the production bundle.

Production Developer ID signing, notarization, Gatekeeper, clean upgrade, uninstall and production-key update validation remain separate V09 checks. The locally self-signed package proves only its local bundle and DMG structure.

## Dependency pin

SwiftPM pins the official `Sparkle` package to tag 2.11.0 in `Package.swift` and `Package.resolved`. The upstream binary package checksum is `f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15`. Sparkle is MIT licensed. See [Dependencies](../docs/DEPENDENCIES.md).

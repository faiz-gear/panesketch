# Third-party dependency inventory

| Dependency | Version | Purpose | License | Integrity source |
|---|---:|---|---|---|
| Sparkle | 2.11.0 | Optional, user-controlled signed software updates in the macOS app only | MIT | Official SPM release ZIP checksum and exact SwiftPM tag/revision |

The exact package pin and revision are in `Package.swift` and `Package.resolved`. The official Sparkle SPM binary ZIP SHA-256 is `f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15`. The release package includes the upstream `LICENSE` as `Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt` and records the embedded framework tree hash in `artifacts/release/build-manifest.json`.

Sparkle is an app-only dependency. PaneSketchDomain, Application, Presentation, CLI, WindowTestHost and mutation-lock helper targets do not import it. `make release-check` confirms the app has the expected framework load command and runpath and that the packaged CLI has no Sparkle load command.

No other third-party Swift package is currently declared. Xcode, Swift, macOS SDK and command-line tools are development toolchain dependencies and are recorded by bootstrap evidence.

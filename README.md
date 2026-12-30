# PaneSketch

**Draw a layout. Restore it in a keystroke.**

PaneSketch is a local-first macOS window-layout editor for people who work across many windows. It turns a saved arrangement into an explicit, reviewable plan, previews the impact, confirms the target, moves one window at a time, reads the result back, and keeps a guarded undo path.

![PaneSketch layout editor](Tests/Fixtures/VisualBaselines/macos-27.2.1-arm64/editor-en-light.png)

The project is built with Swift 6, SwiftUI, AppKit, and public Accessibility APIs. It includes a desktop app, a CLI helper, and a controlled window-test host. PaneSketch stores layouts locally and does not require an account or telemetry service.

## Get started

### Download the latest build

- [Download PaneSketch 1.0.0 RC 1](https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-1.0.0-self-signed-local.dmg)
- [Browse all releases](https://github.com/faiz-gear/panesketch/releases)
- [Read the release evidence](docs/RELEASE_EVIDENCE.md)

The release includes a DMG, an app ZIP, a public signing certificate, and SHA-256 checksums. This candidate is signed with a free, locally generated self-signed certificate. macOS does not trust that certificate by default. It is not an Apple Developer ID signature and is not notarized.

### Install and grant access

1. Download the DMG from the release page and drag `PaneSketch.app` to Applications.
2. Open the app from Finder. Because the certificate is self-signed and not trusted by default, the first launch may require Finder's **Open** action.
3. In **System Settings → Privacy & Security → Accessibility**, enable PaneSketch.
4. Choose a target window, select a snap area, inspect the preview, and confirm the move.
5. Keep the app open while you try a saved layout or workspace. The first move is deliberately reversible.

If macOS reports that the package cannot be verified, inspect the downloaded checksum and package source before opening it. The project does not recommend disabling Gatekeeper globally. The public certificate in the release lets you inspect the signing identity. It does not establish Apple trust.

### Build from source

Build a local candidate with `make self-signed-dmg`. The command creates a temporary signing identity and verifies the generated package on this Mac.


~~~sh
git clone https://github.com/faiz-gear/panesketch.git
cd panesketch
make bootstrap
make build-release
make self-signed-dmg
~~~

The generated app and DMG are written to `artifacts/release/`. Run the local checks before packaging:

~~~sh
make lint
make architecture-check
make test
make integration-test
make presentation-test
make cli-smoke-test
make verify
~~~

`make verify` keeps blocked and not-run criteria visible. It does not convert missing desktop evidence into a pass.

## What PaneSketch does

### Safe single-window moves

PaneSketch creates a plan before changing a window. A preview shows the expected impact. Confirmation is tied to that plan. The command revalidates the target, performs one move, reads the geometry back, and records enough information for a guarded undo. A later user move is preserved instead of being overwritten by undo.

### Snap actions and custom zones

Built-in snap actions cover common halves, thirds, and corners. Settings can store display-scoped custom zones with percentage-based trigger and destination rectangles. A modifier-drag selector previews the destination and submits only after mouse-up. Keyboard selection is available when keyboard observation is enabled.

### Layout editor and workspaces

The editor stores named layouts and workspaces, supports layout-only JSON import and export, and keeps display and window matching data explicit. Tiling and Hybrid policies are represented in the domain model and can reflow a compatible workspace. A layout import never applies a window move by itself.

### CLI and automation

The packaged app includes the `panesketch` helper at `PaneSketch.app/Contents/Helpers/panesketch`.

~~~sh
PaneSketch.app/Contents/Helpers/panesketch --help
PaneSketch.app/Contents/Helpers/panesketch config check
PaneSketch.app/Contents/Helpers/panesketch layouts list
PaneSketch.app/Contents/Helpers/panesketch layouts export --id <layout-id> --output layout.json
PaneSketch.app/Contents/Helpers/panesketch layouts import --input layout.json
~~~

The registered `panesketch://preview/layout/<id>` and `panesketch://preview/workspace/<id>` actions open an impact preview. They do not apply a layout directly.

## Privacy and permissions

Window discovery and geometry writes use the macOS Accessibility permission. PaneSketch does not request Screen Recording permission for its core window path. Layouts and workspaces stay on the local machine. There is no account, advertising, or telemetry implementation.

Window behavior depends on the target application's Accessibility implementation. PaneSketch skips non-standard windows, asks for a choice when identity is ambiguous, revalidates plans, reads the resulting geometry, and preserves undo conflicts.

## Project status

This repository is an actively verified engineering candidate. Unit, integration, presentation, CLI, architecture, lint, packaging, and snapshot checks are recorded under `artifacts/`. Native desktop evidence is kept separate from fixture-based checks. Any criterion that could not be observed on the current host remains `BLOCKED` or `NOT_RUN` in the acceptance index.

Known limitations include the following areas:

- Native cross-application Accessibility behavior depends on the host and the target applications.
- App Intents and URL preview discovery still need packaged-install verification.
- Full multi-display restoration, VoiceOver review, long-running performance capture, and production update feeds require dedicated evidence.
- The local release is not notarized. Sparkle is included behind an app-only port, but this candidate has no production feed or update key.
- The local verification harness is intentionally isolated from the user's existing windows.

See the [acceptance index](docs/acceptance-index.csv) for the current status and evidence paths.

## Repository guide

- [Architecture](docs/ARCHITECTURE.md)
- [Contributing](docs/CONTRIBUTING.md)
- [Roadmap and evidence](docs/ROADMAP.md)
- [Release evidence](docs/RELEASE_EVIDENCE.md)
- [Signing](distribution/SIGNING.md)
- [Sparkle status](distribution/SPARKLE.md)
- [Third-party dependencies](docs/DEPENDENCIES.md)
- [Product and verification contracts](docs/brief/)

## Contributing

Start with the contracts in docs/brief/, then run the focused tests for the layer you change. Keep domain decisions independent of AppKit and SwiftUI. Add evidence for new behavior and leave unavailable external observations marked as blocked. See [CONTRIBUTING.md](docs/CONTRIBUTING.md) for the review checklist.

## License

PaneSketch is released under the [MIT License](LICENSE).

If PaneSketch is useful to you, star the repository, share a reproducible issue, and include the output directory from the relevant verification run. That makes the next release safer for everyone.


The PaneSketch 1.0.0 candidate uses a free, locally generated self-signed certificate. The certificate is not trusted by default, is not an Apple Developer ID identity, and the package is not notarized. Gatekeeper acceptance, clean installation, and upgrade validation remain unverified.

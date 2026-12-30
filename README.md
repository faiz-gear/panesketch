# PaneSketch

**Draw your layout. Restore it in a keystroke.**

PaneSketch is a local-first macOS window-layout editor and workspace prototype for developers and people who work with many windows. It targets macOS 14 or later, uses Swift 6, SwiftUI, AppKit and public Accessibility APIs, and is licensed under MIT.

The current tree builds a menu-bar app, a command-line executable and a controlled window-test host. Layout geometry, window matching, preview plans, read-back checks, guarded undo, versioned local storage, layout-only JSON import/export, safe URL preview actions, and English / Simplified Chinese resources have automated tests. Some v1.0 contract features and all real-desktop release gates remain incomplete. This repository must not be represented as a fully verified v1.0 release yet.

Before applying a batch plan, the editor requires a separate acknowledgement tied to the current plan. Replacing or invalidating that plan clears the acknowledgement. This is an explicit user confirmation gate and does not claim that each impact row was read.

## Build and inspect

Run make bootstrap, make lint, make architecture-check, make build-debug, make build-release, make test, make integration-test, make presentation-test, and make cli-smoke-test for local checks. Logs and JSON results are written under artifacts/<run-id>/. make verify exits non-zero when a required result fails, is blocked or has not run. See docs/brief/ for the complete product and verification contracts and docs/acceptance-index.csv for evidence links.

The local PaneSketch 1.0.0 candidate can be packaged with make app-bundle and make dmg under artifacts/release/. These packages are not signed or notarized, and have not passed Gatekeeper, clean-install or upgrade validation.

The external release-evidence input format and its trust boundary are documented in [English](docs/RELEASE_EVIDENCE.md) and [简体中文](docs/RELEASE_EVIDENCE.zh-Hans.md). JSON structure and hashes do not prove that a reported real-world action occurred.

The Layout inspector provides native Import and Export panels for layout-only JSON. A packaged app contains the CLI helper at PaneSketch.app/Contents/Helpers/panesketch. For an isolated development CLI smoke test, set PANESKETCH_CONFIG_PATH to a temporary file and run scripts/panesketch --help. The wrapper performs a Release build on first use.

## Privacy and permissions

Window discovery and geometry writes require Accessibility permission. PaneSketch does not request Screen Recording permission for its core window path. Layouts and workspaces are stored locally. There is no account, advertising or telemetry implementation. The app exposes PANESKETCH_CONFIG_PATH for isolated development configuration.

Window behavior depends on the target application's Accessibility implementation. PaneSketch skips non-standard windows, requests a choice when identity is ambiguous, revalidates plans, reads resulting geometry and preserves undo conflicts rather than overwriting a later user move.

## Snap gesture and custom zones

Settings can save display-scoped custom snap zones. Each zone has its own trigger rectangle and target rectangle, entered as percentages of the display usable area. Overlapping triggers on one display are rejected. During the configured modifier-drag, the pointer-adjacent selector previews the custom destination without writing the target window. Mouse-up submits it through the same single-window plan, readback and undo path used by the standard snap actions. Arrow keys can select the standard actions when keyboard observation is explicitly enabled.

This path is covered by local state-machine, persistence, command and model tests. Real Accessibility permission behavior, title-bar classification across third-party apps, pointer monitoring and physical multi-display interaction still need isolated native E2E validation.

## Current limitations

The CLI imports and exports layout-only JSON and reports custom snap-zone count during configuration checks. The registered panesketch://preview/layout/<id> and panesketch://preview/workspace/<id> actions only open an impact preview. Neither URL can apply a layout. App Intents for choosing a saved layout or workspace and opening that preview are implemented with tests. Their discovery and execution in a packaged install still need native V06 verification. Custom trigger regions and a pointer-adjacent modifier-drag selector are implemented locally, but their real gesture path has not been validated. Tiling and Hybrid have local policy and automatic reflow implementations, while complete mode behavior and hardware evidence remain open. Sparkle 2.11.0 is integrated behind an app-only port, with settings unavailable when the local bundle has no valid HTTPS feed and EdDSA public key. The current local package has no update endpoint or key, and no test update chain has been run. Trusted multi-display restore and parts of the automation contract remain incomplete. Native UI task automation and screenshots, VoiceOver and accessibility-setting validation, isolated cross-application E01-E12 tests, minimum-macOS testing, the prescribed performance suite and signed/notarized distribution are still outstanding. A live user desktop was not used as an E2E test surface.

## Development

- Architecture: docs/ARCHITECTURE.md
- Contributing: docs/CONTRIBUTING.md
- Roadmap and evidence: docs/ROADMAP.md
- Signing and notarization: distribution/SIGNING.md
- Sparkle status: distribution/SPARKLE.md
- Third-party dependencies: docs/DEPENDENCIES.md
- Product and verification contracts: docs/brief/

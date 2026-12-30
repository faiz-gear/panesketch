# PaneSketch 1.0.0 candidate · release notes draft

**State:** self-signed local candidate. Do not publish these notes as a completed release.

PaneSketch explores a local-first workflow for editing window layouts, previewing affected windows and restoring saved workspaces. The candidate includes a Swift 6 modular application, CLI helper, validated layout-only JSON transfer, allowlisted URL preview actions, App Intents for saved layouts and workspaces, configuration migration and guarded undo.

## Included in this candidate

- Layout presets, proportional split editing, save, undo and redo.
- Per-window preview results with an explicit acknowledgement before applying a batch plan.
- Accessibility window discovery and guarded geometry writes through the Application command path.
- Safe undo recovery, topology invalidation and ambiguity selection.
- Local CLI, URL Scheme, Shortcuts adapters and bilingual English / Simplified Chinese resources.
- Locally built .app and compressed DMG packaging scripts with manifest and content checks.

## Known limitations

- Modifier-drag selection, custom trigger/target previews, keyboard cancellation and release-to-commit are implemented in the local state machine and covered by tests. Native cross-application pointer behavior remains unverified.
- Tiling and Hybrid automatic reflow with exclusions are implemented locally and covered by tests. Per-display defaults, topology settling and the full trusted multi-display workspace model remain incomplete.
- App Intents metadata is packaged and compile-tested, but Shortcuts discovery and task completion have not been tested in a native installed session.
- Native E01–E12 desktop tests, VoiceOver, accessibility settings, performance samples and 15-second real demonstration remain NOT_RUN.
- Sparkle 2.11.0 is integrated behind an app-only port with opt-in checks. The local package has no feed or public key, and a signed test update chain has not been run. Signed distribution, notarization, Gatekeeper acceptance and isolated install/upgrade/uninstall remain incomplete.

## Candidate materials

The package is created under artifacts/release/ and uses a free, locally generated self-signed certificate. It is not signed by Apple Developer ID, is not notarized, and has no public download URL or release checksum. The public release provides a DMG, app ZIP, public certificate, and checksums. Gatekeeper trust, notarization, clean installation, and upgrade validation remain incomplete. See distribution/SIGNING.md, distribution/SPARKLE.md, and docs/acceptance-index.csv before preparing an actual release.

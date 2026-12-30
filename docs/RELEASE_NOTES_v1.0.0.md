# PaneSketch 1.0.0 RC 1

PaneSketch 1.0.0 is a local-first window-layout editor candidate for macOS. This release packages the desktop app, CLI helper, and isolated window-test host.

## Highlights

- Reviewable single-window snap plans with explicit confirmation
- Geometry read-back and guarded undo conflict handling
- Built-in snap actions plus display-scoped custom zones
- Layout-only JSON import and export
- Named layouts and workspaces with local persistence
- English and Simplified Chinese UI resources
- CLI preview and configuration inspection commands
- Swift 6 Clean Architecture split across domain, application, infrastructure, presentation, and update ports
- Reproducible local verification reports with source-tree and artifact hashes

## Verification

The repository records unit, integration, presentation, CLI, architecture, lint, packaging, and snapshot evidence under artifacts/. The acceptance index preserves the status of every criterion. A desktop observation that was unavailable on the current host remains BLOCKED or NOT_RUN.

The local verification harness is intentionally isolated from existing user windows. V05.local harness orchestration is marked SKIPPED_BY_USER in the acceptance notes where applicable.

## Download

Download the [self-signed DMG](https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-1.0.0-self-signed-local.dmg), the app ZIP, the public signing certificate, and the [SHA-256 checksums](https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/checksums.sha256).

Packages in this candidate use a free, locally generated self-signed certificate. macOS does not trust it by default. The packages are not Apple Developer ID artifacts and are not notarized. Verify the checksum before opening a downloaded package.

## First launch

1. Open PaneSketch from Finder.
2. Grant Accessibility permission in System Settings.
3. Choose a window and snap destination.
4. Review the impact preview.
5. Confirm the move and test guarded undo.

## Known limitations

- Native cross-application Accessibility behavior depends on the target application.
- App Intents and URL preview discovery need packaged-install observation.
- Full multi-display restore, VoiceOver review, long-running performance capture, and a production Sparkle feed need dedicated evidence.
- This package is self-signed, not trusted by default, not signed by Apple Developer ID, and not notarized. Gatekeeper acceptance and notarized distribution remain unverified.

See [README.md](../README.md), [release evidence](RELEASE_EVIDENCE.md), and the [acceptance index](acceptance-index.csv) for details.

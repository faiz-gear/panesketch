# Contributing

## Local checks

Use the project's pinned toolchain where possible, then run make bootstrap, make lint, make architecture-check and the affected test target. Run make verify before requesting review. A check that is BLOCKED or NOT_RUN is not a pass. Preserve its result under artifacts and describe the external requirement.

## Code boundaries

Keep layout and identity decisions in PaneSketchDomain. Add use cases and ports in PaneSketchApplication. Put AppKit, Accessibility, filesystem and OS behavior in PaneSketchInfrastructure. Keep interface state and SwiftUI in PaneSketchPresentation. Construct dependencies in PaneSketchApp or the CLI entry point. Do not introduce a global service locator.

## Safety changes

Add a deterministic failure-path test before changing window matching, identity, commit, undo or display logic. Assert both the returned result and the absence of unintended writes. Never use an ordinary user's desktop as an automated test fixture. Use the controlled test host in an isolated macOS account.

## Evidence and privacy

Do not report mock geometry as real Accessibility behavior. Redact window titles, file paths, process identifiers and machine identifiers from screenshots, logs and recordings before sharing. Never commit signing keys, profiles, user configuration, or raw private desktop captures.

## Scope and release

Read docs/brief/GOAL.md, SPEC.md and VERIFICATION.md before claiming a milestone. Keep README capability claims consistent with the acceptance index. Production signing, notarization, publishing and external messages require the project owner's explicit action.

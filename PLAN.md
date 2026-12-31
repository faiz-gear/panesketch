# PaneSketch v1.0 plan and release state

## Scope decisions

- Build and test on the current local macOS host. The user removed earlier-system compatibility matrix and minimum-system delta checks from release scope.
- The user waived implementation and wiring of V05.local Harness infrastructure. The acceptance record uses SKIPPED_BY_USER in its notes and preserves BLOCKED as the formal status. Real desktop E01-E12 remain independently required.
- The public candidate uses a free local self-signed certificate. It is not Apple Developer ID signed and is not notarized.
- Cursor create-verification-skill and maintain-verification-skill are integrated under .agents/skills/.

## Verified local candidate

The latest complete verification before this documentation-only scope cleanup is artifacts/20261230T150646.661090Z-verify/summary.json. It binds tree e9fb45ee6303a91517994ba1e09326ebc728970d2279443760973b9ca0ae75c8 and records 18 PASS, 3 BLOCKED, 2 NOT_RUN, and 0 FAIL. Local engineering checks passed for lint, architecture, Debug and Release builds, coverage and mutation, integration, Presentation, CLI, 76 snapshot baselines, Thread Sanitizer, Mutation Lock, diagnostics, and package integrity. Coverage was Domain 97.68%, Application 91.89%, and all production code 84.29%.

The public release is v1.0.0-rc.1 at https://github.com/faiz-gear/panesketch/releases/tag/v1.0.0-rc.1. GitHub downloads for the DMG, arm64 app ZIP, public certificate, and checksum manifest were fetched and verified. The three payload checksums match. The main branch is pushed. Its publication record is in PROGRESS.md.

## Acceptance still open

V05 real E01-E12 are BLOCKED. V06 native tasks and assistive-technology review are NOT_RUN. V07 fixed-environment Release samples are NOT_RUN. V08 full sanitizer and long-run stability evidence is NOT_RUN. V09 local package checks pass, while trusted install, notarization, Gatekeeper, upgrade, and production update-chain checks are BLOCKED. M0-M8 and full v1.0 completion are not claimed.

The accepted candidate is a public prerelease. Do not present it as a fully accepted stable v1.0 release. Keep real desktop observations and formal distribution evidence separate from local package and snapshot results.

## 2026-12-30 16:18 UTC · current verified candidate

Final current-local-Mac verification is artifacts/20261230T160100.555673Z-verify/summary.json, tree 15841f9e285d336acda8aaf2601e274476d807f331814ed8b63936777fb15dc1. It records 18 PASS, 3 BLOCKED, 2 NOT_RUN, and 0 FAIL. Thread Sanitizer passes after a timing-aware correction to the wrong-process regression assertion. Local coverage, mutation, integration, bilingual snapshots, CLI, architecture, strict builds and self-signed package checks pass. V05 real desktop, native V06, fixed V07 performance, and formal trusted distribution remain BLOCKED or NOT_RUN. The public release remains a prerelease.

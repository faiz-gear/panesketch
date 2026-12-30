# PaneSketch persistent progress

## Latest status · 2026-12-30

The project has a public, self-signed engineering candidate at https://github.com/faiz-gear/panesketch/releases/tag/v1.0.0-rc.1. The repository is public and its main branch is pushed. The tagged source commit is d60f4d2fb5d5c3a418f101db384792739ce50c7d. A later progress-only commit 8260514 is also pushed to main.

### Current verification evidence

- Complete verification: artifacts/20261230T150646.661090Z-verify/summary.json.
- Verified tree before the current documentation/scope cleanup: e9fb45ee6303a91517994ba1e09326ebc728970d2279443760973b9ca0ae75c8.
- Result: 18 PASS, 3 BLOCKED, 2 NOT_RUN, and 0 FAIL. The aggregate remains BLOCKED.
- Passed local evidence includes lint, architecture, Debug and Release builds, coverage and mutation, integration, Presentation, CLI, the 76-image source baseline, Thread Sanitizer, Mutation Lock, diagnostics, and local package integrity.
- Coverage: Domain 97.68%, Application 91.89%, all production code 84.29%. Mutation testing passed.
- The current changes remove obsolete earlier-system compatibility requirements from the goal, product contract, plan, and acceptance wording. A fresh full verification is required before treating the acceptance index or tree binding as current.

### Formal status

- V05.local Harness implementation/wiring: SKIPPED_BY_USER in acceptance notes, formal status BLOCKED. Real E01-E12: BLOCKED. No local desktop automation evidence is claimed.
- V06 native UI, keyboard/focus, VoiceOver, and settings matrix: NOT_RUN.
- V07 fixed Release performance samples: NOT_RUN.
- V08 full sanitizer and long-running stability coverage: NOT_RUN.
- V09 local package structure and signature-integrity checks: PASS. Trusted installation, notarization, Gatekeeper, upgrade and production update chain: BLOCKED.
- No M0-M8 milestone or full v1.0 acceptance is claimed.

### Public release assets

- DMG: https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-1.0.0-self-signed-local.dmg
- Apple Silicon app ZIP: https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-1.0.0-macos-arm64-self-signed.zip
- Public self-signing certificate: https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-Local-Signing-Certificate.pem
- SHA-256 checksums: https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/checksums.sha256

Downloaded assets returned HTTP 200. The DMG, ZIP, and certificate matched the published checksum manifest. The signature uses a free locally generated self-signed certificate, which macOS does not trust by default. This is not Developer ID signing or notarization.

### User-directed scope

Testing is performed on the user's current local Mac. Earlier-system compatibility and minimum-system difference checks are out of scope. The Cursor create-verification-skill and maintain-verification-skill integrations are in .cursor/skills/. The original GOAL.md and project copy docs/brief/GOAL.md must remain byte-identical.

## 2026-12-30 16:18 UTC · final local verification after scope cleanup

A complete make verify finished at 2026-12-30 16:14 UTC on source tree 15841f9e285d336acda8aaf2601e274476d807f331814ed8b63936777fb15dc1. The authoritative summary is artifacts/20261230T160100.555673Z-verify/summary.json: 18 PASS, 3 BLOCKED, 2 NOT_RUN, 0 FAIL, and acceptance-index consistency PASS. The current-local-Mac-only scope adjustment is reflected in the goal and product contract. Earlier-system compatibility checks are no longer in scope.

The first run found a Thread Sanitizer-only timing mismatch in the invalid-process drag test. The product safely rejected the event, but its result was nondeterministically idle or cancelled depending on asynchronous hit-test completion. The test now asserts both valid rejection states and confirms the foreign PID never starts a second hit-test. The focused test passed under Thread Sanitizer, and the complete Thread Sanitizer suite passed in the final full run. No production behavior changed in that correction.

Coverage and mutation evidence at artifacts/20261230T160223.224803Z-unit-property-coverage/coverage-summary.json: Domain 97.68%, Application 91.89%, all production code 84.29%, mutation PASS. The 76 bilingual offscreen snapshots and source-controlled baseline comparison passed. Local self-signed App/DMG structure, contents, signature integrity, manifest and checksums passed at artifacts/20261230T161034.673539Z-release-local-artifacts/. The exact source tree and package manifest identity are recorded there.

The aggregate remains BLOCKED. V05 real E01-E12 is BLOCKED; V05.local Harness implementation/wiring stays SKIPPED_BY_USER in notes with its formal status BLOCKED. V06 native tasks/VoiceOver/settings are NOT_RUN. V07 fixed Release measurements are NOT_RUN. V09 real/formal trusted installation, notarization, Gatekeeper and signed update chain are BLOCKED. No desktop application or test host was launched for E2E, and full v1.0 is not declared complete.

The public v1.0.0-rc.1 candidate assets were replaced with the just-verified local self-signed package. The updated DMG, app ZIP, certificate and checksum file were downloaded from GitHub. Every published checksum passes and each direct asset URL returns HTTP 200. They remain an untrusted-by-default, unnotarized prerelease. This source tree is 15841f9e285d336acda8aaf2601e274476d807f331814ed8b63936777fb15dc1.

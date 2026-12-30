# PaneSketch v1.0 execution plan

## Latest verification checkpoint · 2026-12-30 02:50 UTC

Current source-tree fingerprint is 609225e17541825d2f169de88e6a95e9f5df79d65c35a665e52b318205dce7ed on commit 201d188. The authoritative current run is artifacts/20261230T023705.151304Z-verify/summary.json. It contains 18 PASS, 2 BLOCKED, 3 NOT_RUN, and 0 FAIL checks. make verify exits nonzero because the real-environment and formal-release contracts remain blocked or not run. The acceptance index validates, with local_engineering=PASS, real_environment=BLOCKED, and formal_release=BLOCKED.

V03 coverage is Domain 97.68%, Application 91.88%, and all first-party production code 83.23%. Seeded property, mutation, and Thread Sanitizer checks pass. All 76 offscreen bilingual snapshots and the matching source-controlled baseline pass. The local unsigned app and read-only DMG pass structural validation. E01-E12, native V06 interaction and accessibility, B01-B08 fixed-environment performance, macOS 14 runtime, and formal signing/notarization/install/update checks remain open. M0-M8 are not declared complete.

## Historical execution plan checkpoint · 2026-12-29 04:12 UTC

The current tree fingerprint is `3767fb6d6c0a92aa38ab80cda0758388a93a8bc239440baadc6b334692865e18`. The latest unified evidence is `artifacts/20261229T040748.279551Z-verify/summary.json`. Local static, build, coverage, storage, presentation, CLI, mutation-lock and Thread Sanitizer checks pass. V05 and V07 remain NOT_RUN, V06 remains NOT_RUN after offscreen-only renders, and V09 remains BLOCKED after unsigned app and DMG validation. No milestone is marked complete until its full contract and required real-environment evidence exist.

The authoritative scope and thresholds are preserved verbatim in docs/brief/. A milestone stays open until its required local and real-environment evidence exists.

| Milestone | Deliverable | Exit evidence | Status |
|---|---|---|---|
| M0 | Research, ADRs, modular Swift 6 package, initial app, controlled host, test and static foundation | comparison notes, build, architecture negatives, AX probe | NOT_RUN |
| M1 | Permission, window discovery/read-write, identity, display geometry and safe failures | real target plus denied/revoked behavior | NOT_RUN |
| M2 | Commands, hotkeys, snap zones, selector preview/cancel/commit and undo | real-input E2E and accessibility review | NOT_RUN |
| M3 | Split canvas, rules, persistent layouts, import/export and batch apply | fixed geometry, property, UI and E2E evidence | NOT_RUN |
| M4 | Workspaces, topology, ambiguity and trusted recovery | replay and hardware evidence | NOT_RUN |
| M5 | Floating/Tiling/Hybrid, exclusions and validated gesture plus keyboard path | mode and input contract evidence | NOT_RUN |
| M6 | CLI, URL, Shortcuts, migration and EN + zh-Hans | CLI, integration and localization checks | NOT_RUN |
| M7 | Accessibility, performance, compatibility, regression and visual polish | V03-V08 evidence | NOT_RUN |
| M8 | Reproducible app/DMG, CI, update/signing/notary preparation, docs and demo | V09 and V10 package evidence | NOT_RUN |

Local foundations for several milestones are implemented and tested, but no milestone is marked PASS because the contract requires missing real-environment evidence and remaining product scope.

## Current verification checkpoint · 2026-12-29

The final local tree is fingerprinted as `f4ab6a27c880f8433bd9aaccc2c542e7b61b74813a2dab3624f057b0ee144647`. Unified verification is recorded in `artifacts/20261229T042955.654838Z-verify/summary.json`. Local engineering checks and repeatable contract tests pass. Real desktop E2E, native UI/accessibility, fixed-environment performance and formal signed release remain open as NOT_RUN or BLOCKED. The display debounce generation guard has indirect regression coverage through burst and busy-requeue tests, while a deterministic stale-task wake-up test remains future work.

## Current verification checkpoint · 2026-12-29 04:47 UTC

The source tree fingerprint is now `9e973e8013011b72ed4972655ca74ae39f08fc5a6230894ae41fefcd699896d8`. Unified verification is recorded in `artifacts/20261229T044301.884045Z-verify/summary.json`. The display debounce guard is a pure, directly tested predicate for generation, cancellation and busy-state safety. Local static, build, coverage, integration, presentation, CLI, mutation-lock and Thread Sanitizer checks pass. Real desktop E2E, native UI and accessibility, fixed Release performance and formal signed release remain open as NOT_RUN or BLOCKED.

## 2026-12-29 05:09 UTC continuation checkpoint

- The current source-tree fingerprint is `10f1548b6c59cfc588b7825358535b3df8d1703286e86b8a0f1b4d3a65162fb2`.
- The latest unified verification is `artifacts/20261229T045942.386969Z-verify/summary.json` and its overall status is `BLOCKED`.
- V01 and V02 pass on the current tree. V03 passes with Domain 97.82%, Application 91.71%, all first-party production code 82.72%, two 1,000-case seeded property suites, and mutation 6/6 killed.
- V04 and V08 contain current-tree local subsets only. Full I01-I08 adapter coverage, sanitizers, OS compatibility, and long-run stability remain incomplete.
- V05, V06, and V07 remain NOT_RUN. The available UI evidence is limited to offscreen bilingual snapshots. Real cross-application AX input, native VoiceOver and settings matrices, and fixed Release performance samples are unavailable in the current environment.
- V09 remains BLOCKED. The unsigned local app and DMG structure checks pass. Developer ID signing, notarization, Gatekeeper, isolated install and upgrade, uninstall, production update signatures, and a real desktop demonstration remain unavailable.
- The URL parser now rejects decoded `.` and `..` path components, and the Snap preview exposes a concise localized display-map accessibility summary. The targeted regression and localization tests pass.
- Acceptance records for V01 through V10 were refreshed in `docs/acceptance-index.csv` with current evidence paths and the current tree fingerprint. Broader M, R, I, E, and B rows remain open where their full contracts are not satisfied.
- The local unsigned DMG currently has SHA-256 `2b3fda5baa242eb3e50007754d591a416f584aa4a82c7989219acfc1363815bd`. This is a package integrity value and does not imply signing or notarization.
- An independent R02/R06 review found the local snap and mode foundations sufficiently covered by tests and found no safe patch that would close the remaining real-desktop and hardware evidence gaps.

## 2026-12-29 07:22 UTC execution checkpoint

The latest source identity is `39568d30dfc8b1a4fe9c0b1d728cbdf54d9bdb38fe90919d3aa1bc30ed3187b8`. Full verification is recorded at `artifacts/20261229T071237.027978Z-verify/summary.json` and is `BLOCKED` with no failing check. V01-V03 and the current local storage subset pass. Local presentation, safe CLI, mutation-lock and Thread Sanitizer checks also pass. Full V04 and V08 remain open. V05 and V07 remain NOT_RUN. V06 is NOT_RUN after bilingual offscreen snapshot and source review. V09 and V10 are BLOCKED.

The release-check rebuilt and validated an unsigned 1.0.0 App and DMG. It does not integrate Sparkle, and no signing, notarization, Gatekeeper or isolated install evidence exists. The latest no-display recovery screenshots are available in the V03 evidence directory and are reviewed for visible status text in both languages and narrow layouts. They do not establish native App or VoiceOver behavior.

The next local engineering priority is to inspect update integration and remaining workspace and gesture scope. Product acceptance stays open until the actual interaction and release requirements are implemented and evidenced. No milestone is marked complete.

## 2026-12-29 10:10 UTC continuation checkpoint

The current source tree has changed since the prior fingerprint, so earlier PASS evidence is historical only. This continuation adds verification-index integrity checks, redacted toolchain metadata, dependency parser hardening, pending-drag cancellation and original mouse-down hit testing, plus display-topology retry coverage. Targeted Swift tests and the self-test pass. The next full `make verify` must establish the new source-tree fingerprint before any status is called current.

Remaining gates include real desktop E01-E12, native V06/VoiceOver, fixed Release B01-B08 measurements, macOS 14 diagnostics, trusted multi-display recovery, complete per-display mode behavior, Shortcuts installed-session validation and signed test-update/install validation. The local Sparkle framework integration is present, while the candidate has no feed or key. No M0-M8 milestone is complete and the candidate is not release-ready.

## 2026-12-29 17:38 UTC final verification state

The current source-tree fingerprint is `fa2bf15b57a797c14dbe7dd5d430e8c3edf45a00d04646bb3bddc291bf0d38c2`. The authoritative complete run is `artifacts/20261229T172538.475407Z-verify/summary.json`. Every executable local check in that run passed or produced an explicit contract status. There are no `FAIL` checks.

| Completion level | Status | Current evidence | Blocking scope |
|---|---|---|---|
| Local engineering | NOT_RUN | V01-V03, local V04/V08 subsets, package-local-check and 78-image snapshot preflight in the run above | Full V04/V08 contract and native visual baseline are broader than the repeatable local subset |
| Real environment | BLOCKED | `artifacts/20261229T173550.114236Z-native-ui/result.json`, `artifacts/20261229T173852.297808Z-cross-app-e2e/result.json`, `artifacts/20261229T173853.655604Z-performance-benchmark/result.json` | No isolated authorized desktop, independent cross-app observer, VoiceOver/settings matrix or fixed Release harness |
| Formal release | BLOCKED | `artifacts/20261229T173509.131038Z-release-materials/result.json` | Unsigned local app and DMG, no production Sparkle signatures, no clean install/upgrade/uninstall, no real demo |

No milestone M0-M8 is marked complete because the contracts require real-environment evidence where applicable. The next authorized continuation is to run the three external checks on a disposable test desktop, then rerun `make verify` against the same source tree and only afterward perform credentialed signing/notarization and isolated installation checks.

## Current checkpoint · 2026-12-30 01:02 UTC

The local engineering facets passed in the last complete run on the prior source tree. A reviewed P2 snapshot-fixture defect has now been corrected and the two invalid-zone baseline images replaced with prior/proposed evidence preserved. `make lint` and a fresh offscreen UI snapshot preflight pass on the corrected source. The baseline manifest update requires a new full verification and acceptance-index refresh.

Full v1.0 remains open. The V05 orchestration is not implemented, and no disposable authorized desktop is available. Native UI/VoiceOver, fixed Release performance, minimum-OS compatibility and formal signing/notarization/install tests remain unverified or blocked. No desktop app has been launched from this continuation.

## Follow-up · 2026-12-30 01:24 UTC

A completed full run on commit `040d2a3` passed every local check and returned the expected overall `BLOCKED` because required real and formal evidence is unavailable. A second independent review caught stale baseline capture provenance. The latest preflight now matches every one of the 76 source-controlled PNGs, the evidence pointer names that exact manifest, and post-render invalid-status assertions pass in both locales. Run another full `make verify` on the corrected tree before treating the acceptance index or release manifest as current.

## Final local verification checkpoint · 2026-12-30 01:45 UTC

The latest full run is `artifacts/20261230T012522.223232Z-verify/summary.json` on commit `f0b2c38`, source tree `526129865d036dc92088405372d9ed0a618d0018543a7caa573be177162c504c`. All 17 executable local checks passed, and the acceptance index passed validation. The unified command correctly returns nonzero because its remaining required real/formal facets are unresolved. Completion is local engineering PASS, real environment BLOCKED, formal release BLOCKED.

The invalid-zone snapshot fixture now supplies the rejected draft, asserts its error state after rendering in both locales, and its baseline provenance points to the exact current 76-image capture. Independent code, evidence, architecture and UI/UX reviews are recorded in PROGRESS and run artifacts.

Still open: implement and run real E01-E12 orchestration on a disposable authorized macOS desktop; native V06 task and VoiceOver/accessibility matrix; fixed-machine Release B01-B08; macOS 14; remaining V08 diagnostics and stability; signed/notarized distribution, production update chain, isolated installation/upgrade/uninstall, Gatekeeper and the real demo. Do not treat the local engineering result as completion of M0-M8 or release readiness.

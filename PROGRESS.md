# Current checkpoint · 2026-12-29 04:12 UTC

- Current verification tree fingerprint: `3767fb6d6c0a92aa38ab80cda0758388a93a8bc239440baadc6b334692865e18`. The tree is intentionally uncommitted and has no valid Git HEAD.
- Unified verification run: `artifacts/20261229T040748.279551Z-verify/summary.json`. V01, V02, V03, local V04 subsets, mutation lock and Thread Sanitizer are PASS on this tree. V05 and V07 are explicit NOT_RUN. V06 is explicit NOT_RUN after offscreen snapshots. V09 is BLOCKED after unsigned app and DMG validation.
- V03 current coverage and mutation evidence: `artifacts/20261229T040819.772173Z-unit-property-coverage/coverage-summary.json`. Domain 1383/1414 (97.81%), Application 2843/3100 (91.71%), all production 15863/19168 (82.76%), seeded property suites and mutation suite passed.
- Current package evidence: `artifacts/20261229T041101.684265Z-release-materials/result.json`. App bundle and read-only UDZO DMG validate, App Intents are present, and artifacts are deliberately unsigned. Signing, notarization, Gatekeeper, clean install/upgrade/uninstall, update signatures and the real demo remain unavailable.
- Current UI evidence: `artifacts/20261229T041135.620873Z-native-ui/`. Offscreen EN/zh-Hans states render, including save-error and custom snap-zone trigger/target visuals. UI/UX review confirms those fixes. Native task automation, dark save-error state, focus order, VoiceOver, high-contrast and accessibility settings matrix remain unverified.
- Product scope remains open for the full modifier-drag contract, complete per-display workspace behavior, trusted multi-display recovery, complete Tiling/Hybrid contract, real E01–E12, B01–B08 performance samples, compatibility diagnostics and formal distribution. No M or R milestone is declared complete.

# Persistent progress

## 2026-12-30 00:33 UTC · secure evidence import and deterministic snapshots

- External release evidence import now retains the source report bytes, schema-v2 provenance identifies that retained file, and validation compares it to the normalized report after reversing only the import path prefix. Recomputed imported review metadata no longer permits an ordinary post-import context change. Source and report bytes are checked against the current run artifact inventory.
- All secure external evidence reads are directory bounded, non-following and regular-file checked. Source-copy fstat checks reject mid-copy changes. Resolution loops become controlled input errors, destination output links are rejected before overlap checks, and production release-check rejects evidence directories inside or around the repository root. The generic helper keeps `project_root` optional for isolated fixtures, while the production caller passes the real repository root.
- English and Simplified Chinese `RELEASE_EVIDENCE` docs describe the retained source report and the remaining trust boundary. Reviewer identity and approval are self-reported and not cryptographically authenticated.
- Current targeted evidence: `python3 scripts/test_external_release_evidence.py` 32/32 PASS and `python3 scripts/test_packaging_config.py` 8/8 PASS. Independent code and architecture reviewers confirmed the latest boundary changes and found no new P0/P1 issue. Their resolver-failure test uses fault injection rather than an actual parallel path swap.
- Offscreen permission-required snapshots were made deterministic by explicitly selecting dark appearance, matching the existing source-controlled baseline. `artifacts/20261230T002557.102027Z-ui-snapshot-preflight/result.json` passes and `artifacts/20261230T002847.135698Z-snapshot-baseline/result.json` confirms all 76 images match. This does not establish native UI, VoiceOver or accessibility-settings acceptance.
- A new full `make verify` is running against the stable current tree. The latest observed completed checks are bootstrap, verification self-test, lint, architecture, Debug/Release build and V03 coverage/property/mutation. Do not use the earlier interrupted full-verification attempts as evidence.
- No app was launched and no user desktop windows were inspected or moved. Keep V05, native V06, V07 and formal signing/install/update validation at their measured NOT_RUN or BLOCKED state.

## Current checkpoint
- Date: 2026-12-28 (UTC)
- Goal: execute the verbatim docs/brief/GOAL.md, SPEC.md, and VERIFICATION.md without weakening thresholds or converting simulations into real-environment evidence.
- Project root: this directory. The tree remains intentionally uncommitted and all files are preserved as untracked work.
- Current verification tree fingerprint: 77afc35668b793a21507616354e6526c726821916169132e3fa844437ede4927.
- Host: Apple Silicon arm64, macOS 27.2.1, Swift 6.4.4, Xcode 27.3. macOS 14 compatibility is not independently exercised on this host.
- Real desktop E2E remains unavailable. Do not launch PaneSketch, move user windows, or claim V05, native V06, or V07 performance as passed.
- Independent architecture, code-quality, verification and UI/UX reviews were used. Their current-tree findings contain no unresolved P0/P1. The UI/UX review covers offscreen default-size renders only.

## Current implementation changes
- Permission revocation invalidates preview state and clears window and topology snapshots while retaining local layout data.
- Workspace apply requires a same-process TTY confirmation, displays source window identity and original/target frames, and invalidates the plan if the window or display topology changes while confirmation is pending.
- Undo recovery re-enumerates standard windows after process restart. Title and geometry rank candidates, while ambiguous candidates require explicit selection.
- Configuration and window-mutation locks use bounded, cancellable cross-process acquisition. Configuration reads use ordinary-file checks and an 8 MiB bound. FIFO and oversized-file regressions are covered.
- CLI smoke evidence records the Release binary path and SHA-256, rejects external binary overrides, protects layout import from FIFO blocking, and keeps JSON identifiers lossless.
- A custom layout-name behavior test covers the non-preset localization path.
- The architecture probe explicitly allows Darwin only for the dedicated mutation-lock probe target. Production dependency rules remain unchanged.
- The verification aggregator preserves BLOCKED and NOT_RUN records when make wraps recipe exits as status 2.

## Latest unified evidence
- make verify completed at artifacts/20261228T080217.542911Z-verify/summary.json with a stable tree fingerprint.
- V01 bootstrap PASS. V02 lint, architecture, Debug build and Release build PASS.
- V03 PASS at artifacts/20261228T080237.095664Z-unit-property-coverage/coverage-summary.json.
  - Domain 772/796 = 96.98%.
  - Application 1782/1954 = 91.20%.
  - All first-party production code 7746/9682 = 80.00%.
  - Mutation suite PASS.
- V04 local evidence PASS for configuration-lock process, storage contracts, Presentation revision, CLI safe commands and mutation-lock process. Thread Sanitizer PASS under V08.
- V09 release-materials is BLOCKED after successfully rebuilding the unsigned local app bundle and DMG. The blocker is signed/notarized Gatekeeper validation, isolated install/upgrade/uninstall, production update signatures and the real desktop demonstration.
- V05 cross-app E2E, V06 native task automation, and V07 Release benchmarks are NOT_RUN. Their scripts emit explicit evidence and exit 11 because independent AX observation, native interaction automation, and the fixed performance harness are unavailable.
- Fresh package checks passed locally. artifacts/release/PaneSketch.app/Contents/Info.plist is valid, declares macOS 14.0 minimum and the panesketch URL scheme. artifacts/release/PaneSketch-1.0.0-unsigned-local.dmg is UDZO and has SHA-256 75b953d79556f0cf1dbdabd415d6fc7526ab2d039f761f41c1a5d4ce870e6025. build-manifest.json records signed=false and notarized=false.

## Product-scope gaps that remain open
- R02 pointer-adjacent snap selector, modifier-key interception, hover-only preview, custom trigger regions and a real validated gesture path.
- R03 full per-display canvas/workspace binding, copy/rename/export affordances and accessibility interaction validation.
- R05 trusted multi-display workspace restore, topology settling and hardware evidence.
- R06 Tiling and Hybrid mode behavior, exclusions, and a validated gesture plus keyboard path.
- R07 Shortcuts integration and the remaining automation contract.
- V05 E01-E12 real cross-application AX/input verification.
- V06 native task automation, VoiceOver, accessibility settings matrix and stable screenshot baselines. Current screenshots are offscreen renders only.
- V07 B01-B08 Release measurements and raw samples.
- V08 macOS 14/current release comparison, Address Sanitizer, Main Thread Checker, Leaks and long-run stability evidence.
- V09 clean install, upgrade, uninstall, signing, notarization, Sparkle local update-chain validation and real 15-second recording.

## Next actions
1. Keep implementing the remaining local product scope, prioritizing a safe snap-selector state machine, per-display workspace foundations, and explicit Floating/Tiling/Hybrid configuration while retaining keyboard alternatives.
2. Add behavior tests before each feature and use independent architecture, code-quality, test and UI/UX review agents after substantive changes.
3. Re-run the affected checks after each change. Before release claims, rerun lint, architecture-check, test, integration-test, presentation-test, cli-smoke-test, mutation-lock-test, diagnostic-test, verify, app-bundle, dmg, and release-check.
4. Leave every unavailable real-environment item explicitly marked BLOCKED or NOT_RUN with the smallest required manual setup and a reproducible command.

## Continuation checkpoint · 2026-12-28 12:19 UTC

- The previous unified run and its `80.00%` total-coverage figure are historical. Recent source and scripts changed, so none of those PASS records describe this tree.
- Contract sources were re-read and match the local `docs/brief` copies by line counts. The repository has no Git HEAD and remains uncommitted. Do not manufacture a revision ID.
- URL ID encoding, Shortcuts catalog access through `LayoutWorkspaceUseCases`, duplicate-ID errors, first-run defaults, phrase metadata and bilingual App Intent response text are present.
- Fixed an independently reviewed stale-preview hazard. An invalid workspace URL now clears the previous plan and reports failure. Concurrent startup and URL routing share an awaitable startup task. New Presentation regressions pass on the current implementation.
- The App Intent response explicitly says it requested the preview and that review/confirmation continues in PaneSketch. System delivery is still unverified.
- The unsigned DMG is rebuilt from both SwiftPM products, validated with `hdiutil verify`, mounted read-only, and checked for `/Applications`, App bundle digest and App Intents metadata. Latest direct `scripts/release_check.py` completed package validation then returned BLOCKED for signed/notarized Gatekeeper, isolated install/update, production signatures and real demo.
- Strict format now enables SwiftFormat's NeverForceUnwrap, NeverUseForceTry and NeverUseImplicitlyUnwrappedOptionals rules. The linter rejects silently ignored undo-journal writes. A persistence helper adds a failed command result when a best-effort journal update fails. Regression `testPostWriteJournalFailureCanUseReturnedRecoveryRecord` already covers the injected write failure and must be rerun after this edit.
- One packaging attempt failed because product-only SwiftPM build omitted the embedded CLI resource bundle. Packaging now builds all products in its isolated scratch path. The following `make dmg` passed after mounted-content validation.
- Independent review finds R02 modifier-drag/pointer-adjacent release commit and R06 automatic Tiling/Hybrid reflow still incomplete. The workspace mode UI states that auto-reflow is unavailable, but mode contracts remain unmet. Current UI screenshots are offscreen renders only. Do not report V05, native V06 or V07 as pass.
- Next: finish current build/test fixes in `WindowCommandService`, run full tests and lint, improve `verify.py` aggregation and the acceptance-index schema, then revisit R02/R06 and the multi-display workspace gap. Rebuild DMG and run final `make verify` only after product and docs edits stabilize.

## Continuation checkpoint · 2026-12-28 13:59 UTC

- Current evidence source-tree identity: `b719ebe8776e2933d6c169ef67720c80aa1065d7fe775118df3b1481e436f8ae`. There is no valid Git HEAD. Verification metadata now records a bounded Git-status summary instead of embedding thousands of generated artifact paths.
- Latest unified run: `artifacts/20261228T135346.680216Z-verify/summary.json`. Bootstrap, verification self-test, lint, architecture negatives, Debug/Release builds, coverage/mutation, integration/storage, Presentation revision, CLI smoke, mutation lock and Thread Sanitizer passed. Release check is BLOCKED. UI, cross-app E2E and performance each report NOT_RUN. The wrapper returned nonzero as required for incomplete mandatory checks.
- Coverage in the same run: Domain 989/1013 (97.63%), Application 2041/2212 (92.27%), all first-party production 9931/12228 (81.22%). Property suites each executed 1,000 seeded cases and mutation suite passed. Swift branch records were not emitted by llvm-cov.
- Architecture review findings closed: Domain now stores `WindowKind` and AX subrole mapping remains in Infrastructure; CLI now receives the shared bounded `LayoutTransferFilePort`; CLI smoke checks regular, malformed, oversized, FIFO and symlink imports. The UX review suggestions were addressed with neutral map division guides and a distinct import icon. Latest screenshot artifacts are in `artifacts/20261228T135346.680216Z-native-ui/`, explicitly rendered via offscreen `NSHostingView`.
- A P2 lock ownership-transfer race found by independent review is fixed. Process waiters carry deadlines; release skips expired waiters and continues transfer; after an acquisition continuation resumes, the caller owns cleanup even when cancellation is detected. `testCancelledGrantedProcessLockWaiterTransfersLockToNextWaiter` pauses after ownership handoff, cancels that waiter, and verifies the next waiter can enter. The older lock integration test now uses synchronization signals instead of fixed sleep ordering.
- Independent Architecture, Code Quality and UI/UX reviews were completed. The testing-focused independent review was requested and remains pending. The architecture follow-up is checking the final waiter transfer patch.
- Current acceptance index has 57 rows covering M0-M8, R01-R10, V01-V10, I01-I08, E01-E12 and B01-B08. `PASS` is limited to exact local contract subsets. E/B rows and the broader R/M rows remain NOT_RUN where their full contracts are unmet.
- No main application was launched and no user desktop windows were inspected or moved. Local app and DMG were rebuilt and verified from the final tested code in the unified run. Their unsigned local status and hashes are recorded under `artifacts/20261228T135346.680216Z-release-materials/`.

### Remaining product and release gaps
- R02 modifier-key drag selector, pointer-adjacent overlay, hover-only target preview and release commit are not implemented. Current snap selection is menu/keyboard driven.
- R05 trusted multi-display recovery and topology settling, and R06 automatic Tiling/Hybrid reflow remain incomplete.
- V05 E01-E12 real desktop execution, V06 native task/VoiceOver/preference matrix, and V07 B01-B08 measured Release harness are NOT_RUN.
- V08 minimum macOS 14 comparison, Address Sanitizer, Main Thread Checker, Leaks and long-run stress/compatibility matrix remain.
- V09 clean install/upgrade/uninstall, production signing/notarization/Gatekeeper, production Sparkle signatures and a real 15-second demo remain BLOCKED or unimplemented. The local DMG is deliberately unsigned.

### Next work
1. Collect independent review follow-ups and resolve any concrete defects with regression tests.
2. Continue implementing local product scope, prioritizing one fully testable vertical slice for Tiling/Hybrid or pointer-adjacent snap interaction rather than marking foundations complete.
3. After any source or validation-script change, rerun affected checks and refresh the full evidence tree and acceptance index.
4. Do not claim PaneSketch v1.0 is complete or release-ready until all contract requirements and real environment evidence pass.

## Continuation checkpoint · 2026-12-28 15:04 UTC

- Current verification source-tree fingerprint is a60500a41334a3eb3b21578fe8033b5c980f0ebb558be2494284cb15cbf2a79d, calculated by scripts/verification_support.py while excluding generated artifacts, progress files and the acceptance index. The repository remains an uncommitted tree with no valid Git revision.
- Latest unified run is artifacts/20261228T145946.145769Z-verify/summary.json. Bootstrap, verification harness, lint, architecture negatives, Debug and Release builds, V03 coverage/mutation, storage/configuration locks, Presentation revision, CLI smoke, mutation-lock process and Thread Sanitizer passed on this tree. V06 UI, V05 E2E and V07 benchmark checks remain explicit NOT_RUN. V09 release materials remains BLOCKED.
- Latest V03 evidence is artifacts/20261228T150010.075541Z-unit-property-coverage/coverage-summary.json. Domain is 989/1013 (97.63%), Application 2043/2218 (92.11%), Presentation 5520/6794 (81.25%), Infrastructure 963/1507 (63.90%), and all first-party production code 10407/12705 (81.91%). Mutation testing passed and both seeded property tests emitted 1,000 actual samples with their required seeds.
- MacAccessibilityWindowAccess now wraps every AppKit main-actor snapshot in a bounded MainActorDeadline helper. A one-shot actor gate, a final same-task deadline check, and late-result discard prevent a stalled main actor from extending the port timeout or starting a snapshot after expiry. Deterministic integration tests cover an already expired deadline, timeout while a read-only snapshot is running, late completion and finite test waits.
- Region binding menu entries now explicitly say whether the destination will receive a move or exchange bindings. RegionBindingPresentation.action has direct empty/occupied target tests in both the UI call site and localization test suite.
- Independent Architecture, Code Quality, Testing and UI/UX reviews completed for the latest slice. No unresolved P0/P1 findings remain in the local implementation. UI/UX evidence is still limited to offscreen NSHostingView renders.
- The acceptance index was refreshed to the current tree identity and current-run evidence. Rows without a current full-contract check have blank evidence and are explicitly marked as lacking current-tree evidence. No historical artifact is presented as evidence for this tree.

### Remaining product and release gaps

- R02 modifier-key drag interception, pointer-adjacent multi-display selector, custom trigger regions and a real validated gesture path remain incomplete. The current selector is a menu/keyboard fallback.
- R05 trusted multi-display recovery and topology settling, and R06 automatic Tiling/Hybrid reflow remain incomplete.
- V05 E01-E12 real cross-application AX/input verification, V06 native task automation/VoiceOver/settings matrix, and V07 Release performance samples are NOT_RUN because the isolated desktop and fixed harness are unavailable.
- V08 macOS 14 comparison, Address Sanitizer, Main Thread Checker, Leaks and long-run stability remain incomplete despite current Thread Sanitizer evidence.
- V09 clean install/upgrade/uninstall, signing, notarization, Gatekeeper, production update signatures and a real demonstration remain BLOCKED. The rebuilt local app and DMG are deliberately unsigned.

## Release packaging checkpoint · 2026-12-28 15:07 UTC

- Explicit `make dmg` and `make release-check` were rerun after the final source and test changes. The unsigned app bundle and DMG were rebuilt, mounted read-only, and validated with App Intents metadata. Current DMG SHA-256 is c1fdb6aa96d353d9cc097a0daafcddf51f81ff1602d0722d628f5294aeef9bf5.
- Release check evidence is artifacts/20261228T150557.407885Z-release-materials/result.json. It is BLOCKED only for signing/notarization/Gatekeeper, isolated clean install-upgrade-uninstall, production update signatures and a real desktop demonstration.
- Final code-quality review found no P0/P1. MainActorDeadline has a conditional P2 only if caller Task cancellation propagation is treated as a contract requirement. The current contract explicitly requires bounded deadlines and stale-result safety, which are covered. Cancellation propagation is left as a documented follow-up rather than claimed as implemented.

## 2026-12-29 04:35 UTC checkpoint

- Stabilized source tree fingerprint `f4ab6a27c880f8433bd9aaccc2c542e7b61b74813a2dab3624f057b0ee144647`.
- Fixed AX lifecycle observer partial-registration handling. A window is only retained as observed when all supported registrations succeed. Successful partial registrations are removed so the next refresh retries the complete set.
- Removed unused `windowNotifications` helper.
- Added bounded waits and explicit assertions to presentation and SnapDrag test doubles. `make presentation-test` passes 46/46. SnapDrag passes 24/24 with warnings-as-errors.
- Current unified evidence is `artifacts/20261229T042955.654838Z-verify/summary.json`. V01, V02, V03 and local V04 subsets pass. V08 local sanitizer and lock checks pass. V05, V06 and V07 remain NOT_RUN. V09 remains BLOCKED because signing, notarization, Gatekeeper, isolated install/upgrade/uninstall and a real desktop demo are unavailable.
- V03 evidence is `artifacts/20261229T043024.769899Z-unit-property-coverage/result.json` with Domain 1383/1414 (97.81%), Application 2843/3100 (91.71%), all production 15863/19174 (82.73%), two 1,000-case property suites and mutation 6/6 killed.
- Known verification limitation remains. Display debounce tests cover burst coalescing, cancellation and busy requeue, but do not force a cancelled old task to wake after a generation change. This is documented as a test-strength gap, not a passing claim for that mutation.

## 2026-12-29 04:47 UTC checkpoint

- Added an injected, cancellation-aware display debounce sleeper and the pure `LayoutEditorModel.shouldApplyDisplayChangeRefresh` guard. Its truth table covers current, stale, cancelled and busy refreshes. `LayoutEditorModelTests` now passes 47/47. The guard test directly exercises the stale-generation condition without treating a cancelled task wake-up as physical evidence.
- Current source-tree fingerprint is `9e973e8013011b72ed4972655ca74ae39f08fc5a6230894ae41fefcd699896d8`.
- Latest unified verification is `artifacts/20261229T044301.884045Z-verify/summary.json`. V01, V02, V03, local V04 subsets and local V08 checks pass on this tree. V05 and V07 remain NOT_RUN. V06 remains NOT_RUN after offscreen-only renders. V09 remains BLOCKED after rebuilding and validating unsigned local app and DMG structure.
- Latest V03 evidence is `artifacts/20261229T044330.641939Z-unit-property-coverage/coverage-summary.json`. Domain is 1383/1414 (97.81%), Application is 2843/3100 (91.71%), and all first-party production code is 15873/19192 (82.71%). Mutation testing remains 6/6 killed and both seeded property suites ran 1,000 cases.
- The release preflight rebuilt the unsigned app and DMG. The DMG SHA-256 is `5158eeead92aa867696c219c9a01034ee1150235a985227330f01f46d14a6656` and the app bundle SHA-256 is `461471b9e250fa7c2f538cc939f4ef99fc86e77fbd0b8cf174475d5fac82050a`. Signing, notarization, Gatekeeper, isolated installation, update, uninstall and the real desktop demo remain unavailable.
- The display debounce generation-guard mutation gap is reduced to a direct pure-helper test. A true asynchronous stale-task wake-up race remains a separate future test because cancelling the old task sets its cancellation flag before the generation check.

## 2026-12-29 05:09 UTC checkpoint

- Refreshed `docs/acceptance-index.csv` using the latest unified run and current source-tree fingerprint `10f1548b6c59cfc588b7825358535b3df8d1703286e86b8a0f1b4d3a65162fb2`. Current I05 and I06 local records also point to the latest integration and CLI evidence.
- Current unified evidence is `artifacts/20261229T045942.386969Z-verify/summary.json` with overall status `BLOCKED`.
- Current local engineering evidence passes V01, V02 and V03. V03 reports Domain 1389/1420, Application 2843/3100, all first-party production 15890/19209, two seeded 1,000-case property suites, and mutation 6/6 killed.
- V04 and V08 are recorded as NOT_RUN because only local subsets were exercised. V05, V06 and V07 are explicitly NOT_RUN. V09 and V10 are BLOCKED.
- Recent product hardening includes decoded path-traversal rejection for layout URL identifiers and a localized VoiceOver summary for the Snap display map. These changes have targeted regression coverage and localization checks.
- The unsigned local DMG was rebuilt and structurally validated. Its current SHA-256 is `2b3fda5baa242eb3e50007754d591a416f584aa4a82c7989219acfc1363815bd`.
- No real desktop app was launched or inspected. Native E2E, VoiceOver, accessibility settings, Release performance, macOS 14 comparison, signing, notarization, Gatekeeper, isolated install and upgrade remain unverified or blocked. PaneSketch v1.0 is not declared complete or release-ready.
- Independent R02/R06 review found no safe local patch that would honestly close the remaining gaps. The tested passive modifier-drag state machine, custom zones, keyboard cancellation, topology checks, deterministic tiling assignment, hybrid exclusions, manual overrides and automatic reflow gating are present. Real desktop gesture, hardware behavior and E2E evidence remain required.
- The focused `SnapDragSessionTests` suite was rerun after the review and passed all 24 tests with warnings treated as errors.

## 2026-12-29 07:22 UTC continuation checkpoint

- Current source-tree fingerprint is `39568d30dfc8b1a4fe9c0b1d728cbdf54d9bdb38fe90919d3aa1bc30ed3187b8`. The tree has no commits and its contents are reported as untracked. No real PaneSketch app was launched and no user windows were inspected or moved.
- The first continuation run exposed a Presentation snapshot failure. The automatic workspace fixture lacked the full display frame needed for a valid persisted topology shape. The fixture now matches the display port's ID, geometry, full/usable frame and scale. The display mock now increments topology version when its snapshot changes.
- Added explicit assertions that topology change disables automatic reflow and stops application observers. Legacy WindowPlan decoding already asserted `automaticReflowEligible == false`, so no additional code change was required there.
- No-display recovery now uses the warning status appearance, hides a recovery button when no display is selected, and applies one combined disabled condition to the display menu. Added English and Simplified Chinese snapshots at standard and narrow widths. The snapshot manifest now includes all four outputs.
- Independent Architecture, Code Quality, Test and UI/UX reviewers examined the topology fixture, recovery assertions and snapshots. No P0 or P1 was reported. The final UI/UX review found no P0-P3 issue in the captured no-display states. These are source and offscreen snapshot reviews only.
- Latest full verification is `artifacts/20261229T071237.027978Z-verify/summary.json` with overall status `BLOCKED`. `make verify` returns nonzero because required real-environment and release checks remain blocked or not run. It reports no FAIL checks. V01, V02 and V03 pass. Local storage I05 passes. Local preview revision and safe CLI checks pass as subsets of V04. Thread Sanitizer and the independent-process mutation lock check pass as subsets of V08.
- V03 evidence is `artifacts/20261229T071309.014620Z-unit-property-coverage/coverage-summary.json`. Domain is 1604/1643 (97.63%), Application is 2886/3148 (91.68%), and all first-party production code is 16283/19662 (82.81%). Both 1,000-sample property suites pass with recorded seeds. Mutation testing passes. The llvm-cov export contained no Swift branch records.
- Native UI automation, screenshot baselines, VoiceOver and accessibility preference matrix remain NOT_RUN. Real cross-app E01-E12 are NOT_RUN. Fixed Release B01-B08 measurements are NOT_RUN. Full I01-I08 and V08 contracts are not claimed as passed.
- Release materials evidence is `artifacts/20261229T071549.974984Z-release-materials/result.json`. The unsigned local App and read-only mounted DMG were structurally validated. The build manifest binds version 1.0.0 and source tree `39568d30dfc8b1a4fe9c0b1d728cbdf54d9bdb38fe90919d3aa1bc30ed3187b8`. App SHA-256 is `94d6b2893f1d9f7b95fe97204bde061db227b84461fee081f6a0d6bfe9c54041`. DMG SHA-256 is `20a2bccff57505c598ff267a0ad959c788f9fa732b1c403d84a6f0b4e18f5a26`. The package is explicitly unsigned and unnotarized.
- Sparkle is not integrated. Signing, notarization, Gatekeeper, isolated install/upgrade/uninstall, production update signatures and a real desktop demo remain unavailable or unimplemented. The Homebrew Cask remains a template. No v1.0 completion or release-ready claim is made.
- `docs/acceptance-index.csv` now points every row at the current fingerprint. V01, V02, V03 and I05 are PASS. V09 and V10 are BLOCKED. The other 51 acceptance rows remain NOT_RUN with current or partial evidence kept below the full contract line.

### Next work

1. Inspect remaining local scope against R02, R05-R07 and R10. Do not treat offscreen tests as native evidence.
2. Evaluate a real Sparkle integration with an opt-in automatic check setting and a test-key-only local update path. Keep the production feed and key absent until they are supplied.
3. Continue adding focused regression tests before source changes, then rerun the affected checks and a full `make verify`.
4. Keep M0-M8 open until each phase's complete exit evidence exists. Do not use this checkpoint as a release declaration.

## 2026-12-29 17:38 UTC · final unified verification checkpoint

- Current source-tree fingerprint is `fa2bf15b57a797c14dbe7dd5d430e8c3edf45a00d04646bb3bddc291bf0d38c2`. The latest complete run is `artifacts/20261229T172538.475407Z-verify/summary.json`. The source tree did not change during any check.
- `make verify` completed every target without a `FAIL` result. Bootstrap, verification self-test, lint, architecture negatives, Debug and Release builds, unit/property coverage and mutation testing, configuration/integration contracts, packaging configuration, Presentation tests, CLI smoke, snapshot preflight, mutation-lock process, Thread Sanitizer and local package validation are `PASS`.
- Current V03 evidence is `artifacts/20261229T172624.687203Z-unit-property-coverage/coverage-summary.json`: Domain `1645/1684` (97.68%), Application `3022/3289` (91.88%), all first-party production code `17651/21210` (83.22%). Both seeded property suites ran 1,000 cases and mutation testing passed.
- The current snapshot preflight is `artifacts/20261229T173011.895857Z-ui-snapshot-preflight/result.json`. It contains 78 bilingual light/dark, narrow, multi-display, recovery, snap-selector, auto-reflow, settings and confirmation-preview images. Rendering remains offscreen `NSHostingView`, so this is local visual evidence only.
- The local unsigned package check is `artifacts/20261229T173420.389738Z-release-local-artifacts/result.json`. The later formal preflight is `artifacts/20261229T173509.131038Z-release-materials/result.json`. The app bundle SHA-256 is `43ae6f91acbb56376ab195382974709c6886aa20d470814a8358019ed49c8798` and the DMG SHA-256 is `172947e7b94a3f14fc83532ad75bc73af7fa0aacdcda0f592d43eee7631834ef`. These values identify unsigned local artifacts only.
- V05 cross-application E01-E12, V06 native UI tasks, keyboard/focus, VoiceOver and accessibility settings, V07 B01-B08 fixed Release measurements, V08 Address Sanitizer/Main Thread Checker/Leaks, macOS 14 comparison and source-controlled visual baseline diff remain `NOT_RUN`. No simulated or offscreen result is promoted to real evidence.
- V09 formal release remains `BLOCKED` for Developer ID signing, notarization, Gatekeeper, isolated clean install/upgrade/uninstall, production Sparkle update signatures and the real 15-second desktop demonstration.
- Acceptance index was generated from this run and validates with no errors. It contains 57 rows with 4 `PASS`, 5 `BLOCKED`, and 48 `NOT_RUN`. The three completion levels are `local_engineering=NOT_RUN`, `real_environment=BLOCKED`, and `formal_release=BLOCKED` by contract. PaneSketch v1.0 is not declared complete or release-ready.

### Reproduction

```text
make verify
python3 scripts/verify.py --mode full
python3 scripts/acceptance_index.py --validate docs/acceptance-index.csv
```

The remaining external work requires a disposable authorized macOS desktop, independent AX frame observation, accessibility settings and VoiceOver access, fixed Release benchmark instrumentation, a macOS 14 machine, and user-supplied Developer ID/Sparkle credentials.

## 2026-12-29 18:45 UTC continuation checkpoint

- Current project tree fingerprint is `aed4a11412c3f6541458f4e66f1fd4dd59cb07d966e69cd7aa8dfe4e5eef3ef0`; generated evidence and this progress file are excluded by the documented fingerprint policy.
- The latest complete `make verify` remains historical at tree `fa2bf15b...`; no claim has been carried forward to the modified tree. A current-tree `make snapshot-preflight` is running under `artifacts/20261229T184330.494350Z-ui-snapshot-preflight/`.
- Independent baseline review found that JSON `schema_version: true` compared equal to integer 1 in Python. The parser now requires an actual integer type. Regression tests reject both Boolean and floating-point version values.
- Added isolated `snapshot_baseline.main()` tests for a missing matching baseline (exit 11, NOT_RUN records) and a corrupt manifest (exit 1, FAIL records). Added summary/facet propagation fixtures for both states. This exposed and fixed acceptance-index aggregation so a failed V06 snapshot-baseline facet can no longer be hidden by the broader native UI row remaining NOT_RUN.
- `PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_verification_support.py` passes after these changes. `make lint` and `make architecture-check` also passed on this tree. An earlier snapshot preflight passed before the final validation-code changes and is not current evidence.
- Current offscreen preflight `artifacts/20261229T184330.494350Z-ui-snapshot-preflight/result.json` passed with 76 PNGs and no desktop interaction. Matching source-controlled baseline check `artifacts/20261229T184637.204644Z-snapshot-baseline/result.json` passed for all 76 images on macOS 27.2.1 arm64. Full verification still needs to be run.
- A read-only independent review of the new V06 propagation change has been requested and is pending.
- Next: finish current snapshot preflight; run the source-controlled baseline check; review and fix any independent-review findings; run focused presentation and integration checks and the complete `make verify`; rebuild and validate the current unsigned app and DMG; refresh the acceptance index and report actual completion levels.

## 2026-12-29 19:26 UTC · current full verification checkpoint

- Current complete verification is `artifacts/20261229T190919.675042Z-verify/summary.json`, source tree `554fe213429c2316717b68c437c04586d534ec0559254826688619181950349e`. The tree stayed unchanged for every check. The command completed all targets with no `FAIL` check. Its process exit is nonzero by contract because external and formal release requirements remain unresolved.
- PASS checks include bootstrap, verification harness, lint, architecture negatives, Debug and Release builds, V03 unit/property coverage and mutation testing, local integration/storage/configuration locks, presentation revision, CLI safety, offscreen snapshot preflight, source-controlled baseline comparison, mutation-lock process, Thread Sanitizer, and local package validation.
- V03 evidence is `artifacts/20261229T191001.083506Z-unit-property-coverage/coverage-summary.json`. Domain is 1645/1684 (97.68%), Application is 3022/3289 (91.88%), and all first-party production code is 17647/21210 (83.20%). The seeded property suites and mutation checks passed.
- Current offscreen preflight is `artifacts/20261229T191346.948463Z-ui-snapshot-preflight/result.json`. It contains 76 valid bilingual light/dark, narrow, multi-display, recovery, settings, snap and reflow images. `artifacts/20261229T191638.694102Z-snapshot-baseline/result.json` matches all 76 PNGs byte-for-byte for macOS 27.2.1 arm64. This is offscreen NSHostingView evidence only.
- Release-local evidence is `artifacts/20261229T191747.162068Z-release-local-artifacts/result.json`. The unsigned App and read-only UDZO DMG were rebuilt and structurally validated. The latest DMG SHA-256 is `ad3bba3ce1b27331e4a05ce67a19279174f30e96ae6fa552d08fd99997fe45da` at the local-package check. The formal release preflight rebuilt again and recorded DMG SHA-256 `6c177becbd2dedadce39ff01f23a181442433e0f545356277deb2787a6c6aab8` in `artifacts/20261229T191836.243431Z-release-materials/result.json`. Both values identify unsigned local artifacts only.
- The acceptance index was regenerated and reports 57 rows with 4 PASS, 5 BLOCKED and 48 NOT_RUN. Completion levels are `local_engineering=NOT_RUN`, `real_environment=BLOCKED`, and `formal_release=BLOCKED`. `python3 scripts/acceptance_index.py check` exits successfully.
- V05 E01-E12, native V06 task/keyboard/focus/VoiceOver/settings validation, V07 fixed Release performance B01-B08, macOS 14 comparison, Address Sanitizer/Main Thread Checker/Leaks and full V08 stability matrix remain NOT_RUN or BLOCKED. V09 remains BLOCKED for Developer ID signing, notarization, Gatekeeper, isolated clean install/upgrade/uninstall, production Sparkle signatures and the real 15-second desktop demonstration.
- Latest independent UI review found no P0/P1 visual defects in the 76 offscreen images. It noted a P2 thumbnail text truncation (`Bro...`/`Ter...`) in permission-required example images and a stale baseline `captured_from_tree` provenance field. The baseline images match current rendered bytes, while native UI behavior and accessibility remain unverified.
- Security hardening completed in this slice. Baseline schema versions now reject JSON booleans/floats, preflight and baseline paths reject symlinked project/artifacts ancestors and outside resolution, non-object manifests return structured failure, and snapshot entries require the strict six-field schema. Regression tests cover missing/corrupt baseline reports, status propagation, CI target exclusion, criterion-report mismatches and symlink escape.
- PaneSketch v1.0 is not declared complete or release-ready.

## 2026-12-29 20:06 UTC · snapshot baseline and verification hardening checkpoint

- Fixed the reviewed P2 thumbnail truncation in `Sources/PaneSketchPresentation/LayoutEditorView.swift` with SwiftUI tightening and a smaller minimum scale factor. Review showed exactly two changed images, `editor-permission-required-en.png` and `editor-permission-required-zh-Hans.png`. The proposed images are preserved in `artifacts/20261229T193319.077904Z-snapshot-baseline/baseline-before-update/`, with the reason recorded in `baseline-update-note.txt`.
- Updated the macOS 27.2.1 arm64 source-controlled baseline manifest and the two reviewed PNGs. The current tree preflight and baseline comparison pass for all 76 images. Current evidence is `artifacts/20261229T195221.024012Z-ui-snapshot-preflight/result.json` and `artifacts/20261229T195516.615679Z-snapshot-baseline/result.json`. This remains offscreen `NSHostingView` evidence and does not establish native UI or VoiceOver acceptance.
- Applied verification hardening from independent review. `scripts/snapshot_baseline.py` now rejects a symlinked project-root trust-boundary escape. `scripts/acceptance_index.py` now reads criterion reports even when a target is `NOT_RUN`, `BLOCKED` or `FAIL`, so a criterion-level `FAIL` cannot be hidden. Regression fixtures were added to `scripts/test_verification_support.py`. The focused support test, lint, architecture check, coverage/property/mutation suite and full verification all passed their applicable checks.
- Latest full verification is `artifacts/20261229T194750.771178Z-verify/summary.json`, source tree `ff0fcd1252aae8c396c45813d3c925f97436b63437a00e0a364ba815a69656e5`. The tree stayed unchanged throughout the run. There were 16 PASS checks, 3 NOT_RUN checks and 1 BLOCKED check, with no FAIL check. `python3 scripts/acceptance_index.py check` passes.
- V03 coverage evidence is `artifacts/20261229T194833.542003Z-unit-property-coverage/coverage-summary.json`. Domain is 1645/1684 (97.68%), Application is 3022/3289 (91.88%), and all first-party production code is 17649/21212 (83.20%). Seeded property suites and mutation testing passed.
- The local unsigned package check is `artifacts/20261229T195626.608922Z-release-local-artifacts/result.json`. App bundle SHA-256 is `b570f911e2c6dbd4e51b83abe1b82d844c704d57d63eb665d2d7a6a018533482`. DMG SHA-256 is `3eda8610a231cccea173b39db1df9f195c164dd46ca3fe568eba7476bae044f0`. The later formal release preflight is `artifacts/20261229T195704.329275Z-release-materials/result.json`, which rebuilt the same unsigned app and recorded DMG SHA-256 `bd3ed84c19e519031d2d87fec558ad064d5a2adc836a58a4b7c5d02994ce7f27`. It remains BLOCKED because Developer ID signing, notarization, Gatekeeper, isolated install/upgrade/uninstall, production update signatures and the 15-second real desktop demonstration are unavailable.
- Native UI task automation, keyboard focus, VoiceOver, accessibility settings, cross-application E01-E12, fixed Release performance samples, Address Sanitizer, Main Thread Checker, Leaks, macOS 14 comparison and long-duration stability remain NOT_RUN. No real PaneSketch app was launched and no user windows were inspected or moved.
- Acceptance index remains 57 rows with 4 PASS, 5 BLOCKED and 48 NOT_RUN. Completion levels remain `local_engineering=NOT_RUN`, `real_environment=BLOCKED`, and `formal_release=BLOCKED`. PaneSketch v1.0 is not declared complete or release-ready.

## 2026-12-30 01:02 UTC · corrected invalid-zone snapshot evidence

- Independent UI/UX review of the latest prior snapshot set found a P2 fixture-evidence defect in the invalid custom-zone screenshots. The old fixture attempted to save an invalid region directly through the model, then initialized the settings view from the model's retained valid value. This did not establish a product data-loss defect.
- The fixture now injects the rejected draft into `PaneSketchSettingsView` and asserts `status.snapZonesInvalidRegion`. Current source passed `make lint` (`artifacts/20261230T005133.999779Z-lint/result.json`) and offscreen snapshot preflight (`artifacts/20261230T005205.685751Z-ui-snapshot-preflight/result.json`). The independent UI/UX follow-up reviewed the new English and Simplified Chinese images and found no P0/P1/P2 visual issue. Both show trigger values 90/90/30/30 and the localized warning without truncation.
- The source-controlled macOS 27.2.1 arm64 baseline now updates exactly `settings-invalid-zone-en-light.png` and `settings-invalid-zone-zh-Hans-light.png`. Previous images and manifest plus proposed replacements are retained in `artifacts/20261230T005730.013301Z-snapshot-baseline-update/`. A fresh snapshot/baseline comparison is still required because the baseline manifest changed the source-tree identity.
- The latest full verification before this fixture/baseline change is `artifacts/20261230T002909.938523Z-verify/summary.json`, fingerprint `a6607ff61f03b80f947969ee0a644fe590b9212d31585c84c54c26cfb7f9dca0`. It completed without a FAIL check and reported `local_engineering=PASS`, `real_environment=BLOCKED`, and `formal_release=BLOCKED`. It is historical for the current tree.
- On that historical tree, V03 measured Domain 1645/1684 (97.68%), Application 3022/3289 (91.88%), and all first-party production code 17700/21270 (83.22%). Seeded property tests and mutation testing passed. Current-tree V03 evidence will be established by the next full run.
- Historical local package validation passed for the unsigned `.app` and read-only DMG at `artifacts/20261230T003755.643090Z-release-local-artifacts/result.json`. Historical release materials remained blocked at `artifacts/20261230T003846.771400Z-release-materials/result.json` for signing/notarization/Gatekeeper, isolated install and update-chain evidence, and the real demo. These hashes do not identify a signed or notarized release.
- V05 is still genuinely incomplete: `scripts/e2e.py` has no E01-E12 orchestration, independent frame readback, cleanup, or redacted evidence capture. The current WindowTestHost is a bare executable without a bundle ID or control/readback protocol. The current main user desktop is not a disposable test session. Shell Accessibility trust does not establish trust for PaneSketch or the observer. No App was launched and no user windows were inspected or moved.
- Current indexed acceptance data is stale until the next full `make verify`. Remaining external gates include V05 real cross-app tests, V06 native tasks/VoiceOver/preferences, V07 fixed Release samples, macOS 14 compatibility, additional V08 diagnostics/stability, and V09 signing, notarization, Gatekeeper and isolated install/upgrade/uninstall.
- Current pre-baseline source fingerprint is `c5b91e72cd72ac3a83cfcf6076b5c587dee67b27edda2176bd00acbcddce510a`. The next verification must run on the baseline-updated tree and refresh `docs/acceptance-index.csv`. PaneSketch v1.0 is not declared fully complete or release-ready.

## 2026-12-30 01:24 UTC · validation and baseline provenance follow-up

- Full verification on commit `040d2a3` completed in `artifacts/20261230T010330.547757Z-verify/summary.json`. The source tree stayed at `c5b91e72cd72ac3a83cfcf6076b5c587dee67b27edda2176bd00acbcddce510a`, Git was clean, the acceptance index checked successfully, and there were no FAIL checks. Completion was `local_engineering=PASS`, `real_environment=BLOCKED`, `formal_release=BLOCKED`. This run is historical after the follow-up change below.
- V03 on that run measured Domain 1645/1684 (97.68%), Application 3022/3289 (91.88%), and all first-party production code 17708/21276 (83.23%). Seeded properties, mutation checks and Thread Sanitizer passed. The unsigned local App and DMG check passed. Real V05, V06 and V07 criteria remain NOT_RUN; macOS 14 and formal signed-distribution checks remain BLOCKED.
- The snapshot test now asserts `status.snapZonesInvalidRegion` after each English and Simplified Chinese view render. `make lint` passed at `artifacts/20261230T011939.162387Z-lint/result.json`. The latest preflight at `artifacts/20261230T012004.771820Z-ui-snapshot-preflight/result.json` passed with 76 valid snapshots and both `LayoutEditorSnapshotTests` passing. An independent code/test reviewer confirmed the assertion runs after each hosted view render.
- An independent evidence reviewer found the baseline's `capture_evidence` field still pointed to the pre-replacement run. The manifest is corrected to reference `artifacts/20261230T012004.771820Z-ui-snapshot-preflight/snapshot-manifest.json`, with `captured_from_tree` matching that capture. All 76 PNG hashes, byte counts and dimensions were programmatically checked against that manifest. The prior manifest is archived in `artifacts/20261230T012417.375310Z-snapshot-provenance-correction/`.
- `docs/acceptance-index.csv` still describes the previous full run until a final full `make verify` runs on the provenance-corrected tree. Do not use the previous index as current completion evidence.

## 2026-12-30 01:45 UTC · final current-tree verification

- Authoritative full run: `artifacts/20261230T012522.223232Z-verify/summary.json`, commit `f0b2c38`, source fingerprint `526129865d036dc92088405372d9ed0a618d0018543a7caa573be177162c504c`. Source inputs stayed unchanged. `make verify` returned nonzero because required real/formal checks remain `NOT_RUN` or `BLOCKED`. There were 17 PASS checks, 2 BLOCKED, 3 NOT_RUN, and 0 FAIL. The summary's acceptance index validation is PASS.
- Completion levels are `local_engineering=PASS`, `real_environment=BLOCKED`, and `formal_release=BLOCKED`. The index has 57 rows with 5 PASS, 7 BLOCKED and 45 NOT_RUN. M0-M8 are not claimed fully complete because required real and formal facets remain open.
- V03 at `artifacts/20261230T012614.783606Z-unit-property-coverage/coverage-summary.json` reports Domain 1645/1684 (97.68%), Application 3022/3289 (91.88%), and all first-party production code 17708/21276 (83.23%). The 1,000-case seeded properties, mutation tests and Thread Sanitizer passed. The exporter produced no Swift branch records.
- V06 local snapshot preflight is `artifacts/20261230T013004.806814Z-ui-snapshot-preflight/result.json`; source-controlled baseline comparison is `artifacts/20261230T013254.096998Z-snapshot-baseline/result.json`. All 76 bilingual offscreen images pass, including the corrected invalid-zone values in English and Simplified Chinese. Independent UI/UX review found no remaining visual defect in those images. This does not verify native interactions, keyboard focus or VoiceOver.
- V09 local package validation is `artifacts/20261230T013405.223206Z-release-local-artifacts/result.json`. Candidate manifest `artifacts/20261230T013405.223206Z-release-local-artifacts/candidate-artifact-manifest.json` binds version 1.0.0 and this source tree. App bundle SHA-256 is `b9ab9b7f89c17c36f06fc4e2f25604b064a4e71982159aaabaa826e80769bba`; executable SHA-256 is `24f7464ab4038851e79015d1c99c41e0a0d4a8ffa793d22f389fbcc84844025c`; DMG SHA-256 is `089a4f898e4dadbc438b026efa265be265bd758d27e6e4665510115a6953c4a4`. The app and DMG are explicitly unsigned and unnotarized; no update feed is configured. `release-check` is BLOCKED.
- V05's orchestration remains unimplemented. `scripts/e2e.py` returns `NOT_RUN` for E01-E12 because there is no external-input driver, independent frame observer, cleanup protocol or redacted evidence capture. `Sources/WindowTestHost/main.swift` is still a bare SwiftPM executable without a stable app bundle ID. The architecture review confirmed a disposable authorized desktop is needed, and that the current shell's Accessibility trust does not establish app or observer permission. No PaneSketch app was launched and no user windows were touched.
- V06 native UI tasks and accessibility settings, V07 B01-B08 fixed Release samples, E01-E12, macOS 14 compatibility, additional V08 diagnostics/stability, signed update behavior, clean install/upgrade/uninstall, Gatekeeper acceptance and the real 15-second demonstration remain unverified or blocked. The next actual acceptance step needs an isolated authorized macOS test session, the required OS/hardware matrix, and separately approved production release credentials.
- Independent reviews in this continuation are recorded in `artifacts/20261230T014522Z-independent-reviews/reviews.md`. Architecture review documented the V05 gap and safe host direction; code/test review confirmed the injected draft does not change normal settings initialization and that the error assertion runs after render; UI/UX review confirmed both replacement screenshots and found no remaining issue; baseline review verified exact 76-image path, hash, byte-count and dimension agreement and confirmed the corrected provenance reference.
- PaneSketch v1.0 is not declared fully complete or release-ready.

## 2026-12-30 02:50 UTC · current committed verification and host preparation

- Commit 201d188 adds stable app-side identifiers to the controlled window host, a safe local app-bundle packager, and an evidence-manifest check target. The host packager builds an ad-hoc signed macOS 14+ test-host bundle, verifies the Info.plist and signature identity, records toolchain and tree identity, uses per-run scratch, refuses symlinked path components, atomically publishes with macOS RENAME_EXCL, and never launches the bundle. Existing staging, scratch, final-destination and evidence-manifest collisions have regression tests. Eight focused Python tests pass.
- Independent architecture/code review found no P0/P1 issue. The reviewer confirmed the host remains unlaunched and that a stable NSWindow identifier is fixture metadata only until an independent AX observer demonstrates visibility. Independent acceptance-mapping review confirmed the package preflight does not advance V05 or E01-E12. A conditional same-UID path-replacement race remains outside the trusted runner threat model.
- The real local target passed at artifacts/20261230T023800.494389Z-e2e-test-host-package/result.json. Its copied manifest is covered by that result's artifact SHA-256. It binds tree 609225e17541825d2f169de88e6a95e9f5df79d65c35a665e52b318205dce7ed, bundle ID dev.panesketch.WindowTestHost, local ad-hoc signature and launched=false. No PaneSketch app or test-host window was launched.
- Current authoritative full verification is artifacts/20261230T023705.151304Z-verify/summary.json on commit 201d188, macOS 27.2.1 arm64, with the source tree unchanged. It records 18 PASS, 2 BLOCKED, 3 NOT_RUN and 0 FAIL checks. The acceptance index passes validation. make verify returns nonzero because outstanding real-environment and formal-release requirements remain open.
- Completion is local_engineering=PASS, real_environment=BLOCKED and formal_release=BLOCKED. The index has 57 rows with 5 PASS, 7 BLOCKED and 45 NOT_RUN. M0-M8 are still open because their full exit contracts have not all been met.
- V03 evidence at artifacts/20261230T023809.798861Z-unit-property-coverage/coverage-summary.json reports Domain 1645/1684 (97.68%), Application 3022/3289 (91.88%), and all first-party production code 17708/21276 (83.23%). The 1,000-case seeded properties, mutation suite and Thread Sanitizer pass. llvm-cov exported no Swift branch records.
- Snapshot preflight artifacts/20261230T024159.093574Z-ui-snapshot-preflight/result.json and baseline comparison artifacts/20261230T024445.730737Z-snapshot-baseline/result.json pass for all 76 bilingual offscreen images. The full UI target also rendered all 76 images but remains NOT_RUN for native tasks, VoiceOver and accessibility settings.
- Local package validation at artifacts/20261230T024556.451169Z-release-local-artifacts/result.json rebuilt and verified the unsigned app and read-only UDZO DMG. App bundle SHA-256 is b9ab9b7f89c17c36f06fc4e2f25604b064a4e71982159aaabaa826e80769bba, executable SHA-256 is 24f7464ab4038851e79015d1c99c41e0a0d4a8ffa793d22f389fbcc84844025c, and DMG SHA-256 is 958b0a6a6c66f8a9d07756b36c3357a880cce141afdc932c759e1f12b09cd0ab. Signing, notarization, Gatekeeper, clean install/upgrade/uninstall and the signed update chain remain BLOCKED.
- V05 is NOT_RUN because external-input orchestration, independent frame observation, cleanup and redacted E01-E12 evidence capture are not implemented. V07 is NOT_RUN because the fixed Release sample harness and independent observer are absent. macOS 14 comparison is BLOCKED. These statuses do not change after the local host package passes.
- A prior full run on this tree exposed an incomplete acceptance target crosswalk. The new package target is now represented consistently in full and CI target sets, record mappings and synthetic pipeline fixtures. The current full run and acceptance-index validation pass after that fix.
- Next work remains the fail-closed isolated E2E harness and actual E01-E12 execution, native V06 task/accessibility validation, B01-B08 fixed-machine measurements, macOS 14 and other V08 diagnostics, then credentialed release checks when the required user-controlled environment and credentials are available.
- PaneSketch v1.0 is not declared complete or release-ready.

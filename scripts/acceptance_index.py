#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime
import functools
import hashlib
import math
import csv
import json
import pathlib
import re
import stat
import struct
import sys
import tempfile
import zlib

from verification_support import tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
INDEX = ROOT / "docs/acceptance-index.csv"
VALID_STATUSES = {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
REQUIRED_ITEMS = (
    {f"M{number}" for number in range(9)}
    | {f"R{number:02}" for number in range(1, 11)}
    | {f"V{number:02}" for number in range(1, 11)}
    | {f"I{number:02}" for number in range(1, 9)}
    | {f"E{number:02}" for number in range(1, 13)}
    | {f"B{number:02}" for number in range(1, 9)}
)
FULL_SUMMARY_TARGETS = {
    "bootstrap", "verification-self-test", "lint", "architecture-check",
    "build-debug", "build-release", "test", "integration-test",
    "e2e-host-package",
    "packaging-config-test", "presentation-test", "cli-smoke-test",
    "mutation-lock-test", "diagnostic-test", "package-local-check",
    "release-check", "ui-test",
    "e2e", "benchmark", "snapshot-preflight", "snapshot-baseline",
    "performance-matrix",
    "e2e-harness-contract",
}
MILESTONE_ITEMS = {f"M{number}" for number in range(9)}
FACET_APPLICABILITY: dict[str, set[str]] = {
    **{item: {"local", "real"} for item in MILESTONE_ITEMS - {"M8"}},
    "M8": {"local", "real", "formal"},
    **{f"R{number:02}": {"local", "real"} for number in range(1, 9)},
    "R09": {"local"},
    "R10": {"local", "formal"},
    **{f"I{number:02}": {"local", "real"} for number in (1, 2, 3, 4, 6, 7)},
    "I08": {"local", "formal"},
    "V06": {"local"},
    "V09": {"local"},
    "V05": {"local", "real"},
}

def _schema_version_is_one(value: object) -> bool:
    return type(value) is int and value == 1

FACET_CRITERIA: dict[tuple[str, str], set[str]] = {
    ("M0", "local"): {"research-and-product-contract", "architecture-and-design-records",
                            "runnable-app-build", "verification-plan-and-index"},
    ("M0", "real"): {"independent-real-ax-read-write-probe"},
    ("M1", "local"): {"permission-and-window-ports", "window-discovery-and-mutation-use-cases",
                            "safe-failure-and-recovery-tests"},
    ("M1", "real"): {"authorization-read-write-revocation-and-recovery"},
    ("M2", "local"): {"snap-zones-and-custom-regions", "modifier-drag-selector-state-machine",
                            "keyboard-and-menu-alternative", "cancel-commit-preview-undo-tests"},
    ("M2", "real"): {"real-hotkey-gesture-preview-cancel-and-commit"},
    ("M3", "local"): {"layout-editor-and-validation", "per-display-rules-and-bindings",
                            "save-share-import-export", "batch-apply-and-group-undo"},
    ("M3", "real"): {"independent-real-batch-apply-and-undo"},
    ("M4", "local"): {"workspace-snapshot-and-matching", "topology-change-invalidation",
                            "ambiguous-restore-requires-choice", "local-recovery-tests"},
    ("M4", "real"): {"physical-display-hotplug-sleep-wake-and-restore"},
    ("M5", "local"): {"floating-tiling-hybrid-policies", "automatic-reflow-and-exclusions",
                            "pause-and-manual-override", "local-policy-tests"},
    ("M5", "real"): {"real-tiling-hybrid-and-input-parity"},
    ("M6", "local"): {"cli-and-external-url-entrypoints", "shortcuts-intent-source",
                            "versioned-config-and-migration", "english-and-simplified-chinese",
                            "entrypoint-contract-tests"},
    ("M6", "real"): {"installed-app-shortcut-and-entrypoint-parity"},
    ("M7", "local"): {"accessibility-semantics-and-recovery-states",
                            "repeatable-visual-snapshot-suites", "performance-harnesses",
                            "regression-results"},
    ("M7", "real"): {"native-accessibility-tasks", "release-performance-budgets"},
    ("M8", "local"): {"reproducible-app-and-dmg", "ci-release-scripts-and-docs",
                            "update-preparation-and-cask-draft", "versioned-release-materials"},
    ("M8", "real"): {"real-desktop-demo-and-installation-review"},
    ("M8", "formal"): {"release-integrity-and-report-generation-contracts"},
    ("V05", "real"): {"independent-cross-app-e01-e12"},
    ("R01", "local"): {"permission-state-and-coexistence-tests"},
    ("R01", "real"): {"trusted-authorization-and-application-coexistence"},
    ("R02", "local"): {"snap-selector-geometry-and-state-tests"},
    ("R02", "real"): {"cross-app-gesture-and-pointer-release"},
    ("R03", "local"): {"layout-canvas-rules-persistence-and-transfer-tests"},
    ("R03", "real"): {"native-layout-editing-and-import-export"},
    ("R04", "local"): {"window-match-plan-undo-recovery-tests"},
    ("R04", "real"): {"independent-window-apply-undo-readback"},
    ("R05", "local"): {"workspace-topology-ambiguity-and-retry-tests"},
    ("R05", "real"): {"physical-display-hotplug-and-restore"},
    ("R06", "local"): {"mode-reflow-exclusion-and-pause-tests"},
    ("R06", "real"): {"native-tiling-hybrid-and-input-parity"},
    ("R07", "local"): {"cli-url-intents-migration-and-localization-tests"},
    ("R07", "real"): {"installed-shortcuts-and-entrypoint-parity"},
    ("R08", "local"): {"offscreen-bilingual-snapshot-manifest"},
    ("R08", "real"): {"native-tasks-keyboard-voiceover-and-settings-matrix"},
    ("R09", "local"): {"swift6-modules-dependencies-and-architecture-checks"},
    ("R10", "local"): {"release-materials-and-cask-draft"},
    ("R10", "formal"): {"signed-notarized-distribution-and-install-upgrade"},
    **{(f"I{number:02}", "local"): {criterion} for number, criterion in {
        1: "injected-ax-port-and-readback-contracts", 2: "logical-coordinate-and-topology-contracts",
        3: "command-queue-listener-and-undo-contracts", 4: "matching-rules-and-exclusion-contracts",
        6: "cli-url-and-shortcuts-intent-contracts", 7: "topology-mode-and-pause-contracts",
        8: "privacy-export-offline-and-update-opt-out-contracts",
    }.items()},
    **{(f"I{number:02}", "real"): {criterion} for number, criterion in {
        1: "production-ax-adapter-and-window-readback", 2: "mixed-scale-physical-display-and-dock",
        3: "real-ax-event-loop-and-stale-callbacks", 4: "real-multiwindow-ambiguity-and-exclusions",
        6: "native-shortcuts-and-cross-entrypoint-parity", 7: "real-hotplug-mode-switch-and-recovery",
    }.items()},
    ("I08", "formal"): {"signed-update-chain-and-offline-privacy-validation"},
    ("V06", "local"): {"offscreen-en-zh-snapshots", "light-dark-narrow-multidisplay",
                            "offscreen-bilingual-snapshot-manifest", "source-controlled-ui-snapshot-regressions"},
    ("V05", "local"): {"e2e-harness-orchestration-control-observation-cleanup-evidence"},
    ("V09", "local"): {"app-bundle-build-and-manifest", "dmg-readonly-validation",
                            "ci-and-cask-consistency", "install-docs-and-release-notes"},
}
FACET_TARGETS: dict[tuple[str, str], dict[str, str]] = {}

def _assign_facet_target(item: str, facet: str, target: str) -> None:
    FACET_TARGETS[(item, facet)] = {
        criterion: target for criterion in FACET_CRITERIA[(item, facet)]
    }

_assign_facet_target("M0", "local", "verification-self-test")
FACET_TARGETS[("M0", "local")].update({
    "research-and-product-contract": "bootstrap",
    "architecture-and-design-records": "architecture-check",
    "runnable-app-build": "build-release",
})
for item in ("M1", "M2", "M4", "M5", "R01", "R02", "R04",
             "R05", "R06", "I01", "I02", "I03", "I04", "I07"):
    _assign_facet_target(item, "local", "test")
_assign_facet_target("M3", "local", "test")
FACET_TARGETS[("M3", "local")]["save-share-import-export"] = "test"
_assign_facet_target("R03", "local", "test")
_assign_facet_target("M6", "local", "cli-smoke-test")
_assign_facet_target("V05", "local", "e2e-harness-contract")
_assign_facet_target("V05", "real", "e2e")
FACET_TARGETS[("M6", "local")].update({
    "cli-and-external-url-entrypoints": "test",
    "shortcuts-intent-source": "test",
    "entrypoint-contract-tests": "test",
    "versioned-config-and-migration": "test",
    "english-and-simplified-chinese": "lint",
})
for item in ("M7", "R08"):
    _assign_facet_target(item, "local", "test")
_assign_facet_target("V06", "local", "snapshot-preflight")
FACET_TARGETS[("V06", "local")]["source-controlled-ui-snapshot-regressions"] = "snapshot-baseline"
FACET_TARGETS[("M7", "local")]["repeatable-visual-snapshot-suites"] = "snapshot-preflight"
FACET_TARGETS[("R08", "local")]["offscreen-bilingual-snapshot-manifest"] = "snapshot-preflight"
_assign_facet_target("M8", "local", "package-local-check")
FACET_TARGETS[("M8", "local")]["ci-release-scripts-and-docs"] = "package-local-check"
_assign_facet_target("R09", "local", "architecture-check")
_assign_facet_target("R10", "local", "package-local-check")
_assign_facet_target("R07", "local", "cli-smoke-test")
FACET_TARGETS[("R07", "local")]["cli-url-intents-migration-and-localization-tests"] = "test"
_assign_facet_target("I06", "local", "test")
_assign_facet_target("I08", "local", "test")
FACET_CRITERIA[("I08", "local")].add("diagnostic-log-privacy")
FACET_TARGETS[("I08", "local")]["diagnostic-log-privacy"] = "lint"
_assign_facet_target("V09", "local", "package-local-check")
FACET_TARGETS[("M7", "local")]["performance-harnesses"] = "performance-matrix"
for item in ("M0", "M1", "M2", "M3", "M4", "M5", "M6",
             "M8", "R01", "R02", "R04", "R05", "R06", "R07",
             "I01", "I02", "I03", "I04", "I06", "I07"):
    _assign_facet_target(item, "real", "e2e")
_assign_facet_target("M7", "real", "ui-test")
FACET_TARGETS[("M7", "real")].update({
    "release-performance-budgets": "benchmark",
})
_assign_facet_target("R03", "real", "ui-test")
_assign_facet_target("R08", "real", "ui-test")
_assign_facet_target("M8", "real", "release-check")
_assign_facet_target("R10", "formal", "release-check")
_assign_facet_target("I08", "formal", "release-check")
_assign_facet_target("M8", "formal", "verification-self-test")
FACET_CRITERION_REPORT_IDS: dict[tuple[str, str, str], str] = {
    ("V05", "local", "e2e-harness-orchestration-control-observation-cleanup-evidence"): "V05.local.e2e-harness-orchestration-control-observation-cleanup-evidence",
    ("M8", "real", "real-desktop-demo-and-installation-review"): "M8.real.real-desktop-demo-and-installation-review",
    ("R10", "formal", "signed-notarized-distribution-and-install-upgrade"): "R10.formal.signed-notarized-distribution-and-install-upgrade",
    ("I08", "formal", "signed-update-chain-and-offline-privacy-validation"): "I08.formal.signed-update-chain-and-offline-privacy-validation",
    ("M8", "local", "ci-release-scripts-and-docs"): "M8.local.ci-release-scripts-and-docs",
    ("M8", "local", "reproducible-app-and-dmg"): "M8.local.reproducible-app-and-dmg",
    ("M8", "local", "update-preparation-and-cask-draft"): "M8.local.update-preparation-and-cask-draft",
    ("M8", "local", "versioned-release-materials"): "M8.local.versioned-release-materials",
    ("V09", "local", "app-bundle-build-and-manifest"): "V09.local.app-bundle-build-and-manifest",
    ("V09", "local", "dmg-readonly-validation"): "V09.local.dmg-readonly-validation",
    ("V09", "local", "ci-and-cask-consistency"): "V09.local.ci-and-cask-consistency",
    ("V09", "local", "install-docs-and-release-notes"): "V09.local.install-docs-and-release-notes",
    ("V06", "local", "offscreen-en-zh-snapshots"): "V06.local.offscreen-en-zh-snapshots",
    ("V06", "local", "light-dark-narrow-multidisplay"): "V06.local.light-dark-narrow-multidisplay",
    ("V06", "local", "offscreen-bilingual-snapshot-manifest"): "V06.local.offscreen-bilingual-snapshot-manifest",
    ("V06", "local", "source-controlled-ui-snapshot-regressions"): "V06.local.source-controlled-ui-snapshot-regressions",
    ("M7", "local", "repeatable-visual-snapshot-suites"): "M7.local.repeatable-visual-snapshot-suites",
    ("R08", "local", "offscreen-bilingual-snapshot-manifest"): "R08.local.offscreen-bilingual-snapshot-manifest",
}

def _test_case(suite: str, method: str) -> str:
    return f"{suite}/{method}"

FACET_TEST_CASES: dict[tuple[str, str, str], set[str]] = {
    ("M1", "local", "permission-and-window-ports"): {
        _test_case("PaneSketchIntegrationTests.AccessibilityResultMapperTests", "testAXRemoteTimeoutAndRevokedTrustMapToStablePortFailures"),
        _test_case("PaneSketchIntegrationTests.MacAccessibilityWindowChangeNotifierTests", "testTrustRevocationClosesObserversAndRestorationAllowsRebuild"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testPermissionRequestRefreshAndRevocationUpdateWindowSnapshotsSafely"),
    },
    ("M1", "local", "safe-failure-and-recovery-tests"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitReadbackUnavailableLeavesUnknownRecoveryAndSkipsRemainingEntries"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoReadbackMismatchUpdatesRecoveryAndSafeRetryCompletes"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoWriteFailureKeepsRecoveryEntryAndCanBeRetried"),
    },
    ("M1", "local", "window-discovery-and-mutation-use-cases"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testPrepareClassifiesInvisibleFixedFullScreenExcludedMissingAndUnboundRegions"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testPrepareNeverSelectsAnAuxiliaryPanelAsAStandardWindow"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testAmbiguousMatchingProducesSelectionAndWritesNothing"),
    },
    ("M2", "local", "cancel-commit-preview-undo-tests"): {
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testModifierDragPreviewsWithoutWritingAndMouseUpReturnsOneCommit"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testEscapeModifierReleaseAndTopologyChangeCancelWithoutCommit"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitReadbackAndUndoRestoreOnlyChangedWindow"),
    },
    ("M2", "local", "modifier-drag-selector-state-machine"): {
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testModifierDragPreviewsWithoutWritingAndMouseUpReturnsOneCommit"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testModifierDragCanSelectAcrossNegativeCoordinateDisplayAndSharedEdge"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testConcurrentSecondFinishCannotDuplicateFirstCommit"),
    },
    ("M2", "local", "snap-zones-and-custom-regions"): {
        _test_case("PaneSketchDomainTests.SnapZoneTests", "testTriggerUsesNormalizedUsableAreaAndTargetMapsBackToGlobalCoordinates"),
        _test_case("PaneSketchDomainTests.SnapZoneTests", "testZoneValidationRejectsUnboundedOrDegenerateGeometryAndDuplicateIDs"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testCustomSnapZonePreviewsSeparateTargetAndCommitsOnlyAfterMouseUp"),
    },
    ("M2", "local", "keyboard-and-menu-alternative"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testSnapSelectorSupportsKeyboardSelectionAndRejectsOutOfBoundsPointer"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testArrowSelectionLeavesCustomZoneAndUsesStandardAction"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testModifierDragSupportsKeyboardDirectionAndConfirmation"),
    },
    ("M3", "local", "layout-editor-and-validation"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testSplitAndMergeSelectedRegionPreserveSiblingTree"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testInvalidRatioGapDuplicateAndUnknownMinimumAreRejected"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testSplitGapEditorUsesWideDisplayBoundsForDeepNest"),
    },
    ("M3", "local", "per-display-rules-and-bindings"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testWindowMatcherHandlesExclusionMissingAndUnconstrainedRules"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testWorkspaceTopologyShapeResolvesRenamedDisplayID"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testSameWindowCannotBeBoundToTwoRegions"),
    },
    ("M3", "local", "batch-apply-and-group-undo"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testTilingAssignmentsCommitAndUndoAsOneExplicitBatch"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCancelledBatchKeepsCompletedUndoAndSkipsRemainingWindows"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testTopologyChangeDuringBatchStopsRemainingWritesAndKeepsUndo"),
    },
    ("M3", "local", "save-share-import-export"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testLayoutTransferTextJSONPrivacyAndValidationErrors"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testLayoutTransferActionsExportAndImportValidatedCopies"),
        _test_case("PaneSketchIntegrationTests.ConfigurationContractTests", "testLayoutExportImportRoundTripIsLocalIdentityFreeAndDoesNotOverwrite"),
    },
    ("M4", "local", "workspace-snapshot-and-matching"): {
        _test_case("PaneSketchDomainTests.DisplayTopologyShapeTests", "testOriginShiftDoesNotChangeShapeAndReturnsOpaqueMapping"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCrossProcessWindowAndDisplayChoicesSurviveSourceDisplayDisconnect"),
      _test_case("PaneSketchIntegrationTests.FileConfigurationStoreTests", "testWorkspaceDisplayTopologyShapeRoundTripsAndLegacyWorkspaceDefaultsToNil"),
    },
    ("M4", "local", "topology-change-invalidation"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testChangedTopologyInvalidatesPlanBeforeWrite"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testActiveAutomaticWorkspaceDoesNotReflowAfterSavedTopologyChanges"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testChangedWorkspaceTopologyCanBePreviewedAfterExplicitDisplayChoice"),
    },
    ("M4", "local", "ambiguous-restore-requires-choice"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testPrepareRejectsAmbiguousWorkspaceTopologyBeforeWindowEnumeration"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testApplyingWorkspaceWithAmbiguousSavedTopologyAsksForDisplayChoice"),
    },
    ("M4", "local", "local-recovery-tests"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoRecoversPendingOrUnknownJournalWhenTargetFrameWasWrittenBeforeCrash"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoWaitsForVisibleDisplayChoiceWhenOriginalDisplayIsDisconnected"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testWorkspaceRecoveryWithoutDisplaysExplainsWhyPreviewIsUnavailable"),
    },
    ("M5", "local", "automatic-reflow-and-exclusions"): {
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testAutomaticWorkspaceReflowsOnCreationButPreservesManualMovesAndPause"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testWorkspaceModeAndExclusionsPersistRestoreAndInvalidateAReadyPreview"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testWorkspaceExclusionsAreRemovedFromPositiveBindingCandidates"),
    },
    ("M5", "local", "floating-tiling-hybrid-policies"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testWorkspaceModePolicyKeepsFloatingExplicitAndFiltersTilingAndHybrid"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testManagementModesFilterExplicitWorkspacePreviewEntries"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testTilingPreviewAssignsUnboundRegionsAndLeavesHybridFreeWindowsUnchanged"),
    },
    ("M5", "local", "pause-and-manual-override"): {
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testPauseAndResumeClearWindowCountStatusDetail"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testSingleWindowSnapStaysManualDuringAutomaticWorkspaceReflow"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testHybridManualMoveExclusionProtectsItsCurrentAreaFromOtherTargets"),
    },
    ("M5", "local", "local-policy-tests"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testWorkspaceModePolicyKeepsFloatingExplicitAndFiltersTilingAndHybrid"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testWorkspaceModeExclusionsOverridePositiveRulesAndCapabilityFiltersApply"),
    },
    ("R01", "local", "permission-state-and-coexistence-tests"): {
        _test_case("PaneSketchIntegrationTests.MacAccessibilityWindowChangeNotifierTests", "testTrustRevocationClosesObserversAndRestorationAllowsRebuild"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testPermissionRequestRefreshAndRevocationUpdateWindowSnapshotsSafely"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testPreparePreservesWindowAccessTimeoutFailure"),
    },
    ("R02", "local", "snap-selector-geometry-and-state-tests"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testSnapSelectorKeyboardNavigationFollowsSpatialNeighborsAndStopsAtEdges"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testSnapSelectorMoveUpdatesPreviewAndInvalidMoveKeepsCurrentSelection"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testModifierDragCanSelectAcrossNegativeCoordinateDisplayAndSharedEdge"),
    },
    ("R03", "local", "layout-canvas-rules-persistence-and-transfer-tests"): {
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testLayoutInteractionHistoryAndWindowBindingReassignments"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testLayoutTransferActionsExportAndImportValidatedCopies"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testChangingMainRatioPreservesSecondaryRatioWhenSaved"),
    },
    ("R04", "local", "window-match-plan-undo-recovery-tests"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testAmbiguousMatchingProducesSelectionAndWritesNothing"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitReadbackAndUndoRestoreOnlyChangedWindow"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoReadbackMismatchUpdatesRecoveryAndSafeRetryCompletes"),
    },
    ("R05", "local", "workspace-topology-ambiguity-and-retry-tests"): {
        _test_case("PaneSketchDomainTests.DisplayTopologyShapeTests", "testSideBySideIdenticalDisplayShapesAreAmbiguous"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testDisplayRefreshWaitsForSteppedTopologyToRemainStable"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testDisplayRefreshRetriesFinalWindowEnumerationFailureAfterTopologySettles"),
    },
    ("R06", "local", "mode-reflow-exclusion-and-pause-tests"): {
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testManagementModesFilterExplicitWorkspacePreviewEntries"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testWorkspaceExclusionOverridesAPositiveWindowBindingWithoutWriting"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testPauseAndResumeClearWindowCountStatusDetail"),
    },
    ("R07", "local", "cli-url-intents-migration-and-localization-tests"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testHelpAndCatalogCommandsSupportTextJSONAndMissingArguments"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testExternalPreviewURLParserAcceptsOnlyKnownActionsAndSafeIDs"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testShortcutRoutesUseTheValidatedPreviewURLBuilder"),
        _test_case("PaneSketchIntegrationTests.FileConfigurationStoreTests", "testLegacyVersionZeroMigratesToCurrentSchema"),
        _test_case("PaneSketchPresentationTests.PresentationLocalizationTests", "testLanguageBundlesFollowRequestedLocaleInsteadOfHostPreference"),
    },
    ("I01", "local", "injected-ax-port-and-readback-contracts"): {
        _test_case("PaneSketchIntegrationTests.AccessibilityResultMapperTests", "testAXRemoteTimeoutAndRevokedTrustMapToStablePortFailures"),
        _test_case("PaneSketchIntegrationTests.AXRunLoopSerialExecutorTests", "testMainActorRemainsResponsiveWhileObserverExecutorIsBlocked"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitRechecksStandardWindowImmediatelyBeforeEachWrite"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitReadbackAndUndoRestoreOnlyChangedWindow"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCommitReadbackUnavailableLeavesUnknownRecoveryAndSkipsRemainingEntries"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testPartialWindowWriteIsRecordedAndCanBeUndone"),
        _test_case("PaneSketchIntegrationTests.MacAccessibilityWindowChangeNotifierTests", "testForcedRefreshQueueAndRetryPolicyStayBounded"),
    },
    ("I02", "local", "logical-coordinate-and-topology-contracts"): {
        _test_case("PaneSketchIntegrationTests.AppKitDisplaySnapshotMapperTests", "testVisibleFrameIsMappedOnceAndFullFramePreservesDisplayBounds"),
        _test_case("PaneSketchIntegrationTests.AppKitDisplaySnapshotMapperTests", "testInvalidVisibleFrameIsRejectedWithoutProducingASnapshot"),
        _test_case("PaneSketchIntegrationTests.AppKitDisplaySnapshotMapperTests", "testEmptyIdentifierAndInvalidScalesAreRejected"),
        _test_case("PaneSketchIntegrationTests.AppKitDisplaySnapshotMapperTests", "testPrimaryDisplayMustMatchSystemReportedDisplayID"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testFixedDeveloperLayoutAndTranslatedOrigin"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testCoordinateTransformRoundTripsAndSupportsNegativeOrigins"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testAppKitDisplayFrameConvertsOnceToAXTopLeftSpace"),
        _test_case("PaneSketchDomainTests.DisplayTopologyShapeTests", "testGeometryWithinToleranceMatchesAndGeometryOutsideToleranceIsUnknown"),
        _test_case("PaneSketchDomainTests.DisplayTopologyShapeTests", "testScaleMismatchIsUnknown"),
        _test_case("PaneSketchDomainTests.DisplayTopologyShapeTests", "testUsableInsetMismatchIsUnknown"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testChangedTopologyInvalidatesPlanBeforeWrite"),
    },
    ("I03", "local", "command-queue-listener-and-undo-contracts"): {
        _test_case("PaneSketchIntegrationTests.AXRunLoopSerialExecutorTests", "testConcurrentRefreshesForOneRegistrationShareOneTrailingPass"),
        _test_case("PaneSketchIntegrationTests.AXRunLoopSerialExecutorTests", "testClosingRegistrationResolvesWaitersAndRejectsLateOperationResult"),
        _test_case("PaneSketchIntegrationTests.AXRunLoopSerialExecutorTests", "testMoveAndResizeNotificationsForwardAsGeometrySignals"),
        _test_case("PaneSketchIntegrationTests.MacAccessibilityWindowChangeNotifierTests", "testCancelledOrStaleRefreshBatchCannotApplyResults"),
        _test_case("PaneSketchApplicationTests.SnapDragSessionTests", "testConcurrentSecondFinishCannotDuplicateFirstCommit"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testUndoContinuationUsesPersistedProgressWhenSameRecordWasUpdated"),
    },
    ("I04", "local", "matching-rules-and-exclusion-contracts"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testExactTitleRuleCanPersistUniqueWindowsAndKeepsDuplicateTitlesAmbiguous"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testWindowMatcherHandlesExclusionMissingAndUnconstrainedRules"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testAmbiguousMatchingProducesSelectionAndWritesNothing"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testCandidateSelectionRebuildsAndRevalidatesPlan"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testWorkspaceExclusionsAreRemovedFromPositiveBindingCandidates"),
        _test_case("PaneSketchApplicationTests.WindowCommandServiceTests", "testHybridModeExclusionOverridesAnOtherwiseMatchingBinding"),
    },
    ("I06", "local", "cli-url-and-shortcuts-intent-contracts"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testHelpAndCatalogCommandsSupportTextJSONAndMissingArguments"),
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testLayoutTransferTextJSONPrivacyAndValidationErrors"),
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testPreviewChecksPermissionTargetAndDisplayThenEmitsPlan"),
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testTopologyAndMutationLockFailuresReturnErrorsWithoutWindowWrites"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testExternalPreviewURLParserAcceptsOnlyKnownActionsAndSafeIDs"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testLayoutQueryListsOnlyPersistedLayoutsAndResolvesRequestedIDs"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testWorkspaceQueryListsOnlyPersistedWorkspacesAndResolvesRequestedIDs"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testExternalURLReceivedWhileModelIsBusyIsRejectedWithoutWritingWindows"),
    },
    ("I07", "local", "topology-mode-and-pause-contracts"): {
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testApplyingWorkspaceWithAmbiguousSavedTopologyAsksForDisplayChoice"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testApplyingWorkspaceMapsSavedDisplayIDThroughPersistedTopologyShape"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testAutomaticWorkspaceReflowsOnCreationButPreservesManualMovesAndPause"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testActiveAutomaticWorkspaceDoesNotReflowAfterSavedTopologyChanges"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testWorkspaceModeAndExclusionsPersistRestoreAndInvalidateAReadyPreview"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testPauseAndResumeClearWindowCountStatusDetail"),
    },
    ("I08", "local", "privacy-export-offline-and-update-opt-out-contracts"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testLayoutTransferTextJSONPrivacyAndValidationErrors"),
        _test_case("PaneSketchIntegrationTests.ConfigurationContractTests", "testLayoutExportImportRoundTripIsLocalIdentityFreeAndDoesNotOverwrite"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testLayoutOperationsContinueWhenSoftwareUpdatesAreUnavailable"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testStartupStartsPersistedAutomaticUpdatesOnceAndLeavesDisabledUpdatesStopped"),
        _test_case("PaneSketchUpdateInfrastructureTests.SparkleSoftwareUpdateSettingsTests", "testFactoryDoesNotConstructUpdaterForMissingOrInvalidConfiguration"),
        _test_case("PaneSketchUpdateInfrastructureTests.SparkleSoftwareUpdateSettingsTests", "testSparkleAdapterFailsClosedWhenBundleConfigurationDoesNotMatchValidatedValues"),
    },
    ("M6", "local", "cli-and-external-url-entrypoints"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testPreviewAcceptsWorkspaceTargetAndReportsDisplaySpecificFailures"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testExternalPreviewCommandsBuildOnlyRoundTrippingSafeURLs"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testExternalURLReceivedWhileModelIsBusyIsRejectedWithoutWritingWindows"),
    },
    ("M6", "local", "shortcuts-intent-source"): {
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testShortcutMetadataAndDisplayRepresentationsCanBeLoaded"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testShortcutOpenUsesOnlyValidatedPreviewURLsAndSurfacesOpenFailure"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testLayoutQuerySeedsStarterPresetsForAShortcutsFirstRun"),
    },
    ("M6", "local", "entrypoint-contract-tests"): {
        _test_case("PaneSketchCLITests.PaneSketchCLITests", "testHelpAndCatalogCommandsSupportTextJSONAndMissingArguments"),
        _test_case("PaneSketchAppTests.PaneSketchShortcutsTests", "testShortcutRoutesUseTheValidatedPreviewURLBuilder"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testExternalURLPreviewRejectsMalformedAndMissingTargets"),
    },
    ("M7", "local", "accessibility-semantics-and-recovery-states"): {
        _test_case("PaneSketchPresentationTests.WindowChoiceOptionsTests", "testWindowLabelsEscapeTerminalAndBidirectionalControls"),
        _test_case("PaneSketchPresentationTests.LayoutEditorModelTests", "testWorkspaceRecoveryWithoutDisplaysExplainsWhyPreviewIsUnavailable"),
        _test_case("PaneSketchIntegrationTests.AccessibilityPointerHitTestTests", "testAccessibilitySubroleMapsOnlyStandardWindowToStandardKind"),
    },
    ("M7", "local", "regression-results"): {
        _test_case("PaneSketchDomainTests.LayoutTests", "testPropertyInvariantsForOneThousandSeededNestedLayouts"),
        _test_case("PaneSketchDomainTests.LayoutTests", "testOneThousandSeededDisplayCoordinateTransformsRoundTrip"),
    },
    ("M6", "local", "versioned-config-and-migration"): {
        _test_case("PaneSketchIntegrationTests.FileConfigurationStoreTests", "testLegacyVersionZeroMigratesToCurrentSchema"),
        _test_case("PaneSketchIntegrationTests.FileConfigurationStoreTests", "testUnknownFutureVersionIsReadOnlyAndNotOverwritten"),
        _test_case("PaneSketchIntegrationTests.FileConfigurationStoreTests", "testCorruptPrimaryRecoversBackupAndPreservesLastGoodLayout"),
    },
}
for (item, facet), criteria in FACET_CRITERIA.items():
    if (item, facet) not in FACET_TARGETS:
        raise RuntimeError(f"acceptance facet has no verification target mapping: {item}.{facet}")
    if set(FACET_TARGETS[(item, facet)]) != criteria:
        raise RuntimeError(f"acceptance facet target mapping is incomplete: {item}.{facet}")
TARGET_RECORD_NAMES = {
    "bootstrap": {"bootstrap"},
    "verification-self-test": {"verification-harness"},
    "lint": {"lint"},
    "architecture-check": {"architecture"},
    "build-debug": {"debug-build"},
    "build-release": {"release-build"},
    "e2e-host-package": {"e2e-test-host-package"},
    "e2e-harness-contract": {"e2e-harness-contract"},
    "test": {"unit-property-coverage"},
    "integration-test": {"configuration-lock-process", "storage-contracts"},
    "packaging-config-test": {"update-config-preflight"},
    "presentation-test": {"preview-revision"},
    "cli-smoke-test": {"cli-safe-commands"},
    "mutation-lock-test": {"mutation-lock-process"},
    "diagnostic-test": {"thread-sanitizer"},
    "package-local-check": {"release-local-artifacts"},
    "release-check": {"release-materials"},
    "ui-test": {"native-ui"},
    "e2e": {"cross-app-e2e"},
    "benchmark": {"performance-benchmark"},
    "snapshot-preflight": {"ui-snapshot-preflight"},
    "snapshot-baseline": {"snapshot-baseline"},
    "performance-matrix": {"performance-matrix"},
    "privacy-behavior": {"privacy-behavior"},
}
FACET_COLUMNS = {
    facet: (f"{facet}_status", f"{facet}_observed", f"{facet}_evidence",
            f"{facet}_tree_sha256")
    for facet in ("local", "real", "formal")
}
FACET_DRIVEN_ITEMS = set(FACET_APPLICABILITY) - {"V06", "V09"}
ITEM_TARGETS = {
    "V01": {"bootstrap", "verification-harness"},
    "V02": {"lint", "architecture", "debug-build", "release-build"},
    "V03": {"unit-property-coverage"},
    "V04": {"unit-property-coverage", "configuration-lock-process", "storage-contracts",
              "update-config-preflight", "preview-revision", "cli-safe-commands", "lint"},
    "V05": {"cross-app-e2e"}, "V06": {"native-ui"},
    "V07": {"performance-benchmark"},
    "V08": {"mutation-lock-process", "thread-sanitizer"},
    "V09": {"release-local-artifacts", "release-materials"},
    "I05": {"configuration-lock-process", "storage-contracts"},
    **{f"E{number:02}": {"cross-app-e2e"} for number in range(1, 13)},
    **{f"B{number:02}": {"performance-benchmark"} for number in range(1, 9)},
}
CHECK_BACKED_ITEMS = (
    {f"V{number:02}" for number in range(1, 10)}
    | {"I05"}
    | {f"E{number:02}" for number in range(1, 13)}
    | {f"B{number:02}" for number in range(1, 9)}
)
if (set(FACET_APPLICABILITY) | CHECK_BACKED_ITEMS | {"V10"}) != REQUIRED_ITEMS:
    raise RuntimeError("acceptance requirements do not have an exhaustive completion crosswalk")
if (set(FACET_CRITERIA) != {(item, facet) for item, facets in FACET_APPLICABILITY.items()
                             for facet in facets}):
    raise RuntimeError("acceptance facet criteria do not cover the completion crosswalk")
FACET_DRIVEN_ITEMS = set(FACET_APPLICABILITY) - {"V05", "V06", "V09"}
V04_LOCAL_FACETS = tuple(
    (f"I{number:02}", "local") for number in (1, 2, 3, 4, 6, 7, 8)
)


def _evidence_paths(row: dict[str, str]) -> list[str]:
    value = row.get("evidence")
    if not isinstance(value, str):
        return []
    return [item for item in value.split(";") if item]


def _facet_evidence_paths(row: dict[str, str], facet: str) -> list[str]:
    value = row.get(FACET_COLUMNS[facet][2])
    if not isinstance(value, str):
        return []
    return [item for item in value.split(";") if item]


def _row_evidence_paths(row: dict[str, str]) -> list[str]:
    result: list[str] = []
    for relative in _evidence_paths(row):
        if relative not in result:
            result.append(relative)
    for facet in FACET_COLUMNS:
        for relative in _facet_evidence_paths(row, facet):
            if relative not in result:
                result.append(relative)
    return result


def _record_trees(record: dict) -> tuple[set[str], list[str]]:
    values: set[str] = set()
    errors: list[str] = []
    for key in ("tree_identity", "tree_sha256_before", "tree_sha256_after", "tree_sha256"):
        value = record.get(key)
        if value is None:
            continue
        if not isinstance(value, str) or not value:
            errors.append(f"invalid {key}")
        else:
            values.add(value)
    if len(values) > 1:
        errors.append("source-tree identity fields disagree")
    return values, errors


def _required_tree_pair(record: dict, label: str) -> list[str]:
    errors: list[str] = []
    before = record.get("tree_sha256_before")
    after = record.get("tree_sha256_after")
    if not isinstance(before, str) or not before:
        errors.append(f"{label} has no valid tree_sha256_before")
    if not isinstance(after, str) or not after:
        errors.append(f"{label} has no valid tree_sha256_after")
    if isinstance(before, str) and before and isinstance(after, str) and after and before != after:
        errors.append(f"{label} source tree changed during the check")
    return errors


def _verified_artifact_manifest(
    record_path: pathlib.Path, record: dict, root: pathlib.Path, label: str,
) -> tuple[dict[str, dict], list[str]]:
    if "artifacts" not in record:
        return {}, []
    entries = record.get("artifacts")
    if not isinstance(entries, list):
        return {}, [f"{label}: artifact manifest is not a list"]
    run_directory = record_path.parent.resolve()
    project_root = root.resolve()
    verified: dict[str, dict] = {}
    errors: list[str] = []
    for index, entry in enumerate(entries):
        entry_label = f"{label}: artifact {index}"
        if not isinstance(entry, dict):
            errors.append(f"{entry_label} is not an object")
            continue
        relative = entry.get("path")
        byte_count = entry.get("bytes")
        digest = entry.get("sha256")
        if (not isinstance(relative, str) or not relative
                or type(byte_count) is not int or byte_count < 0
                or not isinstance(digest, str) or len(digest) != 64
                or any(character not in "0123456789abcdef" for character in digest)):
            errors.append(f"{entry_label} has malformed path, size, or SHA-256")
            continue
        pure = pathlib.PurePosixPath(relative)
        if pure.is_absolute() or not pure.parts or ".." in pure.parts:
            errors.append(f"{entry_label} has an unsafe path")
            continue
        candidate = record_path.parent.joinpath(*pure.parts)
        try:
            resolved = candidate.resolve(strict=True)
            resolved.relative_to(run_directory)
            resolved.relative_to(project_root)
            mode = candidate.lstat().st_mode
        except (OSError, ValueError):
            errors.append(f"{entry_label} is missing or escapes its run directory")
            continue
        if candidate.is_symlink() or not stat.S_ISREG(mode):
            errors.append(f"{entry_label} is not a regular file")
            continue
        try:
            data = candidate.read_bytes()
        except OSError:
            errors.append(f"{entry_label} cannot be read")
            continue
        if len(data) != byte_count or hashlib.sha256(data).hexdigest() != digest:
            errors.append(f"{entry_label} content does not match its manifest")
            continue
        root_relative = resolved.relative_to(project_root).as_posix()
        if root_relative in verified:
            errors.append(f"{entry_label} duplicates an artifact path")
            continue
        verified[root_relative] = {**entry, "path": root_relative}
    return verified, errors


def _facet_record_matches_summary(
    record: dict, record_path: pathlib.Path, check: dict, expected_names: set[str],
) -> bool:
    try:
        disk_record = json.loads(record_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return False
    summary_record = {key: value for key, value in record.items() if key != "path"}
    if (not isinstance(disk_record, dict) or disk_record != summary_record
            or disk_record.get("check") not in expected_names
            or disk_record.get("status") != check.get("status")
            or disk_record.get("tree_identity") != check.get("tree_sha256")
            or disk_record.get("tree_sha256_before") != check.get("tree_sha256_before")
            or disk_record.get("tree_sha256_after") != check.get("tree_sha256_after")):
        return False
    return True


def _release_static_criterion_is_valid(
    item: str, facet: str, criterion: str, manifest: dict[str, dict],
    root: pathlib.Path, expected_tree: str,
) -> bool:
    external_criterion_ids = {
        ("M8", "real", "real-desktop-demo-and-installation-review"): "M8.real.real-desktop-demo-and-installation-review",
        ("R10", "formal", "signed-notarized-distribution-and-install-upgrade"): "R10.formal.signed-notarized-distribution-and-install-upgrade",
        ("I08", "formal", "signed-update-chain-and-offline-privacy-validation"): "I08.formal.signed-update-chain-and-offline-privacy-validation",
    }
    external_criterion_id = external_criterion_ids.get((item, facet, criterion))
    if external_criterion_id is not None:
        report_paths = [path for path in manifest
                        if pathlib.PurePosixPath(path).name == "external-release-evidence.json"]
        candidate_paths = [path for path in manifest
                           if pathlib.PurePosixPath(path).name == "candidate-artifact-manifest.json"]
        if len(report_paths) != 1 or len(candidate_paths) != 1:
            return False
        try:
            report = json.loads(root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).read_text(encoding="utf-8"))
            candidate = json.loads(root.joinpath(*pathlib.PurePosixPath(candidate_paths[0]).parts).read_text(encoding="utf-8"))
            from external_release_evidence import validate_external_criterion
            from package_dmg import sha256_file, sha256_tree
            report_path = root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts)
            package_manifest_path = root / "artifacts/release/build-manifest.json"
            package_manifest = json.loads(package_manifest_path.read_text(encoding="utf-8"))
            package_artifacts = package_manifest.get("artifacts") if isinstance(package_manifest, dict) else None
            package_app = root / "artifacts/release/PaneSketch.app"
            executable = package_app / "Contents/MacOS/PaneSketch"
            dmg_name = package_artifacts.get("dmg_name") if isinstance(package_artifacts, dict) else None
            if (not isinstance(candidate, dict) or not isinstance(package_manifest, dict)
                    or not isinstance(package_artifacts, dict)
                    or not isinstance(package_manifest.get("sparkle"), dict)
                    or package_manifest.get("version") != "1.0.0"
                    or package_manifest.get("source_tree_sha256") != expected_tree
                    or package_manifest.get("signed") is not candidate.get("signed")
                    or package_manifest.get("notarized") is not candidate.get("notarized")
                    or not isinstance(dmg_name, str) or pathlib.PurePosixPath(dmg_name).name != dmg_name
                    or not executable.is_file() or not (root / "artifacts/release" / dmg_name).is_file()):
                return False
            if (sha256_tree(package_app) != candidate.get("app_bundle_sha256")
                    or sha256_file(executable) != candidate.get("app_build_sha256")
                    or sha256_file(root / "artifacts/release" / dmg_name) != candidate.get("dmg_sha256")
                    or package_manifest.get("sparkle", {}).get("configured") is not candidate.get("update_feed_configured")):
                return False
            return validate_external_criterion(
                report, external_criterion_id, expected_tree=expected_tree,
                candidate_manifest=candidate, report_directory=report_path.parent,
                verified_artifacts=manifest, project_root=root,
            ) == "PASS"
        except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError, TypeError):
            return False
    if (item, facet, criterion) not in {
        ("M8", "local", "ci-release-scripts-and-docs"),
        ("M8", "local", "update-preparation-and-cask-draft"),
        ("M8", "local", "versioned-release-materials"),
        ("V09", "local", "ci-and-cask-consistency"),
        ("V09", "local", "install-docs-and-release-notes"),
    }:
        return True
    validation_paths = [
        path for path in manifest
        if pathlib.PurePosixPath(path).name == "release-materials-validation.json"
    ]
    if len(validation_paths) != 1:
        return False
    try:
        validation = json.loads(
            root.joinpath(*pathlib.PurePosixPath(validation_paths[0]).parts).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return False
    if (not isinstance(validation, dict)
            or validation.get("record_type") != "release-material-structural-validation"
            or not _schema_version_is_one(validation.get("schema_version"))
            or validation.get("source_tree_sha256") != expected_tree
            or validation.get("status") != "PASS"
            or validation.get("version") != "1.0.0"
            or validation.get("checks") != {
                "workflow_structure": "PASS",
                "cask_template_syntax_and_fields": "PASS",
                "bilingual_release_documents": "PASS",
            }):
        return False
    try:
        from release_materials_validator import (
            validate_cask_template_text, validate_ci_workflow_text,
            validate_release_documents,
        )

        workflow = (root / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        cask = (root / "distribution/homebrew/panesketch.rb.template").read_text(encoding="utf-8")
        english = (root / "README.md").read_text(encoding="utf-8")
        chinese = (root / "README.zh-Hans.md").read_text(encoding="utf-8")
        notes = (root / "docs/release-notes-v1.0-candidate.md").read_text(encoding="utf-8")
        sparkle = (root / "distribution/SPARKLE.md").read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return False
    failures: list[str] = []
    if (item, criterion) in {
        ("M8", "ci-release-scripts-and-docs"),
        ("V09", "ci-and-cask-consistency"),
    }:
        failures.extend(validate_ci_workflow_text(workflow))
    if (item, criterion) in {
        ("M8", "update-preparation-and-cask-draft"),
        ("M8", "versioned-release-materials"),
        ("V09", "ci-and-cask-consistency"),
    }:
        failures.extend(validate_cask_template_text(cask, "1.0.0"))
    if (item, criterion) in {
        ("M8", "ci-release-scripts-and-docs"),
        ("M8", "versioned-release-materials"),
        ("V09", "install-docs-and-release-notes"),
    }:
        failures.extend(validate_release_documents(english, chinese, notes, "1.0.0"))
    if (item, criterion) == ("M8", "update-preparation-and-cask-draft") and (
        "Automatic checks are explicitly off by default" not in sparkle
        or "current local package has no production feed URL or update key" not in sparkle
        or "does not count as V09 update-chain validation" not in sparkle
    ):
        failures.append("Sparkle candidate configuration documentation is incomplete")
    return not failures


@functools.lru_cache(maxsize=8)
def _snapshot_manifest_is_valid(
    run_directory_value: str, expected_tree: str, verified_artifacts_json: str,
) -> bool:
    run_directory = pathlib.Path(run_directory_value)
    try:
        project_root = ROOT.resolve()
        run_directory = run_directory.resolve(strict=True)
        run_relative = run_directory.relative_to(project_root).as_posix()
        manifest_path = run_directory / "snapshot-manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return False
    try:
        from snapshot_contract import expected_snapshot_names
    except ImportError:
        return False
    expected_names = expected_snapshot_names()
    if (not isinstance(manifest, dict)
            or manifest.get("record_type") != "offscreen-ui-snapshot-manifest"
            or not _schema_version_is_one(manifest.get("schema_version"))
            or manifest.get("source_tree_sha256") != expected_tree
            or manifest.get("rendering") != "offscreen NSHostingView"):
        return False
    entries = manifest.get("snapshots")
    if not isinstance(entries, list) or len(entries) != len(expected_names):
        return False
    try:
        verified_artifacts = json.loads(verified_artifacts_json)
    except json.JSONDecodeError:
        return False
    if not isinstance(verified_artifacts, dict):
        return False
    names: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict) or set(entry) != {
            "path", "bytes", "sha256", "pixel_width",
            "pixel_height", "color_type",
        }:
            return False
        relative = entry.get("path")
        if (not isinstance(relative, str) or not relative.startswith(run_relative + "/")
                or pathlib.PurePosixPath(relative).is_absolute()
                or ".." in pathlib.PurePosixPath(relative).parts):
            return False
        name = pathlib.PurePosixPath(relative).name
        if name in names:
            return False
        names.add(name)
        image_path = project_root.joinpath(*pathlib.PurePosixPath(relative).parts)
        artifact_sha = verified_artifacts.get(relative)
        try:
            image_data = image_path.read_bytes()
        except OSError:
            return False
        dimensions = _png_dimensions(image_data)
        if (image_path.is_symlink() or not _png_is_valid(image_data)
                or len(image_data) != entry.get("bytes")
                or hashlib.sha256(image_data).hexdigest() != entry.get("sha256")
                or artifact_sha != entry.get("sha256")
                or dimensions != (entry.get("pixel_width"), entry.get("pixel_height"))
                or type(entry.get("color_type")) is not int
                or entry["color_type"] not in {2, 6}
                or dimensions[0] < 401 or dimensions[1] < 301):
            return False
    return names == expected_names


def _validate_index_unchecked(
    root: pathlib.Path, index_path: pathlib.Path, current_tree: str | None = None,
) -> list[str]:
    errors: list[str] = []
    try:
        with index_path.open(encoding="utf-8", newline="") as file:
            reader = csv.DictReader(file)
            required = {
                "item", "status", "expected", "observed", "command", "started_utc",
                "duration_seconds", "evidence", "tree_sha256", "notes",
                *(column for columns in FACET_COLUMNS.values() for column in columns),
            }
            if reader.fieldnames is None or not required.issubset(reader.fieldnames):
                return ["acceptance index is missing required columns"]
            rows = list(reader)
    except (OSError, csv.Error, UnicodeDecodeError) as error:
        return [f"cannot read acceptance index: {type(error).__name__}"]

    rows_by_item = {row.get("item"): row for row in rows if isinstance(row, dict)}
    seen: set[str] = set()
    scenario_evidence_owners: dict[str, str] = {}
    record_statuses_by_item: dict[str, list[str]] = {}
    for line, row in enumerate(rows, start=2):
        if not isinstance(row, dict):
            errors.append(f"line {line}: malformed CSV row")
            continue
        item_value = row.get("item")
        item = item_value if isinstance(item_value, str) else ""
        label = f"line {line} ({item or 'unknown item'})"
        if not item or item in seen:
            errors.append(f"{label}: empty or duplicate requirement identifier")
        seen.add(item)
        status = row.get("status", "")
        if not isinstance(status, str) or status not in VALID_STATUSES:
            errors.append(f"{label}: invalid status {status!r}")
        digest = row.get("tree_sha256", "")
        evidence = _row_evidence_paths(row)
        if not isinstance(row.get("evidence"), str):
            errors.append(f"{label}: evidence field is missing or malformed")
        for facet, columns in FACET_COLUMNS.items():
            facet_status, facet_observed, facet_evidence_column, facet_tree = (
                row.get(name, "") for name in columns
            )
            if facet in FACET_APPLICABILITY.get(item, set()):
                if not isinstance(facet_status, str) or facet_status not in VALID_STATUSES:
                    errors.append(f"{label}: invalid {facet} facet status {facet_status!r}")
                if not isinstance(facet_observed, str):
                    errors.append(f"{label}: {facet} facet observation is malformed")
                if not isinstance(facet_evidence_column, str):
                    errors.append(f"{label}: {facet} facet evidence field is malformed")
                elif facet_evidence_column and (not isinstance(facet_tree, str) or not facet_tree):
                    errors.append(f"{label}: {facet} facet evidence requires a source tree")
                elif facet_status != "NOT_RUN" and not facet_evidence_column:
                    errors.append(f"{label}: {facet_status} {facet} facet requires evidence and a tree")
                elif facet_status == "NOT_RUN" and (facet_evidence_column and not facet_tree):
                    errors.append(f"{label}: partial {facet} facet evidence requires a source tree")
                if (current_tree and isinstance(facet_status, str) and facet_status != "NOT_RUN"
                        and facet_tree != current_tree):
                    errors.append(f"{label}: {facet} facet is tied to a different source tree")
            elif any((facet_status, facet_observed, facet_evidence_column, facet_tree)):
                errors.append(f"{label}: item has no defined {facet} facet")
        if evidence and (not isinstance(digest, str) or not digest):
            errors.append(f"{label}: evidence has no tree_sha256")
        if isinstance(status, str) and status in {"PASS", "BLOCKED", "FAIL"} and not evidence:
            errors.append(f"{label}: {status} requires evidence")
        record_statuses: list[str] = []
        records: list[tuple[pathlib.Path, dict, dict[str, dict]]] = []
        seen_evidence_paths: set[str] = set()
        for relative in evidence:
            if relative in seen_evidence_paths:
                errors.append(f"{label}: evidence path is repeated")
                continue
            seen_evidence_paths.add(relative)
            pure = pathlib.PurePosixPath(relative)
            if pure.is_absolute() or ".." in pure.parts:
                errors.append(f"{label}: evidence path is unsafe")
                continue
            candidate = root.joinpath(*pure.parts)
            try:
                path = candidate.resolve(strict=True)
                path.relative_to(root.resolve())
                mode = candidate.lstat().st_mode
            except (OSError, ValueError):
                errors.append(f"{label}: evidence is missing or escapes the project root")
                continue
            if candidate.is_symlink() or not stat.S_ISREG(mode):
                errors.append(f"{label}: evidence is not a regular file")
                continue
            try:
                record = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError, UnicodeDecodeError, json.JSONDecodeError):
                errors.append(f"{label}: missing or invalid evidence record {relative}")
                continue
            if not isinstance(record, dict):
                errors.append(f"{label}: evidence record is not an object {relative}")
                continue
            manifest, manifest_errors = _verified_artifact_manifest(path, record, root, f"{label} {relative}")
            errors.extend(manifest_errors)
            records.append((path, record, manifest))
            record_trees, tree_errors = _record_trees(record)
            if tree_errors:
                errors.extend(f"{label}: {error} in evidence record {relative}" for error in tree_errors)
            errors.extend(f"{label}: {error} in evidence record {relative}"
                          for error in _required_tree_pair(record, f"evidence record {relative}"))
            if not record_trees:
                errors.append(f"{label}: evidence record has no source-tree identity {relative}")
            elif digest not in record_trees or len(record_trees) != 1:
                errors.append(f"{label}: evidence tree does not match indexed tree {relative}")
            record_status = record.get("status")
            if not isinstance(record_status, str) or record_status not in VALID_STATUSES:
                errors.append(f"{label}: evidence record has invalid status {relative}")
            elif record.get("summary_phase") not in {"checks-complete", "final"}:
                record_statuses.append(record_status)
        if item.startswith(("E", "B")):
            synthetic_record = any(record.get("synthetic_test_fixture") is True
                                   for _, record, _ in records)
            if synthetic_record and status != "NOT_RUN":
                errors.append(f"{label}: synthetic fixtures cannot be indexed as executed scenarios")
            status_records = [record.get("status") for _, record, _ in records
                              if record.get("record_type") == "scenario-contract-evidence"]
            if status == "PASS" and (len(status_records) != 1 or status_records[0] != status):
                errors.append(f"{label}: scenario wrapper status disagrees with indexed status")
            if status == "PASS":
                supporting = [entry for entry in records if entry[1].get("artifacts") is not None]
                wrappers = [entry for entry in records
                            if entry[1].get("record_type") == "scenario-contract-evidence"]
                if len(supporting) != 1 or len(wrappers) != 1:
                    errors.append(f"{label}: PASS requires one runner manifest and one scenario wrapper")
                else:
                    manifest = supporting[0][2]
                    scenario = wrappers[0][1]
                    source_paths = scenario.get("source_evidence")
                    wrapper_path = wrappers[0][0].relative_to(root.resolve()).as_posix()
                    for artifact_path in [wrapper_path, *(source_paths if isinstance(source_paths, list) else [])]:
                        if not isinstance(artifact_path, str):
                            continue
                        owner = scenario_evidence_owners.get(artifact_path)
                        if owner is not None and owner != item:
                            errors.append(f"{label}: scenario artifact is also owned by {owner}")
                        scenario_evidence_owners[artifact_path] = item
                    if (wrapper_path not in manifest or not isinstance(source_paths, list)
                            or not source_paths or any(not isinstance(path, str) for path in source_paths)
                            or any(path not in manifest for path in source_paths)):
                        errors.append(f"{label}: scenario source evidence is absent from the verified artifact manifest")
                    selected = [{"tree_sha256": digest,
                                 "contract_artifacts": list(manifest.values())}]
                    if not _scenario_evidence_is_present(scenario, item, selected, root):
                        errors.append(f"{label}: scenario evidence does not satisfy its structured contract")
        if item == "V06" and status == "PASS":
            if any(record.get("synthetic_test_fixture") is True for _, record, _ in records):
                errors.append(f"{label}: synthetic UI fixtures cannot be indexed as native review")
            ui_records = [record for _, record, manifest in records
                          if isinstance(record.get("contract_report"), dict)
                          and record["contract_report"].get("report_type") == "ui"]
            if len(ui_records) != 1:
                errors.append(f"{label}: PASS requires one structured UI report")
            else:
                ui_record = ui_records[0]
                manifest = next(manifest for _, record, manifest in records if record is ui_record)
                if not _ui_evidence_is_present(ui_record["contract_report"],
                                               {"contract_artifacts": list(manifest.values()),
                                                "tree_sha256": digest}, root):
                    errors.append(f"{label}: UI report does not satisfy its evidence contract")
        facet_statuses: dict[str, str] = {}
        for facet in FACET_APPLICABILITY.get(item, set()):
            status_column, observed_column, _, tree_column = FACET_COLUMNS[facet]
            facet_status = row.get(status_column, "")
            facet_statuses[facet] = facet_status if facet_status in VALID_STATUSES else "FAIL"
            facet_paths = _facet_evidence_paths(row, facet)
            if not facet_paths:
                continue
            if len(facet_paths) != 1:
                errors.append(f"{label}: {facet} facet requires exactly one current-run evidence record")
                continue
            selected_records = [(path, record, manifest) for path, record, manifest in records
                                if path.relative_to(root.resolve()).as_posix() == facet_paths[0]]
            if len(selected_records) != 1:
                errors.append(f"{label}: {facet} facet evidence is not part of the indexed records")
                continue
            _, outer_record, manifest = selected_records[0]
            summary_checks = {
                entry.get("target"): entry
                for entry in outer_record.get("checks", [])
                if isinstance(entry, dict) and isinstance(entry.get("target"), str)
            }
            nested = outer_record.get("completion_facets")
            if not isinstance(nested, list):
                errors.append(f"{label}: facet evidence summary has no structured completion_facets list")
                continue
            matches = [entry for entry in nested if isinstance(entry, dict)
                       and entry.get("item") == item and entry.get("facet") == facet]
            if len(matches) != 1:
                errors.append(f"{label}: {facet} facet requires one typed completion facet record")
                continue
            facet_record = matches[0]
            if (facet_record.get("record_type") != "acceptance-facet-evidence"
                    or facet_record.get("status") != facet_status
                    or facet_record.get("observed") != row.get(observed_column)):
                errors.append(f"{label}: {facet} facet record disagrees with its indexed status or observation")
            expected_criteria = FACET_CRITERIA[(item, facet)]
            criteria = facet_record.get("criteria")
            if not isinstance(criteria, dict) or set(criteria) != expected_criteria:
                errors.append(f"{label}: {facet} facet criteria do not match the contract crosswalk")
                continue
            verified_records = {
                path.relative_to(root.resolve()).as_posix(): (record, record_manifest)
                for path, record, record_manifest in records
            }
            criterion_statuses: list[str] = []
            for criterion, detail in criteria.items():
                if not isinstance(detail, dict):
                    errors.append(f"{label}: malformed {facet} criterion {criterion}")
                    continue
                criterion_status = detail.get("status")
                criterion_evidence = detail.get("evidence")
                target = detail.get("target")
                criterion_id = detail.get("criterion_id")
                expected_target = FACET_TARGETS[(item, facet)][criterion]
                expected_status, expected_evidence = _facet_check_state(
                    summary_checks.get(expected_target), item=item, facet=facet,
                    criterion=criterion, root=root)
                if not isinstance(criterion_status, str) or criterion_status not in VALID_STATUSES:
                    errors.append(f"{label}: invalid {facet} criterion status {criterion}")
                    continue
                expected_criterion_id = FACET_CRITERION_REPORT_IDS.get((item, facet, criterion))
                expected_case_ids = sorted(FACET_TEST_CASES.get((item, facet, criterion), set()))
                if (target != expected_target or criterion_id != expected_criterion_id
                        or detail.get("case_ids") != expected_case_ids
                        or criterion_status != expected_status
                        or criterion_evidence != expected_evidence
                        or not isinstance(criterion_evidence, list)):
                    errors.append(f"{label}: malformed {facet} criterion evidence {criterion}")
                    continue
                if criterion_status == "NOT_RUN":
                    if criterion_evidence:
                        errors.append(f"{label}: NOT_RUN criterion {criterion} cannot claim evidence")
                elif not criterion_evidence:
                    errors.append(f"{label}: criterion {criterion} has no current-run evidence")
                else:
                    expected_record_names = TARGET_RECORD_NAMES[expected_target]
                    for evidence_path in criterion_evidence:
                        selected = verified_records.get(evidence_path)
                        if (selected is None or selected[0].get("check") not in expected_record_names
                                or selected[0].get("synthetic_test_fixture") is True):
                            errors.append(f"{label}: criterion {criterion} lacks verified target evidence")
                criterion_statuses.append(criterion_status)
            if not criterion_statuses or _strongest_status(criterion_statuses) != facet_status:
                errors.append(f"{label}: {facet} facet status disagrees with its criteria")
            if row.get(tree_column) != digest:
                errors.append(f"{label}: {facet} facet and requirement source trees disagree")
        if item in FACET_DRIVEN_ITEMS:
            expected_status = _strongest_status(list(facet_statuses.values()))
            if status != expected_status:
                errors.append(f"{label}: requirement status disagrees with its applicable facets")
        record_statuses_by_item[item] = record_statuses

        if item == "V10":
            full_summaries = [record for _, record, _ in records if record.get("mode") == "full"]
            for record in full_summaries:
                phase = record.get("summary_phase")
                if phase == "checks-complete":
                    if "completion_status" in record:
                        errors.append(f"{label}: checks-complete summary must not contain completion levels")
                    if status != "NOT_RUN" or record.get("status") != record.get("check_status"):
                        errors.append(f"{label}: checks-complete summary cannot complete V10")
                    continue
                if phase != "final":
                    errors.append(f"{label}: full summary has no valid summary_phase")
                    continue
                levels = record.get("completion_status")
                expected_keys = {"local_engineering", "real_environment", "formal_release"}
                if (not isinstance(levels, dict) or set(levels) != expected_keys
                        or any(not isinstance(value, str) or value not in VALID_STATUSES
                               for value in levels.values())):
                    errors.append(f"{label}: final summary has no valid three-level completion status")
                    continue
                recomputed = completion_status_from_rows([candidate for candidate in rows
                                                          if candidate.get("item") != "V10"])
                for level, value in recomputed.items():
                    if levels.get(level) != value:
                        errors.append(f"{label}: final summary {level} disagrees with indexed rows")
                expected_v10_status = overall_completion_status(record.get("check_status"), levels)
                if (record.get("status") != expected_v10_status
                        or status != expected_v10_status):
                    errors.append(f"{label}: V10 status disagrees with its completion levels")
                expected_observed = (
                    f"Local engineering {recomputed['local_engineering']}; "
                    f"real environment {recomputed['real_environment']}; "
                    f"formal release {recomputed['formal_release']}."
                )
                if row.get("observed") != expected_observed:
                    errors.append(f"{label}: V10 observed text disagrees with its three completion levels")
            if len(full_summaries) > 1 or (status == "PASS" and len(full_summaries) != 1):
                errors.append(f"{label}: a passing V10 requires exactly one current full summary")
        if status == "PASS" and item in ITEM_TARGETS:
            observed_targets = {record.get("check") for _, record, _ in records
                                if isinstance(record.get("check"), str)}
            if observed_targets != ITEM_TARGETS[item]:
                errors.append(f"{label}: PASS evidence does not contain the exact mapped checks")
        if item == "V04":
            comparable_statuses = [
                *record_statuses,
                *(rows_by_item.get(facet_item, {}).get(FACET_COLUMNS[facet][0], "NOT_RUN")
                  for facet_item, facet in V04_LOCAL_FACETS),
            ]
        else:
            comparable_statuses = (list(facet_statuses.values()) if item in FACET_DRIVEN_ITEMS
                                   else record_statuses)
        if item == "V10" and any(record.get("summary_phase") == "checks-complete"
                                     for _, record, _ in records):
            comparable_statuses = []
        if item.startswith(("E", "B")):
            comparable_statuses = [value for _, record, _ in records
                                   if record.get("record_type") == "scenario-contract-evidence"
                                   for value in [record.get("status")]
                                   if isinstance(value, str)]
        if isinstance(status, str) and status == "PASS" and comparable_statuses and any(value != "PASS" for value in comparable_statuses):
            errors.append(f"{label}: PASS includes non-PASS evidence")
        if isinstance(status, str) and status == "NOT_RUN" and "FAIL" in comparable_statuses:
            errors.append(f"{label}: NOT_RUN cannot conceal failed evidence")
        if isinstance(status, str) and status == "BLOCKED" and comparable_statuses and any(
            value not in {"PASS", "BLOCKED", "NOT_RUN"} for value in comparable_statuses
        ):
            errors.append(f"{label}: BLOCKED includes failed evidence")
        if isinstance(status, str) and status == "BLOCKED" and comparable_statuses and not any(
            value in {"BLOCKED", "NOT_RUN"} for value in comparable_statuses
        ):
            errors.append(f"{label}: BLOCKED has no blocked or unrun evidence")
        if current_tree and isinstance(status, str) and status in {"PASS", "BLOCKED", "FAIL"} and digest != current_tree:
            errors.append(f"{label}: status is tied to a different source tree")
    missing = REQUIRED_ITEMS - seen
    unexpected = seen - REQUIRED_ITEMS
    if missing:
        errors.append("acceptance index is missing required items: " + ", ".join(sorted(missing)))
    if unexpected:
        errors.append("acceptance index contains unknown items: " + ", ".join(sorted(unexpected)))

    v04_row = rows_by_item.get("V04")
    if isinstance(v04_row, dict):
        local_facet_statuses: dict[tuple[str, str], str] = {}
        local_source_summaries: set[str] = set()
        local_source_trees: set[str] = set()
        for facet_item, facet in V04_LOCAL_FACETS:
            facet_row = rows_by_item.get(facet_item, {})
            status_column, _, evidence_column, tree_column = FACET_COLUMNS[facet]
            facet_status = facet_row.get(status_column, "NOT_RUN")
            local_facet_statuses[(facet_item, facet)] = (
                facet_status if facet_status in VALID_STATUSES else "FAIL")
            source_paths = _facet_evidence_paths(facet_row, facet)
            if len(source_paths) == 1:
                local_source_summaries.add(source_paths[0])
            facet_tree = facet_row.get(tree_column, "")
            if isinstance(facet_tree, str) and facet_tree:
                local_source_trees.add(facet_tree)
            if v04_row.get("status") == "PASS" and (
                facet_status != "PASS" or len(source_paths) != 1
                or not facet_row.get(evidence_column)
            ):
                errors.append(
                    f"V04: PASS requires complete current-run {facet_item}.{facet} evidence")
        expected_v04_status = _v04_local_contract_status(
            record_statuses_by_item.get("V04", []), local_facet_statuses)
        if v04_row.get("status") != expected_v04_status:
            errors.append("V04: status disagrees with local facets and mapped runner evidence")
        if v04_row.get("status") == "PASS":
            if len(local_source_summaries) != 1:
                errors.append("V04: PASS requires all local facets from one current-run summary")
            if local_source_trees != {v04_row.get("tree_sha256")}:
                errors.append("V04: PASS local facet evidence has a different source tree")
    return errors


def validate_index(
    root: pathlib.Path, index_path: pathlib.Path, current_tree: str | None = None,
) -> list[str]:
    try:
        return _validate_index_unchecked(root, index_path, current_tree=current_tree)
    except (OSError, TypeError, AttributeError, KeyError, IndexError, ArithmeticError, struct.error) as error:
        return [f"acceptance index contains malformed structured evidence ({type(error).__name__})"]


def _strongest_status(statuses: list[str]) -> str:
    for status in ("FAIL", "BLOCKED", "NOT_RUN"):
        if status in statuses:
            return status
    return "PASS"


def _v04_local_contract_status(
    check_statuses: list[str], facet_statuses: dict[tuple[str, str], str],
) -> str:
    statuses = list(check_statuses)
    for key in V04_LOCAL_FACETS:
        status = facet_statuses.get(key, "NOT_RUN")
        statuses.append(status if status in VALID_STATUSES else "FAIL")
    return _strongest_status(statuses)


def completion_status_from_rows(rows: list[dict[str, str]]) -> dict[str, str]:
    by_item = {row.get("item"): row.get("status", "NOT_RUN") for row in rows}
    by_row = {row.get("item"): row for row in rows}

    def valid_status(value: object) -> str:
        return value if isinstance(value, str) and value in VALID_STATUSES else "NOT_RUN"

    def facet_status(item: str, facet: str) -> str:
        row = by_row.get(item, {})
        value = row.get(FACET_COLUMNS[facet][0], "NOT_RUN")
        return valid_status(value)

    def item_status(item: str) -> str:
        return valid_status(by_item.get(item, "NOT_RUN"))

    local_items = {item for item, facets in FACET_APPLICABILITY.items() if "local" in facets}
    real_items = {item for item, facets in FACET_APPLICABILITY.items() if "real" in facets}
    formal_items = {item for item, facets in FACET_APPLICABILITY.items() if "formal" in facets}
    local_status = _strongest_status(
        [*(facet_status(item, "local") for item in sorted(local_items)),
         *(item_status(f"V{number:02}") for number in range(1, 5)),
         item_status("I05")]
    )
    real_status = _strongest_status(
        [local_status, *(facet_status(item, "real") for item in sorted(real_items)),
         *(item_status(f"V{number:02}") for number in range(5, 9)),
         *(item_status(f"E{number:02}") for number in range(1, 13)),
         *(item_status(f"B{number:02}") for number in range(1, 9))]
    )
    formal_status = _strongest_status(
        [real_status, *(facet_status(item, "formal") for item in sorted(formal_items)),
         item_status("V09")]
    )
    return {
        "local_engineering": local_status,
        "real_environment": real_status,
        "formal_release": formal_status,
    }


def overall_completion_status(check_status: object, completion_status: object) -> str:
    expected = {"local_engineering", "real_environment", "formal_release"}
    if (not isinstance(check_status, str) or check_status not in VALID_STATUSES
            or not isinstance(completion_status, dict) or set(completion_status) != expected
            or any(not isinstance(value, str) or value not in VALID_STATUSES
                   for value in completion_status.values())):
        return "FAIL"
    return _strongest_status([check_status, *completion_status.values()])


def _facet_check_state(
    check: dict | None, *, item: str | None = None, facet: str | None = None,
    criterion: str | None = None, root: pathlib.Path | None = None,
) -> tuple[str, list[str]]:
    if not isinstance(check, dict):
        return "NOT_RUN", []
    status = check.get("status", "NOT_RUN")
    if not isinstance(status, str) or status not in VALID_STATUSES:
        return "FAIL", []
    target = FACET_TARGETS.get((item, facet), {}).get(criterion) if (
        isinstance(item, str) and isinstance(facet, str) and isinstance(criterion, str)
    ) else None
    if target == "performance-matrix":
        return _performance_matrix_preflight_state(check, status, root)
    if target == "compatibility-matrix":
        return _compatibility_matrix_state(check, status, root)
    report_id = FACET_CRITERION_REPORT_IDS.get((item, facet, criterion)) if (
        isinstance(item, str) and isinstance(facet, str) and isinstance(criterion, str)
    ) else None
    if ((item, facet, criterion)
            == ("V06", "local", "source-controlled-ui-snapshot-regressions")
            and status != "PASS"):
        if root is None:
            return "FAIL", []
        target = FACET_TARGETS[(item, facet)][criterion]
        records = [
            record for record in check.get("records", [])
            if isinstance(record, dict)
            and record.get("check") in TARGET_RECORD_NAMES[target]
            and record.get("path") in check.get("evidence", [])
        ]
        if len(records) != 1 or not isinstance(records[0].get("path"), str):
            return "FAIL", []
        record = records[0]
        relative_record = record["path"]
        record_path = root.joinpath(*pathlib.PurePosixPath(relative_record).parts)
        if not _facet_record_matches_summary(
            record, record_path, check, TARGET_RECORD_NAMES[target],
        ):
            return "FAIL", [relative_record]
        manifest, manifest_errors = _verified_artifact_manifest(
            record_path, record, root, f"{item}.{facet}.{criterion}")
        if manifest_errors:
            return "FAIL", [relative_record]
        report_paths = [
            path for path in manifest
            if pathlib.PurePosixPath(path).name == "criterion-results.json"
        ]
        if len(report_paths) != 1:
            return "FAIL", [relative_record]
        try:
            report = json.loads(
                root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).read_text(
                    encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            return "FAIL", [relative_record]
        report_id = "V06.local.source-controlled-ui-snapshot-regressions"
        criteria = report.get("criteria") if isinstance(report, dict) else None
        detail = criteria.get(report_id) if isinstance(criteria, dict) else None
        expected_tree = check.get("tree_sha256")
        if (not isinstance(report, dict)
                or report.get("record_type") != "acceptance-criterion-results"
                or not _schema_version_is_one(report.get("schema_version"))
                or report.get("source_tree_sha256") != expected_tree
                or not isinstance(criteria, dict) or set(criteria) != {report_id}
                or not isinstance(detail, dict)
                or detail.get("criterion_id") != report_id
                or detail.get("status") != status):
            return "FAIL", [relative_record]
        return ("NOT_RUN", []) if status == "NOT_RUN" else (status, [relative_record])
    if status == "NOT_RUN" and report_id is None:
        return status, []
    if report_id is None and any(isinstance(record, dict) and record.get("synthetic_test_fixture") is True
           for record in check.get("records", [])):
        return "NOT_RUN", []
    if report_id is None and status in {"FAIL", "BLOCKED"}:
        evidence = check.get("evidence", [])
        return status, list(evidence) if isinstance(evidence, list) else []
    if report_id is not None:
        fallback_status = status if status in {"NOT_RUN", "BLOCKED", "FAIL"} else "NOT_RUN"
        if root is None:
            return fallback_status, []
        target = FACET_TARGETS[(item, facet)][criterion]
        expected_ids = {
            expected for (mapped_item, mapped_facet, mapped_criterion), expected
            in FACET_CRITERION_REPORT_IDS.items()
            if FACET_TARGETS[(mapped_item, mapped_facet)][mapped_criterion] == target
        }
        records = [
            record for record in check.get("records", [])
            if isinstance(record, dict)
            and record.get("check") in TARGET_RECORD_NAMES[target]
            and record.get("path") in check.get("evidence", [])
        ]
        if len(records) != 1:
            evidence = check.get("evidence", [])
            if (item, facet, criterion) == (
                "V05", "local",
                "e2e-harness-orchestration-control-observation-cleanup-evidence",
            ):
                return "FAIL", list(evidence) if isinstance(evidence, list) else []
            if fallback_status == "NOT_RUN":
                return fallback_status, []
            return (fallback_status, list(evidence)) if isinstance(evidence, list) else (fallback_status, [])
        record = records[0]
        relative_record = record.get("path")
        if not isinstance(relative_record, str):
            return fallback_status, []
        record_path = root.joinpath(*pathlib.PurePosixPath(relative_record).parts)
        if not _facet_record_matches_summary(
            record, record_path, check, TARGET_RECORD_NAMES[target],
        ):
            return "FAIL", [relative_record]
        manifest, manifest_errors = _verified_artifact_manifest(
            record_path, record, root, f"{item}.{facet}.{criterion}")
        if manifest_errors:
            return "FAIL", [relative_record]
        report_paths = [
            path for path, artifact in manifest.items()
            if pathlib.PurePosixPath(path).name == "criterion-results.json"
        ]
        if len(report_paths) != 1:
            if (item, facet, criterion) == (
                "V05", "local",
                "e2e-harness-orchestration-control-observation-cleanup-evidence",
            ):
                return "FAIL", [relative_record]
            return (fallback_status, [relative_record]) if fallback_status != "NOT_RUN" else (fallback_status, [])
        try:
            report = json.loads(root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            return "FAIL", [relative_record]
        expected_tree = check.get("tree_sha256")
        criteria = report.get("criteria") if isinstance(report, dict) else None
        if (not isinstance(report, dict) or report.get("record_type") != "acceptance-criterion-results"
                or not _schema_version_is_one(report.get("schema_version"))
                or report.get("source_tree_sha256") != expected_tree
                or not isinstance(criteria, dict) or set(criteria) != expected_ids):
            return "FAIL", [relative_record]
        detail = criteria.get(report_id)
        if (not isinstance(detail, dict) or detail.get("status") not in VALID_STATUSES
                or detail.get("criterion_id") != report_id):
            return "FAIL", [relative_record]
        criterion_status = detail["status"]
        if (item, facet, criterion) == (
            "V05", "local",
            "e2e-harness-orchestration-control-observation-cleanup-evidence",
        ) and criterion_status != status:
            return "FAIL", [relative_record]
        if criterion_status == "PASS" and not _release_static_criterion_is_valid(
            item, facet, criterion, manifest, root, expected_tree,
        ):
            criterion_status = "FAIL"
        if (criterion_status == "PASS"
                and (item, facet, criterion) in {
                    ("V06", "local", "offscreen-en-zh-snapshots"),
                    ("V06", "local", "light-dark-narrow-multidisplay"),
                    ("V06", "local", "offscreen-bilingual-snapshot-manifest"),
                    ("M7", "local", "repeatable-visual-snapshot-suites"),
                    ("R08", "local", "offscreen-bilingual-snapshot-manifest"),
                }
                and not _snapshot_manifest_is_valid(
                    str(record_path.parent), expected_tree,
                    json.dumps({path: artifact.get("sha256") for path, artifact in manifest.items()}),
                )):
            criterion_status = "FAIL"
        if criterion_status == "FAIL":
            return "FAIL", [relative_record]
        if status == "PASS" and criterion_status != "PASS":
            return "FAIL", [relative_record]
        if criterion_status == "NOT_RUN":
            return criterion_status, []
        return criterion_status, [relative_record]
    test_case_ids = FACET_TEST_CASES.get((item, facet, criterion)) if (
        isinstance(item, str) and isinstance(facet, str) and isinstance(criterion, str)
    ) else None
    if test_case_ids is not None:
        if root is None:
            return "NOT_RUN", []
        target = FACET_TARGETS[(item, facet)][criterion]
        if target != "test":
            return "FAIL", []
        records = [
            record for record in check.get("records", [])
            if isinstance(record, dict)
            and record.get("check") in TARGET_RECORD_NAMES[target]
            and record.get("path") in check.get("evidence", [])
        ]
        if len(records) != 1 or not isinstance(records[0].get("path"), str):
            return "NOT_RUN", []
        record = records[0]
        relative_record = record["path"]
        record_path = root.joinpath(*pathlib.PurePosixPath(relative_record).parts)
        if not _facet_record_matches_summary(
            record, record_path, check, TARGET_RECORD_NAMES[target],
        ):
            return "FAIL", [relative_record]
        manifest, manifest_errors = _verified_artifact_manifest(
            record_path, record, root, f"{item}.{facet}.{criterion}")
        if manifest_errors:
            return "FAIL", [relative_record]
        result_paths = [
            path for path in manifest
            if pathlib.PurePosixPath(path).name == "test-case-results.json"
        ]
        if len(result_paths) != 1:
            return "NOT_RUN", []
        try:
            payload = json.loads(
                root.joinpath(*pathlib.PurePosixPath(result_paths[0]).parts).read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            return "FAIL", [relative_record]
        criterion_result_key = f"{item}.{facet}.{criterion}"
        case_results = payload.get("criteria") if isinstance(payload, dict) else None
        result = case_results.get(criterion_result_key) if isinstance(case_results, dict) else None
        expected_cases = sorted(test_case_ids)
        if (not isinstance(payload, dict)
                or payload.get("record_type") != "xctest-process-evidence"
                or not _schema_version_is_one(payload.get("schema_version"))
                or payload.get("source_tree_sha256") != check.get("tree_sha256")
                or not isinstance(case_results, dict)
                or set(case_results) != {
                    f"{mapped_item}.{mapped_facet}.{mapped_criterion}"
                    for (mapped_item, mapped_facet, mapped_criterion), cases
                    in FACET_TEST_CASES.items()
                    if FACET_TARGETS.get((mapped_item, mapped_facet), {}).get(mapped_criterion) == target
                }
                or not isinstance(result, dict)):
            return "FAIL", [relative_record]
        expected_fields = {
            "case_ids", "discovered_case_ids", "filter_pattern", "process_exit_code",
            "started_case_ids", "passed_case_ids", "failed_case_ids",
            "skipped_case_ids", "log_path", "log_sha256",
        }
        expected_filter = "^(?:" + "|".join(re.escape(case_id) for case_id in expected_cases) + ")$"
        if (set(result) != expected_fields or result.get("case_ids") != expected_cases
                or result.get("filter_pattern") != expected_filter
                or not isinstance(result.get("discovered_case_ids"), list)
                or not isinstance(result.get("started_case_ids"), list)
                or not isinstance(result.get("passed_case_ids"), list)
                or not isinstance(result.get("failed_case_ids"), list)
                or not isinstance(result.get("skipped_case_ids"), list)
                or type(result.get("process_exit_code")) is not int
                or not isinstance(result.get("log_path"), str)
                or not isinstance(result.get("log_sha256"), str)):
            return "FAIL", [relative_record]
        log_entry = manifest.get(result["log_path"])
        if (not isinstance(log_entry, dict)
                or result["log_sha256"] != log_entry.get("sha256")):
            return "FAIL", [relative_record]
        if result["discovered_case_ids"] != expected_cases:
            return "NOT_RUN", []
        if result["skipped_case_ids"]:
            return "NOT_RUN", []
        if result["process_exit_code"] != 0 or result["failed_case_ids"]:
            return "FAIL", [relative_record]
        if (result["started_case_ids"] != expected_cases
                or result["passed_case_ids"] != expected_cases):
            return "NOT_RUN", []
        return "PASS", [relative_record]
    target = FACET_TARGETS.get((item, facet), {}).get(criterion) if (
        isinstance(item, str) and isinstance(facet, str) and isinstance(criterion, str)
    ) else None
    if target == "test":
        return "NOT_RUN", []
    evidence = check.get("evidence", [])
    if status == "NOT_RUN":
        return status, []
    return status, list(evidence) if isinstance(evidence, list) else []


def _performance_matrix_report_is_valid(report: object) -> bool:
    if not isinstance(report, dict):
        return False
    required_scenarios = [f"B{number:02}" for number in range(1, 9)]
    measurements = report.get("measurements")
    compatibility = report.get("runtime_compatibility")
    digest = report.get("scenario_definition_sha256")
    required_checks = [
        "B01-B08 definition coverage and budgets",
        "raw sample schema and contiguous ordering",
        "nearest-rank P50/P95, maximum, errors, and timeouts",
        "failure and timeout values remain in statistics",
        "fixed-environment context, Release/debugger constraints, and replay seed schema",
        "macOS 15 and current-stable matrix metadata",
    ]
    return (
        report.get("record_type") == "performance-compatibility-harness-preflight"
        and _schema_version_is_one(report.get("schema_version"))
        and report.get("status") == "PASS"
        and report.get("scope") == "harness self-test only"
        and report.get("scenario_ids") == required_scenarios
        and report.get("compatibility_target_ids")
        == ["minimum-supported", "current-stable"]
        and isinstance(digest, str) and len(digest) == 64
        and all(character in "0123456789abcdef" for character in digest)
        and report.get("checks") == required_checks
        and isinstance(measurements, dict)
        and measurements.get("status") == "NOT_RUN"
        and isinstance(measurements.get("reason"), str) and bool(measurements["reason"])
        and isinstance(compatibility, dict)
        and compatibility.get("status") == "NOT_RUN"
        and isinstance(compatibility.get("reason"), str) and bool(compatibility["reason"])
        and report.get("fixture_values_are_measurements") is False
    )


def _performance_matrix_preflight_state(
    check: dict, status: str, root: pathlib.Path | None,
) -> tuple[str, list[str]]:
    if root is None:
        return (status, []) if status != "PASS" else ("FAIL", [])
    target_names = TARGET_RECORD_NAMES["performance-matrix"]
    records = [
        record for record in check.get("records", [])
        if isinstance(record, dict)
        and record.get("check") in target_names
        and record.get("path") in check.get("evidence", [])
    ]
    if len(records) != 1 or not isinstance(records[0].get("path"), str):
        return "FAIL", []
    record = records[0]
    relative_record = record["path"]
    record_path = root.joinpath(*pathlib.PurePosixPath(relative_record).parts)
    if not _facet_record_matches_summary(record, record_path, check, target_names):
        return "FAIL", [relative_record]
    manifest, manifest_errors = _verified_artifact_manifest(
        record_path, record, root, "M7.local.compatibility-and-performance-harnesses")
    if manifest_errors:
        return "FAIL", [relative_record]
    report_paths = [
        path for path in manifest
        if pathlib.PurePosixPath(path).name == "performance-matrix-preflight.json"
    ]
    if len(report_paths) != 1:
        return "FAIL", [relative_record]
    try:
        report = json.loads(
            root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return "FAIL", [relative_record]
    if not _performance_matrix_report_is_valid(report):
        return "FAIL", [relative_record]
    return ("PASS", [relative_record]) if status == "PASS" else (status, [relative_record])


def _compatibility_matrix_state(
    check: dict, status: str, root: pathlib.Path | None,
) -> tuple[str, list[str]]:
    if root is None:
        return (status, []) if status != "PASS" else ("FAIL", [])
    target_names = TARGET_RECORD_NAMES["compatibility-matrix"]
    records = [
        record for record in check.get("records", [])
        if isinstance(record, dict) and record.get("check") in target_names
        and record.get("path") in check.get("evidence", [])
    ]
    if len(records) != 1 or not isinstance(records[0].get("path"), str):
        return "FAIL", []
    record = records[0]
    if record.get("synthetic_test_fixture") is True:
        return "NOT_RUN", []
    relative_record = record["path"]
    record_path = root.joinpath(*pathlib.PurePosixPath(relative_record).parts)
    if not _facet_record_matches_summary(record, record_path, check, target_names):
        return "FAIL", [relative_record]
    manifest, manifest_errors = _verified_artifact_manifest(
        record_path, record, root, "V08-OS-COMPATIBILITY-MATRIX")
    if manifest_errors:
        return "FAIL", [relative_record]
    report_paths = [
        path for path in manifest
        if pathlib.PurePosixPath(path).name == "compatibility-matrix-results.json"
    ]
    if len(report_paths) != 1:
        return "FAIL", [relative_record]
    try:
        report = json.loads(
            root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).read_text(encoding="utf-8"))
        from compatibility_matrix import load_current_candidate, validate_runtime_report
        expected_tree = check.get("tree_sha256")
        expected_candidate = load_current_candidate(root, expected_tree) if isinstance(expected_tree, str) else None
        validate_runtime_report(
            report, expected_tree=expected_tree, expected_candidate=expected_candidate,
            evidence_root=root.joinpath(*pathlib.PurePosixPath(report_paths[0]).parts).parent,
            verified_artifacts=manifest,
        )
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return "FAIL", [relative_record]
    if report.get("status") != status:
        return "FAIL", [relative_record]
    return (status, [relative_record]) if status != "NOT_RUN" else (status, [])


def completion_facets_from_checks(
    checks: dict[str, dict], summary_path: str, *, root: pathlib.Path | None = None,
) -> list[dict]:
    facets: list[dict] = []
    for item, facet in sorted(FACET_CRITERIA):
        criteria: dict[str, dict] = {}
        for criterion, target in sorted(FACET_TARGETS[(item, facet)].items()):
            check = checks.get(target)
            status, evidence = _facet_check_state(
                check, item=item, facet=facet, criterion=criterion, root=root)
            criteria[criterion] = {
                "status": status,
                "evidence": evidence,
                "target": target,
                "criterion_id": FACET_CRITERION_REPORT_IDS.get((item, facet, criterion)),
                "case_ids": sorted(FACET_TEST_CASES.get((item, facet, criterion), set())),
            }
        status = _strongest_status([detail["status"] for detail in criteria.values()])
        counts = {value: sum(1 for detail in criteria.values() if detail["status"] == value)
                  for value in ("PASS", "FAIL", "BLOCKED", "NOT_RUN")}
        observed = (
            f"{counts['PASS']}/{len(criteria)} criteria passed, {counts['FAIL']} failed, "
            f"{counts['BLOCKED']} blocked, and {counts['NOT_RUN']} not run."
        )
        facets.append({
            "record_type": "acceptance-facet-evidence",
            "item": item, "facet": facet, "status": status,
            "observed": observed, "criteria": criteria,
            "evidence_record_path": summary_path,
        })
    return facets


def sync_index(
    root: pathlib.Path, summary_path: pathlib.Path, index_path: pathlib.Path = INDEX,
) -> list[str]:
    summary_path = summary_path.resolve()
    try:
        summary_path.relative_to(root.resolve())
        summary = json.loads(summary_path.read_text(encoding="utf-8"))
    except (ValueError, OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot load verification summary: {type(error).__name__}") from error
    if not isinstance(summary, dict) or not isinstance(summary.get("checks"), list):
        raise ValueError("verification summary is malformed")
    mode = summary.get("mode")
    phase = summary.get("summary_phase")
    if not isinstance(mode, str) or mode not in {"full", "ci"}:
        raise ValueError("verification summary has no valid run mode")
    if phase not in {"checks-complete", "final"} or (mode == "ci" and phase != "checks-complete"):
        raise ValueError("verification summary has an invalid run phase")
    current_tree = summary.get("tree_sha256_before")
    if not isinstance(current_tree, str) or not current_tree:
        raise ValueError("verification summary has no source-tree identity")
    live_tree, live_tree_errors = tree_fingerprint(root)
    if live_tree_errors:
        raise ValueError("cannot fingerprint the current source tree before acceptance-index sync")
    if live_tree != current_tree:
        raise ValueError("verification summary source tree is stale before acceptance-index sync")
    summary_trees, summary_tree_errors = _record_trees(summary)
    if (summary_tree_errors or _required_tree_pair(summary, "verification summary")
            or summary_trees != {current_tree}):
        raise ValueError("verification summary has inconsistent source-tree identities")
    target_names: list[str] = []
    checks: dict[str, dict] = {}
    for check in summary["checks"]:
        if not isinstance(check, dict) or not isinstance(check.get("target"), str):
            raise ValueError("verification summary contains a malformed check")
        target = check["target"]
        if not target or target in checks:
            raise ValueError(f"verification summary contains an empty or duplicate target {target!r}")
        target_names.append(target)
        checks[target] = check
        if not isinstance(check.get("status"), str) or check.get("status") not in VALID_STATUSES:
            raise ValueError(f"verification summary contains an invalid status for {target}")
        check_trees, check_tree_errors = _record_trees(check)
        if (check_tree_errors or _required_tree_pair(check, f"verification target {target}")
                or check_trees != {current_tree}):
            raise ValueError(f"verification summary has inconsistent tree identity for {target}")
        evidence = check.get("evidence")
        if not isinstance(evidence, list) or any(not isinstance(path, str) or not path for path in evidence):
            raise ValueError(f"verification summary has malformed evidence for {target}")
    full_targets = set(FULL_SUMMARY_TARGETS)
    ci_targets = full_targets - {
        "ui-test", "e2e", "benchmark", "release-check", "snapshot-baseline",
    }
    actual_targets = set(target_names)
    expected_targets = full_targets if mode == "full" else ci_targets
    if actual_targets != expected_targets:
        missing_targets = sorted(expected_targets - actual_targets)
        unexpected_targets = sorted(actual_targets - full_targets)
        detail = []
        if missing_targets:
            detail.append("missing " + ", ".join(missing_targets))
        if unexpected_targets:
            detail.append("unexpected " + ", ".join(unexpected_targets))
        raise ValueError("verification summary target set is incomplete: " + "; ".join(detail))
    for target, check in checks.items():
        check_errors = _summary_check_record_errors(check, target, root, current_tree)
        if check_errors:
            raise ValueError("verification summary has inconsistent target evidence: "
                             + "; ".join(check_errors))
    _validate_unique_scenario_evidence(checks)
    mappings: dict[str, list[str]] = {
        "V01": ["bootstrap", "verification-self-test"],
        "V02": ["lint", "architecture-check", "build-debug", "build-release"],
        "V03": ["test"],
        "V04": ["test", "integration-test", "packaging-config-test",
                  "presentation-test", "cli-smoke-test", "lint"],
        "V05": ["e2e"], "V06": ["ui-test"], "V07": ["benchmark"],
        "V08": ["mutation-lock-test", "diagnostic-test"],
        "V09": ["package-local-check", "release-check"],
        "I05": ["integration-test"],
        **{f"E{number:02}": ["e2e"] for number in range(1, 13)},
        **{f"B{number:02}": ["benchmark"] for number in range(1, 9)},
    }
    if set(mappings) != CHECK_BACKED_ITEMS:
        raise ValueError("check-backed acceptance requirements do not match the completion crosswalk")
    check_statuses = [check["status"] for check in checks.values()]
    expected_summary_status = _strongest_status(check_statuses)
    summary_has_tree_failure = (
        summary.get("tree_sha256_before") != summary.get("tree_sha256_after")
        or bool(summary.get("tree_fingerprint_errors_before"))
        or bool(summary.get("tree_fingerprint_errors_after"))
        or (
            isinstance(summary.get("acceptance_index"), dict)
            and summary["acceptance_index"].get("status") == "FAIL"
        )
    )
    check_status = "FAIL" if summary_has_tree_failure else expected_summary_status
    if summary.get("check_status") != check_status:
        raise ValueError("verification summary check_status disagrees with its check records")
    if phase == "checks-complete":
        if "completion_status" in summary or summary.get("status") != check_status:
            raise ValueError("checks-complete summary must omit completion_status and equal check_status")
    elif mode != "full":
        raise ValueError("final summary must use full verification mode")
    else:
        completion = summary.get("completion_status")
        expected_levels = {"local_engineering", "real_environment", "formal_release"}
        if (not isinstance(completion, dict) or set(completion) != expected_levels
                or any(not isinstance(value, str) or value not in VALID_STATUSES
                       for value in completion.values())):
            raise ValueError("final summary must include exactly three valid completion levels")
        if summary.get("status") != overall_completion_status(check_status, completion):
            raise ValueError("final summary status disagrees with check and completion levels")
    with index_path.open(encoding="utf-8", newline="") as file:
        reader = csv.DictReader(file)
        fields = reader.fieldnames
        required_fields = {
            "item", "status", "expected", "observed", "command",
            "started_utc", "duration_seconds", "evidence", "tree_sha256", "notes",
            *(column for columns in FACET_COLUMNS.values() for column in columns),
        }
        if fields is None or not required_fields.issubset(fields):
            raise ValueError("acceptance index is missing required columns")
        rows = list(reader)

    summary_relative = summary_path.relative_to(root.resolve()).as_posix()
    facet_records = summary.get("completion_facets")
    if not isinstance(facet_records, list):
        raise ValueError("verification summary has no structured completion_facets list")
    outer_records: dict[str, dict] = {}
    for check in checks.values():
        evidence_paths = set(check.get("evidence", []))
        for outer in check.get("records", []):
            if not isinstance(outer, dict):
                continue
            outer_path = outer.get("path")
            if not isinstance(outer_path, str) or outer_path not in evidence_paths:
                continue
            if outer_path in outer_records:
                raise ValueError(f"verification summary duplicates result record {outer_path}")
            outer_records[outer_path] = outer
    facet_sources: dict[tuple[str, str], tuple[dict, str]] = {}
    for facet_record in facet_records:
        if not isinstance(facet_record, dict):
            raise ValueError("verification summary contains a malformed completion facet")
        item, facet = facet_record.get("item"), facet_record.get("facet")
        if item not in FACET_APPLICABILITY or facet not in FACET_APPLICABILITY[item]:
            raise ValueError(f"verification summary has unknown completion facet {item}.{facet}")
        key = (item, facet)
        if key in facet_sources:
            raise ValueError(f"verification summary duplicates completion facet {item}.{facet}")
        if facet_record.get("evidence_record_path") != summary_relative:
            raise ValueError(f"completion facet {item}.{facet} is not bound to this summary")
        expected_criteria = FACET_CRITERIA[(item, facet)]
        if (facet_record.get("record_type") != "acceptance-facet-evidence"
                or facet_record.get("status") not in VALID_STATUSES
                or not isinstance(facet_record.get("observed"), str)
                or not isinstance(facet_record.get("criteria"), dict)
                or set(facet_record["criteria"]) != expected_criteria):
            raise ValueError(f"verification summary has malformed completion facet {item}.{facet}")
        criteria_statuses: list[str] = []
        for criterion, detail in facet_record["criteria"].items():
            if not isinstance(detail, dict):
                raise ValueError(f"completion facet {item}.{facet} has malformed criterion {criterion}")
            criterion_status = detail.get("status")
            criterion_evidence = detail.get("evidence")
            target = detail.get("target")
            expected_target = FACET_TARGETS[(item, facet)][criterion]
            selected_check = checks.get(expected_target)
            expected_status, expected_evidence = _facet_check_state(
                selected_check, item=item, facet=facet, criterion=criterion, root=root)
            expected_criterion_id = FACET_CRITERION_REPORT_IDS.get((item, facet, criterion))
            expected_case_ids = sorted(FACET_TEST_CASES.get((item, facet, criterion), set()))
            if (not isinstance(criterion_status, str) or criterion_status not in VALID_STATUSES
                    or not isinstance(criterion_evidence, list)
                    or target != expected_target
                    or detail.get("criterion_id") != expected_criterion_id
                    or detail.get("case_ids") != expected_case_ids
                    or criterion_status != expected_status
                    or criterion_evidence != expected_evidence
                    or any(path not in outer_records for path in criterion_evidence)):
                raise ValueError(f"completion facet {item}.{facet} has invalid criterion evidence {criterion}")
            if criterion_status != "NOT_RUN" and not criterion_evidence:
                raise ValueError(f"completion criterion {item}.{facet}.{criterion} has no evidence")
            criteria_statuses.append(criterion_status)
        if _strongest_status(criteria_statuses) != facet_record["status"]:
            raise ValueError(f"completion facet status disagrees with its criteria for {item}.{facet}")
        facet_sources[key] = (facet_record, summary_relative)
    expected_facet_keys = set(FACET_CRITERIA)
    if set(facet_sources) != expected_facet_keys:
        missing = sorted(expected_facet_keys - set(facet_sources))
        raise ValueError("verification summary omits completion facets: " +
                         ", ".join(f"{item}.{facet}" for item, facet in missing))

    for row in rows:
        item = row.get("item") or ""
        for facet, columns in FACET_COLUMNS.items():
            status_col, observed_col, evidence_col, tree_col = columns
            if facet in FACET_APPLICABILITY.get(item, set()):
                source = facet_sources.get((item, facet))
                row[status_col] = source[0]["status"] if source else "NOT_RUN"
                row[observed_col] = source[0]["observed"] if source else "No current-run facet evidence was recorded."
                row[evidence_col] = source[1] if source else ""
                row[tree_col] = current_tree if source else ""
            else:
                row[status_col] = row[observed_col] = row[evidence_col] = row[tree_col] = ""

    row_by_item = {row.get("item", ""): row for row in rows}
    for row in rows:
        item = row.get("item") or ""
        if item not in FACET_DRIVEN_ITEMS:
            continue
        applicable = FACET_APPLICABILITY[item]
        statuses = [row[FACET_COLUMNS[facet][0]] for facet in applicable]
        facet_evidence = [row[FACET_COLUMNS[facet][2]] for facet in applicable
                          if row[FACET_COLUMNS[facet][2]]]
        criterion_evidence = [
            evidence_path
            for facet in applicable
            for detail in (facet_sources[(item, facet)][0]["criteria"].values()
                           if (item, facet) in facet_sources else [])
            for evidence_path in detail.get("evidence", [])
        ]
        row["status"] = _strongest_status(statuses)
        row["evidence"] = ";".join(dict.fromkeys([*facet_evidence, *criterion_evidence]))
        row["tree_sha256"] = current_tree if facet_evidence else ""
        row["started_utc"] = summary.get("started_utc", "") if facet_evidence else ""
        row["duration_seconds"] = (str(sum(float(value.get("duration_seconds", 0))
                                                for value in checks.values())) if facet_evidence else "")
        row["observed"] = "; ".join(
            f"{facet} {row[FACET_COLUMNS[facet][0]]}: {row[FACET_COLUMNS[facet][1]]}"
            for facet in sorted(applicable))

    processing_rows = sorted(rows, key=lambda row: 0 if row.get("item") == "I05" else 1)
    for row in processing_rows:
        item = row.get("item") or ""
        if item in FACET_DRIVEN_ITEMS:
            continue
        if item == "V10":
            release = checks.get("release-check")
            evidence = [] if mode == "ci" else [summary_relative]
            if mode != "ci" and release:
                evidence.extend(release.get("evidence", []))
            row["evidence"] = ";".join(evidence)
            row["status"] = (
                "NOT_RUN" if mode == "ci" or phase == "checks-complete" else
                overall_completion_status(summary.get("check_status"), summary.get("completion_status"))
            )
            row["tree_sha256"] = current_tree if evidence else ""
            row["started_utc"] = summary.get("started_utc", "") if evidence else ""
            row["duration_seconds"] = (str(sum(
                float(value.get("duration_seconds", 0)) for value in checks.values()))
                if evidence else "")
            row["observed"] = (
                "CI-only verification ran; V10 full contract was not evaluated."
                if mode == "ci" else
                "Full verification summary is " + row["status"]
                + ". Release and real-environment requirements remain separately classified."
            )
            continue
        targets = mappings.get(item)
        if not targets:
            continue
        missing_mapped_targets = set(targets) - set(checks)
        optional_environment_target = (
            (item in {"V05", "V07"} or item.startswith("E") or item.startswith("B"))
            and missing_mapped_targets.issubset({"e2e", "benchmark"})
        )
        optional_ci_release_target = (
            mode == "ci" and item in {"V09", "R10"}
            and missing_mapped_targets == {"release-check"}
        )
        optional_ci_ui_target = (
            mode == "ci" and item in {"V06", "R08"}
            and missing_mapped_targets == {"ui-test"}
        )
        if missing_mapped_targets and not (
            optional_environment_target or optional_ci_release_target or optional_ci_ui_target
        ):
            raise ValueError(
                f"verification summary lacks mapped checks for {item}: "
                + ", ".join(sorted(missing_mapped_targets)))
        if optional_ci_ui_target:
            row["status"] = "NOT_RUN"
            row["observed"] = "CI excludes native UI and assistive-technology tasks. V06 and R08 remain NOT_RUN."
            row["command"] = "make verify"
            row["started_utc"] = summary.get("started_utc", "")
            row["duration_seconds"] = ""
            facet_evidence = [summary_relative]
            facet_evidence.extend(
                evidence_path
                for facet in FACET_APPLICABILITY[item]
                for detail in facet_sources[(item, facet)][0]["criteria"].values()
                for evidence_path in detail.get("evidence", [])
            )
            row["evidence"] = ";".join(dict.fromkeys(facet_evidence))
            row["tree_sha256"] = current_tree
            continue
        selected = [checks[target] for target in targets if target in checks]
        evidence = [path for check in selected for path in check.get("evidence", [])]
        if item.startswith("E") or item.startswith("B"):
            scenario = _scenario_record(item, selected)
            scenario_evidence = scenario.get("evidence") if scenario else None
            evidence = [path for check in selected for path in check.get("evidence", [])]
            if isinstance(scenario_evidence, str) and scenario_evidence:
                evidence.append(scenario_evidence)
            elif isinstance(scenario_evidence, list) and all(
                isinstance(path, str) and path for path in scenario_evidence
            ):
                if len(scenario_evidence) == 1:
                    evidence.extend(scenario_evidence)
        row["evidence"] = ";".join(evidence)
        row["tree_sha256"] = current_tree if evidence else ""
        if selected:
            row["started_utc"] = selected[0].get("started_utc", "")
            row["duration_seconds"] = str(sum(
                float(value.get("duration_seconds", 0)) for value in selected))
        else:
            row["started_utc"] = ""
            row["duration_seconds"] = ""
        statuses = [check.get("status", "FAIL") for check in selected]
        if item == "V06":
            row["status"] = _strongest_status([
                _complete_contract_status(item, selected, statuses, root=root),
                *(facet_sources[(item, facet)][0]["status"]
                  for facet in FACET_APPLICABILITY[item]),
            ])
        elif item == "V09" and optional_ci_release_target:
            row["status"] = "NOT_RUN"
        elif item == "V04":
            local_facet_statuses = {
                key: facet_sources[key][0]["status"]
                for key in V04_LOCAL_FACETS
            }
            row["status"] = _v04_local_contract_status(
                statuses, local_facet_statuses)
        elif item in {"V08", "I03", "I06", "I08", "R08"}:
            row["status"] = (
                "FAIL" if "FAIL" in statuses else
                "BLOCKED" if "BLOCKED" in statuses else
                "NOT_RUN"
            )
        elif item in {"V05", "V07"}:
            row["status"] = _complete_contract_status(item, selected, statuses, root=root)
        elif item.startswith(("E", "B")):
            row["status"] = _scenario_status(item, selected, statuses, root=root)
        elif item == "I05":
            row["status"] = (
                "PASS" if statuses and all(value == "PASS" for value in statuses)
                else _strongest_status(statuses)
            )
        else:
            row["status"] = _strongest_status(statuses) if statuses else "NOT_RUN"
        if item.startswith("E") or item.startswith("B"):
            is_synthetic = any(result_record.get("synthetic_test_fixture") is True
                               for check_record in selected
                               for result_record in check_record.get("records", [])
                               if isinstance(result_record, dict))
            row["observed"] = _scenario_observation_summary(
                item, _scenario_record(item, selected), synthetic_fixture=is_synthetic,
            )
        elif item == "V04":
            row["observed"] = (
                "I01-I08 local contracts and mapped integration, configuration, CLI, and "
                "Presentation checks were evaluated. Real and formal facets remain separate.")
        elif item == "V06":
            row["observed"] = "Offscreen snapshots were rendered. Native task automation, VoiceOver and settings matrices remain NOT_RUN."
        elif item == "V08":
            row["observed"] = "Selected mutation-lock and Thread Sanitizer checks ran. Full sanitizer and long-run stability evidence remains NOT_RUN."
        elif item == "V09":
            row["observed"] = "Local unsigned package checks ran. Signing, notarization, isolated installation and production update validation remain blocked."
        elif item == "I05":
            row["observed"] = "Local migration, corruption, bounded input, atomic write, inter-process lock and recovery checks ran."
        elif item == "I03":
            row["observed"] = "Presentation revision subset ran. Full queue, AX event loop and undo contract remain NOT_RUN."
        elif item == "I06":
            row["observed"] = "Safe CLI subset ran. Native Shortcuts and cross-entry-point parity remain NOT_RUN."
        elif item == "I08":
            row["observed"] = "Update configuration preflight ran. Full offline and network behavior remains NOT_RUN."
        elif item == "R08":
            row["observed"] = (
                "Offscreen bilingual and appearance snapshots were rendered and their PNG "
                "content manifest was verified. Source-controlled visual baseline review, "
                "native tasks and VoiceOver remain NOT_RUN.")
        if item in FACET_APPLICABILITY:
            facet_paths = [summary_relative]
            criterion_paths = [
                evidence_path
                for facet in FACET_APPLICABILITY[item]
                for detail in facet_sources[(item, facet)][0]["criteria"].values()
                for evidence_path in detail.get("evidence", [])
            ]
            combined_paths = list(dict.fromkeys([
                *[path for path in row["evidence"].split(";") if path],
                *facet_paths, *criterion_paths,
            ]))
            row["evidence"] = ";".join(combined_paths)
            row["tree_sha256"] = current_tree if combined_paths else ""
        row["command"] = "make verify"

    v10 = next((row for row in rows if row.get("item") == "V10"), None)
    if v10 is not None and mode == "full" and phase == "final":
        levels = completion_status_from_rows([row for row in rows if row.get("item") != "V10"])
        v10["status"] = overall_completion_status(summary.get("check_status"), levels)
        v10["observed"] = (
            f"Local engineering {levels['local_engineering']}; "
            f"real environment {levels['real_environment']}; "
            f"formal release {levels['formal_release']}."
        )

    staged_path: pathlib.Path | None = None
    original_index: bytes | None = None
    original_mode: int | None = None
    try:
        staging_directory = root / "artifacts"
        staging_directory.mkdir(parents=True, exist_ok=True)
        if index_path.exists():
            original_index = index_path.read_bytes()
            original_mode = stat.S_IMODE(index_path.stat().st_mode)
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", newline="",
            prefix=index_path.name + ".", suffix=".tmp",
            dir=staging_directory, delete=False,
        ) as file:
            staged_path = pathlib.Path(file.name)
            writer = csv.DictWriter(file, fieldnames=fields, lineterminator=chr(10))
            writer.writeheader()
            writer.writerows(rows)
        if original_mode is not None:
            staged_path.chmod(original_mode)
        errors = validate_index(root, staged_path, current_tree=current_tree)
        if errors:
            return errors
        live_tree, live_tree_errors = tree_fingerprint(root)
        if live_tree_errors:
            return ["cannot fingerprint the current source tree before acceptance-index replacement"]
        if live_tree != current_tree:
            return ["source tree changed while staging the acceptance index"]
        immediate_tree, immediate_errors = tree_fingerprint(root)
        if immediate_errors:
            return ["cannot fingerprint the current source tree immediately before index replacement"]
        if immediate_tree != current_tree:
            return ["source tree changed immediately before acceptance-index replacement"]
        staged_path.replace(index_path)
        staged_path = None
        replaced_tree, replaced_errors = tree_fingerprint(root)
        if replaced_errors or replaced_tree != current_tree:
            if original_index is None:
                index_path.unlink(missing_ok=True)
            else:
                with tempfile.NamedTemporaryFile(
                    mode="wb", prefix=index_path.name + ".rollback.", suffix=".tmp",
                    dir=staging_directory, delete=False,
                ) as rollback_file:
                    rollback_path = pathlib.Path(rollback_file.name)
                    rollback_file.write(original_index)
                if original_mode is not None:
                    rollback_path.chmod(original_mode)
                rollback_path.replace(index_path)
            return ["source tree changed during acceptance-index replacement; prior index restored"]
        return []
    finally:
        if staged_path is not None:
            staged_path.unlink(missing_ok=True)


def _summary_check_record_errors(
    check: dict, target: str, root: pathlib.Path, current_tree: str,
) -> list[str]:
    errors: list[str] = []
    status = check.get("status")
    names = TARGET_RECORD_NAMES.get(target)
    records = check.get("records")
    evidence = check.get("evidence")
    if not isinstance(records, list) or not isinstance(evidence, list):
        return [f"{target} has malformed records or evidence"]
    if names is None:
        return [f"{target} has no result-record mapping"]
    check_names: list[str] = []
    record_statuses: list[str] = []
    record_paths: list[str] = []
    for record in records:
        if not isinstance(record, dict):
            errors.append(f"{target} contains a malformed result record")
            continue
        name = record.get("check")
        relative = record.get("path")
        if name not in names or not isinstance(relative, str) or relative in record_paths:
            errors.append(f"{target} contains an unknown or duplicate result record")
            continue
        record_paths.append(relative)
        check_names.append(name)
        record_statuses.append(record.get("status"))
        try:
            disk = json.loads(root.joinpath(*pathlib.PurePosixPath(relative).parts).read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            errors.append(f"{target} result record is missing or invalid")
            continue
        summary_record = {key: value for key, value in record.items() if key != "path"}
        if disk != summary_record:
            mismatched_fields = sorted(
                key for key in set(disk) | set(summary_record)
                if disk.get(key) != summary_record.get(key))
            errors.append(
                f"{target} in-memory result record disagrees with its evidence file "
                f"for fields {mismatched_fields}")
        disk_trees, disk_tree_errors = _record_trees(disk)
        if disk_tree_errors or disk_trees != {current_tree}:
            errors.append(f"{target} result record has an inconsistent source tree")
    if set(evidence) != set(record_paths) or len(evidence) != len(record_paths):
        errors.append(f"{target} evidence paths disagree with its result records")
    if status == "PASS":
        if (set(check_names) != names or len(check_names) != len(names)
                or set(record_statuses) != {"PASS"} or check.get("exit_code") != 0):
            errors.append(f"{target} cannot be PASS with missing, failing or nonzero result evidence")
    elif status == "FAIL":
        if (set(check_names) != names or len(check_names) != len(names)
                or not isinstance(check.get("exit_code"), int)
                or check.get("exit_code") == 0
                or any(value not in {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
                       for value in record_statuses)
                or not any(value == "FAIL" for value in record_statuses)):
            errors.append(f"{target} cannot be FAIL without complete evidence containing a FAIL result")
    elif status in {"BLOCKED", "NOT_RUN"}:
        if (set(check_names) != names or len(check_names) != len(names)
                or check.get("exit_code") not in {2, 10, 11}
                or any(value not in {"PASS", "BLOCKED", "NOT_RUN"}
                       for value in record_statuses)):
            errors.append(f"{target} has an invalid blocked or not-run result set")
        elif status == "BLOCKED" and "BLOCKED" not in record_statuses:
            errors.append(f"{target} cannot be BLOCKED without a BLOCKED result record")
        elif status == "NOT_RUN" and ("BLOCKED" in record_statuses or "NOT_RUN" not in record_statuses):
            errors.append(f"{target} cannot be NOT_RUN with contradictory result records")
    return errors


def _complete_contract_status(
    item: str, selected: list[dict], statuses: list[str], *, root: pathlib.Path,
) -> str:
    if "FAIL" in statuses:
        return "FAIL"
    if "BLOCKED" in statuses:
        return "BLOCKED"
    check = selected[0] if selected else {}
    selected_state = _selected_record_state(selected)
    if selected_state == "synthetic":
        return "NOT_RUN"
    if selected_state == "invalid":
        return "FAIL"
    if item in {"V05", "V07"}:
        if statuses != ["PASS"]:
            return "NOT_RUN"
        numbers = range(1, 13) if item == "V05" else range(1, 9)
        prefix = "E" if item == "V05" else "B"
        scenarios = check.get("scenario_results")
        if not isinstance(scenarios, dict) or set(scenarios) != {
            f"{prefix}{number:02}" for number in numbers
        }:
            return "NOT_RUN"
        scenario_statuses = [
            value.get("status") if isinstance(value, dict) else None
            for value in scenarios.values()
        ]
        if any(status == "FAIL" for status in scenario_statuses):
            return "FAIL"
        if any(status == "BLOCKED" for status in scenario_statuses):
            return "BLOCKED"
        if scenario_statuses != ["PASS"] * len(scenario_statuses):
            return "NOT_RUN"
        for identifier, scenario in scenarios.items():
            if not _scenario_evidence_is_present(scenario, identifier, selected, root):
                return "FAIL"
        return "PASS"
    report = check.get("contract_report")
    if (
        isinstance(report, dict)
        and report.get("report_type") == "ui"
        and
        check.get("full_contract_passed") is True
        and check.get("six_group_task_paths_passed") is True
        and check.get("bilingual_scheme_matrix_passed") is True
        and check.get("voiceover_passed") is True
        and check.get("accessibility_settings_passed") is True
        and check.get("independent_review_closed") is True
        and statuses == ["PASS"]
        and _ui_evidence_is_present(report, check, root)
    ):
        return "PASS"
    return "NOT_RUN"


def _scenario_status(
    item: str, selected: list[dict], statuses: list[str], *, root: pathlib.Path,
) -> str:
    if not selected:
        return "FAIL" if "FAIL" in statuses else (
            "BLOCKED" if "BLOCKED" in statuses else "NOT_RUN"
        )
    scenario = _scenario_record(item, selected)
    if not isinstance(scenario, dict):
        return "FAIL" if "FAIL" in statuses else "NOT_RUN"
    selected_state = _selected_record_state(selected)
    if selected_state == "synthetic":
        return "NOT_RUN"
    scenario_status = scenario.get("status")
    if not isinstance(scenario_status, str) or scenario_status not in VALID_STATUSES:
        return "FAIL"
    if scenario_status == "BLOCKED" and _scenario_preflight_block_is_present(
        scenario, item, selected, root,
    ):
        return "BLOCKED"
    if scenario_status in {"PASS", "BLOCKED", "FAIL"} and not _scenario_evidence_is_present(
        scenario, item, selected, root,
    ):
        return "FAIL"
    return scenario_status


def _scenario_preflight_block_is_present(
    scenario: dict, item: str, selected: list[dict], root: pathlib.Path,
) -> bool:
    reason_code = scenario.get("reason_code")
    environment = scenario.get("environment")
    if (
        scenario.get("scenario_id") != item
        or not isinstance(reason_code, str)
        or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{2,95}", reason_code)
        or not isinstance(environment, dict)
        or environment.get("runner_stage") != "read-only-preflight"
        or environment.get("ui_actions_performed") is not False
        or environment.get("independent_observation_started") is not False
        or environment.get("isolation_attestation") not in {
            "missing", "supplied_but_not_validated",
        }
        or scenario.get("observations") != {}
        or scenario.get("source_evidence") != []
    ):
        return False
    evidence = scenario.get("evidence")
    if (
        not isinstance(evidence, list)
        or len(evidence) != 1
        or not isinstance(evidence[0], str)
        or pathlib.PurePosixPath(evidence[0]).is_absolute()
        or ".." in pathlib.PurePosixPath(evidence[0]).parts
    ):
        return False
    artifacts = _artifact_index(selected, root)
    if evidence[0] not in artifacts:
        return False
    wrapper = _read_artifact_json(evidence[0], artifacts, root)
    tree = selected[0].get("tree_sha256") if selected else None
    return bool(
        isinstance(wrapper, dict)
        and wrapper.get("record_type") == "scenario-contract-evidence"
        and wrapper.get("scenario_id") == item
        and wrapper.get("status") == "BLOCKED"
        and wrapper.get("source_evidence") == []
        and wrapper.get("reason_code") == reason_code
        and wrapper.get("environment") == environment
        and wrapper.get("observations") == {}
        and wrapper.get("tree_identity") == tree
        and wrapper.get("tree_sha256_before") == tree
        and wrapper.get("tree_sha256_after") == tree
    )


def _scenario_record(item: str, selected: list[dict]) -> dict | None:
    if not selected:
        return None
    scenarios = selected[0].get("scenario_results")
    scenario = scenarios.get(item) if isinstance(scenarios, dict) else None
    return scenario if isinstance(scenario, dict) else None


def _scenario_observation_summary(
    item: str, scenario: dict | None, *, synthetic_fixture: bool = False,
) -> str:
    if synthetic_fixture:
        return f"{item} uses a synthetic test fixture and remains NOT_RUN."
    if not isinstance(scenario, dict):
        return f"{item} was not run. Required scenario evidence is absent."
    status = scenario.get("status")
    if status == "PASS":
        return f"{item} passed with a structured scenario record and verified artifacts."
    if status == "FAIL":
        return f"{item} ran and failed. Review the structured scenario record and artifacts."
    if status == "BLOCKED":
        return f"{item} was blocked by the recorded environment or permission condition."
    if status == "NOT_RUN":
        return f"{item} was not run. The scenario runner recorded NOT_RUN."
    return f"{item} has no valid scenario status."


def _artifact_index(selected: list[dict], root: pathlib.Path) -> dict[str, dict]:
    result: dict[str, dict] = {}
    for check in selected:
        artifacts = check.get("contract_artifacts", [])
        if not isinstance(artifacts, list):
            continue
        for artifact in artifacts:
            if not isinstance(artifact, dict) or not isinstance(artifact.get("path"), str):
                continue
            path = artifact["path"]
            pure = pathlib.PurePosixPath(path)
            if pure.is_absolute() or ".." in pure.parts:
                continue
            file_path = root.joinpath(*pure.parts)
            if file_path.is_symlink() or not file_path.is_file():
                continue
            try:
                relative = file_path.resolve().relative_to(root.resolve()).as_posix()
            except ValueError:
                continue
            data = file_path.read_bytes()
            if (type(artifact.get("bytes")) is not int or artifact.get("bytes") != len(data)
                    or artifact.get("sha256") != hashlib.sha256(data).hexdigest()):
                continue
            result[relative] = artifact
    return result


def _scenario_evidence_is_present(
    scenario: dict, item: str, selected: list[dict], root: pathlib.Path,
) -> bool:
    selected_state = _selected_record_state(selected)
    if selected_state != "real":
        return False
    if not isinstance(scenario, dict) or scenario.get("scenario_id") != item:
        return False
    evidence = scenario.get("evidence")
    if not isinstance(evidence, list) or not evidence or not all(
        isinstance(path, str)
        and path
        and not pathlib.PurePosixPath(path).is_absolute()
        and ".." not in pathlib.PurePosixPath(path).parts
        for path in evidence
    ):
        return False
    if len(set(evidence)) != len(evidence):
        return False
    if not isinstance(scenario.get("environment"), dict) or not scenario["environment"]:
        return False
    required_environment = {"os_version", "app_version", "architecture", "display_configuration"}
    if (not required_environment.issubset(scenario["environment"])
            or any(not isinstance(scenario["environment"].get(key), str)
                   or not scenario["environment"][key].strip() for key in required_environment)):
        return False
    if item.startswith("B") and not {
        "build_configuration", "device_power", "test_host",
    }.issubset(scenario["environment"]):
        return False
    if item.startswith("B") and (
        scenario["environment"].get("build_configuration") != "Release"
        or any(not isinstance(scenario["environment"].get(key), str)
               or not scenario["environment"][key].strip()
               for key in ("build_configuration", "device_power", "test_host"))
    ):
        return False
    observations = scenario.get("observations")
    if not isinstance(observations, dict) or not observations:
        return False
    context = scenario.get("run_context")
    if not _scenario_run_context_is_valid(item, context, selected):
        return False
    if item.startswith("E") and not _e2e_observations_are_valid(item, observations):
        return False
    artifacts = _artifact_index(selected, root)
    source_evidence = scenario.get("source_evidence")
    if (not isinstance(source_evidence, list) or not source_evidence
            or any(not isinstance(path, str) or not path for path in source_evidence)
            or any(pathlib.PurePosixPath(path).is_absolute() or ".." in pathlib.PurePosixPath(path).parts
                   for path in source_evidence)
            or len(set(source_evidence)) != len(source_evidence)):
        return False
    if item.startswith("B") and not _benchmark_metrics_are_valid(
        item, scenario.get("metrics"), source_evidence,
        root=root, run_context=context, verified_artifacts=artifacts,
    ):
        return False
    all_paths = evidence + source_evidence
    if len(set(all_paths)) != len(all_paths) or not all(path in artifacts for path in all_paths):
        return False
    if len(evidence) != 1:
        return False
    evidence_path = root.joinpath(*pathlib.PurePosixPath(evidence[0]).parts)
    try:
        wrapper = json.loads(evidence_path.read_text(encoding="utf-8"))
    except (OSError, ValueError, UnicodeDecodeError, json.JSONDecodeError):
        return False
    tree = selected[0].get("tree_sha256") if selected else None
    if (
        not isinstance(wrapper, dict)
        or wrapper.get("record_type") != "scenario-contract-evidence"
        or wrapper.get("scenario_id") != item
        or wrapper.get("status") != scenario.get("status")
        or wrapper.get("tree_identity") != tree
        or wrapper.get("tree_sha256_before") != tree
        or wrapper.get("tree_sha256_after") != tree
        or wrapper.get("source_evidence") != source_evidence
        or wrapper.get("environment") != scenario.get("environment")
        or wrapper.get("observations") != scenario.get("observations")
        or wrapper.get("metrics") != scenario.get("metrics")
        or wrapper.get("run_context") != context
    ):
        return False
    raw_record_types = {
        "E": "independent-e2e-observation",
        "B": "release-performance-samples",
    }
    expected_record_type = raw_record_types.get(item[:1])
    raw_records: list[dict] = []
    for path in source_evidence:
        try:
            candidate = json.loads(root.joinpath(*pathlib.PurePosixPath(path).parts).read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            continue
        if isinstance(candidate, dict) and candidate.get("record_type") == expected_record_type:
            raw_records.append(candidate)
    if len(raw_records) != 1:
        return False
    raw = raw_records[0]
    if (raw.get("scenario_id") != item
            or raw.get("session_id") != context["session_id"]
            or raw.get("source_tree_sha256") != context["source_tree_sha256"]
            or raw.get("product_pid") != context["product_pid"]
            or raw.get("observer_pid") != context["observer_pid"]):
        return False
    if item.startswith("E"):
        events = raw.get("raw_observations")
        if not _raw_e2e_observations_are_valid(events, observations, context):
            return False
    if item.startswith("B") and raw.get("raw_samples") != scenario.get("metrics"):
        return False
    return True


def _aware_timestamp(value: object) -> datetime.datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo is not None else None


def _raw_e2e_observations_are_valid(
    events: object, observations: dict, context: dict,
) -> bool:
    if not isinstance(events, list) or not events:
        return False
    started = _aware_timestamp(context.get("started_utc"))
    finished = _aware_timestamp(context.get("finished_utc"))
    source = context.get("observer_method")
    if started is None or finished is None or started > finished:
        return False
    if not isinstance(source, str) or not source.strip():
        return False
    if len(events) != len(observations):
        return False
    seen_keys: set[str] = set()
    previous_time = started
    required_fields = {"event", "source", "observed_utc", "observation_key", "observed_value"}
    for event in events:
        if not isinstance(event, dict) or set(event) != required_fields:
            return False
        key = event.get("observation_key")
        if not isinstance(key, str) or key not in observations or key in seen_keys:
            return False
        if event.get("event") != f"observation:{key}" or event.get("source") != source:
            return False
        observed = _aware_timestamp(event.get("observed_utc"))
        if observed is None or observed < started or observed > finished or observed < previous_time:
            return False
        expected_value = observations[key]
        observed_value = event.get("observed_value")
        try:
            same_json_value = (
                type(observed_value) is type(expected_value)
                and json.dumps(observed_value, sort_keys=True, allow_nan=False)
                == json.dumps(expected_value, sort_keys=True, allow_nan=False)
            )
        except (TypeError, ValueError, OverflowError):
            return False
        if not same_json_value:
            return False
        seen_keys.add(key)
        previous_time = observed
    return seen_keys == set(observations)


def _scenario_run_context_is_valid(
    item: str, context: object, selected: list[dict],
) -> bool:
    if not isinstance(context, dict):
        return False
    required = {
        "session_id", "app_bundle_id", "product_pid", "test_host_pid",
        "observer_pid", "observer_kind", "observer_method",
        "started_utc", "finished_utc", "source_tree_sha256",
    }
    if not required.issubset(context):
        return False
    if (not isinstance(context.get("session_id"), str) or not context["session_id"].strip()
            or context.get("app_bundle_id") != "dev.panesketch.PaneSketch"
            or any(type(context.get(key)) is not int or context[key] <= 0
                   for key in ("product_pid", "test_host_pid", "observer_pid"))
            or context["product_pid"] == context["test_host_pid"]
            or context["product_pid"] == context["observer_pid"]
            or not isinstance(context.get("observer_method"), str)
            or not context["observer_method"].strip()):
        return False
    expected_observer_kind = (
        "independent-test-host" if item.startswith("E") else "external-release-harness"
    )
    if context.get("observer_kind") != expected_observer_kind:
        return False
    try:
        started = datetime.datetime.fromisoformat(context["started_utc"].replace("Z", "+00:00"))
        finished = datetime.datetime.fromisoformat(context["finished_utc"].replace("Z", "+00:00"))
    except (AttributeError, TypeError, ValueError):
        return False
    if started.tzinfo is None or finished.tzinfo is None or started > finished:
        return False
    tree = selected[0].get("tree_sha256") if selected else None
    return isinstance(tree, str) and context.get("source_tree_sha256") == tree


def _e2e_observations_are_valid(item: str, observations: dict) -> bool:
    for key in ("trigger", "independent_observer", "outcome", "cleanup"):
        if not isinstance(observations.get(key), str) or not observations[key].strip():
            return False
    required: dict[str, tuple[type, object]] = {
        "E01": {
            "authorization_states": (list, {"denied", "authorized", "revoked", "reauthorized"}),
            "untrusted_write_count": (int, 0),
            "recovered_without_reinstall": (bool, True),
        },
        "E02": {
            "target_frame_verified": (bool, True),
            "unrelated_window_write_count": (int, 0),
            "undo_frame_verified": (bool, True),
        },
        "E03": {
            "hover_write_count": (int, 0), "escape_write_count": (int, 0),
            "release_write_count": (int, 1), "keyboard_path_verified": (bool, True),
            "overlay_dismissed": (bool, True),
        },
        "E04": {
            "completed_steps": (list, {"split", "ratio", "merge", "undo_edit", "save", "restart", "import", "export"}),
            "export_contains_machine_identity": (bool, False),
            "three_window_geometry_verified": (bool, True),
        },
        "E05": {
            "ambiguous_match_prompted": (bool, True),
            "explicit_selection_verified": (bool, True),
            "unrelated_project_write_count": (int, 0),
        },
        "E06": {
            "closed_window_handled": (bool, True),
            "constrained_window_failure_reported": (bool, True),
            "partial_undo_verified": (bool, True),
            "later_manual_move_preserved": (bool, True),
        },
        "E07": {
            "display_arrangements": (list, {"left_right", "above_below"}),
            "negative_coordinates_verified": (bool, True),
            "mixed_scale_verified": (bool, True),
            "dock_positions": (list, {"left", "right", "bottom"}),
        },
        "E08": {
            "hotplug_disconnect_reconnect_verified": (bool, True),
            "sleep_wake_verified": (bool, True),
            "unknown_topology_no_write": (bool, True),
            "trusted_restore_count": (int, 1),
            "first_apply_confirmed": (bool, True),
        },
        "E09": {
            "modes_verified": (list, {"Floating", "Tiling", "Hybrid"}),
            "window_lifecycle_verified": (bool, True),
            "no_reflow_loop": (bool, True),
        },
        "E10": {
            "custom_trigger_and_target_verified": (bool, True),
            "shortcut_conflict_detected": (bool, True),
            "paused_input_write_count": (int, 0),
            "gesture_path_verified": (bool, True),
            "keyboard_alternative_verified": (bool, True),
        },
        "E11": {
            "entry_points_verified": (list, {"cli", "url", "shortcuts"}),
            "preview_write_count": (int, 0),
            "invalid_input_write_count": (int, 0),
            "batch_confirmation_verified": (bool, True),
        },
        "E12": {
            "application_types_verified": (list, {"system_app", "browser", "electron", "ide"}),
            "window_states_verified": (list, {"minimized", "hidden", "fullscreen", "different_space"}),
            "per_application_results_recorded": (bool, True),
        },
    }.get(item)
    if required is None:
        return False
    for key, (expected_type, expected_value) in required.items():
        value = observations.get(key)
        if expected_type is bool:
            if type(value) is not bool or value is not expected_value:
                return False
        elif expected_type is int:
            if type(value) is not int or value != expected_value:
                return False
        elif expected_type is list:
            if (not isinstance(value, list) or any(not isinstance(entry, str) for entry in value)
                    or set(value) != expected_value):
                return False
    return True


def _benchmark_metrics_are_valid(
    item: str, metrics: object, source_evidence: object = None, *,
    root: pathlib.Path | None = None, run_context: object = None,
    verified_artifacts: dict[str, dict] | None = None,
) -> bool:
    if not isinstance(metrics, dict):
        return False
    if not {"failure_count", "timeout_count"}.issubset(metrics):
        return False
    if type(metrics.get("failure_count")) is not int or type(metrics.get("timeout_count")) is not int:
        return False
    if metrics.get("failure_count") != 0 or metrics.get("timeout_count") != 0:
        return False

    def numeric(value: object) -> bool:
        if type(value) not in {int, float}:
            return False
        try:
            return math.isfinite(value)
        except OverflowError:
            return False

    def close(left: object, right: object, *, rel_tol: float = 1e-6,
              abs_tol: float = 1e-6) -> bool:
        try:
            return math.isclose(left, right, rel_tol=rel_tol, abs_tol=abs_tol)
        except (TypeError, OverflowError, ValueError):
            return False

    def count(name: str, minimum: int = 0) -> bool:
        value = metrics.get(name)
        return type(value) is int and value >= minimum

    def samples(name: str, minimum: int) -> bool:
        values = metrics.get(name)
        return (isinstance(values, list) and len(values) >= minimum
                and all(numeric(value) and value >= 0 for value in values))

    def statistics(values_name: str, unit_suffix: str) -> bool:
        values = metrics.get(values_name)
        if not samples(values_name, 1):
            return False
        ordered = sorted(values)
        expected = {
            f"p50_{unit_suffix}": ordered[math.ceil(0.5 * len(ordered)) - 1],
            f"p95_{unit_suffix}": ordered[math.ceil(0.95 * len(ordered)) - 1],
            f"maximum_{unit_suffix}": ordered[-1],
        }
        return all(
            numeric(metrics.get(key))
            and close(metrics[key], value)
            for key, value in expected.items()
        )

    def average(values_name: str) -> float | None:
        values = metrics.get(values_name)
        if not isinstance(values, list) or not values:
            return None
        if not all(numeric(value) and value >= 0 for value in values):
            return None
        try:
            return sum(values) / len(values)
        except (OverflowError, TypeError):
            return None

    if item == "B01":
        return (samples("startup_samples_seconds", 30)
                and statistics("startup_samples_seconds", "seconds")
                and metrics["p95_seconds"] <= 1
                and metrics.get("first_authorization_separate") is True)
    if item == "B02":
        operations = metrics.get("operation_scenarios")
        required = {"left_snap", "right_snap", "center_snap", "cross_display"}
        if not isinstance(operations, dict) or set(operations) != required:
            return False
        for name, scenario in operations.items():
            if not isinstance(scenario, dict):
                return False
            values = scenario.get("samples_ms")
            if (not isinstance(values, list) or len(values) != 100
                    or any(not numeric(value) or value < 0 for value in values)):
                return False
            ordered = sorted(values)
            expected = {
                "p50_ms": ordered[math.ceil(0.5 * len(ordered)) - 1],
                "p95_ms": ordered[math.ceil(0.95 * len(ordered)) - 1],
                "maximum_ms": ordered[-1],
            }
            if any(not numeric(scenario.get(key))
                   or not close(scenario[key], value)
                   for key, value in expected.items()):
                return False
            if scenario["p95_ms"] > 100:
                return False
        return True
    if item == "B03":
        input_samples_match = samples("input_work_samples_ms", 1)
        preview_samples_match = samples("preview_update_samples_ms", 1)
        input_ids = metrics.get("input_event_ids")
        preview_ids = metrics.get("preview_update_ids")
        dropped_ids = metrics.get("dropped_event_ids")
        merged_ids = metrics.get("merged_event_ids")
        identifiers_are_valid = all(
            isinstance(values, list)
            and all(isinstance(value, str) and value.strip() for value in values)
            and len(set(values)) == len(values)
            for values in (input_ids, preview_ids, dropped_ids, merged_ids)
        )
        preview_ordered = sorted(metrics["preview_update_samples_ms"]) if preview_samples_match else []
        preview_statistics_valid = (
            bool(preview_ordered)
            and numeric(metrics.get("p50_preview_update_ms"))
            and numeric(metrics.get("p95_preview_update_ms"))
            and numeric(metrics.get("maximum_preview_update_ms"))
            and close(metrics["p50_preview_update_ms"], preview_ordered[math.ceil(0.5 * len(preview_ordered)) - 1])
            and close(metrics["p95_preview_update_ms"], preview_ordered[math.ceil(0.95 * len(preview_ordered)) - 1])
            and close(metrics["maximum_preview_update_ms"], preview_ordered[-1])
        )
        return (input_samples_match and preview_samples_match and identifiers_are_valid
                and statistics("input_work_samples_ms", "ms")
                and preview_statistics_valid
                and metrics["p95_ms"] <= 5
                and metrics["p95_preview_update_ms"] <= 5
                and count("input_event_count", 1)
                and count("preview_update_count", 1)
                and metrics.get("input_event_count") == len(metrics["input_work_samples_ms"])
                and metrics.get("preview_update_count") == len(metrics["preview_update_samples_ms"])
                and metrics.get("input_event_count") == len(input_ids)
                and metrics.get("preview_update_count") == len(preview_ids)
                and count("dropped_events") and metrics["dropped_events"] == len(dropped_ids)
                and count("merged_events") and metrics["merged_events"] == len(merged_ids))
    if item == "B04":
        return (numeric(metrics.get("duration_seconds")) and metrics["duration_seconds"] >= 300
                and numeric(metrics.get("cpu_seconds")) and 0 <= metrics["cpu_seconds"] <= 1.5
                and samples("cpu_samples_seconds", 300)
                and close(sum(metrics["cpu_samples_seconds"]), metrics["cpu_seconds"],
                          rel_tol=1e-3, abs_tol=0.02))
    if item == "B05":
        footprint_average = average("footprint_samples_mib")
        samples_valid = samples("footprint_samples_mib", 300)
        if not samples_valid or footprint_average is None:
            return False
        values = sorted(metrics["footprint_samples_mib"])
        expected_p95 = values[math.ceil(0.95 * len(values)) - 1]
        return (numeric(metrics.get("duration_seconds")) and metrics["duration_seconds"] >= 300
                and numeric(metrics.get("average_mib")) and 0 <= metrics["average_mib"] <= 80
                and close(metrics["average_mib"], footprint_average)
                and numeric(metrics.get("p95_mib"))
                and close(metrics["p95_mib"], expected_p95)
                and numeric(metrics.get("peak_mib"))
                and close(metrics["peak_mib"], max(values)))
    if item == "B06":
        baseline = average("baseline_samples_mib")
        final = average("final_samples_mib")
        baseline_mib = metrics.get("baseline_mib")
        final_mib = metrics.get("final_mib")
        net_growth_mib = metrics.get("net_growth_mib")
        return (samples("baseline_samples_mib", 30) and samples("final_samples_mib", 30)
                and count("switch_count") and metrics["switch_count"] == 500
                and numeric(metrics.get("settle_seconds")) and metrics["settle_seconds"] >= 30
                and baseline is not None and final is not None
                and numeric(baseline_mib) and close(baseline_mib, baseline)
                and numeric(final_mib) and close(final_mib, final)
                and numeric(net_growth_mib) and close(net_growth_mib, final - baseline)
                and net_growth_mib <= 5)
    if item == "B07":
        return (numeric(metrics.get("duration_seconds")) and metrics["duration_seconds"] >= 600
                and count("hangs_over_250ms") and metrics["hangs_over_250ms"] == 0
                and isinstance(metrics.get("trace_evidence"), str)
                and isinstance(source_evidence, list)
                and metrics["trace_evidence"] in source_evidence
                and _b07_trace_manifest_is_valid(
                    metrics, source_evidence, root=root, run_context=run_context,
                    verified_artifacts=verified_artifacts,
                ))
    if item == "B08":
        seed = metrics.get("seed")
        seed_valid = (type(seed) is int) or (isinstance(seed, str) and bool(seed.strip()))
        return (count("operation_count", 1000)
                and seed_valid
                and metrics.get("final_state_verified") is True
                and metrics.get("responsive_after_run") is True
                and metrics.get("cleanup_verified") is True
                and all(count(key) and metrics[key] == 0 for key in (
                    "crash_count", "deadlock_count", "incorrect_move_count",
                    "unexplained_failure_count")))
    return False


def _b07_trace_manifest_is_valid(
    metrics: dict, source_evidence: list, *, root: pathlib.Path | None,
    run_context: object, verified_artifacts: dict[str, dict] | None,
) -> bool:
    """Validate the parser-produced, hash-bound summary for the B07 Hangs trace."""
    if (root is None or not isinstance(run_context, dict)
            or not isinstance(verified_artifacts, dict)):
        return False
    summary_path = metrics.get("trace_evidence")
    if not isinstance(summary_path, str) or summary_path not in source_evidence:
        return False

    def read_verified_artifact(relative: object) -> tuple[bytes, dict] | None:
        if (not isinstance(relative, str) or relative not in verified_artifacts
                or pathlib.PurePosixPath(relative).is_absolute()
                or ".." in pathlib.PurePosixPath(relative).parts):
            return None
        entry = verified_artifacts[relative]
        if not isinstance(entry, dict):
            return None
        candidate = root.joinpath(*pathlib.PurePosixPath(relative).parts)
        try:
            resolved = candidate.resolve(strict=True)
            resolved.relative_to(root.resolve())
            mode = candidate.lstat().st_mode
            data = candidate.read_bytes()
        except (OSError, ValueError):
            return None
        if (candidate.is_symlink() or not stat.S_ISREG(mode)
                or type(entry.get("bytes")) is not int or len(data) != entry["bytes"]
                or not isinstance(entry.get("sha256"), str)
                or hashlib.sha256(data).hexdigest() != entry["sha256"]):
            return None
        return data, entry

    summary_artifact = read_verified_artifact(summary_path)
    if summary_artifact is None:
        return False
    try:
        summary = json.loads(summary_artifact[0].decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return False
    expected_summary_fields = {
        "schema_version", "record_type", "scenario_id", "session_id",
        "source_tree_sha256", "product_pid", "observer_pid",
        "observer_kind", "observer_method", "source", "measurement",
    }
    if (not isinstance(summary, dict) or set(summary) != expected_summary_fields
            or not _schema_version_is_one(summary.get("schema_version"))
            or summary.get("record_type") != "panesketch-main-thread-hang-summary"
            or summary.get("scenario_id") != "B07"
            or summary.get("session_id") != run_context.get("session_id")
            or summary.get("source_tree_sha256") != run_context.get("source_tree_sha256")
            or summary.get("product_pid") != run_context.get("product_pid")
            or summary.get("observer_pid") != run_context.get("observer_pid")
            or summary.get("observer_kind") != run_context.get("observer_kind")
            or summary.get("observer_method") != run_context.get("observer_method")):
        return False

    source = summary.get("source")
    expected_source_fields = {"kind", "tool_version", "parser", "parser_version",
                              "artifact_path", "artifact_sha256"}
    if (not isinstance(source, dict) or set(source) != expected_source_fields
            or source.get("kind") != "Instruments Hangs"
            or not isinstance(source.get("tool_version"), str) or not source["tool_version"].strip()
            or source.get("parser") != "panesketch-trace-summary"
            or source.get("parser_version") != "1"):
        return False
    source_path = source.get("artifact_path")
    if (not isinstance(source_path, str) or source_path == summary_path
            or source_path not in source_evidence):
        return False
    raw_trace_artifact = read_verified_artifact(source_path)
    if raw_trace_artifact is None:
        return False
    if source.get("artifact_sha256") != raw_trace_artifact[1].get("sha256"):
        return False

    measurement = summary.get("measurement")
    if not isinstance(measurement, dict) or set(measurement) != {
        "started_utc", "finished_utc", "duration_seconds",
        "main_thread_sample_count", "covered_second_buckets", "hangs_over_250ms",
    }:
        return False
    started = _aware_timestamp(measurement.get("started_utc"))
    finished = _aware_timestamp(measurement.get("finished_utc"))
    context_started = _aware_timestamp(run_context.get("started_utc"))
    context_finished = _aware_timestamp(run_context.get("finished_utc"))
    duration = measurement.get("duration_seconds")
    sample_count = measurement.get("main_thread_sample_count")
    covered_buckets = measurement.get("covered_second_buckets")
    hangs = measurement.get("hangs_over_250ms")
    if (started is None or finished is None or context_started is None or context_finished is None
            or started > finished or started < context_started or finished > context_finished
            or type(duration) not in {int, float} or not math.isfinite(duration) or duration < 600
            or not math.isclose((finished - started).total_seconds(), duration, rel_tol=1e-6, abs_tol=0.05)
            or not math.isclose(duration, metrics.get("duration_seconds"), rel_tol=1e-6, abs_tol=0.05)
            or type(sample_count) is not int or sample_count < 600
            or not isinstance(covered_buckets, list)
            or covered_buckets != list(range(600))
            or sample_count < len(covered_buckets)
            or type(hangs) is not int or hangs != metrics.get("hangs_over_250ms")):
        return False
    return True


def _ui_evidence_is_present(report: dict, check: dict, root: pathlib.Path) -> bool:
    if _selected_record_state([check]) != "real":
        return False
    runtime = report.get("runtime")
    if not isinstance(runtime, dict):
        return False
    runtime_required = (
        "session_id", "app_bundle_id", "pid", "app_version",
        "os_version", "architecture", "display_configuration",
        "tree_sha256", "started_utc", "finished_utc",
    )
    if any(key not in runtime for key in runtime_required):
        return False
    if (not isinstance(runtime.get("session_id"), str) or not runtime["session_id"].strip()
            or runtime.get("app_bundle_id") != "dev.panesketch.PaneSketch"
            or type(runtime.get("pid")) is not int or runtime["pid"] <= 0
            or any(not isinstance(runtime.get(key), str) or not runtime[key].strip()
                   for key in ("app_version", "os_version", "architecture", "display_configuration"))
            or runtime.get("tree_sha256") != check.get("tree_sha256")):
        return False

    def timestamp(value: object) -> datetime.datetime | None:
        if not isinstance(value, str) or not value:
            return None
        try:
            parsed = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return None
        return parsed if parsed.tzinfo is not None else None

    session_start = timestamp(runtime.get("started_utc"))
    session_finish = timestamp(runtime.get("finished_utc"))
    if session_start is None or session_finish is None or session_start > session_finish:
        return False
    task_paths = report.get("task_paths")
    expected_tasks = {"onboarding", "menu_bar", "snap_overlay", "layout_editor", "workspace", "settings"}
    if not isinstance(task_paths, dict) or set(task_paths) != expected_tasks:
        return False
    manifest = _artifact_index([check], root)
    referenced: list[str] = []
    for task_name, task in task_paths.items():
        if not isinstance(task, dict) or task.get("completed") is not True:
            return False
        evidence = task.get("evidence")
        if (not isinstance(evidence, list) or not evidence
                or any(not isinstance(path, str) or not path for path in evidence)):
            return False
        referenced.extend(evidence)
        task_claims = task.get("observations")
        if not isinstance(task_claims, dict) or not task_claims:
            return False
        required_flags = {
            "onboarding": {"example_layout_completed", "authorization_explained", "defer_option_available"},
            "menu_bar": {"pause_resume_available", "undo_available", "workspace_context_visible"},
            "snap_overlay": {"hover_has_no_write", "escape_cancels", "keyboard_supported"},
            "layout_editor": {"split_merge_completed", "keyboard_ratio_adjustment", "focus_order_verified"},
            "workspace": {"affected_windows_reviewed", "restore_and_undo_completed"},
            "settings": {"preferences_reviewed", "error_recovery_verified"},
        }[task_name]
        if any(task_claims.get(key) is not True for key in required_flags):
            return False
    matrix = report.get("bilingual_appearance_matrix")
    if not isinstance(matrix, list) or len(matrix) != 24:
        return False
    expected_matrix = {
        (view, locale, appearance)
        for view in expected_tasks
        for locale in ("en", "zh-Hans")
        for appearance in ("light", "dark")
    }
    observed_matrix: set[tuple[str, str, str]] = set()
    for entry in matrix:
        if not isinstance(entry, dict) or not isinstance(entry.get("evidence"), str):
            return False
        if any(not isinstance(entry.get(field), str) for field in ("view", "locale", "appearance")):
            return False
        key = (entry["view"], entry["locale"], entry["appearance"])
        if key in observed_matrix or key not in expected_matrix:
            return False
        if not entry["evidence"].endswith(".png"):
            return False
        observed_matrix.add(key)
        referenced.append(entry["evidence"])
    if observed_matrix != expected_matrix:
        return False
    review = report.get("independent_review")
    if (not isinstance(review, dict) or review.get("closed") is not True
            or not isinstance(review.get("reviewer"), str) or not review["reviewer"]):
        return False
    for field in ("evidence", "voiceover_evidence", "accessibility_settings_evidence"):
        paths = report.get(field)
        if not isinstance(paths, list) or not paths:
            return False
        referenced.extend(paths)
    review_evidence = review.get("evidence")
    if (not isinstance(review_evidence, list) or not review_evidence
            or not isinstance(review.get("findings"), list)
            or not isinstance(review.get("accepted_fixes"), list)
            or not isinstance(review.get("recheck_completed"), bool)
            or review.get("recheck_completed") is not True):
        return False
    referenced.extend(review_evidence)
    if (any(not isinstance(path, str) or not path for path in referenced)
            or len(referenced) != len(set(referenced))
            or any(path not in manifest for path in referenced)):
        return False
    for task_name, task in task_paths.items():
        for path in task["evidence"]:
            record = _read_artifact_json(path, manifest, root)
            if (record is None or record.get("record_type") != "ui-task-evidence"
                    or record.get("task_id") != task_name or record.get("completed") is not True
                    or not isinstance(record.get("interaction_steps"), list)
                    or not record["interaction_steps"]
                    or record.get("session_id") != runtime["session_id"]
                    or record.get("app_bundle_id") != runtime["app_bundle_id"]
                    or record.get("pid") != runtime["pid"]):
                return False
            for step in record["interaction_steps"]:
                if (not isinstance(step, dict) or not isinstance(step.get("action"), str)
                        or not step["action"].strip() or step.get("result") != "verified"
                        or timestamp(step.get("started_utc")) is None
                        or timestamp(step.get("finished_utc")) is None
                        or timestamp(step["started_utc"]) > timestamp(step["finished_utc"])):
                    return False
    for path in report["evidence"]:
        record = _read_artifact_json(path, manifest, root)
        if (record is None or record.get("record_type") != "ui-session-evidence"
                or record.get("session_id") != runtime["session_id"]
                or record.get("app_bundle_id") != runtime["app_bundle_id"]
                or record.get("pid") != runtime["pid"]):
            return False
    for path in report["voiceover_evidence"]:
        record = _read_artifact_json(path, manifest, root)
        views = record.get("views_checked") if isinstance(record, dict) else None
        if (record is None or record.get("record_type") != "voiceover-audit"
                or record.get("issues_open") != 0
                or not isinstance(views, list) or any(not isinstance(view, str) for view in views)
                or set(views) != expected_tasks
                or record.get("session_id") != runtime["session_id"]):
            return False
    for path in report["accessibility_settings_evidence"]:
        record = _read_artifact_json(path, manifest, root)
        settings = record.get("settings") if isinstance(record, dict) else None
        if (record is None or record.get("record_type") != "accessibility-settings-audit"
                or record.get("all_combinations_passed") is not True
                or not isinstance(settings, list) or any(not isinstance(setting, str) for setting in settings)
                or set(settings) != {
                    "large_text", "increase_contrast", "reduce_transparency", "reduce_motion",
                } or record.get("session_id") != runtime["session_id"]):
            return False
    review_path = review_evidence[0]
    review_record = _read_artifact_json(review_path, manifest, root)
    if (review_record is None or review_record.get("record_type") != "independent-ui-review"
            or review_record.get("reviewer") != review.get("reviewer")
            or review_record.get("closed") is not True
            or review_record.get("recheck_completed") is not True
            or review_record.get("source_session_id") != runtime["session_id"]
            or review_record.get("tree_sha256") != runtime["tree_sha256"]):
        return False
    for entry in matrix:
        artifact_path = root.joinpath(*pathlib.PurePosixPath(entry["evidence"]).parts)
        try:
            image_bytes = artifact_path.read_bytes()
        except OSError:
            return False
        if not _png_is_valid(image_bytes):
            return False
        capture = entry.get("capture")
        dimensions = _png_dimensions(image_bytes)
        captured = timestamp(capture.get("captured_utc")) if isinstance(capture, dict) else None
        if (not isinstance(capture, dict) or dimensions is None
                or capture.get("session_id") != runtime["session_id"]
                or capture.get("app_bundle_id") != runtime["app_bundle_id"]
                or capture.get("pid") != runtime["pid"]
                or capture.get("capture_method") not in {"CGWindowListCreateImage", "ScreenCaptureKit"}
                or type(capture.get("window_id")) is not int or capture["window_id"] <= 0
                or capture.get("pixel_width") != dimensions[0]
                or capture.get("pixel_height") != dimensions[1]
                or capture.get("view") != entry.get("view")
                or capture.get("locale") != entry.get("locale")
                or capture.get("appearance") != entry.get("appearance")
                or not isinstance(capture.get("display_configuration"), str)
                or capture["display_configuration"] != runtime["display_configuration"]
                or captured is None or captured < session_start or captured > session_finish):
            return False
    return True


def _selected_record_state(selected: object) -> str:
    if not isinstance(selected, list):
        return "invalid"
    synthetic = False
    for check in selected:
        if not isinstance(check, dict):
            return "invalid"
        records = check.get("records", [])
        if not isinstance(records, list) or any(not isinstance(record, dict) for record in records):
            return "invalid"
        if any(record.get("synthetic_test_fixture") is True for record in records):
            synthetic = True
    return "synthetic" if synthetic else "real"


def _png_dimensions(data: bytes) -> tuple[int, int] | None:
    if len(data) < 33 or not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return None
    if data[12:16] != b"IHDR" or int.from_bytes(data[8:12], "big") != 13:
        return None
    try:
        width, height = struct.unpack(">II", data[16:24])
    except struct.error:
        return None
    return (width, height) if width > 0 and height > 0 else None


def _read_artifact_json(path: str, manifest: dict[str, dict], root: pathlib.Path) -> dict | None:
    if path not in manifest:
        return None
    try:
        value = json.loads(root.joinpath(*pathlib.PurePosixPath(path).parts).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    return value if isinstance(value, dict) else None


def _png_is_valid(data: bytes) -> bool:
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return False
    position = 8
    width = height = bit_depth = color_type = None
    compressed = bytearray()
    saw_iend = False
    while position + 12 <= len(data):
        length = int.from_bytes(data[position:position + 4], "big")
        chunk_type = data[position + 4:position + 8]
        end = position + 12 + length
        if end > len(data):
            return False
        payload = data[position + 8:position + 8 + length]
        expected_crc = int.from_bytes(data[position + 8 + length:end], "big")
        if zlib.crc32(chunk_type + payload) & 0xffffffff != expected_crc:
            return False
        if chunk_type == b"IHDR":
            if length != 13 or width is not None:
                return False
            width, height, bit_depth, color_type, compression, filtering, interlace = struct.unpack(">IIBBBBB", payload)
            if (not width or not height or width > 32768 or height > 32768
                    or compression != 0 or filtering != 0 or interlace != 0):
                return False
        elif chunk_type == b"IDAT":
            compressed.extend(payload)
        elif chunk_type == b"IEND":
            if length != 0:
                return False
            saw_iend = True
            position = end
            break
        position = end
    if not saw_iend or position != len(data) or width is None or not compressed:
        return False
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(color_type)
    if (channels is None or bit_depth != 8 or color_type not in {2, 6}
            or width < 320 or height < 200):
        return False
    row_bytes = width * channels
    expected_size = (row_bytes + 1) * height
    if expected_size > 64 * 1024 * 1024:
        return False
    try:
        decompressor = zlib.decompressobj()
        decoded = decompressor.decompress(compressed, expected_size + 1)
    except zlib.error:
        return False
    if (len(decoded) != expected_size or not decompressor.eof
            or decompressor.unconsumed_tail or decompressor.unused_data):
        return False
    previous = bytearray(row_bytes)
    visible_pixels = 0
    sampled_colours: set[tuple[int, ...]] = set()
    pixel_count = width * height
    sample_stride = max(1, pixel_count // 8192)
    bytes_per_pixel = channels
    for row_index in range(height):
        row_start = row_index * (row_bytes + 1)
        filter_kind = decoded[row_start]
        if filter_kind > 4:
            return False
        encoded = decoded[row_start + 1:row_start + 1 + row_bytes]
        reconstructed = bytearray(row_bytes)
        for byte_index, value in enumerate(encoded):
            left = reconstructed[byte_index - bytes_per_pixel] if byte_index >= bytes_per_pixel else 0
            above = previous[byte_index]
            upper_left = previous[byte_index - bytes_per_pixel] if byte_index >= bytes_per_pixel else 0
            if filter_kind == 1:
                predictor = left
            elif filter_kind == 2:
                predictor = above
            elif filter_kind == 3:
                predictor = (left + above) // 2
            elif filter_kind == 4:
                base = left + above - upper_left
                distances = (abs(base - left), abs(base - above), abs(base - upper_left))
                predictor = (left, above, upper_left)[distances.index(min(distances))]
            else:
                predictor = 0
            reconstructed[byte_index] = (value + predictor) & 0xff
        if color_type == 6:
            visible_pixels += sum(1 for alpha in reconstructed[3::4] if alpha > 12)
            for x in range(0, width, sample_stride):
                pixel_offset = x * 4
                alpha = reconstructed[pixel_offset + 3]
                if alpha > 12:
                    sampled_colours.add(tuple(reconstructed[pixel_offset:pixel_offset + 3]))
        else:
            visible_pixels += width
            for x in range(0, width, sample_stride):
                pixel_offset = x * 3
                sampled_colours.add(tuple(reconstructed[pixel_offset:pixel_offset + 3]))
        if len(sampled_colours) > 16:
            sampled_colours = set(list(sampled_colours)[:16])
        previous = reconstructed
    return visible_pixels >= pixel_count // 20 and len(sampled_colours) >= 2


def _validate_unique_scenario_evidence(checks: dict[str, dict]) -> None:
    owners: dict[str, str] = {}
    for target in ("e2e", "benchmark"):
        check = checks.get(target, {})
        scenarios = check.get("scenario_results")
        if not isinstance(scenarios, dict):
            continue
        for item, scenario in scenarios.items():
            if not isinstance(scenario, dict):
                continue
            for field in ("evidence", "source_evidence"):
                paths = scenario.get(field, [])
                if not isinstance(paths, list) or any(not isinstance(path, str) or not path for path in paths):
                    raise ValueError(f"{item} has malformed {field}")
                if len(set(paths)) != len(paths):
                    raise ValueError(f"{item} repeats a {field} path")
                for path in paths:
                    if path in owners:
                        raise ValueError(f"scenario evidence is shared by {owners[path]} and {item}")
                    owners[path] = item


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    sync = subparsers.add_parser("sync")
    sync.add_argument("summary", type=pathlib.Path)
    subparsers.add_parser("check")
    args = parser.parse_args()
    try:
        if args.command == "sync":
            summary = args.summary if args.summary.is_absolute() else ROOT / args.summary
            errors = sync_index(ROOT, summary)
        else:
            current, fingerprint_errors = tree_fingerprint(ROOT)
            errors = fingerprint_errors + validate_index(ROOT, INDEX, current_tree=current)
    except (OSError, ValueError, csv.Error) as error:
        print(f"Acceptance index check failed: {error}", file=sys.stderr)
        return 1
    if errors:
        print("Acceptance index inconsistencies:")
        print(chr(10).join(errors))
        return 1
    print(f"PASS: acceptance index records are internally consistent ({INDEX.relative_to(ROOT)})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

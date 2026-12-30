# ADR 0010 · Display-scoped custom snap zones

## Status

Accepted for the local implementation. Real pointer-monitor and physical-display evidence remains open under V05 and V06.

## Context

R02 requires custom trigger positions to remain independent from target geometry and to be saved per display. A trigger should preview without moving the window. Its release must preserve the same identity checks, topology validation, readback and undo guarantees as standard snap actions.

## Decision

- Store each zone's display identifier, name, normalized trigger rectangle and normalized target rectangle in the local configuration document. Normalized rectangles are relative to the display's current usable area, so Dock and menu-bar dimensions do not become baked into stored coordinates.
- Require finite, positive rectangles fully inside the unit square. Limit the collection to 64 zones. Reject duplicate identifiers and positive-area trigger overlaps on the same display. Adjacent rectangles are permitted with half-open trigger edges.
- Keep zones in Domain as pure data and validation. The Application snap session snapshots the configured zone list at mouse-down, selects a matching zone during pointer movement and emits a preview or commit request. It performs no window write during movement.
- Route a custom target into the application command service's single-window target preparation method, which revalidates display topology, target containment and the selected standard-window identity. Commit then uses the existing serialized mutation, independent readback and undo journal.
- Keep regular arrow navigation for standard actions. Custom zone editing and persistence live in Presentation and the versioned configuration adapter.

## Consequences

- Custom target dimensions adapt to the display's current usable frame. A disconnected or renamed display causes the zone not to match until the user selects the intended display again.
- The selection priority is deterministic because overlapping trigger areas are invalid. Trigger geometry never intercepts or suppresses system input.
- Local tests verify normalized mapping, overlap rejection, persistence, preview-only behavior, command readback, undo and event-stream integration. They do not establish native Accessibility authorization, real AppKit callback behavior or physical multi-display validation.
- The configuration schema remains version 1 because snapZones is an optional field with an empty default. Existing version-1 documents decode without migration.

## Verification

- SnapZoneTests
- FileConfigurationStoreTests.testCustomSnapZonesPersistAndOverlappingTriggersAreRejected
- SnapDragSessionTests.testCustomSnapZonePreviewsSeparateTargetAndCommitsOnlyAfterMouseUp
- WindowCommandServiceTests.testCustomSingleWindowTargetUsesSameReadbackAndUndoPath
- LayoutEditorModelTests.testPointerSnapZoneFlowsThroughSingleWindowCommitAndUndo
- make lint, make integration-test, make presentation-test, make test

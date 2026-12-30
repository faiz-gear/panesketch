# ADR 0008 · Batch preview review acknowledgement

## Status

Accepted for the v1.0 candidate. Native interaction and VoiceOver verification remain open under V06.

## Context

The layout editor can show more impact rows than fit beside the preview controls, especially in small windows and for multi-window plans. A permanently visible Apply button or keyboard shortcut could let a user commit while the impact summary is still below the scroll viewport. A later plan must not reuse acknowledgement of an earlier plan.

## Decision

- The plan summary lists each planned window result and explains that preview performs no window writes before it presents an acknowledgement control and Apply.
- The fixed canvas header changes to a localized Review plan button once a plan exists. It scrolls to the summary and does not commit.
- The user must explicitly acknowledge review before Apply is enabled. Command-Return is attached to this same gated control.
- The acknowledgement is held by LayoutEditorModel and is bound to the current plan identity. A plan replacement or invalidation clears it. applyPreview() checks the acknowledgement as a second guard, then checks pause and busy state before committing.
- CLI batch operations retain their independent preview, interactive terminal confirmation, and --confirm gate. The single-window snap flow remains a direct, explicit confirmation path.

## Consequences

This prevents an offscreen fixed Apply control and prevents the GUI model API from applying a batch plan before its acknowledgement. The acknowledgement records the user's explicit action. It cannot prove that the person read or understood each row. VoiceOver, keyboard focus order, scrolling and native window-size behavior still require V06 task verification.

## Verification

- LayoutEditorModelTests.testApplyAfterSingleWindowSnapReplacesUndoContinuation verifies apply is rejected before acknowledgement, produces no additional writes, and succeeds after acknowledgement.
- LayoutEditorModelTests.testReadyPreviewIsExplicitlyInvalidatedWhenLayoutChanges verifies stale-plan acknowledgement is cleared and cannot be restored with the old plan ID.
- make ui-test renders current English and Simplified Chinese summary, editor and minimum-width snapshots offscreen. It reports V06 as NOT_RUN because native interaction has not been exercised.

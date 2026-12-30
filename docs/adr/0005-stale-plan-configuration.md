# ADR 0005 · Invalidate plans when workspace inputs change

## Status

Accepted

## Context

Window plans snapshot a workspace's layout, display, mode and bindings. A user can confirm a CLI preview while the GUI or another CLI process edits the same workspace. Checking only window frames and display topology would allow a plan to apply after an exclusion, binding or mode changed.

## Decision

Workspace-backed plans carry the workspace definition and layout used during preparation. Preparation verifies that those inputs match the stored configuration. Commit checks them again while holding the shared window-mutation lock and rejects a mismatch as an invalidated plan.

Layout and workspace writes also acquire the shared mutation lock. The configuration document lock continues to protect atomic file reads and writes. This makes plan validation and window mutation serialize against workspace-affecting configuration edits in the app and CLI.

Layout-only preview plans remain independent of a saved workspace snapshot. They continue to validate window identity, frame and display topology through the existing command path.

## Consequences

- A changed workspace mode, binding, exclusion, display or layout invalidates a pending workspace plan before any window write.
- A workspace rename alone does not invalidate a plan because it does not change window behavior.
- Saving a workspace or layout can briefly wait for an active window operation to finish.
- Direct edits to the configuration file that bypass PaneSketch locks are outside this serialization guarantee.

## Verification

- WindowCommandServiceTests.testWorkspaceRuleChangeAfterPreviewInvalidatesBeforeAnyWrite
- WindowCommandServiceTests.testWorkspaceModeChangeAfterPreviewInvalidatesBeforeAnyWrite
- FileConfigurationStoreTests.testWorkspaceConfigurationEditsWaitForWindowMutationLock

# Workspace restore

## Sub-features

- Save a workspace snapshot
- Restore matching windows with geometry checks
- Handle ambiguous, missing, or changed display topology safely

## How to get to it (user POV)

Create a workspace from the workspace controls, save it, change or close the
run-owned windows, and invoke Restore. Review diagnostics for skipped or
ambiguous windows before confirming writes.

## Driving it with the local macOS app

Use only WindowTestHost windows created by the current run. Save the workspace,
record JSON and observed geometry, close and recreate the host window, restore,
and compare read-back geometry. Keep the evidence directory when cleaning up.

## Gotchas

Display topology is part of the restore safety check. A changed or incomplete
read-back must not silently move a window.

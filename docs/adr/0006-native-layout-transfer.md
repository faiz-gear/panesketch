# ADR 0006 · Native layout file transfer

## Status

Accepted for the local v1.0 candidate.

## Context

Layouts need a discoverable import and export path in the editor. Import must still receive the same Application validation as CLI transfer, and exported layout files must omit bindings and machine identity. Native file panels require a declared content type.

## Decision

Presentation declares JSON through UniformTypeIdentifiers and uses SwiftUI's native file importer and exporter. The selected security-scoped URL is passed to an Application file-read port implemented in Infrastructure. The adapter opens without following symlinks, validates the descriptor with fstat, reads at most 1 MiB plus one byte, and runs the bounded file read away from the main actor. The resulting bytes go to LayoutWorkspaceUseCases.importLayout, which validates nesting, schema version and layout structure before storing a new local ID. Export bytes come from the current in-memory LayoutDefinition through LayoutWorkspaceUseCases.exportLayout, so unsaved canvas edits are included without exporting machine bindings.

The file access boundary does not create a second layout decoder or geometry implementation. Starting and stopping security-scoped access remains in the SwiftUI document-picker flow.

## Consequences

- Import and export are reachable from the layout inspector without knowing the CLI path.
- Existing Application transfer contract tests cover data validation and identity-safe storage. Presentation model tests cover unsaved edit export, import, selection, malformed input, symlink/size rejection and busy-operation serialization.
- Native panel focus, cancellation, VoiceOver and file-provider behavior still require V06 interaction evidence.
- Concurrent file growth is bounded by descriptor-based reads even after the initial fstat size check.

## Verification

- swift test --filter testLayoutTransferActionsExportAndImportValidatedCopies
- make integration-test
- make ui-test for offscreen rendering only, with native interaction still reported separately

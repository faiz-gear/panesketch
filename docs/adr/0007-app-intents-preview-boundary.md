# ADR 0007 · App Intents preview boundary

## Status

Accepted for the v1.0 implementation. Native Shortcuts indexing and task execution still require V06 validation on an installed app bundle.

## Context

R07 requires Shortcuts to use the same validated intent path as the GUI and CLI. External actions that can affect more than one window must expose their impact before any write. App Intents need a discoverable list of layouts and saved workspaces without exposing transient process or window identifiers.

## Decision

The App target owns the App Intents adapter. Its entity queries use `LayoutWorkspaceUseCases` and expose stable layout or workspace IDs with user-visible names. The two intents construct only the existing `panesketch://preview/...` URL form. The URL parser remains the allowlist and validation boundary. Applying a plan still uses the editor's explicit preview and confirmation controls. The App Intent result dialog describes the completed operation as a request to prepare the preview, because opening the URL is not an acknowledgement from the asynchronously handling editor.

AppIntents is allowed only in `PaneSketchApp`. Domain, Application, Presentation, CLI and Infrastructure do not depend on it. The intents do not start applications, persist trust, or execute a window write.

## Consequences

- Shortcuts can enumerate local layouts and workspaces and ask PaneSketch to display a preview. Fresh catalogs follow the same preset initialization as the editor.
- External requests clear stale preview state first and return success only when a preview for the requested layout or workspace exists.
- Startup and external routing share one waitable initialization operation.
- A deleted or invalid ID is rejected by the existing URL parser and model lookup.
- Users still confirm multi-window changes in PaneSketch.
- The SPM build and local package must be checked for App Intents metadata extraction before this can be considered a user-verifiable Shortcuts feature.

## Verification

- Domain tests round-trip generated preview URLs through the production parser.
- Swift 6 strict Debug and Release builds compile the App Intents adapter.
- V06 must verify Shortcuts discovery and execution against the packaged app before R07 or V06 is marked complete.

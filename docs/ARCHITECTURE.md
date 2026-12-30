# Architecture

PaneSketch uses SwiftPM targets as module boundaries. The allowed graph is encoded and checked by scripts/architecture_check.py.

- PaneSketchDomain has no internal project dependencies. It contains layouts, coordinate transforms, matching and window operation records.
- PaneSketchApplication depends on Domain and declares ports. It owns plan, commit, read-back, journal and guarded-undo use cases.
- PaneSketchInfrastructure implements application ports for Accessibility, display topology and local file configuration.
- PaneSketchPresentation depends on Application and Domain and exposes observable editor state and SwiftUI views.
- Presentation uses UniformTypeIdentifiers only to declare JSON in native file importer/exporter controls. It passes the resulting bytes to Application use cases for validation and storage.
- PaneSketchApp and PaneSketchCLI are composition roots. They provide concrete infrastructure adapters through initializers.
- PaneSketchWindowTestHost is an independent process for controlled window experiments.

The window command pipeline is discover, prepare, present, confirm, revalidate, execute, read back and journal. A persisted undo entry is removed only after the requested original geometry is independently observed. Later user moves remain conflicts. Source display identity and usable geometry are stored separately from the layout destination. The app and CLI share an advisory file lock around mutation batches.

Window references are session-scoped. A new CLI process cannot reuse an old Accessibility element handle. It re-enumerates standard windows and rebinds only when process session, role/title constraints and frame evidence identify one candidate. Otherwise it reports candidates and waits for a choice.

## App Intents

App Intents are contained in the App composition root. Their entity queries go through `LayoutWorkspaceUseCases`, so first-run preset creation follows the same catalog path as the editor. A Shortcut opens only an allowlisted preview URL. URL IDs are encoded as one path segment and decoded only after path segmentation. The editor clears stale preview state before handling an external request and cold-start loading is a shared, awaitable operation. This is a preview handoff contract. Native Shortcuts discovery and execution still need V06 validation on an installed app.

## Known gaps

The architecture probe exercises negative graph/import fixtures and validates the current SwiftPM graph and production imports. It does not yet compile intentionally invalid SwiftPM packages, and external product dependency forms need stricter parsing before dependencies are added. The file-lock test and independent-process lock probe cover configuration serialization, but do not establish real app/CLI Accessibility contention. Window mutation locking does not provide a general IPC service. The current workspace domain stores one display binding. Production modifier-drag input, automatic tiling/hybrid reflow, and trusted multi-display restoration remain incomplete.

The Accessibility adapter still collapses some per-window read failures into absent snapshots. Its discovery timeout does not bound preceding main-actor application/display enumeration. Both limitations need injected adapter tests and isolated macOS observation before release.

## Decisions

- Coordinate values use logical points in a top-left global screen space.
- Target selection is never guessed when multiple standard windows remain possible.
- AX calls are isolated in Infrastructure and do not run in Domain, Application or Presentation.
- The last successful undo journal is recoverable and configuration writes use an atomic replacement with backup.

See docs/adr for detailed records and docs/brief/SPEC.md for the complete product contract.

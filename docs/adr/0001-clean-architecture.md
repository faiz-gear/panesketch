# ADR 0001: SwiftPM module boundaries

Status: Accepted

## Context
R09 and V02 require module-enforced dependencies, Swift 6 strict concurrency, and a pure-Swift Domain. UI and AX must not bypass Application ports.

## Decision
Use SwiftPM targets with this directed graph.

```text
Domain (no internal dependency)
Application -> Domain
Infrastructure -> Application, Domain
Presentation -> Application, Domain
App -> Application, Domain, Infrastructure, Presentation
CLI -> Application, Domain, Infrastructure
WindowTestHost (independent test app, no production module dependency)
```

The App and CLI are composition roots. Application owns command/plan/commit/readback/undo ports. AppKit, AX and filesystem objects stay in Infrastructure and are converted to immutable value snapshots at the boundary.

## Consequences
A source import/target graph checker and negative fixtures are required. Any exception must be documented and reviewed; no global service locator. UI commands share the Application command path.

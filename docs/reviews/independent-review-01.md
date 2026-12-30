# Independent review round 01 · 2026-12-27

This record distinguishes document/research review from review of running software. No reviewer claimed to inspect a running build during this round.

## Architecture review

The architecture reviewer independently confirmed the workspace had no existing app, that the contract archive contained only the three brief files, and that the package should be created under the child folder panesketch. Proposed internal graph: Domain has no project dependency; Application depends on Domain; Infrastructure depends on Application and Domain; Presentation depends on Application and Domain; App is the composition root; CLI composes Application, Domain and Infrastructure; WindowTestHost is standalone.

Risks called out include AX identity reuse and ambiguity, AppKit/AX isolation, stale plans, guarded undo, display transforms, and negative import/graph fixtures. The review recommended geometry first, then the Application pipeline, followed by a real AX probe and UI. No source files were edited by the reviewer.

## Verification review

The verification reviewer independently mapped R01–R10, V01–V10, I01–I08, E01–E12, B01–B08, and M0–M8. It confirmed each mandatory Make target and emphasized that real desktop, permission, multi-display, current/minimum OS, performance and distribution credentials cannot be inferred from mocks. No source files were edited by the reviewer.

## UI/UX and competitor research review

The UI/UX reviewer compared pointer-adjacent display mini-map, radial chooser and edge zones. It recommended the mini-map as primary because it can show custom asymmetric layouts and affected regions; edge zones can remain a secondary fast path. This remains a recommendation pending running-app task tests. It also flagged system drag coexistence, display topology and Spaces, permission changes, and focus/VoiceOver behavior. Sources are recorded in docs/research/competitors.md. No runtime visual review was claimed.

## Required follow-up

A separate code-quality review and running-UI review are still required after the first successful build. The implementation author must reproduce, fix or reject findings and record retest evidence.

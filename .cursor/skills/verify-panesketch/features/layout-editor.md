# Layout editor

## Sub-features

- Create, rename, and edit saved layouts
- Preview impact before applying a plan
- Export and import layout-only JSON

## How to get to it (user POV)

Open PaneSketch, choose the Layout inspector, and select a saved layout or the
new-layout action. Use the native Import or Export panel for JSON transfer.

## Driving it with the local macOS app

Build with make app-bundle, launch the run-owned app, use the Layout inspector,
record the visible layout name and exported file, then import the same file and
confirm its name and regions return. Use python3 scripts/ui_test.py
--snapshots-only as a fast supporting check.

## Gotchas

Import is layout-only and does not move windows. A real desktop proof must still
confirm the explicit preview and confirmation gate before any write.

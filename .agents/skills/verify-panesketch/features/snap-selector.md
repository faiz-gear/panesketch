# Snap selector

## Sub-features

- Discover a run-owned target window
- Preview standard or custom snap regions
- Confirm, cancel, and undo with geometry read-back

## How to get to it (user POV)

Start a controlled WindowTestHost window, open PaneSketch's snap action, choose
a region, inspect the preview, and explicitly confirm. Cancel leaves the target
unchanged. Undo is offered only after source-display and geometry checks.

## Driving it with the local macOS app

Package the test host with make e2e-host-package, start it with a run-owned
configuration, and use only the window it creates. Capture geometry before the
preview, after confirmation, and after undo. Run python3 scripts/e2e.py
--preflight before a real AX drive.

## Gotchas

A preflight or state-machine test is not a real E01-E12 pass. Third-party AX
behavior can make a target unavailable. Keep the result blocked when no
independent observer or input driver is present.

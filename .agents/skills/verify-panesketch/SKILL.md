---
name: verify-panesketch
description: "Verify PaneSketch's local macOS desktop app, CLI, layout editor, snap selector, workspace restore, and layout import/export using the repository harnesses. Use when proving a PaneSketch change before review or release."
disable-model-invocation: true
---

# Verify PaneSketch

This skill drives the PaneSketch checkout and its controlled test surfaces. It
never drives an existing user window. Any desktop run must create only windows
and processes owned by the run, record their identifiers, and clean them up.

## Launch

Run from the repository root:

    make bootstrap
    make build-release
    make app-bundle

The release app is written under artifacts/release/PaneSketch.app. The CLI
wrapper is scripts/panesketch. For isolated CLI work, set PANESKETCH_CONFIG_PATH
to a temporary file inside a run-owned directory. Build the controlled window
host with make e2e-host-package. WindowTestHost accepts ping, createWindow,
closeWindow, and shutdown through its run-owned control channel.

To open the built app in a new process, use
\`open -na "$PWD/artifacts/release/PaneSketch.app"\`. The test host requires
--panesketch-e2e-host --run-id <token> --nonce <64-hex> and newline-delimited
JSON on stdin. The host protocol is implemented, but the repository does not
yet connect a live authenticated runner to it. Do not launch the host manually
as a substitute for the missing end-to-end runner.

A desktop drive is ready only after the app process, test host, and
accessibility observations have been recorded. Do not infer readiness from a
successful compile.

## Doctor

Run these read-only checks before driving a surface:

    evidence="$PWD/artifacts/$(date -u +%Y%m%dT%H%M%SZ)-verify-panesketch"
    mkdir -m 700 "$evidence"
    PANESKETCH_EVIDENCE_DIR="$evidence" python3 scripts/e2e.py
    PANESKETCH_EVIDENCE_DIR="$evidence" python3 scripts/e2e_harness_readiness.py
    scripts/panesketch --help

A local desktop pass is eligible only when preflight identifies a run-owned
host session and an observation path. If the report says the real E01-E12
desktop flow, AX observer, or input driver is unavailable, record the
requirement as BLOCKED or NOT_RUN. Do not convert preflight into a real E2E
result.

## Drive

Use the lowest-risk real path for each surface.

1. CLI. Set PANESKETCH_CONFIG_PATH to a run-owned temporary file. Use
   scripts/panesketch --help, layouts list, layouts export, and layouts import with
   layout-only JSON. Check exit status and inspect the resulting file.
2. Layout editor. Launch the packaged app in the run-owned session, open the
   Layout inspector, create or edit a layout, export it through the native save
   panel, import the exported JSON, and confirm the layout appears again.
3. Snap selector. Create a WindowTestHost window, discover it through the
   app's window list, choose a standard or custom snap region, inspect the
   preview, then use explicit confirmation. Cancel leaves the target unchanged.
   Undo revalidates the source display topology before writing.
4. Workspace restore. Save a workspace containing only run-owned test windows,
   close the host windows, restore, and compare observed geometry and matching
   diagnostics. Ambiguous or missing windows must produce a choice or safe skip.

The local state-machine and Swift test suites are useful fast checks, but they
do not replace driving the packaged app with Accessibility.

## Evidence

Create a unique directory under artifacts/<UTC-run-id>-verify-panesketch/. Keep
manifest.json with source-tree and package SHA-256, host/app PIDs, OS and
hardware details, and exact commands. Also keep command transcripts and exit
codes, geometry before and after each drive, screenshots or snapshot manifests,
doctor.json, raw preflight output, and cleanup.json.

A proof includes the action and resulting state plus side effects such as
exported files or restored geometry. Unit tests and off-screen snapshots may
support a claim, but cannot be reported as a real desktop E2E pass.

## Cleanup

Record every PID and test-window identifier at launch. Send shutdown through
the WindowTestHost protocol, close only windows created by this run, and stop
only processes started by this run. Never kill by a broad process name. Remove
run-owned temporary configuration and scratch files after copying evidence.
Leave evidence directories intact. Verify no recorded PID remains and that
cleanup.json exists before declaring cleanup complete.

## Helpers

    python3 scripts/check_runner.py --requirement V03 --name unit-property-coverage -- python3 scripts/test_with_coverage.py
    python3 scripts/ui_test.py --snapshots-only
    python3 scripts/cli_smoke_test.py
    python3 scripts/e2e_harness_readiness.py
    python3 scripts/release_check.py --local-only

For the full local contract report, run make verify. Its report is authoritative
for each requirement. If a requirement is outside available desktop or signing
infrastructure, keep the contract status honest and add the reason to evidence.

## Feature map

See features/README.md for the maintained user-facing feature inventory. Run
/maintain-verification-skill against this directory after changes to commands,
menus, app intents, window matching, or evidence scripts.

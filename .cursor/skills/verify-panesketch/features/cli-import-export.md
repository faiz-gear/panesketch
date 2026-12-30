# CLI import and export

## Sub-features

- Print command help and diagnostics
- Export a layout-only JSON document
- Import validated JSON into isolated configuration

## How to get to it (user POV)

Run scripts/panesketch --help or the packaged helper. Point
PANESKETCH_CONFIG_PATH at a temporary run-owned file, then invoke layout export
or import.

## Driving it with the local CLI

Use the repository wrapper and capture stdout, stderr, exit status, and the
resulting JSON. Run python3 scripts/cli_smoke_test.py for the safe command
preflight.

## Gotchas

The CLI is intentionally layout-only and must not apply a window move. Never
reuse a user's configuration file during verification.

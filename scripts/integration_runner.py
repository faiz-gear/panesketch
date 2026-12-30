#!/usr/bin/env python3
from __future__ import annotations

import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
CHECKS = [
    ("V04-I05-CONFIGURATION-LOCK", "configuration-lock-process", [sys.executable, "scripts/configuration_lock_process_test.py"]),
    ("V04-I05-LOCAL-STORAGE", "storage-contracts", ["swift", "test", "-Xswiftc", "-warnings-as-errors", "--filter", "PaneSketchIntegrationTests"]),
]


def aggregate_exit_codes(codes: list[int]) -> int:
    if any(code not in {0, 10, 11} for code in codes):
        return 1
    return 2 if any(code in {10, 11} for code in codes) else 0


def main() -> int:
    exit_codes = []
    for requirement, name, command in CHECKS:
        print("=== " + name + " ===", flush=True)
        result = subprocess.run([
            sys.executable, "scripts/check_runner.py", "--requirement", requirement,
            "--name", name, "--", *command,
        ], cwd=ROOT)
        exit_codes.append(result.returncode)
    return aggregate_exit_codes(exit_codes)


if __name__ == "__main__":
    raise SystemExit(main())

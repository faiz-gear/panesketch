#!/usr/bin/env python3
from __future__ import annotations
import os
import platform
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
print(f"Host platform: {platform.platform()} ({platform.machine()})")
required_files = [
    ROOT / "Sources/WindowTestHost/main.swift",
    ROOT / "Sources/PaneSketchInfrastructure/MacAccessibilityWindowAccess.swift",
]
missing = [str(path.relative_to(ROOT)) for path in required_files if not path.is_file()]
if missing:
    print("FAIL: controlled host or AX adapter is missing: " + ", ".join(missing))
    raise SystemExit(1)
print("Found the controlled window host and Accessibility adapter.")
print("NOT_RUN: E01-E12 external-input orchestration, independent frame observation, cleanup and redacted evidence capture are not implemented.")
if platform.system() != "Darwin":
    print("External blocker: real macOS Accessibility APIs require a logged-in macOS desktop.")
else:
    print("External condition for future runs: provide an isolated disposable macOS desktop and manually grant Accessibility access.")
    print("The primary user desktop was not inspected or modified.")
raise SystemExit(11)

#!/usr/bin/env python3
from __future__ import annotations
import json, pathlib, platform, shutil, subprocess, sys
from bootstrap_support import DependencyReportError, read_dependency_report
ROOT = pathlib.Path(__file__).resolve().parents[1]
PRODUCT_EVIDENCE = [
    "docs/brief/GOAL.md", "docs/brief/SPEC.md", "docs/brief/VERIFICATION.md",
    "docs/research/competitors.md", "docs/ARCHITECTURE.md",
    "docs/acceptance-facets.md", "docs/acceptance-index.csv",
    *(f"docs/adr/{number:04}-" for number in range(1, 11)),
]
missing_product_evidence = [
    path for path in PRODUCT_EVIDENCE
    if not (ROOT / path).is_file() and not list(ROOT.glob(path + "*.md"))
]
if missing_product_evidence:
    print("Product contract preflight failed because research, architecture or acceptance records are missing: "
          + ", ".join(missing_product_evidence), file=sys.stderr)
    raise SystemExit(1)
competitor_research = (ROOT / "docs/research/competitors.md").read_text(encoding="utf-8")
if (sum(1 for line in competitor_research.splitlines() if line.startswith("| ")) < 8
        or "Pointer-adjacent mini-map" not in competitor_research
        or "Directional radial chooser" not in competitor_research):
    print("Product contract preflight failed because the competitor and interaction comparison is incomplete.",
          file=sys.stderr)
    raise SystemExit(1)
def run(command: list[str]) -> str:
    return subprocess.check_output(command, cwd=ROOT, text=True, stderr=subprocess.STDOUT).strip()
try:
    missing_tools = [tool for tool in ("swift", "xcodebuild", "xcrun", "xcode-select", "sw_vers")
                    if shutil.which(tool) is None]
    if missing_tools:
        print("Bootstrap BLOCKED because required Apple toolchain commands are unavailable: "
              + ", ".join(missing_tools), file=sys.stderr)
        raise SystemExit(10)
    swift = run(["swift", "--version"])
    xcode = run(["xcodebuild", "-version"])
    sdk = run(["xcrun", "--sdk", "macosx", "--show-sdk-version"])
    developer = run(["xcode-select", "-p"])
    os_version = run(["sw_vers", "-productVersion"])
    dependencies, lockfile_sha256 = read_dependency_report(ROOT, run)
    try:
        swift_format_path = run(["xcrun", "--find", "swift-format"])
    except subprocess.CalledProcessError:
        print("Bootstrap BLOCKED because swift-format is unavailable in the selected Xcode.", file=sys.stderr)
        raise SystemExit(10)
    swift_format = run([swift_format_path, "--version"])
except SystemExit:
    raise
except FileNotFoundError as error:
    print(f"Toolchain preflight BLOCKED because a required tool is missing: {error.filename}", file=sys.stderr)
    raise SystemExit(10)
except subprocess.CalledProcessError as error:
    print(f"Toolchain preflight failed: {error}", file=sys.stderr)
    raise SystemExit(1)
except DependencyReportError as error:
    print(f"SwiftPM dependency preflight failed: {error}", file=sys.stderr)
    raise SystemExit(1)
developer_parts = pathlib.Path(developer).parts
if developer.endswith("/CommandLineTools"):
    developer_kind = "Command Line Tools"
elif len(developer_parts) >= 2 and developer_parts[-2:] == ("Contents", "Developer"):
    developer_kind = developer_parts[-3] if len(developer_parts) >= 3 else "Xcode developer tools"
else:
    developer_kind = "Custom developer tools"
report = {
    "host_os": platform.platform(), "macos_product_version": os_version,
    "architecture": platform.machine(), "swift": swift, "xcode": xcode,
    "macos_sdk": sdk, "developer_directory_kind": developer_kind,
    "swift_format": swift_format,
    "swiftpm_dependencies": dependencies,
    "lockfile": {"path": "Package.resolved", "sha256": lockfile_sha256},
}
print(json.dumps(report, indent=2))
print("No permissions, global settings, dependencies or signing credentials were changed.")

#!/usr/bin/env python3
from __future__ import annotations
import pathlib, re, subprocess, sys
from privacy_source_contract import privacy_logging_findings
ROOT = pathlib.Path(__file__).resolve().parents[1]
files = sorted((ROOT / "Sources").rglob("*.swift")) + sorted((ROOT / "Tests").rglob("*.swift"))
if not files:
    print("No Swift source files found", file=sys.stderr); raise SystemExit(1)
command = ["xcrun", "swift-format", "lint", "--strict", *map(str, files)]
result = subprocess.run(command, cwd=ROOT, text=True)
if result.returncode:
    raise SystemExit(result.returncode)
patterns = {
    "forced try": re.compile(r"\btry!\b"),
    "ignored undo-journal persistence failure": re.compile(
        r"\btry\s*\?\s+await\s+configuration\.updateUndoRecord"
    ),
    "forced cast": re.compile(r"\bas!\b"),
    "fatalError": re.compile(r"\bfatalError\s*\("),
    "blocking main-queue sync": re.compile(r"DispatchQueue\.main\.sync"),
    "thread sleep": re.compile(r"Thread\.sleep\s*\("),
    "unchecked Sendable": re.compile(r"@unchecked\s+Sendable"),
    "unsafe nonisolated mutable state": re.compile(r"nonisolated\(unsafe\)"),
}
violations = []
for path in files:
    source = path.read_text(encoding="utf-8")
    for label, pattern in patterns.items():
        for match in pattern.finditer(source):
            line = source.count("\n", 0, match.start()) + 1
            violations.append(f"{path.relative_to(ROOT)}:{line}: {label}")
violations.extend(privacy_logging_findings(
    sorted((ROOT / "Sources").rglob("*.swift")), project_root=ROOT))
if violations:
    print("Semantic static-analysis findings:")
    print("\n".join(violations))
    raise SystemExit(1)
print(f"swift-format strict passed for {len(files)} files; semantic hazard scan found 0 findings")
python_sources = sorted((ROOT / "scripts").rglob("*.py"))
python_compile = subprocess.run(
    [sys.executable, "-m", "py_compile", *map(str, python_sources)], cwd=ROOT)
if python_compile.returncode:
    raise SystemExit(python_compile.returncode)
print(f"Python syntax compile passed for {len(python_sources)} scripts")
localization = subprocess.run([sys.executable, str(ROOT / "scripts/check_localization.py")], cwd=ROOT)
if localization.returncode: raise SystemExit(localization.returncode)
debug_build = subprocess.run(["swift", "build", "--build-tests", "-Xswiftc", "-warnings-as-errors"], cwd=ROOT)
if debug_build.returncode: raise SystemExit(debug_build.returncode)
release_build = subprocess.run(["swift", "build", "-c", "release", "-Xswiftc", "-warnings-as-errors"], cwd=ROOT)
raise SystemExit(release_build.returncode)

#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import json
import os
import pathlib
import shutil
import subprocess
import tempfile

from verification_support import has_verified_mutation_failure

ROOT = pathlib.Path(__file__).resolve().parents[1]

MUTATIONS = [
    {
        "id": "geometry-boundary-inclusion",
        "path": "Sources/PaneSketchDomain/Geometry.swift",
        "before": "point.x <= maxX + tolerance",
        "after": "point.x < maxX + tolerance",
        "test": "testGeometryContainmentValidationAndInsets",
    },
    {
        "id": "display-coordinate-y-sign",
        "path": "Sources/PaneSketchDomain/DisplayCoordinates.swift",
        "before": "let localTopY = cocoaScreenFrame.maxY - cocoaFrame.maxY",
        "after": "let localTopY = cocoaFrame.maxY - cocoaScreenFrame.maxY",
        "test": "testCoordinateTransformRoundTripsAndSupportsNegativeOrigins",
    },
    {
        "id": "ambiguity-selection",
        "path": "Sources/PaneSketchDomain/WindowModel.swift",
        "before": "guard matches.count == 1 else { return .needsSelection(matches.map(\\.reference)) }",
        "after": "guard matches.count != 1 else { return .needsSelection(matches.map(\\.reference)) }",
        "test": "testWindowMatcherHandlesExclusionMissingAndUnconstrainedRules",
    },
    {
        "id": "excluded-window-filter",
        "path": "Sources/PaneSketchDomain/WindowModel.swift",
        "before": "guard !isExcluded, window.isStandardWindow else { return false }",
        "after": "guard window.isStandardWindow else { return false }",
        "test": "testWindowMatcherHandlesExclusionMissingAndUnconstrainedRules",
    },
    {
        "id": "configuration-version-guard",
        "path": "Sources/PaneSketchInfrastructure/FileConfigurationStore.swift",
        "before": "guard version == 1 else { throw ConfigurationStoreError.unsupportedVersion(version) }",
        "after": "guard version != 1 else { throw ConfigurationStoreError.unsupportedVersion(version) }",
        "test": "testUnknownFutureVersionIsReadOnlyAndNotOverwritten",
    },
    {
        "id": "undo-expected-state-conflict",
        "path": "Sources/PaneSketchApplication/WindowCommandService.swift",
        "before": "matchesExpected || Self.matchesInterruptedUndo(current.frame, entry: entry)",
        "after": "matchesExpected && Self.matchesInterruptedUndo(current.frame, entry: entry)",
        "test": "testUndoWriteFailureKeepsRecoveryEntryAndCanBeRetried",
    },
]


def copy_ignore(directory: str, names: list[str]) -> set[str]:
    ignored = {".git", ".build", "artifacts", "__pycache__"}
    return {name for name in names if name in ignored}


def main() -> int:
    evidence = pathlib.Path(os.environ.get("PANESKETCH_EVIDENCE_DIR", ROOT / "artifacts/mutation-direct"))
    evidence.mkdir(parents=True, exist_ok=True)
    started = dt.datetime.now(dt.timezone.utc)
    results: list[dict[str, object]] = []
    with tempfile.TemporaryDirectory(prefix="panesketch-mutations-") as temporary:
        project = pathlib.Path(temporary) / "project"
        shutil.copytree(ROOT, project, ignore=copy_ignore)
        scratch = pathlib.Path(temporary) / "swift-build"
        for mutation in MUTATIONS:
            source = project / str(mutation["path"])
            original = source.read_text(encoding="utf-8")
            before = str(mutation["before"])
            after = str(mutation["after"])
            occurrences = original.count(before)
            if occurrences != 1:
                results.append({"id": mutation["id"], "status": "invalid", "reason": f"expected one mutation site, found {occurrences}"})
                continue
            source.write_text(original.replace(before, after, 1), encoding="utf-8")
            command = ["swift", "test", "--scratch-path", str(scratch), "-Xswiftc", "-warnings-as-errors", "--filter", str(mutation["test"])]
            try:
                run = subprocess.run(
                    command, cwd=project, text=True, stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT, check=False, timeout=90)
                log_path = evidence / f"{mutation['id']}.log"
                log_path.write_text(run.stdout, encoding="utf-8")
                compiled = "Build complete!" in run.stdout
                verified_failure = has_verified_mutation_failure(run.stdout, str(mutation["test"]))
                killed = compiled and run.returncode != 0 and verified_failure
                status = "killed" if killed else ("survived" if run.returncode == 0 else "invalid")
                results.append({
                    "id": mutation["id"], "status": status,
                    "test": mutation["test"], "command": command,
                    "exit_code": run.returncode, "compiled": compiled,
                    "verified_target_assertion_failure": verified_failure,
                    "log": str(log_path.relative_to(ROOT)),
                })
            except subprocess.TimeoutExpired as error:
                output = error.stdout.decode(errors="replace") if isinstance(error.stdout, bytes) else (error.stdout or "")
                log_path = evidence / f"{mutation['id']}.log"
                log_path.write_text(output + "\nMutation test timed out after 90 seconds.\n", encoding="utf-8")
                results.append({"id": mutation["id"], "status": "invalid", "reason": "test timeout", "log": str(log_path.relative_to(ROOT))})
            finally:
                source.write_text(original, encoding="utf-8")

    killed = sum(result.get("status") == "killed" for result in results)
    report = {
        "started_utc": started.isoformat(), "mutation_count": len(MUTATIONS),
        "killed": killed, "survived": sum(result.get("status") == "survived" for result in results),
        "invalid": sum(result.get("status") == "invalid" for result in results),
        "results": results,
    }
    report_path = evidence / "mutation-summary.json"
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))
    print(f"Mutation evidence: {report_path.relative_to(ROOT)}")
    return 0 if killed == len(MUTATIONS) else 1


if __name__ == "__main__":
    raise SystemExit(main())

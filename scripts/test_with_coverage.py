#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import pathlib
import glob
import re
import shutil
import subprocess
import sys

from verification_support import (
    coverage_line_counts, parse_seeded_property_evidence, tree_fingerprint,
)
from acceptance_index import FACET_TARGETS, FACET_TEST_CASES

ROOT = pathlib.Path(__file__).resolve().parents[1]
THRESHOLDS = {"PaneSketchDomain": 95.0, "PaneSketchApplication": 90.0, "allProduction": 80.0}
PROPERTY_TESTS = {
    "testPropertyInvariantsForOneThousandSeededNestedLayouts": {
        "samples": 1_000, "seed": "0x50414E45534B4554",
    },
    "testOneThousandSeededDisplayCoordinateTransformsRoundTrip": {
        "samples": 1_000, "seed": "0x53435245454E5631",
    },
}
EXCLUDED_TEST_SUPPORT_SOURCES = {
    "Sources/WindowTestHost/main.swift": "isolated E2E fixture application",
    "Sources/PaneSketchMutationLockProbe/main.swift": "test-only cross-process lock probe",
}
PRODUCT_OBJECTS = (
    "PaneSketchDesktop",
    "PaneSketchCLI",
    "PaneSketchWindowTestHost",
    "PaneSketchApplicationTests.xctest/Contents/MacOS/PaneSketchApplicationTests",
    "PaneSketchCLITests.xctest/Contents/MacOS/PaneSketchCLITests",
    "PaneSketchDomainTests.xctest/Contents/MacOS/PaneSketchDomainTests",
    "PaneSketchIntegrationTests.xctest/Contents/MacOS/PaneSketchIntegrationTests",
    "PaneSketchPresentationTests.xctest/Contents/MacOS/PaneSketchPresentationTests",
    "PaneSketchAppTests.xctest/Contents/MacOS/PaneSketchAppTests",
)


def run(command: list[str], *, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command, cwd=ROOT, text=True, check=False,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None)


def exported_files(path: pathlib.Path) -> dict[pathlib.Path, dict[str, int]]:
    payload = json.loads(path.read_text(encoding="utf-8"))
    if len(payload.get("data", [])) != 1:
        raise ValueError("llvm-cov export must contain exactly one data record")
    result: dict[pathlib.Path, dict[str, int]] = {}
    for item in payload["data"][0].get("files", []):
        source = pathlib.Path(item["filename"]).resolve()
        line_summary = item["summary"]["lines"]
        if source in result:
            raise ValueError(f"duplicate source entry in llvm-cov export: {source}")
        result[source] = {
            "covered": int(line_summary["covered"]),
            "count": int(line_summary["count"]),
        }
    return result


def discovered_test_ids(output: str) -> list[str]:
    test_id = re.compile(r"[A-Za-z0-9_.]+/test[A-Za-z0-9_]+")
    return [line.strip() for line in output.splitlines() if test_id.fullmatch(line.strip())]


def xctest_events(output: str) -> dict[str, list[str]]:
    events = {name: [] for name in ("started", "passed", "failed", "skipped")}
    pattern = re.compile(
        r"^Test Case '(-\[[^]]+\])' (started|passed|failed|skipped)(?: \([^\n]*?\))?\.$",
        re.MULTILINE)
    for legacy_case, event in pattern.findall(output):
        body = legacy_case[2:-1]
        suite, separator, method = body.rpartition(" ")
        if separator and method.startswith("test"):
            events[event].append(f"{suite}/{method}")
    return events


def record_criterion_test_runs(
    evidence: pathlib.Path, *, tree_identity: str, swift: str, root: pathlib.Path,
) -> dict[str, dict]:
    listing = subprocess.run(
        [swift, "test", "list"], cwd=root, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    (evidence / "unit-test-discovery.log").write_text(listing.stdout, encoding="utf-8")
    discovered = discovered_test_ids(listing.stdout) if listing.returncode == 0 else []
    results: dict[str, dict] = {}
    criteria = sorted(
        ((item, facet, criterion, sorted(case_ids))
         for (item, facet, criterion), case_ids in FACET_TEST_CASES.items()
         if FACET_TARGETS.get((item, facet), {}).get(criterion) == "test"),
        key=lambda value: (value[0], value[1], value[2]))
    case_directory = evidence / "criterion-tests"
    case_directory.mkdir(parents=True, exist_ok=True)
    for item, facet, criterion, case_ids in criteria:
        criterion_id = f"{item}.{facet}.{criterion}"
        filter_pattern = "^(?:" + "|".join(re.escape(case_id) for case_id in case_ids) + ")$"
        log_path = case_directory / f"{criterion_id}.log"
        if listing.returncode == 0 and all(
            discovered.count(case_id) == 1 for case_id in case_ids
        ):
            run_result = subprocess.run(
                [swift, "test", "--filter", filter_pattern,
                 "-Xswiftc", "-warnings-as-errors"],
                cwd=root, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                check=False)
            output = run_result.stdout
            return_code = run_result.returncode
        else:
            output = (
                "NOT_RUN: exact XCTest identifiers were not uniquely discoverable.\n"
                f"swift test list exit code: {listing.returncode}\n")
            return_code = -1
        log_path.write_text(output, encoding="utf-8")
        events = xctest_events(output)
        results[criterion_id] = {
            "case_ids": case_ids,
            "discovered_case_ids": [case_id for case_id in case_ids if discovered.count(case_id) == 1],
            "filter_pattern": filter_pattern,
            "process_exit_code": return_code,
            "started_case_ids": sorted(events["started"]),
            "passed_case_ids": sorted(events["passed"]),
            "failed_case_ids": sorted(events["failed"]),
            "skipped_case_ids": sorted(events["skipped"]),
            "log_path": log_path.relative_to(root).as_posix(),
            "log_sha256": hashlib.sha256(log_path.read_bytes()).hexdigest(),
        }
        print(
            f"XCTest evidence {criterion_id}: exit={return_code}, "
            f"started={len(events['started'])}, passed={len(events['passed'])}, "
            f"failed={len(events['failed'])}, skipped={len(events['skipped'])}",
            flush=True)
    report = {
        "record_type": "xctest-process-evidence",
        "schema_version": 1,
        "source_tree_sha256": tree_identity,
        "criteria": results,
    }
    (evidence / "test-case-results.json").write_text(
        json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return results


def main() -> int:
    evidence_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    evidence = pathlib.Path(evidence_value) if evidence_value else ROOT / "artifacts" / "coverage-direct"
    evidence.mkdir(parents=True, exist_ok=True)
    scratch = ROOT / ".build" / "verification-v03"
    if scratch.exists():
        shutil.rmtree(scratch)
    started = dt.datetime.now(dt.timezone.utc)

    llvm_path = run(["xcrun", "--find", "llvm-cov"], capture=True)
    if llvm_path.returncode != 0:
        print(f"Could not locate llvm-cov: {llvm_path.stderr}", file=sys.stderr)
        return 1
    llvm_cov = llvm_path.stdout.strip()
    llvm_version = run([llvm_cov, "--version"], capture=True)
    (evidence / "coverage-tool.txt").write_text(
        f"{llvm_cov}\n{llvm_version.stdout}{llvm_version.stderr}", encoding="utf-8")
    if llvm_version.returncode != 0:
        print("Could not read llvm-cov version", file=sys.stderr)
        return 1

    test_command = [
        "swift", "test", "--scratch-path", str(scratch), "--enable-code-coverage",
        "-Xswiftc", "-warnings-as-errors",
    ]
    source_tree_identity, source_tree_errors = tree_fingerprint(ROOT)
    if source_tree_errors:
        print("Could not fingerprint project inputs before XCTest", file=sys.stderr)
        return 1
    test_result = subprocess.run(
        test_command, cwd=ROOT, text=True, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, check=False)
    unit_test_log = test_result.stdout
    (evidence / "unit-tests.log").write_text(unit_test_log, encoding="utf-8")
    print(unit_test_log, end="")
    criterion_results = record_criterion_test_runs(
        evidence, tree_identity=source_tree_identity, swift="swift", root=ROOT)
    failed_criteria = [
        criterion_id for criterion_id, result in criterion_results.items()
        if result["process_exit_code"] not in {0, -1} or result["failed_case_ids"]
    ]
    if failed_criteria:
        print(
            "Mapped XCTest criteria failed: " + ", ".join(failed_criteria),
            file=sys.stderr)
        return 1
    if test_result.returncode != 0:
        return test_result.returncode
    final_tree, final_tree_errors = tree_fingerprint(ROOT)
    if final_tree_errors or final_tree != source_tree_identity:
        print("Project inputs changed during XCTest execution", file=sys.stderr)
        return 1
    try:
        property_evidence = parse_seeded_property_evidence(unit_test_log, PROPERTY_TESTS)
    except ValueError as error:
        print(
            f"Required deterministic property-test evidence is invalid: {error}",
            file=sys.stderr)
        return 1

    instrumented_build = run([
        "swift", "build", "--scratch-path", str(scratch), "--enable-code-coverage",
        "-Xswiftc", "-warnings-as-errors",
    ])
    if instrumented_build.returncode != 0:
        return instrumented_build.returncode

    bin_path_result = run(
        ["swift", "build", "--scratch-path", str(scratch), "--show-bin-path"],
        capture=True)
    if bin_path_result.returncode != 0:
        print(bin_path_result.stderr, file=sys.stderr)
        return bin_path_result.returncode
    bin_path = pathlib.Path(bin_path_result.stdout.strip())
    test_profile = bin_path / "codecov" / "default.profdata"
    if not test_profile.is_file() or test_profile.stat().st_mtime < started.timestamp():
        print(f"Current test run did not produce fresh LLVM profile data at {test_profile}", file=sys.stderr)
        return 1

    cli_profile_pattern = evidence / "cli-%p.profraw"
    cli_environment = dict(os.environ)
    cli_environment["PANESKETCH_CLI_BINARY"] = str(bin_path / "PaneSketchCLI")
    cli_environment["LLVM_PROFILE_FILE"] = str(cli_profile_pattern)
    cli_run = subprocess.run(
        [sys.executable, str(ROOT / "scripts/cli_smoke_test.py")], cwd=ROOT,
        env=cli_environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (evidence / "instrumented-cli-smoke.log").write_text(cli_run.stdout, encoding="utf-8")
    if cli_run.returncode != 0:
        print(cli_run.stdout)
        print("Instrumented safe CLI commands failed", file=sys.stderr)
        return cli_run.returncode
    cli_profiles = sorted(pathlib.Path(item) for item in glob.glob(str(evidence / "cli-*.profraw")))
    if not cli_profiles:
        print("Instrumented CLI did not produce any raw profile data", file=sys.stderr)
        return 1
    profdata_path = run(["xcrun", "--find", "llvm-profdata"], capture=True)
    if profdata_path.returncode != 0:
        print(profdata_path.stderr, file=sys.stderr)
        return profdata_path.returncode
    merged_profile = evidence / "merged-profdata.profdata"
    merge_result = run(
        [profdata_path.stdout.strip(), "merge", "-sparse", str(test_profile),
         *map(str, cli_profiles), "-o", str(merged_profile)], capture=True)
    if merge_result.returncode != 0:
        print(merge_result.stderr, file=sys.stderr)
        return merge_result.returncode

    objects = [bin_path / relative for relative in PRODUCT_OBJECTS]
    missing = [path for path in objects if not path.is_file()]
    if missing:
        print("Coverage objects are missing:", file=sys.stderr)
        for path in missing:
            print(f"- {path}", file=sys.stderr)
        return 1
    profile = merged_profile
    common = [llvm_cov, "export", "--format=text", f"--instr-profile={profile}"]
    for obj in objects:
        common.append(f"--object={obj}")

    covered_path = evidence / "llvm-cov-export.json"
    empty_path = evidence / "llvm-cov-empty-profile.json"
    for command, output in ((common, covered_path), ([llvm_cov, "export", "--format=text", "--empty-profile"] + [f"--object={obj}" for obj in objects], empty_path)):
        with output.open("w", encoding="utf-8") as handle:
            result = subprocess.run(
                command, cwd=ROOT, text=True, stdout=handle, stderr=subprocess.PIPE, check=False)
        if result.returncode != 0:
            (evidence / "llvm-cov-error.txt").write_text(result.stderr, encoding="utf-8")
            print(f"llvm-cov export failed with exit code {result.returncode}", file=sys.stderr)
            print(result.stderr, file=sys.stderr)
            return 1

    try:
        covered_files = exported_files(covered_path)
        executable_files = exported_files(empty_path)
    except (KeyError, TypeError, ValueError, json.JSONDecodeError) as error:
        print(f"Invalid llvm-cov export: {error}", file=sys.stderr)
        return 1

    all_sources = sorted((ROOT / "Sources").rglob("*.swift"))
    excluded_sources = {
        (ROOT / relative).resolve(): reason
        for relative, reason in EXCLUDED_TEST_SUPPORT_SOURCES.items()
    }
    sources = [path for path in all_sources if path.resolve() not in excluded_sources]
    production_line_counts, mapping_errors = coverage_line_counts(
        all_sources, executable_files, covered_files, excluded_sources, ROOT)
    if mapping_errors:
        print("Coverage mapping did not match the source tree", file=sys.stderr)
        for error in mapping_errors:
            print(error, file=sys.stderr)
        return 1

    total = {
        "covered": sum(item["covered"] for item in production_line_counts.values()),
        "count": sum(item["count"] for item in production_line_counts.values()),
    }
    production_line_counts["allProduction"] = total
    for key, counts in production_line_counts.items():
        counts["percent"] = (100 * counts["covered"] / counts["count"]) if counts["count"] else 0.0
    missing_modules = sorted({
        "PaneSketchDomain", "PaneSketchApplication", "PaneSketchInfrastructure",
        "PaneSketchPresentation", "PaneSketchApp", "PaneSketchCLI",
    } - set(production_line_counts))
    failures = []
    for module, threshold in THRESHOLDS.items():
        counts = production_line_counts.get(module, {"covered": 0, "count": 0, "percent": 0.0})
        if counts["count"] == 0 or counts["percent"] < threshold:
            failures.append(
                f"{module} {counts['covered']}/{counts['count']} lines ({counts['percent']:.2f}%), needs {threshold:.2f}%")
    if missing_modules:
        failures.append(f"missing production module mappings: {', '.join(missing_modules)}")

    mutation_run = subprocess.run(
        [sys.executable, str(ROOT / "scripts/mutation_test.py")], cwd=ROOT,
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    (evidence / "mutation-testing.log").write_text(mutation_run.stdout, encoding="utf-8")
    mutation_status = "PASS" if mutation_run.returncode == 0 else "FAIL"
    if mutation_run.returncode != 0:
        failures.append("mutation suite did not kill every valid mutation")

    report = {
        "started_utc": started.isoformat(),
        "swift_test_command": test_command,
        "llvm_cov_version": llvm_version.stdout.strip(),
        "profile": str(profile.relative_to(ROOT)),
        "test_profile": str(test_profile.relative_to(ROOT)),
        "instrumented_cli_profiles": [str(path.relative_to(ROOT)) for path in cli_profiles],
        "objects": [str(path.relative_to(ROOT)) for path in objects],
        "thresholds_percent": THRESHOLDS,
        "property_test_expectations": PROPERTY_TESTS,
        "property_test_evidence": property_evidence,
        "modules": production_line_counts,
        "unmapped_sources_without_executable_lines": sorted(
            str(path.relative_to(ROOT)) for path in sources if path.resolve() not in executable_files),
        "branch_coverage": "llvm-cov exported no Swift branch records for this build",
        "mutation_testing": mutation_status,
        "mutation_evidence": str((evidence / "mutation-summary.json").relative_to(ROOT)),
        "status": "FAIL" if failures else "PASS",
        "failures": failures,
        "exclusions": [
            {"source": str(path.relative_to(ROOT)), "reason": reason}
            for path, reason in sorted(excluded_sources.items())
        ],
    }
    (evidence / "coverage-summary.json").write_text(
        json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    for module, counts in production_line_counts.items():
        print(
            f"{module}: {counts['covered']}/{counts['count']} executable lines "
            f"({counts['percent']:.2f}%)")
    if failures:
        print("V03 failed contractual coverage requirements:")
        for failure in failures:
            print(f"- {failure}")
        print(f"Coverage data: {covered_path.relative_to(ROOT)}")
        print(f"Coverage summary: {(evidence / 'coverage-summary.json').relative_to(ROOT)}")
        return 1
    print("Line coverage thresholds and mutation suite passed")
    print(f"Coverage summary: {(evidence / 'coverage-summary.json').relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

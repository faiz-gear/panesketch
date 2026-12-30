#!/usr/bin/env python3
from __future__ import annotations
import argparse, datetime as dt, json, pathlib, platform, shutil, subprocess, sys, time
from verification_support import git_metadata, tree_fingerprint
from contract_report import ContractReportError, promote_contract_report
ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts"

parser = argparse.ArgumentParser(); parser.add_argument("--ci", action="store_true"); args = parser.parse_args()
checks = [
    "bootstrap", "verification-self-test", "lint", "architecture-check", "build-debug", "build-release", "test",
    "integration-test",
    "packaging-config-test",
    "presentation-test", "cli-smoke-test", "snapshot-preflight", "snapshot-baseline",
    "performance-matrix", "diagnostic-test", "release-check",
]
checks.insert(checks.index("test"), "e2e-host-package")
checks.insert(checks.index("e2e-host-package"), "e2e-harness-contract")
checks.insert(checks.index("diagnostic-test"), "mutation-lock-test")
checks.insert(checks.index("release-check"), "package-local-check")
if args.ci:
    checks.remove("release-check")
    checks.remove("snapshot-baseline")
else:
    checks += ["ui-test", "e2e", "benchmark"]
run_id = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ") + ("-verify-ci" if args.ci else "-verify")
started_at = dt.datetime.now(dt.timezone.utc)
tree_identity, fingerprint_errors_before = tree_fingerprint(ROOT)
summary = {
    "run_id": run_id, "mode": "ci" if args.ci else "full",
    "summary_phase": "checks-complete",
    "status": "PASS", "checks": [], "completion_facets": [],
    "check_status": "NOT_RUN",
    "started_utc": started_at.isoformat(), "tree_sha256_before": tree_identity,
    "tree_sha256_after": None, "git_revision": git_metadata(ROOT)[0],
    "git_status": git_metadata(ROOT)[1],
    "tree_fingerprint_errors_before": fingerprint_errors_before,
    "platform": platform.platform(), "architecture": platform.machine(),
    "tree_exclusions": sorted([".git", ".build", "artifacts", "PLAN.md", "PROGRESS.md", "docs/acceptance-index.csv", "__pycache__"]),
}
try:
    summary["git_revision"] = subprocess.check_output(
        ["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, stderr=subprocess.DEVNULL,
        text=True).strip()
except Exception:
    pass
requirement_check_names = {
    "bootstrap": ("bootstrap", "V01-BOOTSTRAP-PREFLIGHT"),
    "verification-self-test": ("verification-harness", "V01-VERIFICATION-HARNESS"),
    "lint": ("lint", "V02-STATIC-FOUNDATION"),
    "architecture-check": ("architecture", "V02-ARCHITECTURE-PROBE"),
    "build-debug": ("debug-build", "V02-DEBUG-BUILD"),
    "build-release": ("release-build", "V02-RELEASE-BUILD"),
    "e2e-host-package": ("e2e-test-host-package", "V05-TEST-HOST-PACKAGE"),
    "e2e-harness-contract": ("e2e-harness-contract", "V05-LOCAL-HARNESS-CONTRACT"),
    "test": ("unit-property-coverage", "V03"),
    "integration-test": ("storage-contracts", "V04-I05-LOCAL-STORAGE"),
    "packaging-config-test": ("update-config-preflight", "V04-I08-UPDATE-CONFIG-PREFLIGHT"),
    "presentation-test": ("preview-revision", "V04-I03-PRESENTATION-REVISION"),
    "cli-smoke-test": ("cli-safe-commands", "V04-I06-CLI-SAFE-PREFLIGHT"),
    "mutation-lock-test": ("mutation-lock-process", "V08-MUTATION-LOCK-PROCESS"),
    "diagnostic-test": ("thread-sanitizer", "V08-THREAD-SANITIZER"),
    "package-local-check": ("release-local-artifacts", "V09-LOCAL-PACKAGE"),
    "release-check": ("release-materials", "V09-MATERIALS-PREFLIGHT"),
    "ui-test": ("native-ui", "V06"),
    "snapshot-preflight": ("ui-snapshot-preflight", "V06-OFFSCREEN-SNAPSHOT-PREFLIGHT"),
    "snapshot-baseline": ("snapshot-baseline", "V06-LOCAL-SNAPSHOT-BASELINE"),
    "performance-matrix": ("performance-matrix", "M7-LOCAL-PERFORMANCE-MATRIX-PREFLIGHT"),
    "e2e": ("cross-app-e2e", "V05"),
    "benchmark": ("performance-benchmark", "V07"),
}
for target in checks:
    started_check = dt.datetime.now(dt.timezone.utc)
    artifacts_before = set(ARTIFACTS.rglob("result.json"))
    wall_start = time.monotonic()
    print(f"\n=== make {target} ===", flush=True)
    result = subprocess.run(["make", target], cwd=ROOT)
    duration = time.monotonic() - wall_start
    tree_after_check, fingerprint_errors_after = tree_fingerprint(ROOT)
    status = "FAIL"
    fresh_records = sorted(set(ARTIFACTS.rglob("result.json")) - artifacts_before)
    records = []
    for path in fresh_records:
        try:
            record = json.loads(path.read_text(encoding="utf-8"))
            records.append({"path": str(path.relative_to(ROOT)), **record})
        except (OSError, json.JSONDecodeError):
            continue
    if target == "integration-test":
        expected_records = {
            ("configuration-lock-process", "V04-I05-CONFIGURATION-LOCK"),
            ("storage-contracts", "V04-I05-LOCAL-STORAGE"),
        }
    else:
        check_name, requirement_name = requirement_check_names[target]
        expected_records = {(check_name, requirement_name)}
    exact_records = [
        record for record in records
        if (record.get("check"), record.get("requirement")) in expected_records
    ]
    complete_record_set = {
        (record.get("check"), record.get("requirement")) for record in exact_records
    } == expected_records
    tree_unchanged = (
        tree_after_check == tree_identity
        and not fingerprint_errors_after
        and not fingerprint_errors_before
    )
    if complete_record_set and len(exact_records) == len(expected_records) and tree_unchanged:
        if all(record.get("tree_identity") == tree_identity for record in exact_records):
            record_statuses = {record.get("status") for record in exact_records}
            if result.returncode == 0 and record_statuses == {"PASS"}:
                status = "PASS"
            elif result.returncode in {2, 10, 11} and record_statuses and record_statuses <= {"PASS", "BLOCKED", "NOT_RUN"}:
                if "BLOCKED" in record_statuses:
                    status = "BLOCKED"
                elif "NOT_RUN" in record_statuses:
                    status = "NOT_RUN"
    check_record = {
        "target": target, "status": status, "exit_code": result.returncode,
        "started_utc": started_check.isoformat(), "duration_seconds": round(duration, 6),
        "tree_sha256": tree_after_check,
        "tree_sha256_before": tree_identity, "tree_sha256_after": tree_after_check,
        "evidence": [record["path"] for record in exact_records],
        "tree_fingerprint_errors": fingerprint_errors_after,
        "records": exact_records,
    }
    report_types = {"ui-test": "ui", "e2e": "e2e", "benchmark": "benchmark"}
    if target in report_types:
        try:
            check_record = promote_contract_report(
                check_record, exact_records, expected_type=report_types[target],
                tree_identity=tree_identity)
        except ContractReportError as error:
            status = "FAIL"
            check_record["status"] = status
            check_record["contract_report_error"] = str(error)
    summary["checks"].append(check_record)
    if not tree_unchanged:
        print("Verification stopped because project inputs changed during the full run.")
        break
summary["finished_utc"] = dt.datetime.now(dt.timezone.utc).isoformat()
summary["tree_sha256_after"], fingerprint_errors_after = tree_fingerprint(ROOT)
summary["tree_fingerprint_errors_after"] = fingerprint_errors_after
def strongest_status(statuses: list[str]) -> str:
    for value in ("FAIL", "BLOCKED", "NOT_RUN"):
        if value in statuses:
            return value
    return "PASS"

if summary["tree_sha256_after"] != tree_identity or fingerprint_errors_after or fingerprint_errors_before:
    summary["check_status"] = "FAIL"
else:
    statuses = {check["status"] for check in summary["checks"]}
    summary["check_status"] = strongest_status(list(statuses))
summary["status"] = summary["check_status"]
output = ROOT / "artifacts" / run_id; output.mkdir(parents=True, exist_ok=False)
summary_path = output / "summary.json"
from acceptance_index import completion_facets_from_checks
summary["completion_facets"] = completion_facets_from_checks(
    {check["target"]: check for check in summary["checks"]},
    summary_path.relative_to(ROOT).as_posix(),
    root=ROOT,
)
summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
try:
    from acceptance_index import overall_completion_status, sync_index

    if args.ci:
        index_path = output / "acceptance-index.csv"
        shutil.copyfile(ROOT / "docs/acceptance-index.csv", index_path)
    else:
        index_path = ROOT / "docs/acceptance-index.csv"
    index_display_path = index_path.relative_to(ROOT).as_posix()
    index_errors = sync_index(ROOT, summary_path, index_path)
    if index_errors:
        summary["status"] = "FAIL"
        summary["acceptance_index"] = {
            "status": "FAIL", "path": index_display_path,
            "errors": index_errors,
        }
        summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    else:
        summary["acceptance_index"] = {
            "status": "PASS", "path": index_display_path,
            "errors": [],
        }
        if args.ci:
            # CI stores a run-scoped index and does not report final completion levels.
            summary["status"] = summary["check_status"]
            summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        else:
            try:
                import csv
                from acceptance_index import completion_status_from_rows

                with index_path.open(encoding="utf-8", newline="") as index_file:
                    index_rows = list(csv.DictReader(index_file))
                summary["completion_status"] = completion_status_from_rows(
                    [row for row in index_rows if row.get("item") != "V10"]
                )
                summary["summary_phase"] = "final"
                summary["status"] = overall_completion_status(
                    summary["check_status"], summary["completion_status"],
                )
                summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
                final_index_errors = sync_index(ROOT, summary_path, index_path)
                if final_index_errors:
                    summary["status"] = "FAIL"
                    summary["acceptance_index"] = {
                        "status": "FAIL", "path": index_display_path,
                        "errors": final_index_errors,
                    }
            except Exception as error:
                summary["status"] = "FAIL"
                summary["acceptance_index"] = {
                    "status": "FAIL", "path": index_display_path,
                    "errors": [f"{type(error).__name__}: {error}"],
                }
except Exception as error:
    summary["status"] = "FAIL"
    summary["acceptance_index"] = {
        "status": "FAIL", "path": "docs/acceptance-index.csv" if not args.ci else "artifacts/" + run_id + "/acceptance-index.csv",
        "errors": [f"{type(error).__name__}: {error}"],
    }
summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
print(json.dumps(summary, indent=2))
print(f"Verification summary: artifacts/{run_id}/summary.json")
raise SystemExit(0 if summary["status"] == "PASS" else 1)

#!/usr/bin/env python3
from __future__ import annotations
import argparse, datetime as dt, json, pathlib, platform, subprocess, sys, time
import re
import os
from verification_support import artifact_manifest, git_metadata, tree_fingerprint
from contract_report import ContractReportError, normalize_report_evidence, read_contract_report
ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts"
LOCAL_PATH = re.compile(
    r"(?<![A-Za-z0-9:/])/(?:Applications|Library|System|Users|private|var|tmp|Volumes|opt|usr|bin|sbin|dev|home|root|nix|cores|Network|etc|workspace|workspaces|github|runner|mnt|media|srv|data|source|repo|repos|build)(?:/[^,;:\r\n\"'<>)]*)?"
)
FILE_URI = re.compile(r"file://(?:localhost)?/[^,;:\r\n\"'<>)]*", re.IGNORECASE)
HOME_PATH = re.compile(r"\$HOME(?:/[^,;:\r\n\"'<>)]*)?")
PROJECT_PATH = re.compile(r"\$PROJECT(?:/[^,;:\r\n\"'<>)]*)?")

def redact(text: str) -> str:
    text = text.replace(str(pathlib.Path.home()), "$HOME")
    text = text.replace(str(ROOT), "$PROJECT")
    text = FILE_URI.sub("$LOCAL_FILE_URL", text)
    text = HOME_PATH.sub("$HOME", text)
    text = PROJECT_PATH.sub("$PROJECT", text)
    return LOCAL_PATH.sub("$LOCAL_PATH", text)


def _redact_report_strings(value):
    if isinstance(value, str):
        return redact(value)
    if isinstance(value, list):
        return [_redact_report_strings(item) for item in value]
    if isinstance(value, dict):
        return {
            redact(key) if isinstance(key, str) else key: _redact_report_strings(item)
            for key, item in value.items()
        }
    return value


def _expected_report_type(name: str) -> str | None:
    return {
        "native-ui": "ui",
        "cross-app-e2e": "e2e",
        "verification-test-contract-e2e": "e2e",
        "performance-benchmark": "benchmark",
    }.get(name)


def _bind_scenario_evidence(report: dict, out_dir: pathlib.Path, tree_before: str, tree_after: str) -> dict:
    if report.get("report_type") not in {"e2e", "benchmark"}:
        return report
    bound = dict(report)
    scenarios = {}
    evidence_dir = out_dir / "scenario-evidence"
    evidence_dir.mkdir(exist_ok=True)
    for scenario_id, raw_scenario in report["scenario_results"].items():
        scenario = dict(raw_scenario)
        source_evidence = scenario.get("evidence", [])
        if not isinstance(source_evidence, list):
            raise ContractReportError(f"{scenario_id} has malformed source evidence")
        record = {
            "record_type": "scenario-contract-evidence", "scenario_id": scenario_id,
            "status": scenario.get("status"), "source_evidence": source_evidence,
            "reason_code": scenario.get("reason_code"),
            "environment": scenario.get("environment"),
            "observations": scenario.get("observations"),
            "metrics": scenario.get("metrics"),
            "run_context": scenario.get("run_context"),
            "tree_identity": tree_before, "tree_sha256_before": tree_before,
            "tree_sha256_after": tree_after,
        }
        record_path = evidence_dir / f"{scenario_id}.json"
        safe_record = _redact_report_strings(record)
        record_path.write_text(json.dumps(safe_record, indent=2) + "\n", encoding="utf-8")
        scenario["source_evidence"] = source_evidence
        scenario["evidence"] = [record_path.relative_to(ROOT).as_posix()]
        scenarios[scenario_id] = scenario
    bound["scenario_results"] = scenarios
    return bound

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--requirement", required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--synthetic-test-fixture", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.synthetic_test_fixture and not args.requirement.startswith("TEST-"):
        parser.error("--synthetic-test-fixture is reserved for TEST-* requirements")
    command = args.command[1:] if args.command and args.command[0] == "--" else args.command
    if not command:
        parser.error("a command is required")
    run_started = dt.datetime.now(dt.timezone.utc)
    run_id = run_started.strftime("%Y%m%dT%H%M%S.%fZ") + "-" + args.name.replace("/", "-")
    out_dir = ARTIFACTS / run_id
    out_dir.mkdir(parents=True, exist_ok=False)
    tree_before, fingerprint_errors_before = tree_fingerprint(ROOT)
    start = time.monotonic()
    environment = dict(os.environ)
    environment["PANESKETCH_EVIDENCE_DIR"] = str(out_dir)
    try:
        result = subprocess.run(
            command, cwd=ROOT, env=environment, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=float(os.environ.get("PANESKETCH_CHECK_TIMEOUT", "1800")))
        returncode = result.returncode
        stdout = result.stdout
        timed_out = False
    except subprocess.TimeoutExpired as error:
        returncode = 124
        stdout = error.stdout or ""
        if isinstance(stdout, bytes):
            stdout = stdout.decode("utf-8", errors="replace")
        stdout += "\nVerification command timed out. Partial output was preserved.\n"
        timed_out = True
    duration = time.monotonic() - start
    output = redact(stdout)
    tree_after, fingerprint_errors_after = tree_fingerprint(ROOT)
    status = "FAIL" if timed_out else {0: "PASS", 10: "BLOCKED", 11: "NOT_RUN"}.get(returncode, "FAIL")
    if tree_after != tree_before or fingerprint_errors_before or fingerprint_errors_after:
        status = "FAIL"
        output += "\nEvidence invalidated: project inputs changed or could not be fingerprinted.\n"
    contract_report = None
    report_path = out_dir / "contract-report.json"
    expected_type = _expected_report_type(args.name)
    if expected_type is not None and not report_path.exists():
        status = "FAIL"
        output += f"\nMissing required structured {expected_type} contract report.\n"
    if report_path.exists():
        try:
            if expected_type is None:
                raise ContractReportError("this check is not allowed to produce a contract report")
            contract_report = read_contract_report(report_path, expected_type=expected_type)
            contract_report = normalize_report_evidence(
                contract_report, evidence_directory=out_dir, project_root=ROOT)
            contract_report = _bind_scenario_evidence(
                contract_report, out_dir, tree_before, tree_after)
            contract_report = _redact_report_strings(contract_report)
            if contract_report.get("status") != status:
                raise ContractReportError("contract report status disagrees with command exit status")
            report_path.write_text(json.dumps(contract_report, indent=2) + "\n", encoding="utf-8")
        except ContractReportError as error:
            status = "FAIL"
            output += f"\nInvalid structured contract report: {error}.\n"
            contract_report = None
    (out_dir / "output.log").write_text(output, encoding="utf-8")
    record = {
        "requirement": args.requirement, "check": args.name, "status": status,
        "expected": "Command exits 0 and produces its specified evidence",
        "actual": f"exit={returncode}", "command": _redact_report_strings(command),
        "started_utc": run_started.isoformat(), "duration_seconds": round(duration, 6),
        "evidence": str((out_dir / "output.log").relative_to(ROOT)),
        "git_revision": git_metadata(ROOT)[0],
        "git_status": git_metadata(ROOT)[1],
        "tree_sha256_before": tree_before, "tree_sha256_after": tree_after,
        "tree_identity": tree_before,
        "tree_fingerprint_errors_before": fingerprint_errors_before,
        "tree_fingerprint_errors_after": fingerprint_errors_after,
        "tree_exclusions": sorted([".git", ".build", "artifacts", "PLAN.md", "PROGRESS.md", "docs/acceptance-index.csv", "__pycache__"]),
        "platform": platform.platform(),
        "architecture": platform.machine(), "exit_code": returncode,
        "artifacts": artifact_manifest(out_dir),
    }
    if args.synthetic_test_fixture:
        record["synthetic_test_fixture"] = True
    if contract_report is not None:
        record["contract_report"] = contract_report
    (out_dir / "result.json").write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    sys.stdout.write(output)
    print(f"[{status}] {args.requirement} {args.name} ({duration:.3f}s) · evidence {record['evidence']}")
    if status == "FAIL":
        return 1
    return returncode if (
        tree_after == tree_before and not fingerprint_errors_before and not fingerprint_errors_after
    ) else 1

if __name__ == "__main__":
    raise SystemExit(main())

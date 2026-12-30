#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import json
import os
import pathlib
import platform

ROOT = pathlib.Path(__file__).resolve().parents[1]
REASON_CODE = "fixed-release-performance-harness-unavailable"


def report_payload() -> dict[str, object]:
    scenarios = {
        f"B{number:02}": {
            "scenario_id": f"B{number:02}",
            "status": "NOT_RUN",
            "reason_code": REASON_CODE,
            "evidence": [],
            "environment": {
                "runner_stage": "read-only-preflight",
                "release_harness_available": False,
            },
            "observations": {},
        }
        for number in range(1, 9)
    }
    return {
        "schema_version": 1,
        "report_type": "benchmark",
        "status": "NOT_RUN",
        "started_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "host_platform": {
            "system": platform.system(),
            "release": platform.release(),
            "architecture": platform.machine(),
        },
        "reason_code": REASON_CODE,
        "measurements_started": False,
        "scenario_results": scenarios,
    }


def write_report() -> pathlib.Path:
    evidence_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not evidence_value:
        raise OSError("PANESKETCH_EVIDENCE_DIR is missing")
    evidence_directory = pathlib.Path(evidence_value)
    if evidence_directory.is_symlink() or not evidence_directory.is_dir():
        raise OSError("benchmark evidence directory is unavailable or linked")
    report_path = evidence_directory / "contract-report.json"
    descriptor = os.open(report_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as output:
        json.dump(report_payload(), output, indent=2)
        output.write("\n")
        output.flush()
        os.fsync(output.fileno())
    return report_path


def main() -> int:
    print(f"Host platform: {platform.system()} {platform.release()} ({platform.machine()})")
    print(
        "NOT_RUN: no independent AX observer, signposted Release harness, 30-run startup "
        "sample, per-scenario 100-run sample or 10-minute hang trace exists yet.")
    print("No performance numbers are inferred from unit-test timing.")
    try:
        report = write_report()
    except OSError as error:
        print(f"FAIL: unable to write structured performance status: {error}")
        return 1
    print(f"Structured benchmark status: {report.relative_to(ROOT).as_posix()}")
    return 11


if __name__ == "__main__":
    raise SystemExit(main())

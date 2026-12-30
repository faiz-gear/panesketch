#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import json
import os
import pathlib
import platform

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCENARIO_IDS = tuple(f"E{number:02}" for number in range(1, 13))
REQUIRED_FILES = (
    ROOT / "Sources/WindowTestHost/main.swift",
    ROOT / "Sources/PaneSketchInfrastructure/MacAccessibilityWindowAccess.swift",
)


def blocked_report(*, attestation_present: bool) -> dict[str, object]:
    reason = "e2e_orchestration_not_implemented"
    if not attestation_present:
        reason = "isolated_disposable_session_attestation_missing"
    blocked_reasons = ["e2e_orchestration_not_implemented"]
    if not attestation_present:
        blocked_reasons.insert(0, "isolated_disposable_session_attestation_missing")
    scenarios = {
        identifier: {
            "scenario_id": identifier,
            "status": "BLOCKED",
            "reason_code": reason,
            "evidence": [],
            "environment": {
                "isolation_attestation": "supplied_but_not_validated"
                if attestation_present else "missing",
                "runner_stage": "read-only-preflight",
                "ui_actions_performed": False,
                "independent_observation_started": False,
            },
            "observations": {},
        }
        for identifier in SCENARIO_IDS
    }
    return {
        "schema_version": 1,
        "report_type": "e2e",
        "status": "BLOCKED",
        "started_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "source_tree_validation": "deferred-to-check-runner",
        "host_platform": {
            "system": platform.system(),
            "release": platform.release(),
            "architecture": platform.machine(),
        },
        "safety": {
            "product_or_test_host_processes_launched": False,
            "windows_inspected": False,
            "input_events_sent": False,
            "existing_product_or_test_host_processes_terminated": False,
            "accessibility_prompts_requested": False,
        },
        "blocked_reason_code": reason,
        "blocked_reason_codes": blocked_reasons,
        "local_harness_capabilities": {
            "scenario_orchestration": "NOT_IMPLEMENTED",
            "host_control_protocol": "IMPLEMENTED_NOT_CONNECTED_TO_RUNNER",
            "public_key_lease_verifier": "IMPLEMENTED_TESTED_ISSUER_AND_KEY_PIN_MISSING",
            "live_session_permission_adapter": "NOT_IMPLEMENTED",
            "independent_frame_assertion_validator": "IMPLEMENTED_TESTED_OBSERVER_PROCESS_MISSING",
            "independent_frame_observer": "NOT_IMPLEMENTED",
            "injected_scenario_runner": "IMPLEMENTED_SYNTHETIC_ONLY",
            "owned_resource_cleanup": "IMPLEMENTED_SYNTHETIC_ONLY_OS_ADAPTERS_MISSING",
            "redacted_evidence_capture": "IMPLEMENTED_PRIVATE_SYNTHETIC_WRITER_OS_RUNNER_INTEGRATION_MISSING",
        },
        "scenario_results": scenarios,
    }


def checked_evidence_directory(value: str | None) -> pathlib.Path:
    if not isinstance(value, str) or not value:
        raise OSError("PANESKETCH_EVIDENCE_DIR is missing")
    candidate = pathlib.Path(os.path.abspath(value))
    artifacts = pathlib.Path(os.path.abspath(ROOT / "artifacts"))
    if artifacts.is_symlink():
        raise OSError("project artifacts directory is a symbolic link")
    if not artifacts.is_dir():
        raise OSError("project artifacts directory is unavailable")
    try:
        candidate.relative_to(artifacts)
    except ValueError as error:
        raise OSError("evidence directory is outside project artifacts") from error
    current = candidate
    while current != artifacts:
        if current.is_symlink():
            raise OSError("evidence directory contains a symbolic link")
        current = current.parent
    if not candidate.is_dir():
        raise OSError("evidence directory is missing")
    resolved_artifacts = artifacts.resolve(strict=True)
    resolved_candidate = candidate.resolve(strict=True)
    try:
        resolved_candidate.relative_to(resolved_artifacts)
    except ValueError as error:
        raise OSError("evidence directory resolves outside project artifacts") from error
    return resolved_candidate


def write_report(evidence_directory: pathlib.Path, report: dict[str, object]) -> pathlib.Path:
    target = evidence_directory / "contract-report.json"
    payload = json.dumps(report, ensure_ascii=False, indent=2).encode("utf-8") + b"\n"
    descriptor = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        output_file = os.fdopen(descriptor, "wb")
        descriptor = -1
        with output_file as output:
            output.write(payload)
            output.flush()
            os.fsync(output.fileno())
    except BaseException:
        if descriptor >= 0:
            try:
                os.close(descriptor)
            except OSError:
                pass
        raise
    return target


def main() -> int:
    try:
        evidence_directory = checked_evidence_directory(
            os.environ.get("PANESKETCH_EVIDENCE_DIR"))
    except OSError as error:
        print(f"FAIL: unable to safely write V05 preflight evidence: {error}")
        return 1

    missing = [path for path in REQUIRED_FILES if not path.is_file() or path.is_symlink()]
    if missing:
        missing_names = ", ".join(path.relative_to(ROOT).as_posix() for path in missing)
        print(f"FAIL: controlled host or AX adapter is missing: {missing_names}")
        return 1

    attestation_present = bool(os.environ.get("PANESKETCH_E2E_ISOLATION_ATTESTATION"))
    report = blocked_report(attestation_present=attestation_present)
    report_path = write_report(evidence_directory, report)
    print(f"Host platform: {platform.system()} {platform.release()} ({platform.machine()})")
    print("Safety gate: no app was launched, no windows were inspected, and no input was sent.")
    print(f"BLOCKED: {report['blocked_reason_code']}")
    if attestation_present:
        print("The supplied isolation attestation was not read or validated.")
    else:
        print("No isolated disposable-session attestation was supplied.")
    print("The full E01-E12 orchestration and independent readback are not implemented.")
    print(f"Structured V05 report: {report_path.relative_to(ROOT).as_posix()}")
    return 10


if __name__ == "__main__":
    raise SystemExit(main())

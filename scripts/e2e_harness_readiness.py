#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import pathlib

from criterion_report import write_criterion_results
from e2e import checked_evidence_directory
from verification_support import tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
CRITERION_ID = "V05.local.e2e-harness-orchestration-control-observation-cleanup-evidence"
MISSING_LOCAL_COMPONENTS = (
    "complete E01-E12 scenario orchestration and scenario-specific assertions",
    "independent lease issuer and a production-pinned verification key",
    "trusted source-tree and launch-artifact manifest digest provider",
    "live audit-session, permission and display-inventory runtime adapter",
    "controlled child-process adapter with authenticated pipes and code-identity verification",
    "live process adapter that copies validated config bytes into a private child-owned directory",
    "real input adapter rechecking the lease before every input event",
    "independent Accessibility observer process bound to target PID and fixture identity",
    "bounded cancellation-safe ports and confirmed owned-resource cleanup integration",
    "integration of real observations, source identity, and the redacted evidence writer",
    "live composition wiring the one-shot registry to trusted lease issuance and real adapters",
)


def write_readiness_report() -> pathlib.Path:
    evidence_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not evidence_value:
        raise OSError("PANESKETCH_EVIDENCE_DIR is required")
    evidence_directory = checked_evidence_directory(evidence_value)
    source_tree, errors = tree_fingerprint(ROOT)
    if errors:
        raise OSError("project tree cannot be fingerprinted")
    report = {
        "record_type": "panesketch-e2e-harness-readiness",
        "schema_version": 1,
        "source_tree_sha256": source_tree,
        "status": "BLOCKED",
        "criterion_id": CRITERION_ID,
        "local_harness_status": "BLOCKED",
        "missing_local_components": list(MISSING_LOCAL_COMPONENTS),
        "implemented_foundations": {
            "strict_host_control_message_schema": "IMPLEMENTED_UNIT_TESTED",
            "host_requires_run_id_and_nonce_at_startup": "IMPLEMENTED_COMPILE_VERIFIED",
            "host_reply_excludes_observed_geometry": "IMPLEMENTED_UNIT_TESTED",
            "p256_public_key_lease_verifier": "IMPLEMENTED_UNIT_TESTED",
            "independent_ax_frame_assertion_validator": "IMPLEMENTED_UNIT_TESTED",
            "injected_scenario_orchestration": "IMPLEMENTED_SYNTHETIC_ONLY",
            "cancellation_and_failure_cleanup_order": "IMPLEMENTED_SYNTHETIC_ONLY",
            "execution_plan_digest_lease_binding": "IMPLEMENTED_UNIT_TESTED",
            "cross_process_single_use_run_and_nonce_registry": "IMPLEMENTED_UNIT_TESTED",
            "registry_wired_to_real_lease_and_adapters": "NOT_IMPLEMENTED",
            "bounded_execution_plan_encoding": "IMPLEMENTED_UNIT_TESTED",
            "run_scoped_configuration_path_validation": "IMPLEMENTED_NOFOLLOW_READER_UNIT_TESTED_LIVE_LAUNCH_WIRING_MISSING",
            "duplicate_fixture_preflight": "IMPLEMENTED_UNIT_TESTED",
            "controller_issued_opaque_process_handle": "CONTRACT_AND_FAKE_REGISTRY_TESTED",
            "cleanup_wait_timeout": "SOFT_TIMEOUT_ONLY_ADAPTER_COMPLETION_UNPROVEN",
            "per_event_authorization_callback": "IMPLEMENTED_PORT_CONTRACT_TESTED",
            "stable_redacted_failure_codes": "IMPLEMENTED_UNIT_TESTED",
            "secure_lease_file_reader": "IMPLEMENTED_UNIT_TESTED",
            "nonblocking_fifo_lease_rejection": "IMPLEMENTED_UNIT_TESTED",
            "atomic_exclusive_private_redacted_report_writer": "IMPLEMENTED_UNIT_TESTED",
            "evidence_step_status_and_final_report_invariants": "IMPLEMENTED_UNIT_TESTED",
            "evidence_writer_execution_plan_binding": "RUNNER_PROGRAM_BOUND_SYNTHETIC_ONLY",
            "real_file_writer_runner_cancellation_consistency": "IMPLEMENTED_INTEGRATION_TESTED",
            "lease_runtime_permission_fields": "CONTRACT_ONLY_NO_OS_ADAPTER",
        },
        "separate_real_environment_gates": [
            "disposable authorized macOS GUI session",
            "per-process Accessibility and input authorization",
            "physical display and operating-system test matrix",
        ],
        "safety": {
            "product_or_host_launched": False,
            "windows_inspected": False,
            "input_sent": False,
            "permissions_changed": False,
            "lease_loaded_or_issued": False,
            "host_package_alone_satisfies_harness": False,
        },
        "reason_code": "local_e2e_harness_not_implemented",
    }
    path = evidence_directory / "e2e-harness-readiness.json"
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as destination:
        json.dump(report, destination, indent=2)
        destination.write("\n")
    write_criterion_results({CRITERION_ID: "BLOCKED"})
    return path


def main() -> int:
    try:
        report_path = write_readiness_report()
    except (OSError, RuntimeError, ValueError) as error:
        print(f"FAIL: unable to record E2E harness readiness: {type(error).__name__}")
        return 1
    print(f"BLOCKED: local E2E harness implementation is incomplete ({CRITERION_ID}).")
    print(f"Readiness evidence: {report_path.relative_to(ROOT).as_posix()}")
    print("No product, test host or desktop process was launched.")
    return 10


if __name__ == "__main__":
    raise SystemExit(main())

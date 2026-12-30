#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import pathlib
import tempfile
from unittest import mock

import e2e
import e2e_harness_readiness
from acceptance_index import _scenario_status
from check_runner import _bind_scenario_evidence
from contract_report import promote_contract_report, read_contract_report
from verification_support import artifact_manifest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def test_blocked_report_marks_all_scenarios_without_claiming_observation() -> None:
    report = e2e.blocked_report(attestation_present=False)
    assert report["status"] == "BLOCKED"
    assert report["blocked_reason_codes"] == [
        "isolated_disposable_session_attestation_missing",
        "e2e_orchestration_not_implemented",
    ]
    assert report["local_harness_capabilities"]["host_control_protocol"] == "IMPLEMENTED_NOT_CONNECTED_TO_RUNNER"
    assert report["local_harness_capabilities"]["public_key_lease_verifier"] == "IMPLEMENTED_TESTED_ISSUER_AND_KEY_PIN_MISSING"
    assert report["local_harness_capabilities"]["independent_frame_assertion_validator"] == "IMPLEMENTED_TESTED_OBSERVER_PROCESS_MISSING"
    assert report["local_harness_capabilities"]["injected_scenario_runner"] == "IMPLEMENTED_SYNTHETIC_ONLY"
    assert report["local_harness_capabilities"]["redacted_evidence_capture"] == "IMPLEMENTED_PRIVATE_SYNTHETIC_WRITER_OS_RUNNER_INTEGRATION_MISSING"
    assert report["local_harness_capabilities"]["independent_frame_observer"] == "NOT_IMPLEMENTED"
    assert set(report["scenario_results"]) == set(e2e.SCENARIO_IDS)
    assert all(
        scenario["status"] == "BLOCKED"
        and scenario["evidence"] == []
        and scenario["observations"] == {}
        and scenario["environment"]["ui_actions_performed"] is False
        and scenario["environment"]["independent_observation_started"] is False
        for scenario in report["scenario_results"].values()
    )
    assert all(value is False for value in report["safety"].values())


def test_unvalidated_attestation_does_not_enable_runner() -> None:
    report = e2e.blocked_report(attestation_present=True)
    assert report["status"] == "BLOCKED"
    assert report["blocked_reason_code"] == "e2e_orchestration_not_implemented"
    assert report["blocked_reason_codes"] == ["e2e_orchestration_not_implemented"]
    assert all(
        scenario["environment"]["isolation_attestation"] == "supplied_but_not_validated"
        for scenario in report["scenario_results"].values()
    )


def test_evidence_directory_is_limited_to_regular_artifacts_descendants() -> None:
    artifacts = ROOT / "artifacts"
    with tempfile.TemporaryDirectory(prefix=".e2e-preflight-", dir=artifacts) as temporary:
        candidate = pathlib.Path(temporary)
        assert e2e.checked_evidence_directory(str(candidate)) == candidate.resolve()
        try:
            e2e.checked_evidence_directory(os.fspath(candidate / "missing"))
        except OSError as error:
            assert "missing" in str(error)
        else:
            raise AssertionError("a missing evidence directory was accepted")

        external_link = candidate / "outside-link"
        with tempfile.TemporaryDirectory() as external:
            external_link.symlink_to(external, target_is_directory=True)
            try:
                e2e.checked_evidence_directory(os.fspath(external_link))
            except OSError as error:
                assert "symbolic link" in str(error)
            else:
                raise AssertionError("a symlinked evidence directory was accepted")

    with tempfile.TemporaryDirectory() as outside:
        try:
            e2e.checked_evidence_directory(outside)
        except OSError as error:
            assert "outside project artifacts" in str(error)
        else:
            raise AssertionError("an external evidence directory was accepted")

    with tempfile.TemporaryDirectory(prefix=".e2e-preflight-root-") as temporary:
        fake_root = pathlib.Path(temporary) / "project"
        fake_root.mkdir()
        outside = pathlib.Path(temporary) / "outside"
        outside.mkdir()
        (fake_root / "artifacts").symlink_to(outside, target_is_directory=True)
        with mock.patch.object(e2e, "ROOT", fake_root):
            try:
                e2e.checked_evidence_directory(str(fake_root / "artifacts" / "run"))
            except OSError as error:
                assert "symbolic link" in str(error)
            else:
                raise AssertionError("a symlinked artifacts root was accepted")

    artifacts = ROOT / "artifacts"
    with tempfile.TemporaryDirectory(prefix=".e2e-preflight-parent-", dir=artifacts) as parent:
        with tempfile.TemporaryDirectory(prefix=".e2e-preflight-target-") as external:
            link = pathlib.Path(parent) / "linked-parent"
            link.symlink_to(external, target_is_directory=True)
            try:
                e2e.checked_evidence_directory(str(link / "child"))
            except OSError as error:
                assert "symbolic link" in str(error)
            else:
                raise AssertionError("a nested symlink ancestor was accepted")


def test_main_writes_blocked_contract_without_desktop_activity() -> None:
    artifacts = ROOT / "artifacts"
    with tempfile.TemporaryDirectory(prefix=".e2e-preflight-", dir=artifacts) as temporary:
        evidence_directory = pathlib.Path(temporary)
        with mock.patch.dict(os.environ, {"PANESKETCH_EVIDENCE_DIR": str(evidence_directory)}):
            os.environ.pop("PANESKETCH_E2E_ISOLATION_ATTESTATION", None)
            assert e2e.main() == 10

        report_path = evidence_directory / "contract-report.json"
        report = read_contract_report(report_path, expected_type="e2e")
        assert report["status"] == "BLOCKED"
        assert report["safety"]["product_or_test_host_processes_launched"] is False
        assert report["scenario_results"]["E01"]["status"] == "BLOCKED"
        assert report_path.stat().st_mode & 0o077 == 0
        try:
            e2e.write_report(evidence_directory, report)
        except FileExistsError:
            pass
        else:
            raise AssertionError("a pre-existing contract report was overwritten")

    with tempfile.TemporaryDirectory(prefix=".e2e-preflight-link-", dir=artifacts) as temporary:
        root = pathlib.Path(temporary)
        linked_directory = root / "evidence"
        linked_directory.mkdir()
        outside_sentinel = root / "outside-sentinel.txt"
        outside_sentinel.write_text("preserve", encoding="utf-8")
        linked_report = linked_directory / "contract-report.json"
        linked_report.symlink_to(outside_sentinel)
        try:
            e2e.write_report(linked_directory, report)
        except FileExistsError:
            pass
        else:
            raise AssertionError("a report symlink was accepted for writing")
        assert outside_sentinel.read_text(encoding="utf-8") == "preserve"


def test_local_harness_readiness_is_separate_from_real_scenario_status() -> None:
    with tempfile.TemporaryDirectory(prefix=".e2e-harness-readiness-", dir=ROOT / "artifacts") as temporary:
        evidence_directory = pathlib.Path(temporary)
        with mock.patch.dict(os.environ, {"PANESKETCH_EVIDENCE_DIR": str(evidence_directory)}):
            assert e2e_harness_readiness.main() == 10
        report = json.loads((evidence_directory / "e2e-harness-readiness.json").read_text(
            encoding="utf-8"))
        criterion_report = json.loads((evidence_directory / "criterion-results.json").read_text(
            encoding="utf-8"))
        assert report["status"] == "BLOCKED"
        assert report["safety"]["product_or_host_launched"] is False
        assert report["safety"]["input_sent"] is False
        assert report["safety"]["lease_loaded_or_issued"] is False
        assert report["safety"]["host_package_alone_satisfies_harness"] is False
        criterion = e2e_harness_readiness.CRITERION_ID
        assert criterion_report["criteria"][criterion]["status"] == "BLOCKED"
        assert len(report["missing_local_components"]) >= 5
        assert report["implemented_foundations"]["strict_host_control_message_schema"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["p256_public_key_lease_verifier"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["independent_ax_frame_assertion_validator"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["cancellation_and_failure_cleanup_order"] == "IMPLEMENTED_SYNTHETIC_ONLY"
        assert report["implemented_foundations"]["secure_lease_file_reader"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["bounded_execution_plan_encoding"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["duplicate_fixture_preflight"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["atomic_exclusive_private_redacted_report_writer"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["evidence_step_status_and_final_report_invariants"] == "IMPLEMENTED_UNIT_TESTED"
        assert report["implemented_foundations"]["evidence_writer_execution_plan_binding"] == "RUNNER_PROGRAM_BOUND_SYNTHETIC_ONLY"
        assert report["implemented_foundations"]["run_scoped_configuration_path_validation"] == "IMPLEMENTED_NOFOLLOW_READER_UNIT_TESTED_LIVE_LAUNCH_WIRING_MISSING"
        assert report["implemented_foundations"]["real_file_writer_runner_cancellation_consistency"] == "IMPLEMENTED_INTEGRATION_TESTED"
        assert report["separate_real_environment_gates"]


def test_blocked_scenarios_survive_contract_binding_and_acceptance_mapping() -> None:
    artifacts = ROOT / "artifacts"
    with tempfile.TemporaryDirectory(prefix=".e2e-acceptance-test-", dir=artifacts) as temporary:
        evidence_directory = pathlib.Path(temporary)
        tree_identity = "d" * 64
        report = e2e.blocked_report(attestation_present=False)
        contract_path = evidence_directory / "contract-report.json"
        contract_path.write_text(json.dumps(report), encoding="utf-8")
        bound_report = _bind_scenario_evidence(
            report, evidence_directory, tree_identity, tree_identity,
        )
        contract_path.write_text(json.dumps(bound_report), encoding="utf-8")
        record_path = evidence_directory / "result.json"
        relative_record_path = record_path.relative_to(ROOT).as_posix()
        record = {
            "path": relative_record_path,
            "status": "BLOCKED",
            "check": "cross-app-e2e",
            "tree_identity": tree_identity,
            "tree_sha256_before": tree_identity,
            "tree_sha256_after": tree_identity,
            "contract_report": bound_report,
            "artifacts": artifact_manifest(evidence_directory),
        }
        check = {
            "target": "e2e",
            "status": "BLOCKED",
            "tree_sha256": tree_identity,
            "records": [record],
        }
        promoted = promote_contract_report(
            check, [record], expected_type="e2e", tree_identity=tree_identity,
        )
        for identifier in e2e.SCENARIO_IDS:
            assert _scenario_status(
                identifier, [promoted], ["BLOCKED"], root=ROOT,
            ) == "BLOCKED", identifier

        omitted = dict(promoted)
        omitted["scenario_results"] = dict(promoted["scenario_results"])
        omitted["scenario_results"].pop("E12")
        assert _scenario_status("E12", [omitted], ["BLOCKED"], root=ROOT) == "NOT_RUN"

        invalid = dict(promoted)
        invalid["scenario_results"] = dict(promoted["scenario_results"])
        invalid_scenarios = dict(invalid["scenario_results"])
        invalid_scenarios["E01"] = dict(invalid_scenarios["E01"])
        invalid_scenarios["E01"]["environment"] = {
            **invalid_scenarios["E01"]["environment"],
            "runner_stage": "unverified",
        }
        invalid["scenario_results"] = invalid_scenarios
        assert _scenario_status("E01", [invalid], ["BLOCKED"], root=ROOT) == "FAIL"

        invalid_reason = dict(promoted)
        invalid_reason_scenarios = dict(promoted["scenario_results"])
        invalid_reason_scenarios["E01"] = dict(invalid_reason_scenarios["E01"])
        invalid_reason_scenarios["E01"]["reason_code"] = "different_reason"
        invalid_reason["scenario_results"] = invalid_reason_scenarios
        assert _scenario_status(
            "E01", [invalid_reason], ["BLOCKED"], root=ROOT,
        ) == "FAIL"

        synthetic = dict(promoted)
        synthetic["records"] = [{**record, "synthetic_test_fixture": True}]
        assert _scenario_status("E01", [synthetic], ["BLOCKED"], root=ROOT) == "NOT_RUN"


def main() -> None:
    test_blocked_report_marks_all_scenarios_without_claiming_observation()
    test_unvalidated_attestation_does_not_enable_runner()
    test_evidence_directory_is_limited_to_regular_artifacts_descendants()
    test_main_writes_blocked_contract_without_desktop_activity()
    test_local_harness_readiness_is_separate_from_real_scenario_status()
    test_blocked_scenarios_survive_contract_binding_and_acceptance_mapping()
    print("V05 read-only preflight safety and report tests passed")


if __name__ == "__main__":
    main()

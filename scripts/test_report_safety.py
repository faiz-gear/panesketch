#!/usr/bin/env python3
from __future__ import annotations

import contextlib
import io
import json
import pathlib
import sys
import tempfile
from unittest.mock import patch

import check_runner
from contract_report import (
    ContractReportError,
    normalize_report_evidence,
    read_contract_report,
)


def _expect_contract_error(path: pathlib.Path, payload: dict) -> None:
    path.write_text(json.dumps(payload), encoding="utf-8")
    try:
        read_contract_report(path, expected_type="e2e")
    except ContractReportError:
        return
    raise AssertionError("malformed contract report was accepted")


def _run_contract_status_mismatch(
    root: pathlib.Path, name: str, exit_code: int, report: dict | None,
) -> dict:
    artifacts = root / "artifacts"
    report_json = json.dumps(report)
    child = (
        "import json,os,pathlib,sys; "
        "out=pathlib.Path(os.environ['PANESKETCH_EVIDENCE_DIR']); "
        "report=json.loads(sys.argv[1]); "
        "[(out / evidence).parent.mkdir(parents=True,exist_ok=True) "
        "for scenario in (report or {}).get('scenario_results',{}).values() "
        "for evidence in scenario.get('evidence',[])]; "
        "[(out / evidence).write_text('{}') "
        "for scenario in (report or {}).get('scenario_results',{}).values() "
        "for evidence in scenario.get('evidence',[])]; "
        "((out/'contract-report.json').write_text(json.dumps(report)) "
        "if report is not None else None); "
        "raise SystemExit(int(sys.argv[2]))"
    )
    argv = [
        "check_runner.py", "--requirement", f"TEST-CONTRACT-STATUS-{name.upper()}",
        "--name", "cross-app-e2e", "--", sys.executable, "-c", child,
        report_json, str(exit_code),
    ]
    captured = io.StringIO()
    with (
        patch.object(check_runner, "ROOT", root),
        patch.object(check_runner, "ARTIFACTS", artifacts),
        patch.object(sys, "argv", argv),
        contextlib.redirect_stdout(captured),
    ):
        result = check_runner.main()
    assert result == 1, captured.getvalue()
    result_path = next(artifacts.rglob("result.json"))
    return json.loads(result_path.read_text(encoding="utf-8"))


def main() -> None:
    diagnostics = check_runner.redact(
        "/workspace/lyle/project/Sources/Window.swift:27: error: expected } after declaration"
    )
    assert "/workspace/" not in diagnostics
    assert diagnostics == "$LOCAL_PATH:27: error: expected } after declaration"

    spaced_path_diagnostics = check_runner.redact(
        "/Users/alice/Work/My Project/Sources/Window.swift:18: error: type mismatch"
    )
    assert "/Users/alice/" not in spaced_path_diagnostics
    assert spaced_path_diagnostics.endswith(":18: error: type mismatch")
    uri_diagnostics = check_runner.redact(
        "file:///Users/alice/My Project/file.swift:19: error: access denied"
    )
    assert "file:///Users/" not in uri_diagnostics
    assert uri_diagnostics.endswith(":19: error: access denied")
    assert check_runner.redact("https://example.com/path") == "https://example.com/path"

    with tempfile.TemporaryDirectory(prefix="panesketch-report-safety-") as temporary:
        root = pathlib.Path(temporary)
        out_dir = root / "run"
        out_dir.mkdir()
        missing_report_root = root / "missing-report"
        missing_report_artifacts = missing_report_root / "artifacts"
        missing_report_argv = [
            "check_runner.py", "--requirement", "TEST-MISSING-REPORT",
            "--name", "cross-app-e2e", "--", sys.executable, "-c", "pass",
        ]
        missing_report_capture = io.StringIO()
        with (
            patch.object(check_runner, "ROOT", missing_report_root),
            patch.object(check_runner, "ARTIFACTS", missing_report_artifacts),
            patch.object(sys, "argv", missing_report_argv),
            contextlib.redirect_stdout(missing_report_capture),
        ):
            assert check_runner.main() == 1, missing_report_capture.getvalue()
        missing_result = json.loads(next(missing_report_artifacts.rglob("result.json")).read_text())
        assert missing_result["status"] == "FAIL"
        assert "Missing required structured e2e contract report" in (
            next(missing_report_artifacts.rglob("output.log")).read_text())
        blocked_report = {
            "schema_version": 1,
            "report_type": "e2e",
            "status": "BLOCKED",
            "scenario_results": {
                "E01": {"scenario_id": "E01", "status": "BLOCKED"},
            },
        }
        for exit_code, report, label in (
            (0, blocked_report, "pass-exit-blocked-report"),
            (10, None, "blocked-exit-missing-report"),
            (11, blocked_report, "not-run-exit-blocked-report"),
        ):
            mismatch = _run_contract_status_mismatch(
                root / label, label, exit_code, report,
            )
            assert mismatch["status"] == "FAIL", (label, mismatch)

        passing_scenarios = {
            f"E{number:02}": {
                "scenario_id": f"E{number:02}",
                "status": "PASS",
                "evidence": [f"scenario-{number:02}.json"],
                "environment": {"machine": "controlled-test-fixture"},
                "observations": {"fixture": "report status mismatch test"},
            }
            for number in range(1, 13)
        }
        passing_report = {
            "schema_version": 1,
            "report_type": "e2e",
            "status": "PASS",
            "scenario_results": passing_scenarios,
        }
        mismatch = _run_contract_status_mismatch(
            root / "blocked-exit-pass-report", "blocked-exit-pass-report",
            10, passing_report,
        )
        assert mismatch["status"] == "FAIL"
        report = {
            "report_type": "e2e",
            "scenario_results": {
                "E01": {
                    "status": "NOT_RUN",
                    "evidence": ["/workspace/private/evidence.json"],
                    "environment": {"test_host": "/workspace/private-host"},
                    "observations": {
                        "note": "/Users/alice/Secrets/token.txt:4: error: denied",
                    },
                    "metrics": {"trace": "file:///Users/alice/trace.json"},
                },
            },
        }
        with patch.object(check_runner, "ROOT", root):
            check_runner._bind_scenario_evidence(report, out_dir, "a" * 64, "a" * 64)
        wrapper_path = out_dir / "scenario-evidence/E01.json"
        wrapper_text = wrapper_path.read_text(encoding="utf-8")
        assert "/workspace/" not in wrapper_text
        assert "/Users/alice/" not in wrapper_text
        assert "file:///Users/" not in wrapper_text
        assert "$LOCAL_PATH:4: error: denied" in wrapper_text
        assert "$LOCAL_PATH" in wrapper_text
        assert "/Users/alice/Secrets/token.txt" not in wrapper_text
        redacted_keys = check_runner._redact_report_strings({"/Users/alice/private-key": "safe"})
        assert next(iter(redacted_keys)) == "$LOCAL_PATH"

        command_root = root / "command-runner"
        command_artifacts = command_root / "artifacts"
        command_argv = [
            "check_runner.py", "--requirement", "TEST-REDACTION",
            "--name", "redaction-test", "--", sys.executable,
            "-c", "pass", "/workspace/private/argument.txt",
        ]
        captured = io.StringIO()
        with (
            patch.object(check_runner, "ROOT", command_root),
            patch.object(check_runner, "ARTIFACTS", command_artifacts),
            patch.object(sys, "argv", command_argv),
            contextlib.redirect_stdout(captured),
        ):
            assert check_runner.main() == 0, captured.getvalue()
        result_path = next(command_artifacts.rglob("result.json"))
        result = json.loads(result_path.read_text(encoding="utf-8"))
        assert "/workspace/" not in json.dumps(result["command"])
        assert "$LOCAL_PATH" in result["command"][-1]

        persisted_report_directory = root / "persisted-report"
        persisted_report_artifacts = persisted_report_directory / "artifacts"
        persisted_child = (
            "import json,os,pathlib; "
            "out=pathlib.Path(os.environ['PANESKETCH_EVIDENCE_DIR']); "
            "(out/'E01.json').write_text('{}'); "
            "(out/'contract-report.json').write_text(json.dumps({"
            "'schema_version':1,'report_type':'e2e','status':'BLOCKED',"
            "'scenario_results':{'E01':{'status':'BLOCKED',"
            "'environment':{'host':'/Users/alice/private-machine'},"
            "'observations':{'/workspace/private-note':'safe'},"
            "'run_context':{'session_id':'session-e01','observer_method':'independent host'},"
            "'evidence':['E01.json']}}})); raise SystemExit(10)"
        )
        persisted_argv = [
            "check_runner.py", "--requirement", "TEST-REPORT-REDACTION",
            "--name", "verification-test-contract-e2e", "--",
            sys.executable, "-c", persisted_child,
        ]
        persisted_capture = io.StringIO()
        with (
            patch.object(check_runner, "ROOT", root),
            patch.object(check_runner, "ARTIFACTS", persisted_report_artifacts),
            patch.object(sys, "argv", persisted_argv),
            contextlib.redirect_stdout(persisted_capture),
        ):
            assert check_runner.main() == 10, persisted_capture.getvalue()
        persisted_result_path = next(persisted_report_artifacts.rglob("result.json"))
        persisted_raw_path = persisted_result_path.parent / "contract-report.json"
        persisted_json = json.loads(persisted_raw_path.read_text(encoding="utf-8"))
        assert "/Users/alice/" not in persisted_raw_path.read_text(encoding="utf-8")
        assert "/workspace/" not in persisted_raw_path.read_text(encoding="utf-8")
        assert "$LOCAL_PATH" in json.dumps(persisted_json)
        persisted_scenario = persisted_json["scenario_results"]["E01"]
        scenario_wrapper_path = persisted_result_path.parent / "scenario-evidence/E01.json"
        scenario_wrapper = json.loads(scenario_wrapper_path.read_text(encoding="utf-8"))
        assert persisted_scenario["run_context"] == scenario_wrapper["run_context"]
        assert persisted_scenario["run_context"]["session_id"] == "session-e01"

        malformed_path = root / "malformed-report.json"
        _expect_contract_error(malformed_path, {
            "schema_version": 1, "report_type": "e2e",
            "status": [], "scenario_results": {},
        })
        _expect_contract_error(malformed_path, {
            "schema_version": 1, "report_type": "e2e",
            "status": "NOT_RUN",
            "scenario_results": {"E01": {"status": {"invalid": True}}},
        })
        _expect_contract_error(malformed_path, {
            "schema_version": 1, "report_type": "e2e",
            "status": "NOT_RUN",
            "scenario_results": {"E01": {
                "status": "NOT_RUN", "scenario_id": ["E01"],
            }},
        })

        nul_path_report = {
            "schema_version": 1, "report_type": "e2e",
            "status": "NOT_RUN",
            "scenario_results": {"E01": {
                "status": "NOT_RUN", "evidence": ["bad\u0000path"],
            }},
        }
        try:
            normalize_report_evidence(
                nul_path_report, evidence_directory=out_dir, project_root=root,
            )
        except ContractReportError:
            pass
        else:
            raise AssertionError("NUL-containing report path was not classified as invalid")

    print(
        "PASS: persisted report and command paths are redacted, compiler diagnostics remain intact, "
        "and malformed structured report values are classified as contract errors"
    )


if __name__ == "__main__":
    main()

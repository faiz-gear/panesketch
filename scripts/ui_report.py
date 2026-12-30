#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import pathlib


def native_ui_not_run_payload() -> dict[str, object]:
    return {
        "schema_version": 1,
        "report_type": "ui",
        "status": "NOT_RUN",
        "reason_code": "native-ui-task-and-accessibility-automation-unavailable",
        "full_contract_passed": False,
        "six_group_task_paths_passed": False,
        "bilingual_scheme_matrix_passed": False,
        "voiceover_passed": False,
        "accessibility_settings_passed": False,
        "independent_review_closed": False,
        "offscreen_snapshot_preflight": "PASS",
        "source_controlled_baseline_status": "NOT_RUN",
    }


def write_native_ui_not_run_report(evidence_directory: pathlib.Path) -> pathlib.Path:
    report_path = evidence_directory / "contract-report.json"
    descriptor = os.open(report_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as output:
        json.dump(native_ui_not_run_payload(), output, indent=2)
        output.write("\n")
        output.flush()
        os.fsync(output.fileno())
    return report_path

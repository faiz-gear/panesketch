#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import pathlib
import tempfile
from unittest import mock

import benchmark
from contract_report import read_contract_report
from ui_report import native_ui_not_run_payload, write_native_ui_not_run_report

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main() -> None:
    artifacts = ROOT / "artifacts"
    with tempfile.TemporaryDirectory(prefix=".runner-not-run-test-", dir=artifacts) as temporary:
        evidence_directory = pathlib.Path(temporary)
        ui_payload = native_ui_not_run_payload()
        assert ui_payload["status"] == "NOT_RUN"
        ui_path = write_native_ui_not_run_report(evidence_directory)
        ui_report = read_contract_report(ui_path, expected_type="ui")
        assert ui_report["offscreen_snapshot_preflight"] == "PASS"
        assert ui_report["voiceover_passed"] is False

    with tempfile.TemporaryDirectory(prefix=".runner-not-run-test-", dir=artifacts) as temporary:
        evidence_directory = pathlib.Path(temporary)
        with mock.patch.dict(os.environ, {"PANESKETCH_EVIDENCE_DIR": str(evidence_directory)}):
            benchmark_path = benchmark.write_report()
        benchmark_report = read_contract_report(benchmark_path, expected_type="benchmark")
        assert benchmark_report["status"] == "NOT_RUN"
        assert set(benchmark_report["scenario_results"]) == {
            f"B{number:02}" for number in range(1, 9)
        }
        assert all(
            scenario["status"] == "NOT_RUN"
            and scenario["evidence"] == []
            and scenario["observations"] == {}
            for scenario in benchmark_report["scenario_results"].values()
        )
        persisted = json.loads(benchmark_path.read_text(encoding="utf-8"))
        assert persisted["measurements_started"] is False

    print("Native UI and benchmark NOT_RUN contract reports validate independently")


if __name__ == "__main__":
    main()

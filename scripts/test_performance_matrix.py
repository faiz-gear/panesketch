#!/usr/bin/env python3
from __future__ import annotations

import copy
import json
import pathlib
import tempfile
import unittest

import performance_matrix as matrix


class PerformanceMatrixDefinitionsTests(unittest.TestCase):
    def test_exact_b01_b08_definitions_and_thresholds_are_present(self) -> None:
        matrix.validate_scenario_definitions()
        self.assertEqual(set(matrix.SCENARIOS), {f"B{number:02}" for number in range(1, 9)})
        self.assertEqual(matrix.SCENARIOS["B01"]["budget"]["value"], 1000)
        self.assertIn("separately", matrix.SCENARIOS["B01"]["first_authorization_reporting"].lower())
        self.assertEqual(matrix.SCENARIOS["B02"]["minimum_samples_per_variant"], 100)
        self.assertEqual(matrix.SCENARIOS["B03"]["budget"]["value"], 5)
        self.assertEqual(matrix.SCENARIOS["B03"]["minimum_samples"], 2)
        self.assertEqual(matrix.SCENARIOS["B04"]["duration_seconds"], 300)
        self.assertEqual(matrix.SCENARIOS["B04"]["budget"]["value"], 1.5)
        self.assertEqual(matrix.SCENARIOS["B04"]["equivalent_budget"]["value"], 0.5)
        self.assertEqual(matrix.SCENARIOS["B05"]["minimum_samples"], 300)
        self.assertEqual(matrix.SCENARIOS["B05"]["budget"]["value"], 80)
        self.assertEqual(matrix.SCENARIOS["B06"]["operation_count"], 500)
        self.assertEqual(matrix.SCENARIOS["B06"]["budget"]["value"], 5)
        self.assertEqual(matrix.SCENARIOS["B07"]["duration_seconds"], 600)
        self.assertEqual(matrix.SCENARIOS["B07"]["minimum_samples"], 600)
        self.assertEqual(matrix.SCENARIOS["B07"]["budget"]["threshold"], 250)
        self.assertEqual(matrix.SCENARIOS["B07"]["budget"]["value"], 0)
        self.assertEqual(matrix.SCENARIOS["B08"]["minimum_samples"], 1000)
        self.assertEqual(matrix.SCENARIOS["B08"]["budget"]["value"], 0)

    def test_definition_rejects_missing_scenario_or_invalid_b02_coverage(self) -> None:
        broken = copy.deepcopy(matrix.SCENARIOS)
        del broken["B08"]
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_scenario_definitions(broken)
        broken = copy.deepcopy(matrix.SCENARIOS)
        broken["B02"]["variants"] = ["left", "right", "top", "cross-display"]
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_scenario_definitions(broken)
        broken = copy.deepcopy(matrix.SCENARIOS)
        broken["B02"]["variants"] = ["left", "right"]
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_scenario_definitions(broken)


class CompatibilityMetadataTests(unittest.TestCase):
    def test_compatibility_matrix_has_minimum_and_unresolved_stable_target(self) -> None:
        matrix.validate_compatibility_metadata()
        target_by_id = {target["id"]: target for target in matrix.COMPATIBILITY_MATRIX["targets"]}
        self.assertEqual(target_by_id["minimum-supported"]["major_version"], 15)
        self.assertIsNone(target_by_id["current-stable"]["major_version"])
        self.assertTrue(target_by_id["current-stable"]["runtime_evidence_required"])

    def test_compatibility_metadata_rejects_claimed_stable_version_or_missing_dimension(self) -> None:
        broken = copy.deepcopy(matrix.COMPATIBILITY_MATRIX)
        broken["targets"][1]["major_version"] = 15
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_compatibility_metadata(broken)
        broken = copy.deepcopy(matrix.COMPATIBILITY_MATRIX)
        broken["targets"][0]["id"] = []
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_compatibility_metadata(broken)
        broken = copy.deepcopy(matrix.COMPATIBILITY_MATRIX)
        broken["required_dimensions"].remove("cpu_architecture")
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_compatibility_metadata(broken)


class SampleValidationTests(unittest.TestCase):
    @staticmethod
    def run_context() -> dict[str, object]:
        return {
            "macos_version": "fixture-only", "macos_build": "fixture-only",
            "cpu_architecture": "fixture-only", "xcode_version": "fixture-only",
            "sdk_version": "fixture-only", "app_version": "fixture-only",
            "app_build_sha256": "a" * 64, "build_configuration": "Release",
            "debugger_attached": False, "accessibility_authorized": True,
            "power_source": "fixture-only",
            "displays": [{"pixel_width": 1920, "pixel_height": 1080,
                           "scale_factor": 2, "refresh_hz": 60}],
            "test_host": "fixture-only", "window_count": 1,
        }

    def test_nearest_rank_statistics_use_all_successful_samples(self) -> None:
        samples = [
            {"sample_index": index, "status": "ok", "value": value, "unit": "ms"}
            for index, value in enumerate(range(1, 21))
        ]
        result = matrix.summarize_samples("B01", samples)
        self.assertEqual(result["p50"], 10)
        self.assertEqual(result["p95"], 19)
        self.assertEqual(result["max"], 20)
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertFalse(result["budget_passed"])

    def test_b01_first_authorization_is_retained_outside_normal_startup_budget(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B01",
            "startup_kind": "first-authorization",
            "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 8000, "unit": "ms"}],
        }
        result = matrix.validate_sample_series(record)
        self.assertEqual(result["sample_count"], 1)
        self.assertEqual(result["max"], 8000)
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertIsNone(result["budget_observed"])
        failed = dict(record)
        failed["samples"] = [{
            "sample_index": 0, "status": "timeout", "value": 12000,
            "unit": "ms", "error": "first authorization timed out",
        }]
        failed_result = matrix.validate_sample_series(failed)
        self.assertEqual(failed_result["status"], "FAIL")

    def test_failed_and_timed_out_observations_are_retained_and_fail_the_series(self) -> None:
        samples = [
            {"sample_index": 0, "status": "ok", "value": 7, "unit": "ms"},
            {"sample_index": 1, "status": "error", "value": 40, "unit": "ms", "error": "injected failure"},
            {"sample_index": 2, "status": "timeout", "value": 1200, "unit": "ms", "error": "injected timeout"},
        ]
        result = matrix.summarize_samples("B01", samples)
        self.assertEqual(result["sample_count"], 3)
        self.assertEqual(result["error_count"], 1)
        self.assertEqual(result["timeout_count"], 1)
        self.assertEqual(result["max"], 1200)
        self.assertEqual(result["status"], "FAIL")

    def test_b02_requires_named_variant_and_minimum_per_variant(self) -> None:
        sample = {"sample_index": 0, "status": "ok", "value": 10, "unit": "ms"}
        with self.assertRaises(matrix.HarnessContractError):
            matrix.summarize_samples("B02", [sample])
        result = matrix.summarize_samples("B02", [sample], variant="left")
        self.assertEqual(result["minimum_sample_count"], 100)
        self.assertEqual(result["status"], "NOT_RUN")
        with self.assertRaises(matrix.HarnessContractError):
            matrix.summarize_samples("B02", [sample], variant=[])

    def test_invalid_sample_order_status_unit_and_nonfinite_value_are_rejected(self) -> None:
        base = {"sample_index": 0, "status": "ok", "value": 10, "unit": "ms"}
        invalid_samples = [
            {**base, "sample_index": 1},
            {**base, "status": "skipped"},
            {**base, "unit": "seconds"},
            {**base, "value": float("nan")},
            {**base, "extra": True},
        ]
        for sample in invalid_samples:
            with self.subTest(sample=sample), self.assertRaises(matrix.HarnessContractError):
                matrix.summarize_samples("B01", [sample])

    def test_budget_evaluator_fails_when_sufficient_p95_exceeds_budget(self) -> None:
        samples = [
            {"sample_index": index, "status": "ok", "value": 1500, "unit": "ms"}
            for index in range(30)
        ]
        result = matrix.summarize_samples("B01", samples)
        self.assertEqual(result["status"], "FAIL")
        self.assertEqual(result["budget_observed"], 1500)

    def test_run_context_requires_fixed_release_environment_and_display_details(self) -> None:
        context = self.run_context()
        matrix.validate_run_context(context)
        for field, replacement in (("debugger_attached", True),
                                   ("build_configuration", "Debug"),
                                   ("accessibility_authorized", False)):
            broken = dict(context)
            broken[field] = replacement
            with self.subTest(field=field), self.assertRaises(matrix.HarnessContractError):
                matrix.validate_run_context(broken)

    def test_sample_series_requires_release_context_and_scenario_specific_run_metadata(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B08", "replay_seed": 42,
            "run_context": self.run_context(),
            "outcomes": {
                "crashes": 0, "deadlocks": 0,
                "unintended_window_mutations": 0, "unexplained_failures": 0,
                "responsive": True, "cleanup_completed": True,
            },
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 1, "unit": "operation"}],
        }
        result = matrix.validate_sample_series(record)
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertEqual(result["replay_seed"], 42)
        for field, replacement in (("replay_seed", None), ("run_context", {})):
            broken = dict(record)
            broken[field] = replacement
            with self.subTest(field=field), self.assertRaises(matrix.HarnessContractError):
                matrix.validate_sample_series(broken)
        for schema_version in (True, 1.0):
            broken = dict(record)
            broken["schema_version"] = schema_version
            with self.subTest(schema_version=schema_version), self.assertRaises(
                matrix.HarnessContractError
            ):
                matrix.validate_sample_series(broken)
        startup = {
            "schema_version": 1, "scenario_id": "B01",
            "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 500, "unit": "ms"}],
        }
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(startup)
        idle = {
            "schema_version": 1, "scenario_id": "B04",
            "duration_seconds": 299, "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 1, "unit": "cpu_seconds"}],
        }
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(idle)

    def test_b06_run_series_keeps_exact_operation_and_settle_contract(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B06",
            "operation_count": 499, "settle_seconds": 30,
            "baseline_footprint_mib": 60, "restored_footprint_mib": 62,
            "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 1, "unit": "MiB"}],
        }
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(record)
        record["operation_count"] = 500.0
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(record)

    def test_b06_valid_delta_is_computed_from_restored_and_baseline_footprints(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B06",
            "operation_count": 500, "settle_seconds": 30,
            "baseline_footprint_mib": 60, "restored_footprint_mib": 62,
            "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 2, "unit": "MiB"}],
        }
        result = matrix.validate_sample_series(record)
        self.assertEqual(result["budget_observed"], 2)
        self.assertTrue(result["budget_passed"])
        self.assertEqual(result["status"], "PASS")

    def test_b02_series_requires_independent_observer_metadata(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B02",
            "variant": "left", "observer_kind": "product-self-report",
            "run_context": self.run_context(),
            "samples": [{"sample_index": 0, "status": "ok",
                           "value": 10, "unit": "ms"}],
        }
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(record)

    def test_b03_requires_every_input_and_preview_update_to_have_one_sample(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B03",
            "input_event_count": 2, "preview_update_count": 2,
            "dropped_event_ids": ["input-3"], "merged_event_ids": ["input-4"],
            "run_context": self.run_context(),
            "samples": [
                {"sample_index": 0, "status": "ok", "value": 1, "unit": "ms",
                 "metadata": {"event_kind": "input", "event_id": "input-1"}},
                {"sample_index": 1, "status": "ok", "value": 1, "unit": "ms",
                 "metadata": {"event_kind": "input", "event_id": "input-2"}},
                {"sample_index": 2, "status": "ok", "value": 2, "unit": "ms",
                 "metadata": {"event_kind": "preview-update", "event_id": "preview-1"}},
                {"sample_index": 3, "status": "ok", "value": 2, "unit": "ms",
                 "metadata": {"event_kind": "preview-update", "event_id": "preview-2"}},
            ],
        }
        result = matrix.validate_sample_series(record)
        self.assertEqual(result["input_event_count"], 2)
        self.assertEqual(result["preview_update_count"], 2)
        incomplete = copy.deepcopy(record)
        incomplete["samples"].pop()
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(incomplete)
        duplicate = copy.deepcopy(record)
        duplicate["samples"][3]["metadata"]["event_id"] = "preview-1"
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(duplicate)

    def test_b08_outcome_failures_cannot_pass_a_complete_sample_series(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B08", "replay_seed": 42,
            "run_context": self.run_context(),
            "outcomes": {
                "crashes": 0, "deadlocks": 0,
                "unintended_window_mutations": 1, "unexplained_failures": 0,
                "responsive": True, "cleanup_completed": True,
            },
            "samples": [
                {"sample_index": index, "status": "ok",
                 "value": 1, "unit": "operation"}
                for index in range(1000)
            ],
        }
        result = matrix.validate_sample_series(record)
        self.assertEqual(result["status"], "FAIL")

    def test_b07_without_trace_samples_remains_not_run_even_with_duration(self) -> None:
        result = matrix.summarize_samples("B07", [])
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertEqual(result["sample_count"], 0)
        self.assertEqual(result["budget_observed"], 0)
        self.assertFalse(result["budget_passed"])

    def test_b07_requires_ten_minute_trace_coverage_and_bound_sample_count(self) -> None:
        record = {
            "schema_version": 1, "scenario_id": "B07",
            "duration_seconds": 600, "main_thread_sample_count": 600,
            "covered_second_buckets": list(range(600)),
            "run_context": self.run_context(),
            "samples": [
                {"sample_index": index, "status": "ok", "value": 1, "unit": "ms"}
                for index in range(600)
            ],
        }
        self.assertEqual(matrix.validate_sample_series(record)["status"], "PASS")
        incomplete = copy.deepcopy(record)
        incomplete["covered_second_buckets"].remove(599)
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(incomplete)
        incomplete = copy.deepcopy(record)
        incomplete["samples"] = incomplete["samples"][:1]
        incomplete["main_thread_sample_count"] = 1
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_sample_series(incomplete)


class PreflightReportTests(unittest.TestCase):
    def test_self_test_report_never_claims_benchmark_or_runtime_pass(self) -> None:
        report = matrix.harness_self_test()
        self.assertEqual(report["status"], "PASS")
        self.assertEqual(report["scope"], "harness self-test only")
        self.assertEqual(report["measurements"]["status"], "NOT_RUN")
        self.assertEqual(report["runtime_compatibility"]["status"], "NOT_RUN")
        self.assertFalse(report["fixture_values_are_measurements"])

    def test_report_is_written_to_run_scoped_directory(self) -> None:
        report = matrix.harness_self_test()
        with tempfile.TemporaryDirectory() as directory:
            path = matrix.write_preflight_report(report, pathlib.Path(directory))
            self.assertEqual(path.name, "performance-matrix-preflight.json")
            written = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(written, report)


if __name__ == "__main__":
    unittest.main(verbosity=2)

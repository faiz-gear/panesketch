#!/usr/bin/env python3
"""Validate local performance and compatibility harness contracts.

This module does not run or report product benchmarks. Its self-test validates the
scenario definitions, raw-sample schema, aggregation rules, and compatibility
matrix metadata so a trusted host can collect real evidence later.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import pathlib
import sys
from typing import Any

SCENARIOS: dict[str, dict[str, Any]] = {
    "B01": {
        "name": "startup-to-hotkey-ready",
        "measurement": "External launch to registered hotkey that accepts an event. First authorization is reported separately.",
        "unit": "ms",
        "startup_kinds": ["normal", "first-authorization"],
        "first_authorization_reporting": "Report separately from the normal 30-sample startup series.",
        "minimum_samples": 30,
        "duration_seconds": None,
        "budget": {"statistic": "p95", "operator": "<=", "value": 1000},
    },
    "B02": {
        "name": "window-mutation-readback",
        "measurement": "Hotkey receipt through independent observer readback of the correct window frame.",
        "unit": "ms",
        "variants": ["left", "right", "center", "cross-display"],
        "minimum_samples_per_variant": 100,
        "duration_seconds": None,
        "budget": {"statistic": "p95", "operator": "<=", "value": 100},
    },
    "B03": {
        "name": "drag-main-thread-work",
        "measurement": "Main-thread work for every input and associated preview update, retaining frame, merge, and drop observations.",
        "unit": "ms",
        "minimum_samples": 2,
        "sample_policy": "Every observed input and associated preview update",
        "duration_seconds": None,
        "budget": {"statistic": "p95", "operator": "<=", "value": 5},
    },
    "B04": {
        "name": "idle-cpu",
        "measurement": "Process CPU time during stable idle, reported as seconds and one-core percentage.",
        "unit": "cpu_seconds",
        "minimum_samples": 1,
        "duration_seconds": 300,
        "budget": {"statistic": "max", "operator": "<=", "value": 1.5},
        "equivalent_budget": {"metric": "average_one_core_percent", "operator": "<=", "value": 0.5},
    },
    "B05": {
        "name": "idle-physical-footprint",
        "measurement": "Physical footprint sampled once per second during the same stable idle interval.",
        "unit": "MiB",
        "minimum_samples": 300,
        "sample_interval_seconds": 1,
        "duration_seconds": 300,
        "budget": {"statistic": "average", "operator": "<=", "value": 80},
    },
    "B06": {
        "name": "layout-switch-memory-growth",
        "measurement": "Physical footprint delta from the warmed baseline after 500 layout switches, restoring the same initial layout, then settling.",
        "unit": "MiB",
        "minimum_samples": 1,
        "operation_count": 500,
        "settle_seconds": 30,
        "budget": {"statistic": "max", "operator": "<=", "value": 5},
        "allow_negative_values": True,
    },
    "B07": {
        "name": "sustained-main-thread-hangs",
        "measurement": "Main-thread trace during ten minutes of alternating drag, preview, commit, switch, and undo.",
        "unit": "ms",
        "minimum_samples": 600,
        "duration_seconds": 600,
        "budget": {"statistic": "count_above", "threshold": 250, "operator": "==", "value": 0},
    },
    "B08": {
        "name": "seeded-mixed-operation-stress",
        "measurement": "Replayed mixed operations with final-state, responsiveness, cleanup, and failure checks.",
        "unit": "operation",
        "minimum_samples": 1000,
        "requires_replay_seed": True,
        "budget": {"statistic": "failure_count", "operator": "==", "value": 0},
    },
}

COMPATIBILITY_MATRIX: dict[str, Any] = {
    "schema_version": 1,
    "scope": "matrix metadata only; this file is not runtime evidence",
    "minimum_supported_macos_major": 14,
    "required_dimensions": [
        "macos_version_and_build",
        "cpu_architecture",
        "xcode_and_sdk",
        "accessibility_permission_state",
        "input_devices",
        "display_and_scaling_setup",
    ],
    "targets": [
        {
            "id": "minimum-supported",
            "platform": "macOS",
            "major_version": 14,
            "version_source": "fixed-product-contract",
            "runtime_evidence_required": True,
        },
        {
            "id": "current-stable",
            "platform": "macOS",
            "major_version": None,
            "version_source": "resolve-and-record-during-real-run",
            "runtime_evidence_required": True,
        },
    ],
}

SAMPLE_STATUSES = {"ok", "error", "timeout"}
SAMPLE_REQUIRED_FIELDS = {"sample_index", "status", "value", "unit"}
SAMPLE_OPTIONAL_FIELDS = {"error", "metadata"}
RUN_CONTEXT_FIELDS = {
    "macos_version", "macos_build", "cpu_architecture",
    "xcode_version", "sdk_version", "app_version",
    "app_build_sha256", "build_configuration", "debugger_attached",
    "accessibility_authorized", "power_source", "displays",
    "test_host", "window_count",
}


class HarnessContractError(ValueError):
    """A local harness definition or sample violates its declared schema."""


def _is_finite_number(value: object) -> bool:
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        return False
    try:
        return math.isfinite(value)
    except (OverflowError, TypeError):
        return False


def _nearest_rank(values: list[float], percentile: float) -> float | None:
    if not values:
        return None
    if not 0 < percentile <= 1:
        raise HarnessContractError("percentile must be in the interval (0, 1]")
    ordered = sorted(values)
    rank = max(1, math.ceil(percentile * len(ordered)))
    return ordered[rank - 1]


def validate_scenario_definitions(scenarios: dict[str, dict[str, Any]] = SCENARIOS) -> None:
    expected_ids = {f"B{number:02}" for number in range(1, 9)}
    if set(scenarios) != expected_ids:
        raise HarnessContractError("performance definitions must cover exactly B01-B08")
    for scenario_id, definition in scenarios.items():
        required = {"name", "measurement", "unit", "budget"}
        if scenario_id != "B02":
            required.add("minimum_samples")
        if not required.issubset(definition):
            raise HarnessContractError(f"{scenario_id} is missing required scenario fields")
        if not all(isinstance(definition[field], str) and definition[field] for field in ("name", "measurement", "unit")):
            raise HarnessContractError(f"{scenario_id} has an empty name, measurement, or unit")
        if scenario_id != "B02":
            minimum = definition["minimum_samples"]
            if type(minimum) is not int or minimum < 1:
                raise HarnessContractError(f"{scenario_id} has an invalid minimum sample count")
        budget = definition["budget"]
        if (not isinstance(budget, dict) or budget.get("statistic") not in {"p95", "average", "max", "count_above", "failure_count"}
                or budget.get("operator") not in {"<=", "=="}
                or not _is_finite_number(budget.get("value"))):
            raise HarnessContractError(f"{scenario_id} has an invalid budget declaration")
        if scenario_id == "B02":
            variants = definition.get("variants")
            if (not isinstance(variants, list) or variants != ["left", "right", "center", "cross-display"]
                    or len(set(variants)) != len(variants)
                    or any(not isinstance(value, str) or not value for value in variants)
                    or type(definition.get("minimum_samples_per_variant")) is not int
                    or definition["minimum_samples_per_variant"] != 100):
                raise HarnessContractError("B02 must define four scenarios with 100 samples each")
        if scenario_id == "B08" and definition.get("minimum_samples") != 1000:
            raise HarnessContractError("B08 must retain the 1,000-operation minimum")


def validate_compatibility_metadata(matrix: dict[str, Any] = COMPATIBILITY_MATRIX) -> None:
    if not isinstance(matrix, dict) or type(matrix.get("schema_version")) is not int or matrix.get("schema_version") != 1:
        raise HarnessContractError("compatibility matrix schema version must be 1")
    if type(matrix.get("minimum_supported_macos_major")) is not int or matrix.get("minimum_supported_macos_major") != 14:
        raise HarnessContractError("compatibility matrix must include the macOS 14 minimum target")
    dimensions = matrix.get("required_dimensions")
    expected_dimensions = set(COMPATIBILITY_MATRIX["required_dimensions"])
    if (not isinstance(dimensions, list)
            or any(not isinstance(dimension, str) for dimension in dimensions)
            or set(dimensions) != expected_dimensions
            or len(dimensions) != len(expected_dimensions)):
        raise HarnessContractError("compatibility matrix dimensions are incomplete or duplicated")
    targets = matrix.get("targets")
    if not isinstance(targets, list) or len(targets) != 2:
        raise HarnessContractError("compatibility matrix must define minimum and current-stable targets")
    if any(not isinstance(target, dict) for target in targets):
        raise HarnessContractError("compatibility matrix targets must be objects")
    target_ids = [target.get("id") for target in targets]
    if any(not isinstance(target_id, str) for target_id in target_ids):
        raise HarnessContractError("compatibility matrix target identifiers must be strings")
    by_id = {target_ids[index]: targets[index] for index in range(len(targets))}
    if set(by_id) != {"minimum-supported", "current-stable"}:
        raise HarnessContractError("compatibility matrix target identifiers are invalid")
    minimum = by_id["minimum-supported"]
    if (minimum.get("platform") != "macOS" or minimum.get("major_version") != 14
            or minimum.get("runtime_evidence_required") is not True):
        raise HarnessContractError("minimum target must require runtime evidence on macOS 14")
    stable = by_id["current-stable"]
    if (stable.get("platform") != "macOS" or stable.get("major_version") is not None
            or stable.get("version_source") != "resolve-and-record-during-real-run"
            or stable.get("runtime_evidence_required") is not True):
        raise HarnessContractError("current stable must be resolved and observed during a real run")
    if matrix.get("scope") != "matrix metadata only; this file is not runtime evidence":
        raise HarnessContractError("compatibility matrix must identify itself as metadata only")


def validate_run_context(context: dict[str, Any]) -> None:
    if not isinstance(context, dict) or set(context) != RUN_CONTEXT_FIELDS:
        raise HarnessContractError("run context must contain exactly the fixed-environment fields")
    for key in (
        "macos_version", "macos_build", "cpu_architecture",
        "xcode_version", "sdk_version", "app_version",
        "app_build_sha256", "power_source", "test_host",
    ):
        if not isinstance(context.get(key), str) or not context[key]:
            raise HarnessContractError(f"run context field {key} must be non-empty text")
    digest = context["app_build_sha256"]
    if (len(digest) != 64
            or any(character not in "0123456789abcdef" for character in digest)):
        raise HarnessContractError("app_build_sha256 must be a lowercase SHA-256 digest")
    if context["build_configuration"] != "Release":
        raise HarnessContractError("product performance runs must use a Release build")
    if context["debugger_attached"] is not False:
        raise HarnessContractError("product performance runs must not attach a debugger")
    if context["accessibility_authorized"] is not True:
        raise HarnessContractError("real AX performance runs require explicit authorization")
    if type(context["window_count"]) is not int or context["window_count"] < 0:
        raise HarnessContractError("window_count must be a non-negative integer")
    displays = context["displays"]
    if not isinstance(displays, list) or not displays:
        raise HarnessContractError("run context must record at least one display")
    for display in displays:
        if not isinstance(display, dict) or set(display) != {
            "pixel_width", "pixel_height", "scale_factor", "refresh_hz",
        }:
            raise HarnessContractError("display context has an invalid field set")
        if any(type(display[field]) is not int or display[field] <= 0 for field in ("pixel_width", "pixel_height", "refresh_hz")):
            raise HarnessContractError("display dimensions and refresh rate must be positive integers")
        if not _is_finite_number(display["scale_factor"]) or display["scale_factor"] <= 0:
            raise HarnessContractError("display scale factor must be a positive finite number")


def validate_sample_series(record: dict[str, Any]) -> dict[str, Any]:
    required_fields = {"schema_version", "scenario_id", "run_context", "samples"}
    allowed_fields = {
        "schema_version", "scenario_id", "variant", "run_context",
        "samples", "replay_seed", "duration_seconds",
        "operation_count", "settle_seconds", "observer_kind", "outcomes",
        "baseline_footprint_mib", "restored_footprint_mib",
        "startup_kind", "input_event_count", "preview_update_count",
        "dropped_event_ids", "merged_event_ids",
        "main_thread_sample_count", "covered_second_buckets",
    }
    if (not isinstance(record, dict) or not required_fields.issubset(record)
            or set(record) - allowed_fields):
        raise HarnessContractError("sample series record has an invalid field set")
    if type(record.get("schema_version")) is not int or record["schema_version"] != 1:
        raise HarnessContractError("sample series schema version must be 1")
    scenario_id = record.get("scenario_id")
    if not isinstance(scenario_id, str) or scenario_id not in SCENARIOS:
        raise HarnessContractError("sample series has an unknown scenario identifier")
    validate_run_context(record.get("run_context"))
    if scenario_id == "B08":
        seed = record.get("replay_seed")
        if not ((type(seed) is int and seed >= 0) or (isinstance(seed, str) and seed)):
            raise HarnessContractError("B08 requires a non-negative integer or non-empty replay seed")
    if scenario_id in {"B04", "B05", "B07"}:
        duration = record.get("duration_seconds")
        expected_duration = SCENARIOS[scenario_id]["duration_seconds"]
        if not _is_finite_number(duration) or duration < expected_duration:
            raise HarnessContractError(f"{scenario_id} run duration is shorter than its defined interval")
    if scenario_id == "B07":
        sample_count = record.get("main_thread_sample_count")
        buckets = record.get("covered_second_buckets")
        sample_values = record.get("samples")
        if (not isinstance(sample_values, list)
                or type(sample_count) is not int or sample_count < 600
                or sample_count != len(sample_values)
                or not isinstance(buckets, list) or buckets != list(range(600))):
            raise HarnessContractError("B07 requires at least one recorded main-thread sample in every second of the ten-minute trace")
    if scenario_id == "B06":
        if type(record.get("operation_count")) is not int or record["operation_count"] != 500:
            raise HarnessContractError("B06 requires exactly 500 layout switches")
        if not _is_finite_number(record.get("settle_seconds")) or record["settle_seconds"] < 30:
            raise HarnessContractError("B06 requires at least 30 seconds of settling")
        baseline = record.get("baseline_footprint_mib")
        restored = record.get("restored_footprint_mib")
        if (not _is_finite_number(baseline) or baseline < 0
                or not _is_finite_number(restored) or restored < 0):
            raise HarnessContractError("B06 requires non-negative baseline and restored footprints")
    if scenario_id == "B03":
        input_count = record.get("input_event_count")
        preview_count = record.get("preview_update_count")
        samples = record.get("samples")
        if type(input_count) is not int or input_count < 1:
            raise HarnessContractError("B03 requires a positive input event count")
        if type(preview_count) is not int or preview_count < 1:
            raise HarnessContractError("B03 requires a positive preview update count")
        if not isinstance(samples, list) or len(samples) < input_count + preview_count:
            raise HarnessContractError("B03 samples must cover every input and preview update")
        seen_events: set[tuple[str, str]] = set()
        input_ids: set[str] = set()
        preview_ids: set[str] = set()
        for sample in record["samples"]:
            metadata = sample.get("metadata") if isinstance(sample, dict) else None
            if not isinstance(metadata, dict) or set(metadata) != {"event_kind", "event_id"}:
                raise HarnessContractError("B03 samples require a typed event kind and identifier")
            event_kind = metadata.get("event_kind")
            event_id = metadata.get("event_id")
            if (not isinstance(event_kind, str) or event_kind not in {"input", "preview-update"}
                    or not isinstance(event_id, str) or not event_id.strip()):
                raise HarnessContractError("B03 event observations are malformed")
            event_key = (event_kind, event_id)
            if event_key in seen_events:
                raise HarnessContractError("B03 event observations must be unique")
            seen_events.add(event_key)
            (input_ids if event_kind == "input" else preview_ids).add(event_id)
        if len(input_ids) != input_count or len(preview_ids) != preview_count:
            raise HarnessContractError("B03 sample event identifiers do not match declared counts")
        for field in ("dropped_event_ids", "merged_event_ids"):
            values = record.get(field)
            if (not isinstance(values, list)
                    or any(not isinstance(value, str) or not value.strip() for value in values)
                    or len(set(values)) != len(values)):
                raise HarnessContractError(f"B03 {field} must be a unique list of event identifiers")
    variant = record.get("variant")
    if scenario_id == "B01" and record.get("startup_kind") not in SCENARIOS["B01"]["startup_kinds"]:
        raise HarnessContractError("B01 must distinguish normal startup from first authorization")
    if scenario_id == "B02" and record.get("observer_kind") != "independent":
        raise HarnessContractError("B02 requires an independent window-frame observer")
    outcomes = None
    if scenario_id == "B08":
        outcomes = record.get("outcomes")
        if not isinstance(outcomes, dict) or set(outcomes) != {
            "crashes", "deadlocks", "unintended_window_mutations",
            "unexplained_failures", "responsive", "cleanup_completed",
        }:
            raise HarnessContractError("B08 requires complete stress outcome observations")
        for key in ("crashes", "deadlocks", "unintended_window_mutations", "unexplained_failures"):
            if type(outcomes[key]) is not int or outcomes[key] < 0:
                raise HarnessContractError(f"B08 outcome {key} must be a non-negative integer")
        if type(outcomes["responsive"]) is not bool or type(outcomes["cleanup_completed"]) is not bool:
            raise HarnessContractError("B08 responsiveness and cleanup results must be booleans")
    result = summarize_samples(scenario_id, record.get("samples"), variant=variant)
    if scenario_id == "B01" and record["startup_kind"] == "first-authorization":
        if result["status"] != "FAIL":
            result["status"] = "NOT_RUN"
        result["budget_observed"] = None
        result["budget_passed"] = False
        result["note"] = "First-authorization samples are retained separately from the normal startup budget."
    if scenario_id == "B06":
        observed_delta = float(record["restored_footprint_mib"]) - float(record["baseline_footprint_mib"])
        if (result["max"] is None
                or not math.isclose(result["max"], observed_delta, abs_tol=0.01)):
            raise HarnessContractError("B06 sample value must equal restored minus baseline footprint")
    if scenario_id == "B08":
        outcomes_passed = (
            all(outcomes[key] == 0 for key in (
                "crashes", "deadlocks", "unintended_window_mutations",
                "unexplained_failures",
            ))
            and outcomes["responsive"] is True
            and outcomes["cleanup_completed"] is True
        )
        if not outcomes_passed:
            result["status"] = "FAIL"
        result["outcomes"] = outcomes
    result["run_context"] = record["run_context"]
    result["replay_seed"] = record.get("replay_seed")
    result["duration_seconds"] = record.get("duration_seconds")
    result["operation_count"] = record.get("operation_count")
    result["settle_seconds"] = record.get("settle_seconds")
    result["observer_kind"] = record.get("observer_kind")
    result["startup_kind"] = record.get("startup_kind")
    result["input_event_count"] = record.get("input_event_count")
    result["preview_update_count"] = record.get("preview_update_count")
    result["dropped_event_ids"] = record.get("dropped_event_ids")
    result["merged_event_ids"] = record.get("merged_event_ids")
    return result


def summarize_samples(
    scenario_id: str, samples: list[dict[str, Any]], *, variant: str | None = None,
) -> dict[str, Any]:
    if scenario_id not in SCENARIOS:
        raise HarnessContractError(f"unknown performance scenario {scenario_id}")
    definition = SCENARIOS[scenario_id]
    variants = definition.get("variants")
    if variants is not None and variant not in variants:
        raise HarnessContractError(f"{scenario_id} requires one of its declared variants")
    if variants is None and variant is not None:
        raise HarnessContractError(f"{scenario_id} does not define variants")
    if not isinstance(samples, list):
        raise HarnessContractError("sample series must be a list")
    numeric_values: list[float] = []
    error_count = 0
    timeout_count = 0
    for expected_index, sample in enumerate(samples):
        if not isinstance(sample, dict) or not SAMPLE_REQUIRED_FIELDS.issubset(sample):
            raise HarnessContractError("sample record is missing required fields")
        if set(sample) - SAMPLE_REQUIRED_FIELDS - SAMPLE_OPTIONAL_FIELDS:
            raise HarnessContractError("sample record contains undeclared fields")
        if type(sample["sample_index"]) is not int or sample["sample_index"] != expected_index:
            raise HarnessContractError("sample indices must be contiguous and retain original order")
        status = sample["status"]
        if not isinstance(status, str) or status not in SAMPLE_STATUSES:
            raise HarnessContractError("sample status must be ok, error, or timeout")
        if sample["unit"] != definition["unit"]:
            raise HarnessContractError(f"{scenario_id} sample unit does not match its definition")
        if not _is_finite_number(sample["value"]):
            raise HarnessContractError("sample value must be a finite number, including failures and timeouts")
        if sample["value"] < 0 and not definition.get("allow_negative_values", False):
            raise HarnessContractError("sample value cannot be negative for this metric")
        if status == "error":
            if not isinstance(sample.get("error"), str) or not sample["error"]:
                raise HarnessContractError("failed samples must preserve a non-empty error")
            error_count += 1
        elif status == "timeout":
            if not isinstance(sample.get("error"), str) or not sample["error"]:
                raise HarnessContractError("timed-out samples must preserve a non-empty timeout description")
            timeout_count += 1
        elif "error" in sample:
            raise HarnessContractError("successful samples cannot carry an error description")
        metadata = sample.get("metadata", {})
        if not isinstance(metadata, dict):
            raise HarnessContractError("sample metadata must be an object")
        numeric_values.append(float(sample["value"]))

    minimum = definition.get("minimum_samples_per_variant") if variants is not None else definition["minimum_samples"]
    sample_count = len(samples)
    sufficient = sample_count >= minimum
    budget = definition["budget"]
    statistic = budget["statistic"]
    observed: float | int | None
    if statistic == "p95":
        observed = _nearest_rank(numeric_values, 0.95)
    elif statistic == "average":
        observed = sum(numeric_values) / sample_count if sample_count else None
    elif statistic == "max":
        observed = max(numeric_values) if numeric_values else None
    elif statistic == "count_above":
        observed = sum(value > budget["threshold"] for value in numeric_values)
    else:
        observed = error_count + timeout_count

    budget_passed = False
    if sufficient and observed is not None:
        if budget["operator"] == "<=":
            budget_passed = observed <= budget["value"]
        else:
            budget_passed = observed == budget["value"]
    status_result = ("FAIL" if error_count or timeout_count or (sufficient and not budget_passed)
                     else "PASS" if sufficient else "NOT_RUN")
    return {
        "scenario_id": scenario_id,
        "variant": variant,
        "status": status_result,
        "sample_count": sample_count,
        "minimum_sample_count": minimum,
        "error_count": error_count,
        "timeout_count": timeout_count,
        "p50": _nearest_rank(numeric_values, 0.50),
        "p95": _nearest_rank(numeric_values, 0.95),
        "max": max(numeric_values) if numeric_values else None,
        "budget_statistic": statistic,
        "budget_observed": observed,
        "budget": budget,
        "budget_passed": budget_passed,
        "note": "This evaluator preserves failed and timed-out observations; it is not a product measurement.",
    }


def harness_self_test() -> dict[str, Any]:
    validate_scenario_definitions()
    validate_compatibility_metadata()
    sample_values = [
        {"sample_index": index, "status": "ok", "value": value, "unit": "ms"}
        for index, value in enumerate(range(1, 21))
    ]
    percentile_check = summarize_samples("B01", sample_values)
    if percentile_check["p50"] != 10 or percentile_check["p95"] != 19 or percentile_check["max"] != 20:
        raise HarnessContractError("nearest-rank percentile self-test failed")
    failure_samples = [
        {"sample_index": 0, "status": "ok", "value": 7, "unit": "ms"},
        {"sample_index": 1, "status": "error", "value": 40, "unit": "ms", "error": "fixture failure"},
        {"sample_index": 2, "status": "timeout", "value": 1200, "unit": "ms", "error": "fixture timeout"},
    ]
    failure_check = summarize_samples("B01", failure_samples)
    if (failure_check["error_count"] != 1 or failure_check["timeout_count"] != 1
            or failure_check["sample_count"] != 3 or failure_check["max"] != 1200
            or failure_check["status"] != "FAIL"):
        raise HarnessContractError("failure and timeout retention self-test failed")
    fixture_context = {
        "macos_version": "fixture-only", "macos_build": "fixture-only",
        "cpu_architecture": "fixture-only", "xcode_version": "fixture-only",
        "sdk_version": "fixture-only", "app_version": "fixture-only",
        "app_build_sha256": "0" * 64, "build_configuration": "Release",
        "debugger_attached": False, "accessibility_authorized": True,
        "power_source": "fixture-only",
        "displays": [{"pixel_width": 1920, "pixel_height": 1080,
                       "scale_factor": 2, "refresh_hz": 60}],
        "test_host": "fixture-only", "window_count": 1,
    }
    fixture_series = validate_sample_series({
        "schema_version": 1, "scenario_id": "B08",
        "replay_seed": 1, "run_context": fixture_context,
        "outcomes": {
            "crashes": 0, "deadlocks": 0,
            "unintended_window_mutations": 0, "unexplained_failures": 0,
            "responsive": True, "cleanup_completed": True,
        },
        "samples": [{"sample_index": 0, "status": "ok",
                       "value": 1, "unit": "operation"}],
    })
    if (fixture_series["status"] != "NOT_RUN"
            or fixture_series["replay_seed"] != 1
            or fixture_series["run_context"] != fixture_context):
        raise HarnessContractError("sample-series context and replay-seed self-test failed")
    return {
        "record_type": "performance-compatibility-harness-preflight",
        "schema_version": 1,
        "status": "PASS",
        "scope": "harness self-test only",
        "scenario_ids": sorted(SCENARIOS),
        "scenario_definition_sha256": hashlib.sha256(
            json.dumps(SCENARIOS, sort_keys=True, separators=(",", ":")).encode("utf-8")
        ).hexdigest(),
        "compatibility_target_ids": [target["id"] for target in COMPATIBILITY_MATRIX["targets"]],
        "checks": [
            "B01-B08 definition coverage and budgets",
            "raw sample schema and contiguous ordering",
            "nearest-rank P50/P95, maximum, errors, and timeouts",
            "failure and timeout values remain in statistics",
            "fixed-environment context, Release/debugger constraints, and replay seed schema",
            "macOS 14 and current-stable matrix metadata",
        ],
        "measurements": {"status": "NOT_RUN", "reason": "Self-test fixtures are not Release samples."},
        "runtime_compatibility": {"status": "NOT_RUN", "reason": "Metadata validation does not build or run PaneSketch on a target OS."},
        "fixture_values_are_measurements": False,
    }


def write_preflight_report(report: dict[str, Any], output_directory: pathlib.Path) -> pathlib.Path:
    if not output_directory.is_dir():
        raise HarnessContractError("evidence directory does not exist")
    report_path = output_directory / "performance-matrix-preflight.json"
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return report_path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="validate harness definitions and sample helpers")
    args = parser.parse_args()
    if not args.self_test:
        parser.error("only --self-test is supported by the local preflight")
    output_directory = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not output_directory:
        print("PANESKETCH_EVIDENCE_DIR is required so the preflight has a run-scoped evidence path", file=sys.stderr)
        return 2
    try:
        report = harness_self_test()
        report_path = write_preflight_report(report, pathlib.Path(output_directory))
    except (HarnessContractError, OSError) as error:
        print(f"performance-matrix harness self-test failed: {error}", file=sys.stderr)
        return 1
    print("PASS: performance and compatibility harness self-test only")
    print(f"Measurements: {report['measurements']['status']}")
    print(f"Runtime compatibility: {report['runtime_compatibility']['status']}")
    print(f"Evidence: {report_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

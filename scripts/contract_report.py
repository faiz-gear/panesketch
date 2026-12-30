#!/usr/bin/env python3
from __future__ import annotations

import copy
import json
import pathlib

VALID_STATUSES = {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
REPORT_TYPES = {"ui", "e2e", "benchmark"}


class ContractReportError(ValueError):
    pass


def read_contract_report(path: pathlib.Path, *, expected_type: str) -> dict:
    if not isinstance(expected_type, str) or expected_type not in REPORT_TYPES:
        raise ContractReportError(f"unsupported contract report type: {expected_type}")
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ContractReportError("contract report is unreadable or invalid JSON") from error
    if not isinstance(value, dict):
        raise ContractReportError("contract report must be a JSON object")
    schema_version = value.get("schema_version")
    if (not isinstance(schema_version, int) or isinstance(schema_version, bool)
            or schema_version != 1 or value.get("report_type") != expected_type):
        raise ContractReportError("contract report version or type does not match its check")
    status = value.get("status")
    if not isinstance(status, str) or status not in VALID_STATUSES:
        raise ContractReportError("contract report has an invalid status")
    if expected_type in {"e2e", "benchmark"}:
        scenarios = value.get("scenario_results")
        if not isinstance(scenarios, dict):
            raise ContractReportError("scenario contract report has no scenario_results object")
        prefix, maximum = ("E", 12) if expected_type == "e2e" else ("B", 8)
        for identifier, scenario in scenarios.items():
            if (
                not isinstance(identifier, str)
                or len(identifier) != 3
                or identifier[0] != prefix
                or not identifier[1:].isdigit()
                or not 1 <= int(identifier[1:]) <= maximum
            ):
                raise ContractReportError(f"unknown {expected_type} scenario identifier")
            if not isinstance(scenario, dict):
                raise ContractReportError(f"{identifier} has an invalid scenario report")
            scenario_status = scenario.get("status")
            if not isinstance(scenario_status, str) or scenario_status not in VALID_STATUSES:
                raise ContractReportError(f"{identifier} has an invalid scenario report")
            scenario_id = scenario.get("scenario_id")
            if scenario_id is not None and (
                not isinstance(scenario_id, str) or scenario_id != identifier
            ):
                raise ContractReportError(f"{identifier} has a mismatched scenario_id")
        if value["status"] == "PASS":
            required = {f"{prefix}{number:02}" for number in range(1, maximum + 1)}
            if set(scenarios) != required or any(
                scenario.get("status") != "PASS"
                or not isinstance(scenario.get("evidence"), list)
                or not scenario["evidence"]
                or not isinstance(scenario.get("environment"), dict)
                or not scenario.get("environment")
                or not isinstance(scenario.get("observations"), dict)
                or not scenario.get("observations")
                for scenario in scenarios.values()
            ):
                raise ContractReportError("a passing contract report requires every scenario to pass")
    if expected_type == "ui" and value["status"] == "PASS":
        required_flags = (
            "full_contract_passed", "six_group_task_paths_passed",
            "bilingual_scheme_matrix_passed", "voiceover_passed",
            "accessibility_settings_passed", "independent_review_closed",
        )
        if any(value.get(field) is not True for field in required_flags):
            raise ContractReportError("a passing UI report must explicitly satisfy every V06 group")
        task_paths = value.get("task_paths")
        expected_tasks = {"onboarding", "menu_bar", "snap_overlay", "layout_editor", "workspace", "settings"}
        if not isinstance(task_paths, dict) or set(task_paths) != expected_tasks:
            raise ContractReportError("a passing UI report must include all six task paths")
        if any(not isinstance(task_paths[name], dict) or task_paths[name].get("completed") is not True
               for name in expected_tasks):
            raise ContractReportError("a passing UI report contains an incomplete task path")
        matrix = value.get("bilingual_appearance_matrix")
        if not isinstance(matrix, list) or len(matrix) != 24:
            raise ContractReportError("a passing UI report is missing bilingual appearance evidence")
        review = value.get("independent_review")
        if (not isinstance(review, dict) or not isinstance(review.get("reviewer"), str)
                or not review["reviewer"] or review.get("closed") is not True):
            raise ContractReportError("a passing UI report is missing its closed independent review")
        for field in ("evidence", "voiceover_evidence", "accessibility_settings_evidence"):
            if not isinstance(value.get(field), list) or not value[field]:
                raise ContractReportError(f"a passing UI report is missing {field}")
    return value


def normalize_report_evidence(
    report: dict, *, evidence_directory: pathlib.Path, project_root: pathlib.Path,
) -> dict:
    normalized = copy.deepcopy(report)

    def normalize_paths(container: dict, key: str, owner: str) -> None:
        paths = container.get(key)
        if paths is None:
            return
        if not isinstance(paths, list) or any(not isinstance(path, str) or not path for path in paths):
            raise ContractReportError(f"{owner} has malformed {key}")
        result = []
        for relative in paths:
            candidate = pathlib.PurePosixPath(relative)
            if candidate.is_absolute() or ".." in candidate.parts:
                raise ContractReportError(f"{owner} has an unsafe evidence path")
            try:
                path = (evidence_directory / pathlib.Path(*candidate.parts)).resolve()
                path.relative_to(evidence_directory.resolve())
                root_relative = path.relative_to(project_root.resolve()).as_posix()
                regular_file = path.is_file() and not path.is_symlink()
            except (OSError, RuntimeError, ValueError) as error:
                raise ContractReportError(f"{owner} evidence escapes its run directory") from error
            if not regular_file:
                raise ContractReportError(f"{owner} evidence file is missing or not regular")
            result.append(root_relative)
        if len(set(result)) != len(result):
            raise ContractReportError(f"{owner} repeats an evidence path")
        container[key] = result

    if report["report_type"] in {"e2e", "benchmark"}:
        for identifier, scenario in normalized["scenario_results"].items():
            normalize_paths(scenario, "evidence", identifier)
    if report["report_type"] == "ui":
        normalize_paths(normalized, "evidence", "ui report")
        normalize_paths(normalized, "voiceover_evidence", "ui report")
        normalize_paths(normalized, "accessibility_settings_evidence", "ui report")
        task_paths = normalized.get("task_paths", {})
        if isinstance(task_paths, dict):
            for identifier, task in task_paths.items():
                if isinstance(task, dict):
                    normalize_paths(task, "evidence", identifier)
        review = normalized.get("independent_review")
        if isinstance(review, dict):
            normalize_paths(review, "evidence", "independent review")
    return normalized


def promote_contract_report(
    check: dict, records: list[dict], *, expected_type: str, tree_identity: str,
) -> dict:
    reports = [record for record in records if record.get("contract_report") is not None]
    if len(reports) > 1:
        raise ContractReportError(f"multiple contract reports were produced for {check.get('target')}")
    if not reports:
        return check
    source = reports[0]
    record_tree = source.get("tree_identity")
    if record_tree != tree_identity or source.get("tree_sha256_before") != tree_identity or source.get("tree_sha256_after") != tree_identity:
        raise ContractReportError("contract report is not bound to the verified source tree")
    report = source["contract_report"]
    if not isinstance(report, dict) or report.get("report_type") != expected_type:
        raise ContractReportError("contract report type does not match its verification target")
    if report.get("status") != check.get("status"):
        raise ContractReportError("contract report status disagrees with its check result")
    promoted = copy.deepcopy(check)
    promoted["contract_report"] = copy.deepcopy(report)
    artifacts: list[dict] = []
    for record in records:
        record_path = record.get("path")
        if not isinstance(record_path, str) or "/" not in record_path:
            raise ContractReportError("contract report result has no artifact root")
        prefix = record_path.rsplit("/", 1)[0]
        entries = record.get("artifacts", [])
        if not isinstance(entries, list):
            raise ContractReportError("contract report artifact manifest is malformed")
        for artifact in entries:
            if not isinstance(artifact, dict) or not isinstance(artifact.get("path"), str):
                raise ContractReportError("contract report artifact entry is malformed")
            artifacts.append({**artifact, "path": f"{prefix}/{artifact['path']}"})
    promoted["contract_artifacts"] = artifacts
    if expected_type in {"e2e", "benchmark"}:
        promoted["scenario_results"] = copy.deepcopy(report["scenario_results"])
    else:
        for field in (
            "full_contract_passed", "six_group_task_paths_passed",
            "bilingual_scheme_matrix_passed", "voiceover_passed",
            "accessibility_settings_passed", "independent_review_closed",
        ):
            promoted[field] = report.get(field)
    return promoted

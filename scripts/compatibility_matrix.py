#!/usr/bin/env python3
"""Validate isolated macOS 15 and current-stable runtime evidence."""
from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
import pathlib
import shutil
import sys
from typing import Any

from package_dmg import sha256_file, sha256_tree
from performance_matrix import (
    COMPATIBILITY_MATRIX, HarnessContractError, validate_compatibility_metadata,
)
from verification_support import artifact_manifest, tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
TARGET_IDS = [target["id"] for target in COMPATIBILITY_MATRIX["targets"]]
ALLOWED_STATUSES = {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
CANDIDATE_FIELDS = {"version", "app_build_sha256", "app_bundle_sha256"}
OBSERVATION_FIELDS = {
    "record_type", "schema_version", "source_tree_sha256", "target_id",
    "candidate", "os_version", "os_build", "cpu_architecture",
    "xcode_version", "sdk_version", "accessibility_permission_states",
    "input_devices", "display_and_scaling_setup", "build_status",
    "runtime_status", "product_pid", "test_host_pid", "observer_pid",
    "observer_kind", "observer_method", "started_utc", "finished_utc",
}


def _digest(value: object) -> bool:
    return (isinstance(value, str) and len(value) == 64
            and any(character != "0" for character in value)
            and all(character in "0123456789abcdef" for character in value))


def _timestamp(value: object) -> dt.datetime | None:
    if not isinstance(value, str):
        return None
    try:
        parsed = dt.datetime.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.tzinfo is not None else None


def load_current_candidate(root: pathlib.Path, expected_tree: str) -> dict[str, str] | None:
    manifest_path = root / "artifacts/release/build-manifest.json"
    app_path = root / "artifacts/release/PaneSketch.app"
    executable_path = app_path / "Contents/MacOS/PaneSketch"
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        artifacts = manifest.get("artifacts") if isinstance(manifest, dict) else None
        if (not isinstance(manifest, dict) or not isinstance(artifacts, dict)
                or manifest.get("version") != "1.0.0"
                or manifest.get("source_tree_sha256") != expected_tree
                or not app_path.is_dir() or not executable_path.is_file()):
            return None
        app_hash = sha256_tree(app_path)
        build_hash = sha256_file(executable_path)
        if (artifacts.get("app_bundle_sha256") != app_hash
                or artifacts.get("app_executable_sha256") != build_hash):
            return None
        return {
            "version": "1.0.0",
            "app_build_sha256": build_hash,
            "app_bundle_sha256": app_hash,
        }
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, TypeError, ValueError):
        return None


def _candidate_is_valid(candidate: object, expected_tree: str) -> bool:
    return (isinstance(candidate, dict) and set(candidate) == CANDIDATE_FIELDS
            and candidate.get("version") == "1.0.0"
            and _digest(candidate.get("app_build_sha256"))
            and _digest(candidate.get("app_bundle_sha256")))


def _display_is_valid(display: object) -> bool:
    if not isinstance(display, dict) or set(display) != {
        "pixel_width", "pixel_height", "scale_factor", "refresh_hz",
    }:
        return False
    return (all(type(display.get(key)) is int and display[key] > 0 for key in (
        "pixel_width", "pixel_height", "refresh_hz"))
        and type(display.get("scale_factor")) in {int, float}
        and math.isfinite(display["scale_factor"])
        and display["scale_factor"] > 0)


def _observation_valid(
    observation: object, target: dict[str, Any], expected_tree: str,
    expected_candidate: dict[str, str],
) -> bool:
    if not isinstance(observation, dict) or set(observation) != OBSERVATION_FIELDS:
        return False
    started = _timestamp(observation.get("started_utc"))
    finished = _timestamp(observation.get("finished_utc"))
    candidate = observation.get("candidate")
    permissions = observation.get("accessibility_permission_states")
    devices = observation.get("input_devices")
    displays = observation.get("display_and_scaling_setup")
    pids = [observation.get(name) for name in ("product_pid", "test_host_pid", "observer_pid")]
    if (observation.get("record_type") != "macos-compatibility-target-observation"
            or type(observation.get("schema_version")) is not int
            or observation["schema_version"] != 1
            or observation.get("source_tree_sha256") != expected_tree
            or observation.get("target_id") != target.get("id")
            or candidate != expected_candidate
            or any(not isinstance(observation.get(field), str) or not observation[field].strip()
                   for field in ("os_version", "os_build", "cpu_architecture",
                                 "xcode_version", "sdk_version", "observer_method"))
            or observation.get("build_status") != "PASS"
            or observation.get("runtime_status") != "PASS"
            or observation.get("observer_kind") != "independent-test-host"
            or any(type(pid) is not int or pid <= 0 for pid in pids)
            or len(set(pids)) != 3
            or started is None or finished is None or finished < started):
        return False
    try:
        major = int(observation["os_version"].split(".", 1)[0])
    except (ValueError, AttributeError):
        return False
    if target.get("id") == "minimum-supported" and major != 15:
        return False
    if target.get("id") == "current-stable" and major < 15:
        return False
    if (not isinstance(permissions, list)
            or any(not isinstance(state, str) for state in permissions)
            or set(permissions) != {"not-granted", "granted"}
            or not isinstance(devices, list) or not devices
            or any(not isinstance(device, str) or not device.strip() for device in devices)
            or not isinstance(displays, list) or not displays
            or any(not _display_is_valid(display) for display in displays)):
        return False
    return True


def validate_target_result(
    target: object, *, expected_tree: str | None = None,
    expected_candidate: dict[str, str] | None = None, evidence_root: pathlib.Path | None = None,
    verified_artifacts: dict[str, dict] | None = None,
) -> None:
    if not isinstance(target, dict) or not isinstance(target.get("id"), str) or target["id"] not in TARGET_IDS:
        raise HarnessContractError("compatibility target identifier is invalid")
    status = target.get("status")
    if not isinstance(status, str) or status not in ALLOWED_STATUSES:
        raise HarnessContractError("compatibility target status is invalid")
    if status != "PASS":
        if set(target) != {"id", "status", "reason"} or not isinstance(target.get("reason"), str) or not target["reason"].strip():
            raise HarnessContractError("unpassed compatibility target requires a reason and no runtime claims")
        return
    required = {"id", "status", "observation_path"}
    if set(target) != required:
        raise HarnessContractError("passing compatibility target requires one typed runtime observation")
    relative = target.get("observation_path")
    if (not isinstance(relative, str) or pathlib.PurePosixPath(relative).is_absolute()
            or not pathlib.PurePosixPath(relative).parts or ".." in pathlib.PurePosixPath(relative).parts
            or evidence_root is None or verified_artifacts is None
            or not isinstance(expected_tree, str) or expected_candidate is None):
        raise HarnessContractError("passing compatibility target has no safe, bound observation artifact")
    observation_path = evidence_root / pathlib.PurePosixPath(relative)
    try:
        resolved = observation_path.resolve(strict=True)
        resolved.relative_to(evidence_root.resolve())
        if observation_path.is_symlink() or not observation_path.is_file():
            raise HarnessContractError("compatibility observation is not a regular file")
        root_relative = resolved.relative_to(evidence_root.parents[2].resolve()).as_posix()
        entry = verified_artifacts.get(root_relative)
        if not isinstance(entry, dict):
            raise HarnessContractError("compatibility observation is not in the verified artifact manifest")
        observation = json.loads(observation_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError) as error:
        raise HarnessContractError(f"compatibility observation is missing or malformed: {error}") from error
    expected = {"id": target["id"], "status": "PASS"}
    observation_view = {key: value for key, value in observation.items() if key not in {"record_type", "schema_version"}}
    if (not _observation_valid(observation, expected, expected_tree, expected_candidate)
            or observation_view.get("target_id") != target["id"]):
        raise HarnessContractError("compatibility observation does not prove the requested target")


def validate_runtime_report(
    report: object, *, expected_tree: str | None = None,
    expected_candidate: dict[str, str] | None = None, evidence_root: pathlib.Path | None = None,
    verified_artifacts: dict[str, dict] | None = None,
) -> None:
    if not isinstance(report, dict) or set(report) != {
        "record_type", "schema_version", "source_tree_sha256",
        "candidate", "status", "started_utc", "finished_utc", "targets",
    }:
        raise HarnessContractError("compatibility report has an invalid field set")
    if report.get("record_type") != "macos-runtime-compatibility-results":
        raise HarnessContractError("compatibility report has an unknown record type")
    if type(report.get("schema_version")) is not int or report["schema_version"] != 1:
        raise HarnessContractError("compatibility report schema version must be integer 1")
    tree = report.get("source_tree_sha256")
    if (not isinstance(tree, str) or len(tree) != 64
            or any(character not in "0123456789abcdef" for character in tree)
            or (expected_tree is not None and tree != expected_tree)):
        raise HarnessContractError("compatibility report is not bound to the expected source tree")
    candidate = report.get("candidate")
    targets_value = report.get("targets")
    all_unpassed = (isinstance(targets_value, list) and all(
        isinstance(target, dict) and target.get("status") != "PASS"
        for target in targets_value))
    if ((expected_candidate is not None and candidate != expected_candidate)
            or (candidate is None and not all_unpassed)
            or (candidate is not None and not _candidate_is_valid(candidate, tree))):
        raise HarnessContractError("compatibility report is not bound to the v1.0.0 packaged App")
    started = _timestamp(report.get("started_utc"))
    finished = _timestamp(report.get("finished_utc"))
    if started is None or finished is None or finished < started:
        raise HarnessContractError("compatibility report timestamps must be ordered and timezone-aware")
    targets = report.get("targets")
    if not isinstance(targets, list) or len(targets) != len(TARGET_IDS):
        raise HarnessContractError("compatibility report must contain the exact ordered OS target set")
    if any(not isinstance(target, dict) for target in targets) or [target.get("id") for target in targets] != TARGET_IDS:
        raise HarnessContractError("compatibility report target order or identifiers are invalid")
    for target in targets:
        validate_target_result(
            target, expected_tree=tree, expected_candidate=candidate,
            evidence_root=evidence_root, verified_artifacts=verified_artifacts,
        )
    target_statuses = [target["status"] for target in targets]
    expected_status = (
        "FAIL" if "FAIL" in target_statuses else
        "BLOCKED" if "BLOCKED" in target_statuses else
        "NOT_RUN" if "NOT_RUN" in target_statuses else
        "PASS"
    )
    if report.get("status") != expected_status:
        raise HarnessContractError("compatibility report summary status disagrees with target results")


def blocked_report(tree: str, reason: str, candidate: dict[str, str] | None) -> dict[str, Any]:
    now = dt.datetime.now(dt.timezone.utc).isoformat()
    return {
        "record_type": "macos-runtime-compatibility-results",
        "schema_version": 1,
        "source_tree_sha256": tree,
        "candidate": candidate,
        "status": "BLOCKED",
        "started_utc": now,
        "finished_utc": now,
        "targets": [
            {"id": target_id, "status": "BLOCKED", "reason": reason}
            for target_id in TARGET_IDS
        ],
    }


def _verified_run_artifacts(evidence_directory: pathlib.Path) -> dict[str, dict]:
    root_relative = evidence_directory.resolve().relative_to(ROOT.resolve()).as_posix()
    return {
        (pathlib.PurePosixPath(root_relative) / entry["path"]).as_posix(): {
            **entry, "path": (pathlib.PurePosixPath(root_relative) / entry["path"]).as_posix(),
        }
        for entry in artifact_manifest(evidence_directory)
    }


def _copy_runtime_report(source_directory: pathlib.Path, destination_directory: pathlib.Path) -> dict[str, Any]:
    report_path = source_directory / "compatibility-matrix-results.json"
    if report_path.is_symlink():
        raise HarnessContractError("compatibility report must not be symlinked")
    report = json.loads(report_path.read_text(encoding="utf-8"))
    if not isinstance(report, dict) or not isinstance(report.get("targets"), list):
        raise HarnessContractError("compatibility report targets must be a list")
    evidence_root = destination_directory / "runtime-evidence"
    if evidence_root.exists():
        shutil.rmtree(evidence_root)
    evidence_root.mkdir(parents=True)
    for target in report["targets"]:
        if not isinstance(target, dict) or target.get("status") != "PASS":
            continue
        relative = target.get("observation_path")
        pure = pathlib.PurePosixPath(relative) if isinstance(relative, str) else None
        if pure is None or pure.is_absolute() or not pure.parts or ".." in pure.parts:
            raise HarnessContractError("compatibility observation path must be a safe relative path")
        source = source_directory / pure
        resolved = source.resolve(strict=True)
        resolved.relative_to(source_directory.resolve())
        if source.is_symlink() or not source.is_file():
            raise HarnessContractError("compatibility observation must be a regular file")
        destination = evidence_root / pure.name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
        target["observation_path"] = (pathlib.PurePosixPath("runtime-evidence") / pure.name).as_posix()
    destination_report = destination_directory / "compatibility-matrix-results.json"
    destination_report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--runtime-evidence-dir",
        default=os.environ.get("PANESKETCH_COMPATIBILITY_EVIDENCE_DIR"),
        help="directory with compatibility-matrix-results.json and its typed observations",
    )
    args = parser.parse_args()
    output_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not output_value:
        print("PANESKETCH_EVIDENCE_DIR is required", file=sys.stderr)
        return 2
    output_directory = pathlib.Path(output_value)
    tree, errors = tree_fingerprint(ROOT)
    if errors:
        print("Cannot fingerprint project inputs", file=sys.stderr)
        return 1
    try:
        validate_compatibility_metadata()
        candidate = load_current_candidate(ROOT, tree)
        output_directory.mkdir(parents=True, exist_ok=True)
        if args.runtime_evidence_dir and candidate is not None:
            input_directory = pathlib.Path(args.runtime_evidence_dir).resolve(strict=True)
            if not input_directory.is_dir():
                raise HarnessContractError("runtime evidence input must be a directory")
            report = _copy_runtime_report(input_directory, output_directory)
            validate_runtime_report(
                report, expected_tree=tree, expected_candidate=candidate,
                evidence_root=output_directory,
                verified_artifacts=_verified_run_artifacts(output_directory),
            )
        else:
            report = blocked_report(
                tree,
                ("No v1.0.0 package matching the current source tree is available."
                 if candidate is None else
                 "No isolated macOS 15 host and current-stable runtime observations were supplied."),
                candidate,
            )
            destination = output_directory / "compatibility-matrix-results.json"
            destination.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            validate_runtime_report(report, expected_tree=tree, expected_candidate=candidate)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, HarnessContractError, ValueError) as error:
        print(f"Compatibility matrix report failed validation: {error}", file=sys.stderr)
        return 1
    print(f"{report['status']}: macOS 15 and current-stable target status recorded.")
    print(f"Evidence: {(output_directory / 'compatibility-matrix-results.json').name}")
    return {"PASS": 0, "FAIL": 1, "BLOCKED": 10, "NOT_RUN": 11}[report["status"]]


if __name__ == "__main__":
    raise SystemExit(main())

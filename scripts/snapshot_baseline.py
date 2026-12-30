#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
import pathlib
import platform
from typing import Any

from acceptance_index import _png_dimensions, _schema_version_is_one
from snapshot_contract import expected_snapshot_names
from verification_support import tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts"
BASELINE_ROOT = ROOT / "Tests/Fixtures/VisualBaselines"
CRITERION_ID = "V06.local.source-controlled-ui-snapshot-regressions"
BASELINE_COMPARISON = "exact PNG SHA-256 within matching OS and architecture"


def _safe_project_path(path: pathlib.Path, *, project_root: pathlib.Path = ROOT) -> pathlib.Path | None:
    root_path = pathlib.Path(os.path.abspath(project_root))
    candidate = pathlib.Path(os.path.abspath(path))
    # The project root is the trust boundary. If it is itself a symlink, a
    # relative child can resolve outside the caller's intended project tree.
    if root_path.is_symlink():
        return None
    try:
        relative = candidate.relative_to(root_path)
    except ValueError:
        return None
    cursor = root_path
    for component in relative.parts:
        cursor = cursor / component
        if cursor.is_symlink():
            return None
    try:
        resolved_root = root_path.resolve(strict=True)
        resolved_candidate = candidate.resolve(strict=True)
        resolved_candidate.relative_to(resolved_root)
    except (OSError, RuntimeError, ValueError):
        return None
    return resolved_candidate


def _read_manifest(path: pathlib.Path) -> tuple[dict[str, Any] | None, list[str]]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None, ["visual baseline manifest is missing or invalid JSON"]
    if not isinstance(data, dict) or data.get("record_type") != "panesketch-visual-baseline":
        return None, ["visual baseline manifest has an unsupported record type"]
    if not _schema_version_is_one(data.get("schema_version")):
        return None, ["visual baseline manifest has an unsupported schema version"]
    if not isinstance(data.get("snapshots"), list):
        return None, ["visual baseline manifest snapshot list is invalid"]
    captured_tree = data.get("captured_from_tree")
    if (not isinstance(data.get("platform"), str)
            or not isinstance(data.get("architecture"), str)
            or not isinstance(captured_tree, str) or len(captured_tree) != 64
            or any(character not in "0123456789abcdef" for character in captured_tree)
            or data.get("comparison") != BASELINE_COMPARISON):
        return None, ["visual baseline manifest is missing source or environment identity"]
    return data, []


def baseline_manifest_status(
    path: pathlib.Path, *, project_root: pathlib.Path = ROOT,
) -> tuple[str, dict[str, Any] | None, list[str]]:
    root_path = pathlib.Path(os.path.abspath(project_root))
    manifest_path = pathlib.Path(os.path.abspath(path))
    try:
        relative = manifest_path.relative_to(root_path)
    except ValueError:
        return "FAIL", None, ["visual baseline path is outside the project root"]
    cursor = root_path
    components = relative.parts
    for index, component in enumerate(components):
        cursor = cursor / component
        if cursor.is_symlink():
            return "FAIL", None, ["visual baseline path contains a symbolic link"]
        if not cursor.exists():
            return "NOT_RUN", None, []
        if index < len(components) - 1 and not cursor.is_dir():
            return "FAIL", None, ["visual baseline parent is not a directory"]
        if index == len(components) - 1 and not cursor.is_file():
            return "FAIL", None, ["visual baseline manifest is not a regular file"]
    manifest, errors = _read_manifest(manifest_path)
    if errors or manifest is None:
        return "FAIL", None, errors
    return "PASS", manifest, []


def compare_png_sets(
    actual_directory: pathlib.Path, baseline_directory: pathlib.Path,
    baseline_manifest: dict[str, Any], *, current_platform: str, current_architecture: str,
    expected_names: set[str] | None = None,
) -> list[str]:
    errors: list[str] = []
    if baseline_manifest.get("platform") != current_platform:
        return ["no visual baseline exists for this operating system version"]
    if baseline_manifest.get("architecture") != current_architecture:
        return ["no visual baseline exists for this CPU architecture"]
    entries = baseline_manifest["snapshots"]
    by_name: dict[str, dict[str, Any]] = {}
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
            errors.append("visual baseline manifest contains a malformed snapshot entry")
            continue
        name = entry["path"]
        if pathlib.Path(name).name != name or name in by_name:
            errors.append("visual baseline manifest contains an unsafe or duplicate snapshot name")
            continue
        by_name[name] = entry
    expected = expected_names if expected_names is not None else expected_snapshot_names()
    if set(by_name) != expected:
        errors.append("visual baseline manifest does not contain the exact expected snapshot set")
    actual_files = {path.name: path for path in actual_directory.glob("*.png")}
    baseline_files = {path.name: path for path in baseline_directory.glob("*.png")}
    if set(actual_files) != expected:
        errors.append("rendered snapshots do not contain the exact expected PNG set")
    if set(baseline_files) != expected:
        errors.append("source-controlled baseline does not contain the exact expected PNG set")
    for name in sorted(expected & set(actual_files) & set(baseline_files) & set(by_name)):
        actual = actual_files[name]
        baseline = baseline_files[name]
        if actual.is_symlink() or baseline.is_symlink():
            errors.append(f"{name}: symbolic links are not allowed")
            continue
        try:
            actual_data = actual.read_bytes()
            baseline_data = baseline.read_bytes()
        except OSError:
            errors.append(f"{name}: snapshot cannot be read")
            continue
        entry = by_name[name]
        baseline_sha = hashlib.sha256(baseline_data).hexdigest()
        actual_sha = hashlib.sha256(actual_data).hexdigest()
        actual_dimensions = _png_dimensions(actual_data)
        baseline_dimensions = _png_dimensions(baseline_data)
        expected_dimensions = (entry.get("pixel_width"), entry.get("pixel_height"))
        if (actual_dimensions != expected_dimensions or baseline_dimensions != expected_dimensions
                or len(baseline_data) != entry.get("bytes")
                or baseline_sha != entry.get("sha256")):
            errors.append(f"{name}: baseline content disagrees with its source-controlled manifest")
            continue
        if len(actual_data) != entry.get("bytes") or actual_sha != entry.get("sha256"):
            errors.append(f"{name}: rendered output differs from the source-controlled baseline")
    return errors


def latest_snapshot_preflight(current_tree: str) -> tuple[pathlib.Path | None, dict[str, Any] | None]:
    artifacts_root = _safe_project_path(ARTIFACTS, project_root=ROOT)
    if artifacts_root is None:
        return None, None
    candidates = sorted(
        ARTIFACTS.glob("*-ui-snapshot-preflight"),
        key=lambda path: path.stat().st_mtime if not path.is_symlink() else 0,
        reverse=True,
    )
    for directory in candidates:
        safe_directory = _safe_project_path(directory, project_root=ROOT)
        if safe_directory is None or not directory.is_dir():
            continue
        result_path = directory / "result.json"
        if result_path.is_symlink() or not result_path.is_file():
            continue
        try:
            record = json.loads(result_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            continue
        if isinstance(record, dict) and record.get("tree_identity") == current_tree:
            return directory, record
    return None, None


def validate_snapshot_preflight(
    directory: pathlib.Path, record: dict[str, Any], current_tree: str,
) -> tuple[dict[str, pathlib.Path], list[str]]:
    errors: list[str] = []
    safe_directory = _safe_project_path(directory, project_root=ROOT)
    if safe_directory is None:
        return {}, ["snapshot preflight directory is outside the project or contains a symbolic link"]
    if (record.get("check") != "ui-snapshot-preflight"
            or record.get("requirement") != "V06-OFFSCREEN-SNAPSHOT-PREFLIGHT"
            or record.get("status") != "PASS" or record.get("exit_code") != 0
            or record.get("tree_sha256_before") != current_tree
            or record.get("tree_sha256_after") != current_tree):
        return {}, ["current-tree snapshot preflight did not pass"]
    raw_artifacts = record.get("artifacts")
    if not isinstance(raw_artifacts, list):
        return {}, ["snapshot preflight artifact manifest is invalid"]
    by_name: dict[str, dict[str, Any]] = {}
    for item in raw_artifacts:
        if not isinstance(item, dict) or not isinstance(item.get("path"), str):
            errors.append("snapshot preflight contains a malformed artifact entry")
            continue
        name = pathlib.Path(item["path"]).name
        if pathlib.Path(item["path"]).name != item["path"] or name in by_name:
            errors.append("snapshot preflight contains an unsafe or duplicate artifact name")
            continue
        by_name[name] = item

    manifest_path = directory / "snapshot-manifest.json"
    if manifest_path.is_symlink() or "snapshot-manifest.json" not in by_name:
        return {}, ["snapshot preflight manifest is missing or linked"]
    try:
        snapshot_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return {}, ["snapshot preflight manifest is invalid"]
    if (not isinstance(snapshot_manifest, dict)
            or snapshot_manifest.get("record_type") != "offscreen-ui-snapshot-manifest"
            or not _schema_version_is_one(snapshot_manifest.get("schema_version"))
            or snapshot_manifest.get("source_tree_sha256") != current_tree
            or snapshot_manifest.get("rendering") != "offscreen NSHostingView"):
        return {}, ["snapshot preflight manifest identity is inconsistent"]
    entries = snapshot_manifest.get("snapshots")
    expected = expected_snapshot_names()
    if not isinstance(entries, list) or len(entries) != len(expected):
        return {}, ["snapshot preflight has an incomplete image manifest"]
    image_paths: dict[str, pathlib.Path] = {}
    expected_directory = directory.relative_to(ROOT).as_posix()
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
            errors.append("snapshot preflight contains a malformed snapshot entry")
            continue
        if set(entry) != {"path", "bytes", "sha256", "pixel_width", "pixel_height", "color_type"}:
            errors.append("snapshot preflight contains an incomplete snapshot entry")
            continue
        name = pathlib.Path(entry["path"]).name
        relative = pathlib.PurePosixPath(entry["path"])
        if (relative.is_absolute() or ".." in relative.parts
                or relative.parent.as_posix() != expected_directory
                or name in image_paths or name not in expected):
            errors.append("snapshot preflight contains an unsafe or duplicate snapshot path")
            continue
        image_path = ROOT.joinpath(*relative.parts)
        if _safe_project_path(image_path, project_root=ROOT) != image_path:
            errors.append(f"{name}: snapshot preflight image is outside the project or linked")
            continue
        artifact = by_name.get(name)
        if image_path.is_symlink() or not image_path.is_file() or artifact is None:
            errors.append(f"{name}: snapshot preflight image is missing or linked")
            continue
        try:
            image_data = image_path.read_bytes()
        except OSError:
            errors.append(f"{name}: snapshot preflight image cannot be read")
            continue
        image_sha = hashlib.sha256(image_data).hexdigest()
        dimensions = _png_dimensions(image_data)
        if (len(image_data) != entry.get("bytes") or image_sha != entry.get("sha256")
                or len(image_data) != artifact.get("bytes")
                or image_sha != artifact.get("sha256")
                or dimensions != (entry.get("pixel_width"), entry.get("pixel_height"))):
            errors.append(f"{name}: image bytes disagree with snapshot or runner evidence")
            continue
        image_paths[name] = image_path
    if set(image_paths) != expected:
        errors.append("snapshot preflight image set does not match the expected snapshots")
    return image_paths, errors


def _write_reports(
    evidence_directory: pathlib.Path, status: str, source_tree: str,
    source_path: str | None, baseline_path: str, snapshot_count: int, errors: list[str],
) -> None:
    report = {
        "record_type": "visual-baseline-comparison",
        "schema_version": 1,
        "source_tree_sha256": source_tree,
        "status": status,
        "snapshot_preflight_evidence": source_path,
        "baseline_directory": baseline_path,
        "snapshot_count": snapshot_count,
        "errors": errors,
    }
    (evidence_directory / "snapshot-baseline-results.json").write_text(
        json.dumps(report, indent=2) + "\n", encoding="utf-8")
    criterion_report = {
        "record_type": "acceptance-criterion-results",
        "schema_version": 1,
        "source_tree_sha256": source_tree,
        "criteria": {
            CRITERION_ID: {"criterion_id": CRITERION_ID, "status": status},
        },
    }
    (evidence_directory / "criterion-results.json").write_text(
        json.dumps(criterion_report, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    output_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not output_value:
        print("FAIL: PANESKETCH_EVIDENCE_DIR is required")
        return 1
    evidence_directory = pathlib.Path(output_value)
    safe_artifacts = _safe_project_path(ARTIFACTS, project_root=ROOT)
    if safe_artifacts is None:
        print("FAIL: project artifacts directory contains a symbolic link")
        return 1
    try:
        safe_evidence = _safe_project_path(evidence_directory, project_root=ROOT)
        if safe_evidence is None:
            raise ValueError
        safe_evidence.relative_to(safe_artifacts)
    except ValueError:
        print("FAIL: evidence directory must be inside the project artifacts directory")
        return 1

    source_tree, tree_errors = tree_fingerprint(ROOT)
    if tree_errors:
        print("FAIL: source tree could not be fingerprinted")
        return 1
    current_platform = platform.platform()
    current_architecture = platform.machine()
    baseline_directory = BASELINE_ROOT / (
        f"macos-{platform.mac_ver()[0]}-{current_architecture}")
    manifest_path = baseline_directory / "baseline-manifest.json"
    baseline_status, baseline, baseline_errors = baseline_manifest_status(
        manifest_path, project_root=ROOT)
    source_directory, preflight_record = latest_snapshot_preflight(source_tree)
    source_relative = (source_directory.relative_to(ROOT).as_posix()
                       if source_directory is not None else None)
    baseline_relative = baseline_directory.relative_to(ROOT).as_posix()
    snapshot_count = 0
    errors: list[str] = []
    status = "NOT_RUN"

    if baseline_status == "FAIL":
        errors.extend(baseline_errors)
        status = "FAIL"
    elif baseline_status == "NOT_RUN":
        errors.append("no source-controlled baseline exists for this OS and architecture")
    elif source_directory is None or preflight_record is None:
        errors.append("no passing snapshot preflight exists for the current source tree")
    else:
        image_paths, preflight_errors = validate_snapshot_preflight(
            source_directory, preflight_record, source_tree)
        if preflight_errors:
            errors.extend(preflight_errors)
            status = "FAIL"
        elif baseline is None:
            errors.append("source-controlled baseline manifest was not loaded")
            status = "FAIL"
        else:
            snapshot_count = len(image_paths)
            errors = compare_png_sets(
                source_directory, baseline_directory, baseline,
                current_platform=current_platform, current_architecture=current_architecture)
            status = "FAIL" if errors else "PASS"

    _write_reports(
        evidence_directory, status, source_tree, source_relative, baseline_relative,
        snapshot_count, errors)
    for error in errors:
        print(f"{status}: {error}")
    if status == "PASS":
        print(
            f"PASS: all {snapshot_count} snapshots exactly match the source-controlled "
            f"{current_platform}/{current_architecture} baseline.")
        return 0
    if status == "NOT_RUN":
        print("NOT_RUN: baseline comparison requires current-tree snapshot and matching OS evidence")
        return 11
    return 1


if __name__ == "__main__":
    raise SystemExit(main())

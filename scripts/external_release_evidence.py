#!/usr/bin/env python3
"""Strictly validate typed observations for real and formal release criteria."""
from __future__ import annotations

import copy
import datetime as dt
import hashlib
import json
import math
import os
import pathlib
import stat
import shutil
import tempfile
from typing import Any

CRITERIA: dict[str, dict[str, set[str]]] = {
    "M8.real.real-desktop-demo-and-installation-review": {
        "isolated-install-first-launch", "authorization-onboarding",
        "quit-and-relaunch", "installation-review", "15-second-desktop-demo",
    },
    "R10.formal.signed-notarized-distribution-and-install-upgrade": {
        "developer-id-signing", "notarization-and-stapling", "gatekeeper-first-launch",
        "clean-install", "upgrade-and-migration", "uninstall-cleanup",
    },
    "I08.formal.signed-update-chain-and-offline-privacy-validation": {
        "signed-update-acceptance", "invalid-signature-rejection",
        "automatic-check-opt-out", "offline-layout-import-export",
    },
}
EXTERNAL_CRITERION_IDS = set(CRITERIA)
MAX_EXTERNAL_JSON_BYTES = 16 * 1024 * 1024
CANDIDATE_FIELDS = {
    "version", "app_build_sha256", "app_bundle_sha256", "dmg_sha256",
    "signed", "notarized", "update_feed_configured",
}

CHECK_FIELDS: dict[str, dict[str, type | tuple[type, ...]]] = {
    "isolated-install-first-launch": {
        "install_location": str, "first_launch_status": str,
        "app_version": str, "app_bundle_sha256": str,
    },
    "authorization-onboarding": {
        "prompt_observed": bool, "permission_recovery_verified": bool,
        "app_responsive_after_permission_change": bool,
    },
    "quit-and-relaunch": {
        "quit_exit_code": int, "relaunch_ready": bool,
    },
    "installation-review": {
        "login_items": list, "orphaned_process_count": int,
        "listener_count_after_quit": int,
    },
    "15-second-desktop-demo": {
        "duration_seconds": (int, float), "video_sha256": str,
        "capture_path": str,
    },
    "developer-id-signing": {
        "team_id": str, "signing_identity": str,
        "codesign_verify_exit_code": int, "designated_requirement": str,
    },
    "notarization-and-stapling": {
        "submission_id": str, "notary_status": str, "ticket_stapled": bool,
    },
    "gatekeeper-first-launch": {
        "spctl_assessment": str, "first_launch_status": str,
    },
    "clean-install": {
        "installed_version": str, "install_status": str,
    },
    "upgrade-and-migration": {
        "from_version": str, "to_version": str,
        "migration_idempotent": bool, "rollback_verified": bool,
    },
    "uninstall-cleanup": {
        "orphaned_process_count": int, "login_item_count_after": int,
        "configuration_retained_tested": bool, "configuration_removed_tested": bool,
    },
    "signed-update-acceptance": {
        "update_signature_verified": bool, "update_installed": bool,
        "installed_version": str,
    },
    "invalid-signature-rejection": {
        "invalid_signature_rejected": bool, "modified_artifact_executed": bool,
    },
    "automatic-check-opt-out": {
        "automatic_checks_disabled": bool, "network_request_count": int,
    },
    "offline-layout-import-export": {
        "network_request_count": int, "layout_roundtrip_matches": bool,
        "identity_fields_present": bool,
    },
}


def _is_sha256(value: object) -> bool:
    return (isinstance(value, str) and len(value) == 64
            and any(character != "0" for character in value)
            and all(character in "0123456789abcdef" for character in value))


def _safe_relative_path(value: object) -> pathlib.PurePosixPath | None:
    if (not isinstance(value, str) or not value or "\\" in value or "\x00" in value
            or pathlib.PureWindowsPath(value).drive):
        return None
    pure = pathlib.PurePosixPath(value)
    if (pure.is_absolute() or not pure.parts
            or any(part in {"", ".", ".."} for part in value.split("/"))):
        return None
    return pure


def _unique_json_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"JSON object contains duplicate key {key!r}")
        result[key] = value
    return result


def _reject_nonstandard_json_constant(value: str) -> None:
    raise ValueError(f"JSON constant {value!r} is not permitted")


def _strict_json_loads(value: bytes | str, *, description: str) -> Any:
    try:
        text = value.decode("utf-8") if isinstance(value, bytes) else value
        return json.loads(
            text, object_pairs_hook=_unique_json_object,
            parse_constant=_reject_nonstandard_json_constant,
        )
    except (UnicodeDecodeError, ValueError, RecursionError) as error:
        raise ValueError(f"{description} is invalid or too deeply nested JSON") from error


def _canonical_json_bytes(value: object, *, description: str) -> bytes:
    try:
        return json.dumps(
            value, sort_keys=True, separators=(",", ":"), allow_nan=False,
        ).encode("utf-8")
    except (TypeError, ValueError) as error:
        raise ValueError(f"{description} is not canonical JSON data") from error


def _source_shaped_report(report: object, *, imported: bool) -> dict[str, Any]:
    if not isinstance(report, dict) or not isinstance(report.get("criteria"), dict):
        raise ValueError("reviewed report must contain a criteria object")
    source_report = copy.deepcopy(report)
    if not imported:
        return source_report
    criteria = source_report["criteria"]
    for detail in criteria.values():
        if not isinstance(detail, dict) or not isinstance(detail.get("checks"), list):
            raise ValueError("imported criterion must contain a checks list")
        for check in detail["checks"]:
            if not isinstance(check, dict) or not isinstance(check.get("evidence"), list):
                raise ValueError("imported check must contain an evidence list")
            source_paths: list[str] = []
            for relative in check["evidence"]:
                pure = _safe_relative_path(relative)
                if pure is None or pure.parts[0] != "external-evidence" or len(pure.parts) < 2:
                    raise ValueError("imported report evidence path is not normalized")
                source_paths.append(pathlib.PurePosixPath(*pure.parts[1:]).as_posix())
            check["evidence"] = source_paths
            observation = check.get("observation")
            if isinstance(observation, dict) and isinstance(observation.get("capture_path"), str):
                capture = _safe_relative_path(observation["capture_path"])
                if (capture is None or capture.parts[0] != "external-evidence"
                        or len(capture.parts) < 2):
                    raise ValueError("imported report capture path is not normalized")
                observation["capture_path"] = pathlib.PurePosixPath(*capture.parts[1:]).as_posix()
    return source_report


def _container_signature_is_valid(
    suffix: str, header: bytes, trailer: bytes, size: int,
) -> bool:
    if suffix in {".mp4", ".m4v", ".mov"}:
        return (size >= 24 and header[4:8] == b"ftyp"
                and int.from_bytes(header[:4], "big") >= 16)
    if suffix == ".gif":
        return (size >= 14 and header[:6] in {b"GIF87a", b"GIF89a"}
                and b"\x2c" in header[10:] and b"\x3b" in trailer)
    if suffix in {".mkv", ".webm"}:
        return size >= 16 and header[:4] == b"\x1a\x45\xdf\xa3"
    if suffix == ".avi":
        return size >= 16 and header[:4] == b"RIFF" and header[8:12] == b"AVI "
    return False


def _file_stat_signature(stat_result: os.stat_result) -> tuple[int, int, int, int, int]:
    return (
        stat_result.st_dev, stat_result.st_ino, stat_result.st_size,
        stat_result.st_mtime_ns, stat_result.st_ctime_ns,
    )


def _resolve_strict(path: pathlib.Path) -> pathlib.Path:
    try:
        return path.resolve(strict=True)
    except (OSError, RuntimeError, RecursionError) as error:
        raise OSError("path cannot be resolved safely") from error


def _resolve_non_strict(path: pathlib.Path) -> pathlib.Path:
    try:
        return path.resolve(strict=False)
    except (OSError, RuntimeError, RecursionError) as error:
        raise OSError("path cannot be resolved safely") from error


def _open_regular_file_descriptor(
    path: pathlib.Path, *, allowed_root: pathlib.Path | None = None,
) -> int:
    if not all(hasattr(os, flag_name) for flag_name in ("O_DIRECTORY", "O_NOFOLLOW", "O_NONBLOCK")):
        raise OSError("secure regular-file opening is unavailable on this platform")
    if os.open not in os.supports_dir_fd:
        raise OSError("directory-relative file opening is unavailable on this platform")
    absolute_path = _resolve_strict(path.parent) / path.name
    if allowed_root is not None:
        try:
            absolute_path.parent.relative_to(_resolve_strict(allowed_root))
        except (OSError, RuntimeError, ValueError) as error:
            raise OSError("file parent is outside the allowed directory") from error
    if len(absolute_path.parts) < 2:
        raise OSError("file path must name a file below a directory")
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK
    file_flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    directory_descriptor = os.open(os.sep, directory_flags)
    try:
        for component in absolute_path.parts[1:-1]:
            if component in {"", ".", ".."}:
                raise OSError("file path contains an unsafe component")
            next_descriptor = os.open(
                component, directory_flags, dir_fd=directory_descriptor,
            )
            os.close(directory_descriptor)
            directory_descriptor = next_descriptor
        file_descriptor = os.open(
            absolute_path.parts[-1], file_flags, dir_fd=directory_descriptor,
        )
        try:
            if not stat.S_ISREG(os.fstat(file_descriptor).st_mode):
                raise OSError("path does not reference a regular file")
        except OSError:
            os.close(file_descriptor)
            raise
        return file_descriptor
    finally:
        os.close(directory_descriptor)


def _read_stable_bytes(
    path: pathlib.Path, *, maximum_bytes: int, allowed_root: pathlib.Path | None = None,
) -> bytes:
    with os.fdopen(
        _open_regular_file_descriptor(path, allowed_root=allowed_root), "rb",
    ) as source:
        before = os.fstat(source.fileno())
        if before.st_size > maximum_bytes:
            raise ValueError("external JSON file exceeds the size limit")
        data = source.read(maximum_bytes + 1)
        after = os.fstat(source.fileno())
    if (len(data) > maximum_bytes or len(data) != after.st_size
            or _file_stat_signature(before) != _file_stat_signature(after)):
        raise OSError("file changed while being read")
    return data


def _hash_recording_file(
    path: pathlib.Path, *, allowed_root: pathlib.Path | None = None,
) -> tuple[int, str, bool]:
    digest = hashlib.sha256()
    header = bytearray()
    trailer = b""
    byte_count = 0
    with os.fdopen(
        _open_regular_file_descriptor(path, allowed_root=allowed_root), "rb",
    ) as source:
        before = os.fstat(source.fileno())
        while chunk := source.read(1024 * 1024):
            if len(header) < 64:
                header.extend(chunk[:64 - len(header)])
            trailer = (trailer + chunk)[-64:]
            digest.update(chunk)
            byte_count += len(chunk)
        after = os.fstat(source.fileno())
    if (_file_stat_signature(before) != _file_stat_signature(after)
            or byte_count != after.st_size):
        raise OSError("recording changed while being read")
    valid_container = _container_signature_is_valid(
        path.suffix.lower(), bytes(header), trailer, byte_count,
    )
    return byte_count, digest.hexdigest(), valid_container


def _timestamp(value: object) -> dt.datetime | None:
    if not isinstance(value, str):
        return None
    try:
        parsed = dt.datetime.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.tzinfo is not None else None


def _hash_file(
    path: pathlib.Path, *, allowed_root: pathlib.Path | None = None,
) -> tuple[int, str]:
    digest = hashlib.sha256()
    byte_count = 0
    with os.fdopen(
        _open_regular_file_descriptor(path, allowed_root=allowed_root), "rb",
    ) as source:
        before = os.fstat(source.fileno())
        while chunk := source.read(1024 * 1024):
            digest.update(chunk)
            byte_count += len(chunk)
        after = os.fstat(source.fileno())
    if (_file_stat_signature(before) != _file_stat_signature(after)
            or byte_count != after.st_size):
        raise OSError("file changed while being hashed")
    return byte_count, digest.hexdigest()


def _copy_and_hash_file(
    source: pathlib.Path, destination: pathlib.Path, *, allowed_root: pathlib.Path,
) -> tuple[int, str]:
    digest = hashlib.sha256()
    byte_count = 0
    with os.fdopen(
        _open_regular_file_descriptor(source, allowed_root=allowed_root), "rb",
    ) as source_stream, destination.open("wb") as destination_stream:
        before = os.fstat(source_stream.fileno())
        while chunk := source_stream.read(1024 * 1024):
            destination_stream.write(chunk)
            digest.update(chunk)
            byte_count += len(chunk)
        after = os.fstat(source_stream.fileno())
    if (_file_stat_signature(before) != _file_stat_signature(after)
            or byte_count != after.st_size):
        raise OSError("source changed while being copied")
    return byte_count, digest.hexdigest()


_IMPORT_MANIFEST_UNSET = object()


def _load_import_manifest(
    report_directory: pathlib.Path, *,
    verified_artifacts: dict[str, dict] | None = None,
    project_root: pathlib.Path | None = None,
) -> dict[str, Any] | None:
    if (verified_artifacts is None) != (project_root is None):
        raise ValueError("import-manifest verification requires both an inventory and project root")
    import_path = report_directory / "external-evidence-import-manifest.json"
    if import_path.is_symlink():
        raise ValueError("external evidence import manifest must not be a symlink")
    if not import_path.exists():
        return None
    try:
        import_bytes = _read_stable_bytes(
            import_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES, allowed_root=report_directory,
        )
        loaded_manifest = _strict_json_loads(
            import_bytes,
            description="external evidence import manifest",
        )
    except (OSError, ValueError) as error:
        raise ValueError("external evidence import manifest is malformed") from error
    if (not isinstance(loaded_manifest, dict)
            or set(loaded_manifest) != {
                "record_type", "schema_version", "source_report_sha256",
                "source_report_bytes", "source_report_path", "imported_files", "notice",
            }
            or loaded_manifest.get("record_type") != "panesketch-external-release-evidence-import"
            or type(loaded_manifest.get("schema_version")) is not int
            or loaded_manifest["schema_version"] != 2
            or not _is_sha256(loaded_manifest.get("source_report_sha256"))
            or type(loaded_manifest.get("source_report_bytes")) is not int
            or loaded_manifest["source_report_bytes"] <= 0
            or loaded_manifest.get("source_report_path") != "external-release-evidence.source.json"
            or not isinstance(loaded_manifest.get("imported_files"), dict)
            or not isinstance(loaded_manifest.get("notice"), str)):
        raise ValueError("external evidence import manifest has an invalid schema")
    if verified_artifacts is not None and project_root is not None:
        try:
            relative = _resolve_strict(import_path).relative_to(
                _resolve_strict(project_root)
            ).as_posix()
        except (OSError, RuntimeError, ValueError) as error:
            raise ValueError("external evidence import manifest is outside the project") from error
        artifact = verified_artifacts.get(relative)
        if (not isinstance(artifact, dict) or type(artifact.get("bytes")) is not int
                or not _is_sha256(artifact.get("sha256"))
                or artifact["bytes"] != len(import_bytes)
                or artifact["sha256"] != hashlib.sha256(import_bytes).hexdigest()):
            raise ValueError("external evidence import manifest does not match the artifact inventory")
    return loaded_manifest


def _validate_imported_source_report(
    report: object, *, report_directory: pathlib.Path, import_manifest: dict[str, Any],
    verified_artifacts: dict[str, dict], project_root: pathlib.Path,
) -> bool:
    source_path = report_directory / import_manifest["source_report_path"]
    if source_path.is_symlink() or not source_path.is_file():
        return False
    try:
        source_bytes = _read_stable_bytes(
            source_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES, allowed_root=report_directory,
        )
        source_report = _strict_json_loads(
            source_bytes, description="retained source release report",
        )
        normalized_report = _source_shaped_report(report, imported=True)
        source_canonical = _canonical_json_bytes(
            source_report, description="retained source release report",
        )
        normalized_canonical = _canonical_json_bytes(
            normalized_report, description="normalized imported release report",
        )
        artifact_relative = _resolve_strict(source_path).relative_to(
            _resolve_strict(project_root)
        ).as_posix()
    except (OSError, RuntimeError, TypeError, ValueError):
        return False
    artifact = verified_artifacts.get(artifact_relative)
    return (
        len(source_bytes) == import_manifest["source_report_bytes"]
        and hashlib.sha256(source_bytes).hexdigest() == import_manifest["source_report_sha256"]
        and source_canonical == normalized_canonical
        and isinstance(artifact, dict)
        and type(artifact.get("bytes")) is int
        and _is_sha256(artifact.get("sha256"))
        and artifact["bytes"] == len(source_bytes)
        and artifact["sha256"] == hashlib.sha256(source_bytes).hexdigest()
    )


def reviewed_source_evidence_manifest_sha256(
    report: object, *, report_directory: pathlib.Path,
    import_manifest: dict[str, Any] | None | object = _IMPORT_MANIFEST_UNSET,
    verified_artifacts: dict[str, dict] | None = None,
    project_root: pathlib.Path | None = None,
) -> str:
    """Hash the canonical source-path-to-content map for passing criteria.

    Imported reports use source hashes retained by the import manifest. Evidence
    files stay byte-for-byte unchanged while report references are rewritten. The
    manifest is provenance metadata, not an authenticated identity or observation.
    Current copied-file bytes are checked against both source and copy hashes.
    """
    if not isinstance(report, dict) or not isinstance(report.get("criteria"), dict):
        raise ValueError("reviewed evidence report must contain a criteria object")
    if (verified_artifacts is None) != (project_root is None):
        raise ValueError("artifact verification requires both an inventory and a project root")
    if import_manifest is _IMPORT_MANIFEST_UNSET:
        import_manifest = _load_import_manifest(report_directory)

    files: dict[str, str] = {}
    for criterion in report["criteria"].values():
        if not isinstance(criterion, dict) or criterion.get("status") != "PASS":
            continue
        checks = criterion.get("checks")
        if not isinstance(checks, list):
            raise ValueError("reviewed passing criterion must contain a checks list")
        for check in checks:
            evidence = check.get("evidence") if isinstance(check, dict) else None
            if not isinstance(evidence, list):
                raise ValueError("reviewed check must contain an evidence list")
            if any(_safe_relative_path(relative) is None for relative in evidence):
                raise ValueError("reviewed evidence path must be safe and relative")
            if len(evidence) != len(set(evidence)):
                raise ValueError("reviewed check contains duplicate evidence paths")
            for relative in evidence:
                pure = _safe_relative_path(relative)
                if pure is None:
                    raise ValueError("reviewed evidence path must be safe and relative")
                if import_manifest is None:
                    source_path = report_directory.joinpath(*pure.parts)
                    try:
                        report_root = _resolve_strict(report_directory)
                        resolved_path = _resolve_strict(source_path)
                        resolved_path.relative_to(report_root)
                    except (OSError, RuntimeError, ValueError) as error:
                        raise ValueError("reviewed evidence path escapes or is missing") from error
                    current = report_directory
                    for part in pure.parts:
                        current /= part
                        if current.is_symlink():
                            raise ValueError("reviewed evidence path must not traverse symlinks")
                    if not source_path.is_file():
                        raise ValueError("reviewed evidence must reference a regular file")
                    byte_count, digest = _hash_file(
                        source_path, allowed_root=report_directory,
                    )
                    if byte_count <= 0:
                        raise ValueError("reviewed evidence file must not be empty")
                    source_key = pure.as_posix()
                    artifact_path = source_path
                else:
                    if pure.parts[0] != "external-evidence" or len(pure.parts) < 2:
                        raise ValueError("imported evidence path must include its evidence directory")
                    source_key = pathlib.PurePosixPath(*pure.parts[1:]).as_posix()
                    imported = import_manifest["imported_files"].get(source_key)
                    if (not isinstance(imported, dict) or set(imported) != {
                            "source_bytes", "source_sha256", "copied_path",
                            "copied_bytes", "copied_sha256", "normalization",
                        }
                            or type(imported.get("source_bytes")) is not int
                            or imported["source_bytes"] <= 0
                            or not _is_sha256(imported.get("source_sha256"))
                            or imported.get("copied_path") != pure.as_posix()
                            or type(imported.get("copied_bytes")) is not int
                            or imported["copied_bytes"] <= 0
                            or not _is_sha256(imported.get("copied_sha256"))
                            or imported.get("normalization") not in {"copy", "capture-path-referenced"}):
                        raise ValueError("imported evidence manifest entry is invalid")
                    copied_path = report_directory.joinpath(*pure.parts)
                    try:
                        report_root = _resolve_strict(report_directory)
                        _resolve_strict(copied_path).relative_to(report_root)
                    except (OSError, RuntimeError, ValueError) as error:
                        raise ValueError("imported evidence path escapes or is missing") from error
                    current = report_directory
                    for part in pure.parts:
                        current /= part
                        if current.is_symlink():
                            raise ValueError("imported evidence path must not traverse symlinks")
                    if not copied_path.is_file():
                        raise ValueError("imported evidence must reference a regular file")
                    copied_bytes, copied_digest = _hash_file(
                        copied_path, allowed_root=report_directory,
                    )
                    if (copied_bytes != imported["copied_bytes"]
                            or copied_digest != imported["copied_sha256"]):
                        raise ValueError("imported evidence bytes do not match the import manifest")
                    if (imported["source_bytes"] != copied_bytes
                            or imported["source_sha256"] != copied_digest):
                        raise ValueError("imported evidence bytes differ from their source bytes")
                    digest = imported["source_sha256"]
                    byte_count = copied_bytes
                    artifact_path = copied_path
                if verified_artifacts is not None and project_root is not None:
                    try:
                        artifact_relative = _resolve_strict(artifact_path).relative_to(
                            _resolve_strict(project_root)).as_posix()
                    except (OSError, RuntimeError, ValueError) as error:
                        raise ValueError("reviewed evidence path is outside the project") from error
                    artifact = verified_artifacts.get(artifact_relative)
                    if (not isinstance(artifact, dict)
                            or type(artifact.get("bytes")) is not int
                            or not _is_sha256(artifact.get("sha256"))
                            or artifact["bytes"] != byte_count
                            or artifact["sha256"] != digest):
                        raise ValueError("reviewed evidence does not match the artifact inventory")
                existing = files.get(source_key)
                if existing is not None and existing != digest:
                    raise ValueError("reviewed source path has conflicting content digests")
                files[source_key] = digest
    canonical = json.dumps(files, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def reviewed_report_manifest_sha256(report: object, *, imported: bool) -> str:
    """Hash report claims except the review object itself.

    The import process prefixes evidence and capture paths. Reverse that exact
    normalization before hashing so a review of the source report stays bound to
    the same report-level context after import.
    """
    if not isinstance(report, dict):
        raise ValueError("reviewed report must be a JSON object")
    reviewed_report = _source_shaped_report(
        {key: value for key, value in report.items() if key != "review"}, imported=imported,
    )
    canonical = _canonical_json_bytes(reviewed_report, description="reviewed report")
    return hashlib.sha256(canonical).hexdigest()


def _observation_is_valid(check_id: str, observation: object, candidate: dict[str, Any]) -> bool:
    fields = CHECK_FIELDS[check_id]
    if not isinstance(observation, dict) or set(observation) != set(fields):
        return False
    for field, expected_type in fields.items():
        value = observation[field]
        if expected_type is int and type(value) is not int:
            return False
        if expected_type is bool and type(value) is not bool:
            return False
        if expected_type is str and (not isinstance(value, str) or not value.strip()):
            return False
        if isinstance(expected_type, tuple) and (type(value) not in expected_type or not math.isfinite(value)):
            return False
        if expected_type is list and (not isinstance(value, list) or any(not isinstance(entry, str) or not entry for entry in value)):
            return False
    if check_id == "isolated-install-first-launch":
        return (observation["install_location"] == "isolated"
                and observation["first_launch_status"] == "PASS"
                and observation["app_version"] == candidate["version"]
                and observation["app_bundle_sha256"] == candidate["app_bundle_sha256"])
    if check_id == "authorization-onboarding":
        return (observation["prompt_observed"] is True
                and observation["permission_recovery_verified"] is True
                and observation["app_responsive_after_permission_change"] is True)
    if check_id == "quit-and-relaunch":
        return observation["quit_exit_code"] == 0 and observation["relaunch_ready"] is True
    if check_id == "installation-review":
        return (observation["login_items"] == []
                and observation["orphaned_process_count"] == 0
                and observation["listener_count_after_quit"] == 0)
    if check_id == "15-second-desktop-demo":
        return (observation["duration_seconds"] >= 15
                and _is_sha256(observation["video_sha256"])
                and _safe_relative_path(observation["capture_path"]) is not None)
    if check_id == "developer-id-signing":
        return (candidate["signed"] is True
                and observation["codesign_verify_exit_code"] == 0
                and not observation["team_id"].lower().startswith(("fixture", "example", "placeholder"))
                and not observation["signing_identity"].lower().startswith(("fixture", "example", "placeholder")))
    if check_id == "notarization-and-stapling":
        return (candidate["signed"] is True and candidate["notarized"] is True
                and observation["notary_status"] == "Accepted"
                and observation["ticket_stapled"] is True
                and not observation["submission_id"].lower().startswith(("fixture", "example", "placeholder")))
    if check_id == "gatekeeper-first-launch":
        return (candidate["signed"] is True and candidate["notarized"] is True
                and observation["spctl_assessment"] == "accepted"
                and observation["first_launch_status"] == "PASS")
    if check_id == "clean-install":
        return (candidate["signed"] is True and candidate["notarized"] is True
                and observation["installed_version"] == candidate["version"]
                and observation["install_status"] == "PASS")
    if check_id == "upgrade-and-migration":
        return (candidate["signed"] is True and candidate["notarized"] is True
                and observation["to_version"] == candidate["version"]
                and observation["migration_idempotent"] is True
                and observation["rollback_verified"] is True)
    if check_id == "uninstall-cleanup":
        return (candidate["signed"] is True and candidate["notarized"] is True
                and observation["orphaned_process_count"] == 0
                and observation["login_item_count_after"] == 0
                and observation["configuration_retained_tested"] is True
                and observation["configuration_removed_tested"] is True)
    if check_id == "signed-update-acceptance":
        return (candidate["signed"] is True and candidate["update_feed_configured"] is True
                and observation["update_signature_verified"] is True
                and observation["update_installed"] is True
                and observation["installed_version"] == candidate["version"])
    if check_id == "invalid-signature-rejection":
        return observation["invalid_signature_rejected"] is True and observation["modified_artifact_executed"] is False
    if check_id == "automatic-check-opt-out":
        return (candidate["update_feed_configured"] is True
                and observation["automatic_checks_disabled"] is True
                and observation["network_request_count"] == 0)
    if check_id == "offline-layout-import-export":
        return (observation["network_request_count"] == 0
                and observation["layout_roundtrip_matches"] is True
                and observation["identity_fields_present"] is False)
    return False


def validate_candidate_manifest(candidate: object, expected_tree: str) -> bool:
    if not isinstance(candidate, dict) or set(candidate) != {
        "record_type", "schema_version", "source_tree_sha256", *CANDIDATE_FIELDS,
    }:
        return False
    if (candidate.get("record_type") != "panesketch-release-candidate-artifacts"
            or type(candidate.get("schema_version")) is not int or candidate["schema_version"] != 1
            or candidate.get("source_tree_sha256") != expected_tree
            or candidate.get("version") != "1.0.0"
            or any(not _is_sha256(candidate.get(field)) for field in (
                "app_build_sha256", "app_bundle_sha256", "dmg_sha256"))
            or any(type(candidate.get(field)) is not bool for field in (
                "signed", "notarized", "update_feed_configured"))):
        return False
    return True


def copy_external_release_input(
    source_directory: pathlib.Path, destination_directory: pathlib.Path,
    *, project_root: pathlib.Path | None = None,
) -> dict[str, Any]:
    """Copy a report and referenced files, recording any path normalization."""
    if source_directory.is_symlink():
        raise ValueError("external release evidence input directory must not be a symlink")
    source_root = _resolve_strict(source_directory)
    if not source_root.is_dir():
        raise ValueError("external release evidence input must be a directory")
    if project_root is not None:
        try:
            repository_root = _resolve_strict(project_root)
            source_root.relative_to(repository_root)
        except ValueError:
            try:
                repository_root.relative_to(source_root)
            except ValueError:
                pass
            else:
                raise ValueError("external release evidence input directory must be outside the repository")
        else:
            raise ValueError("external release evidence input directory must be outside the repository")
    if destination_directory.is_symlink():
        raise ValueError("external release evidence destination must not be a symlink")
    destination_directory.mkdir(parents=True, exist_ok=True)
    destination_base = _resolve_strict(destination_directory)
    if not destination_base.is_dir():
        raise ValueError("external release evidence destination must be a directory")
    destination_root = destination_base / "external-evidence"
    outputs = (
        destination_root,
        destination_base / "external-release-evidence.json",
        destination_base / "external-evidence-import-manifest.json",
        destination_base / "external-release-evidence.source.json",
    )
    for output in outputs:
        if output.is_symlink():
            raise ValueError("external evidence output must not be a symlink")
        if output.exists():
            raise ValueError("external evidence output already exists for this run")
    try:
        _resolve_non_strict(destination_root).relative_to(source_root)
        destination_overlaps_source = True
    except ValueError:
        try:
            source_root.relative_to(_resolve_non_strict(destination_root))
            destination_overlaps_source = True
        except ValueError:
            destination_overlaps_source = False
        except OSError as error:
            raise ValueError("external release evidence destination cannot be resolved safely") from error
    except OSError as error:
        raise ValueError("external release evidence destination cannot be resolved safely") from error
    if destination_overlaps_source:
        raise ValueError("external release evidence source and destination must be separate")

    def safe_relative_path(value: object, label: str) -> pathlib.PurePosixPath:
        pure = _safe_relative_path(value)
        if pure is None:
            raise ValueError(f"{label} must be a safe POSIX relative path")
        return pure

    report_path = source_root / "external-release-evidence.json"
    if report_path.is_symlink() or not report_path.is_file():
        raise ValueError("external release evidence report must be a regular file")
    report_bytes = _read_stable_bytes(
        report_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES, allowed_root=source_root,
    )
    report = _strict_json_loads(report_bytes, description="external release report")
    if not isinstance(report, dict) or not isinstance(report.get("criteria"), dict):
        raise ValueError("external release report must contain a criteria object")
    staging_root = pathlib.Path(tempfile.mkdtemp(prefix=".external-evidence-stage-", dir=destination_base))
    staging_evidence = staging_root / "external-evidence"
    staging_evidence.mkdir()
    (staging_root / "external-release-evidence.source.json").write_bytes(report_bytes)
    imported_files: dict[str, dict[str, Any]] = {}
    try:
        for detail in report["criteria"].values():
            if not isinstance(detail, dict) or not isinstance(detail.get("checks"), list):
                raise ValueError("external criterion entries must contain a checks list")
            for check in detail["checks"]:
                if not isinstance(check, dict) or not isinstance(check.get("evidence"), list):
                    raise ValueError("external check entries must contain evidence paths")
                rewritten_paths = []
                for relative in check["evidence"]:
                    pure = safe_relative_path(relative, "external evidence path")
                    source_key = pure.as_posix()
                    existing_import = imported_files.get(source_key)
                    if existing_import is not None:
                        rewritten_paths.append(existing_import["copied_path"])
                        continue
                    source = source_root.joinpath(*pure.parts)
                    source_component = source_root
                    for part in pure.parts:
                        source_component /= part
                        if source_component.is_symlink():
                            raise ValueError("external evidence paths must not traverse symlinks")
                    resolved_source = _resolve_strict(source)
                    resolved_source.relative_to(source_root)
                    if not source.is_file():
                        raise ValueError("external evidence must reference regular files")
                    destination = staging_evidence.joinpath(*pure.parts)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    source_bytes, source_sha256 = _copy_and_hash_file(
                        source, destination, allowed_root=source_root,
                    )
                    normalization = "copy"
                    if destination.suffix.lower() == ".json":
                        try:
                            raw_observation = _strict_json_loads(
                                _read_stable_bytes(
                                    destination, maximum_bytes=MAX_EXTERNAL_JSON_BYTES,
                                    allowed_root=staging_root,
                                ),
                                description="external JSON evidence",
                            )
                        except (OSError, ValueError) as error:
                            raise ValueError("external JSON evidence is invalid") from error
                        if (isinstance(raw_observation, dict)
                                and isinstance(raw_observation.get("observation"), dict)):
                            capture_path = raw_observation["observation"].get("capture_path")
                            if isinstance(capture_path, str):
                                capture_relative = safe_relative_path(
                                    capture_path, "external capture path",
                                )
                                # Keep structured source evidence byte-for-byte. Only the
                                # report's reference is rewritten to the run-scoped location.
                                if capture_relative.as_posix() != capture_path:
                                    raise ValueError("external capture path must use canonical POSIX form")
                                normalization = "capture-path-referenced"
                    rewritten_paths.append(
                        (pathlib.PurePosixPath("external-evidence") / pure).as_posix())
                    copied_bytes, copied_sha256 = _hash_file(
                        destination, allowed_root=staging_root,
                    )
                    imported_files[source_key] = {
                        "source_bytes": source_bytes,
                        "source_sha256": source_sha256,
                        "copied_path": (pathlib.PurePosixPath("external-evidence") / pure).as_posix(),
                        "copied_bytes": copied_bytes,
                        "copied_sha256": copied_sha256,
                        "normalization": normalization,
                    }
                check["evidence"] = rewritten_paths
                observation = check.get("observation")
                if isinstance(observation, dict) and isinstance(observation.get("capture_path"), str):
                    capture_relative = safe_relative_path(
                        observation["capture_path"], "external capture path",
                    )
                    observation["capture_path"] = (
                        pathlib.PurePosixPath("external-evidence") / capture_relative
                    ).as_posix()
        (staging_root / "external-release-evidence.json").write_text(
            json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        import_manifest = {
            "record_type": "panesketch-external-release-evidence-import",
            "schema_version": 2,
            "source_report_sha256": hashlib.sha256(report_bytes).hexdigest(),
            "source_report_bytes": len(report_bytes),
            "source_report_path": "external-release-evidence.source.json",
            "imported_files": imported_files,
            "notice": "Evidence files are copied byte-for-byte. Report capture references are rewritten only in the report. Hashes do not authenticate who performed an observation or prove that a reported action occurred.",
        }
        (staging_root / "external-evidence-import-manifest.json").write_text(
            json.dumps(import_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        # Publish only after every source has been checked and copied to staging. Exclusive hard
        # links refuse a destination race or a symlink instead of following or replacing it.
        os.rename(staging_evidence, destination_root)
        for name in (
            "external-release-evidence.json", "external-evidence-import-manifest.json",
            "external-release-evidence.source.json",
        ):
            staged_file = staging_root / name
            final_file = destination_base / name
            os.link(staged_file, final_file)
            staged_file.unlink()
    finally:
        shutil.rmtree(staging_root, ignore_errors=True)
    return report


def validate_external_criterion(
    report: object, criterion_id: str, *, expected_tree: str,
    candidate_manifest: object, report_directory: pathlib.Path,
    verified_artifacts: dict[str, dict], project_root: pathlib.Path,
) -> str:
    if criterion_id not in CRITERIA or not validate_candidate_manifest(candidate_manifest, expected_tree):
        return "FAIL"
    if not isinstance(report, dict) or set(report) != {
        "record_type", "schema_version", "source_tree_sha256",
        "started_utc", "finished_utc", "environment",
        "candidate_manifest_path", "candidate", "collector_id", "review", "criteria",
    }:
        return "FAIL"
    started = _timestamp(report.get("started_utc"))
    finished = _timestamp(report.get("finished_utc"))
    if (report.get("record_type") != "external-release-contract-evidence"
            or type(report.get("schema_version")) is not int or report["schema_version"] != 1
            or report.get("source_tree_sha256") != expected_tree
            or started is None or finished is None or finished < started):
        return "FAIL"
    if report.get("candidate_manifest_path") != "candidate-artifact-manifest.json":
        return "FAIL"
    candidate_fields = {field: candidate_manifest[field] for field in CANDIDATE_FIELDS}
    if report.get("candidate") != candidate_fields:
        return "FAIL"
    candidate_path = report_directory / "candidate-artifact-manifest.json"
    try:
        if not candidate_path.is_file() or candidate_path.is_symlink():
            return "FAIL"
        candidate_root_relative = _resolve_strict(candidate_path).relative_to(
            _resolve_strict(project_root)).as_posix()
        candidate_data = _read_stable_bytes(
            candidate_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES,
            allowed_root=report_directory,
        )
        candidate_bytes = len(candidate_data)
        candidate_file_sha256 = hashlib.sha256(candidate_data).hexdigest()
        on_disk_candidate = _strict_json_loads(
            candidate_data, description="candidate artifact manifest",
        )
    except (OSError, RuntimeError, ValueError):
        return "FAIL"
    candidate_artifact = verified_artifacts.get(candidate_root_relative)
    if (not isinstance(candidate_artifact, dict)
            or type(candidate_artifact.get("bytes")) is not int
            or not _is_sha256(candidate_artifact.get("sha256"))
            or candidate_artifact["bytes"] != candidate_bytes
            or candidate_artifact["sha256"] != candidate_file_sha256
            or on_disk_candidate != candidate_manifest):
        return "FAIL"
    report_path = report_directory / "external-release-evidence.json"
    try:
        if not report_path.is_file() or report_path.is_symlink():
            return "FAIL"
        report_root_relative = _resolve_strict(report_path).relative_to(
            _resolve_strict(project_root)).as_posix()
        report_data = _read_stable_bytes(
            report_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES,
            allowed_root=report_directory,
        )
        report_bytes = len(report_data)
        report_file_sha256 = hashlib.sha256(report_data).hexdigest()
        on_disk_report = _strict_json_loads(
            report_data, description="external release report",
        )
    except (OSError, RuntimeError, ValueError):
        return "FAIL"
    report_artifact = verified_artifacts.get(report_root_relative)
    if (not isinstance(report_artifact, dict)
            or type(report_artifact.get("bytes")) is not int
            or not _is_sha256(report_artifact.get("sha256"))
            or report_artifact["bytes"] != report_bytes
            or report_artifact["sha256"] != report_file_sha256
            or on_disk_report != report):
        return "FAIL"
    try:
        import_manifest = _load_import_manifest(
            report_directory, verified_artifacts=verified_artifacts, project_root=project_root,
        )
    except ValueError:
        return "FAIL"
    if (import_manifest is not None
            and not _validate_imported_source_report(
                report, report_directory=report_directory, import_manifest=import_manifest,
                verified_artifacts=verified_artifacts, project_root=project_root,
            )):
        return "FAIL"
    environment = report.get("environment")
    if (not isinstance(environment, dict) or set(environment) != {
            "os_version", "os_build", "cpu_architecture", "app_version",
            "app_build_sha256", "app_bundle_sha256"
        }
            or any(not isinstance(environment.get(field), str) or not environment[field].strip()
                   for field in ("os_version", "os_build", "cpu_architecture"))
            or environment.get("app_version") != candidate_manifest["version"]
            or environment.get("app_build_sha256") != candidate_manifest["app_build_sha256"]
            or environment.get("app_bundle_sha256") != candidate_manifest["app_bundle_sha256"]):
        return "FAIL"
    criteria = report.get("criteria")
    if not isinstance(criteria, dict) or set(criteria) != EXTERNAL_CRITERION_IDS:
        return "FAIL"
    passing_criteria = sorted(
        key for key, detail in criteria.items()
        if isinstance(detail, dict) and detail.get("status") == "PASS"
    )
    review = report.get("review")
    collector_id = report.get("collector_id")
    if not isinstance(collector_id, str) or not collector_id.strip():
        return "FAIL"
    if passing_criteria:
        if not isinstance(review, dict) or set(review) != {
            "record_type", "schema_version", "decision",
            "reviewer_id", "reviewed_utc",
            "reviewed_criteria", "candidate_manifest_sha256",
            "reviewed_evidence_manifest_sha256", "reviewed_report_manifest_sha256",
        }:
            return "FAIL"
        reviewed_at = _timestamp(review.get("reviewed_utc"))
        try:
            candidate_digest = candidate_file_sha256
            evidence_digest = reviewed_source_evidence_manifest_sha256(
                report, report_directory=report_directory, import_manifest=import_manifest,
                verified_artifacts=verified_artifacts, project_root=project_root,
            )
            report_digest = reviewed_report_manifest_sha256(
                report, imported=import_manifest is not None,
            )
        except (OSError, TypeError, ValueError):
            return "FAIL"
        if (review.get("record_type") != "panesketch-independent-release-review"
                or type(review.get("schema_version")) is not int or review["schema_version"] != 1
                or review.get("decision") != "approved"
                or not isinstance(review.get("reviewer_id"), str)
                or not review["reviewer_id"].strip()
                or review["reviewer_id"].strip().casefold() == collector_id.strip().casefold()
                or any(token in review["reviewer_id"].casefold()
                       for token in ("fixture", "example", "placeholder", "unknown"))
                or reviewed_at is None or reviewed_at < finished
                or review.get("reviewed_criteria") != passing_criteria
                or review.get("candidate_manifest_sha256") != candidate_digest
                or review.get("reviewed_evidence_manifest_sha256") != evidence_digest
                or review.get("reviewed_report_manifest_sha256") != report_digest):
            return "FAIL"
    elif review is not None:
        return "FAIL"
    reviewed_imported_files = (
        import_manifest.get("imported_files") if import_manifest is not None else None
    )
    detail = criteria.get(criterion_id)
    if (not isinstance(detail, dict) or detail.get("criterion_id") != criterion_id
            or detail.get("status") not in {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
            or not isinstance(detail.get("checks"), list)):
        return "FAIL"
    criterion_status = detail["status"]
    checks = detail["checks"]
    if criterion_status != "PASS":
        if (set(detail) != {"criterion_id", "status", "checks", "reason"}
                or not isinstance(detail.get("reason"), str) or not detail["reason"].strip()
                or checks):
            return "FAIL"
        return criterion_status
    if set(detail) != {"criterion_id", "status", "checks"}:
        return "FAIL"
    required_checks = CRITERIA[criterion_id]
    if len(checks) != len(required_checks):
        return "FAIL"
    seen: set[str] = set()
    for check in checks:
        if (not isinstance(check, dict) or set(check) != {
                "check_id", "status", "evidence", "observation"
            }
                or not isinstance(check.get("check_id"), str)
                or check["check_id"] not in required_checks
                or check.get("status") != "PASS"):
            return "FAIL"
        check_id = check["check_id"]
        if check_id in seen or not _observation_is_valid(check_id, check.get("observation"), candidate_manifest):
            return "FAIL"
        seen.add(check_id)
        evidence = check.get("evidence")
        if (not isinstance(evidence, list) or not evidence
                or any(_safe_relative_path(relative) is None for relative in evidence)):
            return "FAIL"
        if len(evidence) != len(set(evidence)):
            return "FAIL"
        capture_path = None
        if check_id == "15-second-desktop-demo":
            capture_path = check["observation"]["capture_path"]
            if evidence.count(capture_path) != 1:
                return "FAIL"
        structured_observation_found = False
        for relative in evidence:
            pure_relative = _safe_relative_path(relative)
            if pure_relative is None:
                return "FAIL"
            evidence_path = report_directory.joinpath(*pure_relative.parts)
            try:
                report_root = _resolve_strict(report_directory)
                path = _resolve_strict(evidence_path)
                path.relative_to(report_root)
            except (OSError, RuntimeError, ValueError):
                return "FAIL"
            current = report_directory
            for part in pure_relative.parts:
                current /= part
                if current.is_symlink():
                    return "FAIL"
            if not evidence_path.is_file():
                return "FAIL"
            try:
                root_relative = path.relative_to(_resolve_strict(project_root)).as_posix()
            except (OSError, RuntimeError, ValueError):
                return "FAIL"
            entry = verified_artifacts.get(root_relative)
            if (not isinstance(entry, dict) or type(entry.get("bytes")) is not int
                    or entry["bytes"] <= 0 or not _is_sha256(entry.get("sha256"))):
                return "FAIL"
            try:
                if check_id == "15-second-desktop-demo" and relative == capture_path:
                    actual_bytes, actual_sha256, media_container_valid = _hash_recording_file(
                        evidence_path, allowed_root=report_directory,
                    )
                    evidence_data = None
                else:
                    evidence_data = _read_stable_bytes(
                        evidence_path, maximum_bytes=MAX_EXTERNAL_JSON_BYTES,
                        allowed_root=report_directory,
                    )
                    actual_bytes = len(evidence_data)
                    actual_sha256 = hashlib.sha256(evidence_data).hexdigest()
                    media_container_valid = None
            except OSError:
                return "FAIL"
            except ValueError:
                return "FAIL"
            if actual_bytes != entry["bytes"] or actual_sha256 != entry["sha256"]:
                return "FAIL"
            if check_id == "15-second-desktop-demo" and relative == capture_path:
                if (entry["sha256"] != check["observation"]["video_sha256"]
                        or media_container_valid is not True):
                    return "FAIL"
                continue
            try:
                raw_observation = _strict_json_loads(
                    evidence_data, description="structured observation evidence",
                )
            except (OSError, ValueError):
                return "FAIL"
            import_manifest_path = report_directory / "external-evidence-import-manifest.json"
            if import_manifest_path.exists() or import_manifest_path.is_symlink():
                source_key = pathlib.PurePosixPath(*pure_relative.parts[1:]).as_posix()
                imported_entry = (
                    reviewed_imported_files.get(source_key)
                    if reviewed_imported_files is not None else None
                )
                raw_value = (
                    raw_observation.get("observation")
                    if isinstance(raw_observation, dict) else None
                )
                if (isinstance(imported_entry, dict)
                        and imported_entry.get("normalization") == "capture-path-referenced"
                        and isinstance(raw_value, dict)
                        and isinstance(raw_value.get("capture_path"), str)):
                    raw_capture = _safe_relative_path(raw_value["capture_path"])
                    if raw_capture is None:
                        return "FAIL"
                    raw_value["capture_path"] = (
                        pathlib.PurePosixPath("external-evidence") / raw_capture
                    ).as_posix()
            if (not isinstance(raw_observation, dict) or set(raw_observation) != {
                    "record_type", "schema_version", "source_tree_sha256",
                    "criterion_id", "check_id", "observed_utc", "observation",
                }
                    or raw_observation.get("record_type") != "panesketch-external-release-observation"
                    or type(raw_observation.get("schema_version")) is not int
                    or raw_observation["schema_version"] != 1
                    or raw_observation.get("source_tree_sha256") != expected_tree
                    or raw_observation.get("criterion_id") != criterion_id
                    or raw_observation.get("check_id") != check_id
                    or raw_observation.get("observation") != check["observation"]):
                return "FAIL"
            observed_at = _timestamp(raw_observation.get("observed_utc"))
            if observed_at is None or observed_at < started or observed_at > finished:
                return "FAIL"
            structured_observation_found = True
        if not structured_observation_found:
            return "FAIL"
    return "PASS" if seen == required_checks else "FAIL"


def validate_external_criteria(
    report: object, *, expected_tree: str, candidate_manifest: object,
    report_directory: pathlib.Path, verified_artifacts: dict[str, dict], project_root: pathlib.Path,
) -> dict[str, str]:
    """Preserve an independent status for every external release criterion."""
    return {
        criterion_id: validate_external_criterion(
            report, criterion_id, expected_tree=expected_tree,
            candidate_manifest=candidate_manifest, report_directory=report_directory,
            verified_artifacts=verified_artifacts, project_root=project_root,
        )
        for criterion_id in sorted(EXTERNAL_CRITERION_IDS)
    }

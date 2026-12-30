#!/usr/bin/env python3
from __future__ import annotations

import copy
import datetime as dt
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import external_release_evidence as evidence

TREE = "e" * 64
CANDIDATE = {
    "version": "1.0.0", "app_build_sha256": "a" * 64,
    "app_bundle_sha256": "b" * 64, "dmg_sha256": "c" * 64,
    "signed": True, "notarized": True, "update_feed_configured": True,
}
VIDEO_FIXTURE = (
    b"\x00\x00\x00\x18ftypisom\x00\x00\x02\x00isomiso2"
    b"\x00\x00\x00\x10mdat\x00\x00\x00\x00\x00\x00\x00\x00"
)


def make_observation(check_id: str) -> dict[str, object]:
    defaults: dict[str, dict[str, object]] = {
        "isolated-install-first-launch": {
            "install_location": "isolated", "first_launch_status": "PASS",
            "app_version": "1.0.0", "app_bundle_sha256": CANDIDATE["app_bundle_sha256"],
        },
        "authorization-onboarding": {
            "prompt_observed": True, "permission_recovery_verified": True,
            "app_responsive_after_permission_change": True,
        },
        "quit-and-relaunch": {"quit_exit_code": 0, "relaunch_ready": True},
        "installation-review": {
            "login_items": [], "orphaned_process_count": 0,
            "listener_count_after_quit": 0,
        },
        "15-second-desktop-demo": {
            "duration_seconds": 15.2, "video_sha256": "d" * 64,
            "capture_path": "external-evidence/demo.mp4",
        },
        "developer-id-signing": {
            "team_id": "A1B2C3D4E5", "signing_identity": "Developer ID Application: PaneSketch (A1B2C3D4E5)",
            "codesign_verify_exit_code": 0, "designated_requirement": "identifier dev.panesketch.PaneSketch",
        },
        "notarization-and-stapling": {
            "submission_id": "7d252a81-9dc2-4d68-9b5b-1e21e13452c0",
            "notary_status": "Accepted", "ticket_stapled": True,
        },
        "gatekeeper-first-launch": {"spctl_assessment": "accepted", "first_launch_status": "PASS"},
        "clean-install": {"installed_version": "1.0.0", "install_status": "PASS"},
        "upgrade-and-migration": {
            "from_version": "0.9.0", "to_version": "1.0.0",
            "migration_idempotent": True, "rollback_verified": True,
        },
        "uninstall-cleanup": {
            "orphaned_process_count": 0, "login_item_count_after": 0,
            "configuration_retained_tested": True, "configuration_removed_tested": True,
        },
        "signed-update-acceptance": {
            "update_signature_verified": True, "update_installed": True,
            "installed_version": "1.0.0",
        },
        "invalid-signature-rejection": {
            "invalid_signature_rejected": True, "modified_artifact_executed": False,
        },
        "automatic-check-opt-out": {
            "automatic_checks_disabled": True, "network_request_count": 0,
        },
        "offline-layout-import-export": {
            "network_request_count": 0, "layout_roundtrip_matches": True,
            "identity_fields_present": False,
        },
    }
    return defaults[check_id]


def refresh_review(report: dict, report_directory: pathlib.Path) -> None:
    passing_criteria = sorted(
        criterion_id for criterion_id, detail in report["criteria"].items()
        if isinstance(detail, dict) and detail.get("status") == "PASS"
    )
    if not passing_criteria:
        report["review"] = None
        return
    candidate_path = report_directory / "candidate-artifact-manifest.json"
    report["review"] = {
        "record_type": "panesketch-independent-release-review",
        "schema_version": 1,
        "decision": "approved",
        "reviewer_id": "release-reviewer-02",
        "reviewed_utc": "2026-12-29T12:15:00+00:00",
        "reviewed_criteria": passing_criteria,
        "candidate_manifest_sha256": hashlib.sha256(candidate_path.read_bytes()).hexdigest(),
        "reviewed_evidence_manifest_sha256": (
            evidence.reviewed_source_evidence_manifest_sha256(
                report, report_directory=report_directory,
            )
        ),
        "reviewed_report_manifest_sha256": evidence.reviewed_report_manifest_sha256(
            report, imported=False,
        ),
    }


def write_report_and_refresh_artifact(
    report: dict, report_directory: pathlib.Path, project_root: pathlib.Path,
    artifacts: dict[str, dict],
) -> None:
    report_path = report_directory / "external-release-evidence.json"
    report_path.write_text(json.dumps(report), encoding="utf-8")
    data = report_path.read_bytes()
    artifacts[report_path.relative_to(project_root).as_posix()] = {
        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
    }


def create_complete_fixture(
    root: pathlib.Path,
) -> tuple[dict, dict, pathlib.Path, dict[str, dict], pathlib.Path]:
    report_directory = root / "artifacts" / "run-id"
    external_directory = report_directory / "external-evidence"
    external_directory.mkdir(parents=True)
    candidate_manifest = {
        "record_type": "panesketch-release-candidate-artifacts",
        "schema_version": 1, "source_tree_sha256": TREE, **CANDIDATE,
    }
    (report_directory / "candidate-artifact-manifest.json").write_text(
        json.dumps(candidate_manifest), encoding="utf-8")
    criteria = {}
    for criterion_id, check_ids in evidence.CRITERIA.items():
        checks = []
        for check_id in sorted(check_ids):
            observation = make_observation(check_id)
            raw_name = f"{criterion_id.split('.')[0]}-{check_id}.json"
            raw_path = external_directory / raw_name
            raw_record = {
                "record_type": "panesketch-external-release-observation",
                "schema_version": 1, "source_tree_sha256": TREE,
                "criterion_id": criterion_id, "check_id": check_id,
                "observed_utc": "2026-12-29T12:05:00+00:00",
                "observation": observation,
            }
            raw_path.write_text(json.dumps(raw_record), encoding="utf-8")
            references = [f"external-evidence/{raw_name}"]
            if check_id == "15-second-desktop-demo":
                video = external_directory / "demo.mp4"
                video.write_bytes(VIDEO_FIXTURE)
                observation["video_sha256"] = hashlib.sha256(video.read_bytes()).hexdigest()
                raw_record["observation"] = observation
                raw_path.write_text(json.dumps(raw_record), encoding="utf-8")
                references.append("external-evidence/demo.mp4")
            checks.append({
                "check_id": check_id, "status": "PASS",
                "evidence": references, "observation": observation,
            })
        criteria[criterion_id] = {
            "criterion_id": criterion_id, "status": "PASS", "checks": checks,
        }
    report = {
        "record_type": "external-release-contract-evidence",
        "schema_version": 1, "source_tree_sha256": TREE,
        "started_utc": "2026-12-29T12:00:00+00:00",
        "finished_utc": "2026-12-29T12:10:00+00:00",
        "environment": {
            "os_version": "27.2.1", "os_build": "fixture OS build",
            "cpu_architecture": "arm64", "app_version": CANDIDATE["version"],
            "app_build_sha256": CANDIDATE["app_build_sha256"],
            "app_bundle_sha256": CANDIDATE["app_bundle_sha256"],
        },
        "candidate_manifest_path": "candidate-artifact-manifest.json",
        "candidate": CANDIDATE, "collector_id": "release-collector-01",
        "review": None, "criteria": criteria,
    }
    refresh_review(report, report_directory)
    report_path = report_directory / "external-release-evidence.json"
    report_path.write_text(json.dumps(report), encoding="utf-8")
    verified_artifacts = {}
    for path in sorted(report_directory.rglob("*")):
        if path.is_file() and not path.is_symlink():
            data = path.read_bytes()
            verified_artifacts[path.relative_to(root).as_posix()] = {
                "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
            }
    return report, candidate_manifest, report_directory, verified_artifacts, root


class ExternalReleaseEvidenceTests(unittest.TestCase):
    def test_external_input_copy_rewrites_report_paths_and_preserves_source_json_bytes(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            original_report = (source_directory / "external-release-evidence.json").read_bytes()
            destination = root / "imported-run"

            copied = evidence.copy_external_release_input(source_directory, destination)

            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            check = next(
                item for item in copied["criteria"][criterion_id]["checks"]
                if item["check_id"] == "15-second-desktop-demo"
            )
            expected_path = "external-evidence/external-evidence/demo.mp4"
            self.assertEqual(check["observation"]["capture_path"], expected_path)
            self.assertIn(expected_path, check["evidence"])
            copied_video = destination / expected_path
            self.assertEqual(copied_video.read_bytes(), VIDEO_FIXTURE)

            raw_path = next(path for path in check["evidence"] if path.endswith(".json"))
            raw = json.loads((destination / raw_path).read_text(encoding="utf-8"))
            self.assertEqual(raw["observation"]["capture_path"], "external-evidence/demo.mp4")
            original_raw = json.loads(
                (source_directory / check["evidence"][0].removeprefix("external-evidence/"))
                .read_text(encoding="utf-8")
            )
            self.assertEqual(raw, original_raw)

            import_manifest = json.loads(
                (destination / "external-evidence-import-manifest.json").read_text(encoding="utf-8")
            )
            self.assertEqual(
                import_manifest["source_report_sha256"], hashlib.sha256(original_report).hexdigest(),
            )
            source_copy = destination / import_manifest["source_report_path"]
            self.assertEqual(source_copy.read_bytes(), original_report)
            self.assertEqual(import_manifest["schema_version"], 2)
            self.assertEqual(
                import_manifest["imported_files"]["external-evidence/M8-15-second-desktop-demo.json"][
                    "normalization"
                ],
                "capture-path-referenced",
            )
            self.assertIn("do not authenticate", import_manifest["notice"])

    def test_external_input_copy_rejects_unsafe_paths_and_symlink_components(self) -> None:
        for unsafe_path in ("../outside.json", "/tmp/outside.json", "C:/outside.json", "a\\b.json"):
            with self.subTest(path=unsafe_path), tempfile.TemporaryDirectory() as temporary:
                root = pathlib.Path(temporary)
                _, _, source_directory, _, _ = create_complete_fixture(root)
                report_path = source_directory / "external-release-evidence.json"
                report = json.loads(report_path.read_text(encoding="utf-8"))
                report["criteria"][next(iter(evidence.CRITERIA))]["checks"][0]["evidence"][0] = unsafe_path
                report_path.write_text(json.dumps(report), encoding="utf-8")
                with self.assertRaises(ValueError):
                    evidence.copy_external_release_input(source_directory, root / "imported-run")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            external_directory = source_directory / "external-evidence"
            alias = external_directory / "aliased"
            alias.symlink_to(external_directory, target_is_directory=True)
            report_path = source_directory / "external-release-evidence.json"
            report = json.loads(report_path.read_text(encoding="utf-8"))
            criterion_id = next(iter(evidence.CRITERIA))
            original = report["criteria"][criterion_id]["checks"][0]["evidence"][0]
            report["criteria"][criterion_id]["checks"][0]["evidence"][0] = (
                "external-evidence/aliased/" + pathlib.PurePosixPath(original).name
            )
            report_path.write_text(json.dumps(report), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "symlinks"):
                evidence.copy_external_release_input(source_directory, root / "imported-run")

    def test_external_input_copy_failure_preserves_previous_destination_and_rejects_output_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "imported-run"
            existing_evidence = destination / "external-evidence"
            existing_evidence.mkdir(parents=True)
            sentinel = existing_evidence / "preserve-me.txt"
            sentinel.write_text("previous evidence", encoding="utf-8")

            report_path = source_directory / "external-release-evidence.json"
            report = json.loads(report_path.read_text(encoding="utf-8"))
            criterion_id = next(iter(evidence.CRITERIA))
            report["criteria"][criterion_id]["checks"][0]["evidence"][0] = "../outside.json"
            report_path.write_text(json.dumps(report), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "already exists"):
                evidence.copy_external_release_input(source_directory, destination)
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "previous evidence")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "imported-run"
            destination.mkdir()
            sentinel = root / "outside-sentinel.txt"
            sentinel.write_text("outside data", encoding="utf-8")
            (destination / "external-release-evidence.json").symlink_to(sentinel)
            with self.assertRaisesRegex(ValueError, "must not be a symlink"):
                evidence.copy_external_release_input(source_directory, destination)
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "outside data")

    def test_external_input_copy_rejects_cyclic_destination_link_without_raising_runtime_error(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "cyclic-output"
            destination.mkdir()
            looping_output = destination / "external-evidence"
            looping_output.symlink_to(looping_output, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "must not be a symlink"):
                evidence.copy_external_release_input(source_directory, destination)

    def test_external_input_copy_converts_destination_resolution_race_to_input_error(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "destination-resolution-race"
            destination.mkdir()
            with mock.patch.object(
                evidence, "_resolve_non_strict", side_effect=OSError("symlink loop"),
            ):
                with self.assertRaisesRegex(ValueError, "destination cannot be resolved safely"):
                    evidence.copy_external_release_input(source_directory, destination)

    def test_external_input_copy_rejects_sources_inside_or_around_repository_root(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            repository_root = root / "repository"
            repository_root.mkdir()
            nested_source = repository_root / "private-release-evidence"
            nested_source.mkdir()
            (nested_source / "external-release-evidence.json").write_bytes(
                (source_directory / "external-release-evidence.json").read_bytes()
            )
            with self.assertRaisesRegex(ValueError, "must be outside the repository"):
                evidence.copy_external_release_input(
                    nested_source, root / "nested-import", project_root=repository_root,
                )

            repository_inside_source = source_directory / "repository"
            repository_inside_source.mkdir()
            with self.assertRaisesRegex(ValueError, "must be outside the repository"):
                evidence.copy_external_release_input(
                    source_directory, root / "ancestor-import",
                    project_root=repository_inside_source,
                )

    def test_desktop_demo_requires_a_present_video_path_with_matching_digest(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            demo = next(
                check for check in report["criteria"][criterion_id]["checks"]
                if check["check_id"] == "15-second-desktop-demo"
            )
            video_path = demo["observation"]["capture_path"]
            demo["evidence"].remove(video_path)
            demo["observation"]["capture_path"] = "external-evidence/missing-video.mp4"
            raw_path = report_directory / demo["evidence"][0]
            raw = json.loads(raw_path.read_text(encoding="utf-8"))
            raw["observation"]["capture_path"] = demo["observation"]["capture_path"]
            raw_path.write_text(json.dumps(raw), encoding="utf-8")
            raw_bytes = raw_path.read_bytes()
            artifacts[raw_path.relative_to(project_root).as_posix()] = {
                "bytes": len(raw_bytes), "sha256": hashlib.sha256(raw_bytes).hexdigest(),
            }
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(
                evidence.validate_external_criterion(
                    report, criterion_id, expected_tree=TREE,
                    candidate_manifest=candidate, report_directory=report_directory,
                    verified_artifacts=artifacts, project_root=project_root,
                ),
                "FAIL",
            )

    def test_desktop_demo_rejects_non_video_bytes_even_with_matching_hash(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            demo = next(
                check for check in report["criteria"][criterion_id]["checks"]
                if check["check_id"] == "15-second-desktop-demo"
            )
            relative_video = demo["observation"]["capture_path"]
            video_path = report_directory / relative_video
            video_path.write_bytes(b"text claiming to be a desktop recording")
            digest = hashlib.sha256(video_path.read_bytes()).hexdigest()
            demo["observation"]["video_sha256"] = digest
            raw_path = report_directory / next(path for path in demo["evidence"] if path.endswith(".json"))
            raw = json.loads(raw_path.read_text(encoding="utf-8"))
            raw["observation"]["video_sha256"] = digest
            raw_path.write_text(json.dumps(raw), encoding="utf-8")
            for path in (raw_path, video_path):
                data = path.read_bytes()
                artifacts[path.relative_to(project_root).as_posix()] = {
                    "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                }
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(
                evidence.validate_external_criterion(
                    report, criterion_id, expected_tree=TREE,
                    candidate_manifest=candidate, report_directory=report_directory,
                    verified_artifacts=artifacts, project_root=project_root,
                ),
                "FAIL",
            )

    def test_external_input_copy_rejects_bad_report_json_and_symlinked_report(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, source_directory, _, _ = create_complete_fixture(root)
            report_path = source_directory / "external-release-evidence.json"
            original = report_path.read_bytes()
            report_path.write_text("{broken", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "invalid or too deeply nested JSON"):
                evidence.copy_external_release_input(source_directory, root / "first-import")
            report_path.unlink()
            target = source_directory / "saved-report.json"
            target.write_bytes(original)
            report_path.symlink_to(target)
            with self.assertRaisesRegex(ValueError, "regular file"):
                evidence.copy_external_release_input(source_directory, root / "second-import")

    def test_external_input_rejects_duplicate_keys_and_excessively_nested_json(self) -> None:
        for payload in (
            b'{"criteria":{},"criteria":{}}',
            b"[" * 1_200 + b"]" * 1_200,
        ):
            with self.subTest(payload_length=len(payload)), tempfile.TemporaryDirectory() as temporary:
                root = pathlib.Path(temporary)
                _, _, source_directory, _, _ = create_complete_fixture(root)
                (source_directory / "external-release-evidence.json").write_bytes(payload)
                with self.assertRaises(ValueError):
                    evidence.copy_external_release_input(source_directory, root / "imported-run")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, _, source_directory, _, _ = create_complete_fixture(root)
            check = report["criteria"][
                "M8.real.real-desktop-demo-and-installation-review"
            ]["checks"][0]
            raw_path = source_directory / check["evidence"][0]
            raw_path.write_bytes(b"[" * 1_200 + b"]" * 1_200)
            with self.assertRaisesRegex(ValueError, "external JSON evidence is invalid"):
                evidence.copy_external_release_input(source_directory, root / "imported-run")

    def test_fifo_import_manifest_fails_without_blocking(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, _, report_directory, _, _ = create_complete_fixture(root)
            os.mkfifo(report_directory / "external-evidence-import-manifest.json")
            script_directory = pathlib.Path(evidence.__file__).resolve().parent
            script = (
                "import pathlib,sys; sys.path.insert(0, sys.argv[1]); "
                "import external_release_evidence as module; "
                "module._load_import_manifest(pathlib.Path(sys.argv[2]))"
            )
            result = subprocess.run(
                [sys.executable, "-c", script, str(script_directory), str(report_directory)],
                capture_output=True, text=True, timeout=2,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("malformed", result.stderr)

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, _, source_directory, _, _ = create_complete_fixture(root)
            check = report["criteria"][
                "M8.real.real-desktop-demo-and-installation-review"
            ]["checks"][0]
            raw_path = source_directory / check["evidence"][0]
            raw_path.write_bytes(b'{"observation":{},"observation":{}}')
            with self.assertRaisesRegex(ValueError, "external JSON evidence is invalid"):
                evidence.copy_external_release_input(source_directory, root / "imported-run")

    def test_secure_open_requires_file_parent_inside_allowed_root(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            allowed = root / "allowed"
            outside = root / "outside"
            allowed.mkdir()
            outside.mkdir()
            inside_file = allowed / "evidence.json"
            outside_file = outside / "evidence.json"
            inside_file.write_text("{}", encoding="utf-8")
            outside_file.write_text("{}", encoding="utf-8")
            with os.fdopen(
                evidence._open_regular_file_descriptor(inside_file, allowed_root=allowed), "rb",
            ) as stream:
                self.assertEqual(stream.read(), b"{}")
            with self.assertRaisesRegex(OSError, "outside the allowed directory"):
                evidence._open_regular_file_descriptor(outside_file, allowed_root=allowed)

            linked_file = allowed / "linked-file.json"
            linked_file.symlink_to(inside_file)
            with self.assertRaises(OSError):
                evidence._open_regular_file_descriptor(linked_file, allowed_root=allowed)

            looping_file = allowed / "looping-file.json"
            looping_file.symlink_to(looping_file)
            with self.assertRaises(OSError):
                evidence._read_stable_bytes(
                    looping_file, maximum_bytes=1024, allowed_root=allowed,
                )

            linked_parent = allowed / "linked-parent"
            linked_parent.symlink_to(outside, target_is_directory=True)
            with self.assertRaisesRegex(OSError, "outside the allowed directory"):
                evidence._open_regular_file_descriptor(
                    linked_parent / "evidence.json", allowed_root=allowed,
                )

    def test_external_input_copy_rejects_source_changed_during_read(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            allowed = root / "allowed"
            allowed.mkdir()
            source = allowed / "evidence.json"
            destination = root / "copied-evidence.json"
            source.write_bytes(b"first")
            real_fdopen = evidence.os.fdopen
            did_mutate = False

            class SourceStreamWithMutation:
                def __init__(self, stream) -> None:
                    self.stream = stream

                def __enter__(self):
                    return self

                def __exit__(self, exception_type, exception, traceback):
                    self.stream.close()

                def fileno(self) -> int:
                    return self.stream.fileno()

                def read(self, size: int = -1) -> bytes:
                    nonlocal did_mutate
                    data = self.stream.read(size)
                    if not did_mutate:
                        did_mutate = True
                        with source.open("ab") as writer:
                            writer.write(b"changed")
                    return data

            def fdopen_with_mutation(descriptor: int, mode: str):
                stream = real_fdopen(descriptor, mode)
                if mode == "rb":
                    return SourceStreamWithMutation(stream)
                return stream

            with mock.patch.object(evidence.os, "fdopen", side_effect=fdopen_with_mutation):
                with self.assertRaisesRegex(OSError, "source changed while being copied"):
                    evidence._copy_and_hash_file(source, destination, allowed_root=allowed)
            self.assertTrue(did_mutate)

    def test_shared_report_validates_each_criterion_against_same_candidate(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            for criterion_id in evidence.CRITERIA:
                with self.subTest(criterion=criterion_id):
                    self.assertEqual(
                        evidence.validate_external_criterion(
                            report, criterion_id, expected_tree=TREE,
                            candidate_manifest=candidate, report_directory=report_directory,
                            verified_artifacts=artifacts, project_root=project_root,
                        ),
                        "PASS",
                    )

    def test_imported_report_uses_source_evidence_hashes_after_path_normalization(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            source_report, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "imported-run"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in sorted(destination.rglob("*")):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            source_demo = next(
                check for check in source_report["criteria"][
                    "M8.real.real-desktop-demo-and-installation-review"
                ]["checks"] if check["check_id"] == "15-second-desktop-demo"
            )
            original_source_video = source_directory / source_demo["observation"]["capture_path"]
            original_source_video.write_bytes(b"changed after import")
            for criterion_id in evidence.CRITERIA:
                with self.subTest(criterion=criterion_id):
                    self.assertEqual(
                        evidence.validate_external_criterion(
                            imported_report, criterion_id, expected_tree=TREE,
                            candidate_manifest=candidate, report_directory=destination,
                            verified_artifacts=artifacts, project_root=root,
                        ),
                        "PASS",
                    )

    def test_direct_evidence_bytes_must_match_the_verified_artifact_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            check = report["criteria"][criterion_id]["checks"][0]
            evidence_path = report_directory / check["evidence"][0]
            evidence_path.write_text(
                json.dumps(json.loads(evidence_path.read_text(encoding="utf-8")), indent=2) + "\n",
                encoding="utf-8",
            )
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_symlink_loop_in_evidence_returns_fail_without_raising(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            check = report["criteria"][criterion_id]["checks"][0]
            looping_path = report_directory / "evidence-loop.json"
            looping_path.symlink_to(looping_path)
            check["evidence"] = [looping_path.name]
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_imported_report_rejects_context_change_after_path_normalization(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "imported-context-change"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            imported_report["environment"]["os_version"] = "27.2.2"
            report_path = destination / "external-release-evidence.json"
            report_path.write_text(
                json.dumps(imported_report, indent=2, sort_keys=True) + "\n", encoding="utf-8",
            )
            report_bytes = report_path.read_bytes()
            artifacts[report_path.relative_to(root).as_posix()] = {
                "bytes": len(report_bytes), "sha256": hashlib.sha256(report_bytes).hexdigest(),
            }
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=destination, verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_imported_report_context_change_fails_after_inventory_refresh(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "imported-metadata-context-change"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }

            imported_report["collector_id"] = "collector-changed-after-review"
            report_path = destination / "external-release-evidence.json"
            report_path.write_text(
                json.dumps(imported_report, indent=2, sort_keys=True) + "\n", encoding="utf-8",
            )
            report_bytes = report_path.read_bytes()
            artifacts[report_path.relative_to(root).as_posix()] = {
                "bytes": len(report_bytes), "sha256": hashlib.sha256(report_bytes).hexdigest(),
            }
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=destination, verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_imported_report_rejects_rehashed_context_and_changed_provenance(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "rehash-after-import"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }

            imported_report["environment"]["os_version"] = "tampered-after-review"
            imported_report["review"]["reviewed_report_manifest_sha256"] = (
                evidence.reviewed_report_manifest_sha256(imported_report, imported=True)
            )
            report_path = destination / "external-release-evidence.json"
            report_path.write_text(
                json.dumps(imported_report, indent=2, sort_keys=True) + "\n", encoding="utf-8",
            )
            report_bytes = report_path.read_bytes()
            artifacts[report_path.relative_to(root).as_posix()] = {
                "bytes": len(report_bytes), "sha256": hashlib.sha256(report_bytes).hexdigest(),
            }
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=destination, verified_artifacts=artifacts, project_root=root), "FAIL")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "tampered-source-report"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            manifest_path = destination / "external-evidence-import-manifest.json"
            manifest_bytes = manifest_path.read_bytes()
            manifest = json.loads(manifest_bytes)
            manifest["notice"] = "changed after import"
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=destination, verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_changed_source_before_import_and_tampered_copy_after_import_fail(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, source_directory, _, _ = create_complete_fixture(root)
            source_check = report["criteria"][
                "M8.real.real-desktop-demo-and-installation-review"
            ]["checks"][0]
            source_path = source_directory / source_check["evidence"][0]
            source_path.write_text(
                json.dumps(json.loads(source_path.read_text(encoding="utf-8")), indent=2) + "\n",
                encoding="utf-8",
            )
            destination = root / "changed-source-import"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, "M8.real.real-desktop-demo-and-installation-review",
                expected_tree=TREE, candidate_manifest=candidate, report_directory=destination,
                verified_artifacts=artifacts, project_root=root), "FAIL")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "tampered-copy-import"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            check = imported_report["criteria"][
                "M8.real.real-desktop-demo-and-installation-review"
            ]["checks"][0]
            copied_path = destination / check["evidence"][0]
            copied_path.write_bytes(copied_path.read_bytes() + b"tamper")
            import_manifest_path = destination / "external-evidence-import-manifest.json"
            import_manifest = json.loads(import_manifest_path.read_text(encoding="utf-8"))
            source_key = check["evidence"][0].removeprefix("external-evidence/")
            tampered_bytes = copied_path.read_bytes()
            import_manifest["imported_files"][source_key]["copied_bytes"] = len(tampered_bytes)
            import_manifest["imported_files"][source_key]["copied_sha256"] = (
                hashlib.sha256(tampered_bytes).hexdigest()
            )
            import_manifest_path.write_text(json.dumps(import_manifest), encoding="utf-8")
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, "M8.real.real-desktop-demo-and-installation-review",
                expected_tree=TREE, candidate_manifest=candidate, report_directory=destination,
                verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_import_manifest_copy_hash_or_size_must_match_current_copy(self) -> None:
        for field, value in (("copied_sha256", "f" * 64), ("copied_bytes", 1)):
            with self.subTest(manifest_field=field), tempfile.TemporaryDirectory() as temporary:
                root = pathlib.Path(temporary)
                _, candidate, source_directory, _, _ = create_complete_fixture(root)
                destination = root / "manifest-mismatch-import"
                imported_report = evidence.copy_external_release_input(source_directory, destination)
                (destination / "candidate-artifact-manifest.json").write_bytes(
                    (source_directory / "candidate-artifact-manifest.json").read_bytes()
                )
                check = imported_report["criteria"][
                    "M8.real.real-desktop-demo-and-installation-review"
                ]["checks"][0]
                source_key = check["evidence"][0].removeprefix("external-evidence/")
                import_path = destination / "external-evidence-import-manifest.json"
                import_manifest = json.loads(import_path.read_text(encoding="utf-8"))
                import_manifest["imported_files"][source_key][field] = value
                import_path.write_text(json.dumps(import_manifest), encoding="utf-8")
                artifacts = {}
                for path in destination.rglob("*"):
                    if path.is_file() and not path.is_symlink():
                        data = path.read_bytes()
                        artifacts[path.relative_to(root).as_posix()] = {
                            "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                        }
                self.assertEqual(evidence.validate_external_criterion(
                    imported_report, "M8.real.real-desktop-demo-and-installation-review",
                    expected_tree=TREE, candidate_manifest=candidate, report_directory=destination,
                    verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_duplicate_json_keys_in_candidate_and_import_manifest_fail(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            candidate_path = report_directory / "candidate-artifact-manifest.json"
            candidate_path.write_bytes(b'{"record_type":"one","record_type":"two"}')
            candidate_bytes = candidate_path.read_bytes()
            artifacts[candidate_path.relative_to(project_root).as_posix()] = {
                "bytes": len(candidate_bytes), "sha256": hashlib.sha256(candidate_bytes).hexdigest(),
            }
            self.assertEqual(evidence.validate_external_criterion(
                report, next(iter(evidence.CRITERIA)), expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            _, candidate, source_directory, _, _ = create_complete_fixture(root)
            destination = root / "duplicate-import-manifest"
            imported_report = evidence.copy_external_release_input(source_directory, destination)
            (destination / "candidate-artifact-manifest.json").write_bytes(
                (source_directory / "candidate-artifact-manifest.json").read_bytes()
            )
            import_path = destination / "external-evidence-import-manifest.json"
            import_path.write_text(
                '{"record_type":"one","record_type":"two"}', encoding="utf-8",
            )
            artifacts = {}
            for path in destination.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    data = path.read_bytes()
                    artifacts[path.relative_to(root).as_posix()] = {
                        "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                    }
            self.assertEqual(evidence.validate_external_criterion(
                imported_report, next(iter(evidence.CRITERIA)), expected_tree=TREE,
                candidate_manifest=candidate, report_directory=destination,
                verified_artifacts=artifacts, project_root=root), "FAIL")

    def test_duplicate_keys_in_direct_observation_fail_at_validation(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            raw_path = report_directory / report["criteria"][criterion_id]["checks"][0]["evidence"][0]
            raw_path.write_bytes(b'{"observation":{},"observation":{}}')
            raw_bytes = raw_path.read_bytes()
            artifacts[raw_path.relative_to(project_root).as_posix()] = {
                "bytes": len(raw_bytes), "sha256": hashlib.sha256(raw_bytes).hexdigest(),
            }
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_independent_review_is_required_distinct_and_bound_to_candidate_and_evidence(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = next(iter(evidence.CRITERIA))

            missing_reviewer = copy.deepcopy(report)
            missing_reviewer["review"] = None
            write_report_and_refresh_artifact(missing_reviewer, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                missing_reviewer, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

            same_reviewer = copy.deepcopy(report)
            same_reviewer["review"]["reviewer_id"] = same_reviewer["collector_id"]
            write_report_and_refresh_artifact(same_reviewer, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                same_reviewer, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

            alternate_self_reported_id = copy.deepcopy(report)
            alternate_self_reported_id["review"]["reviewer_id"] = "unauthenticated-reviewer-label"
            write_report_and_refresh_artifact(
                alternate_self_reported_id, report_directory, project_root, artifacts,
            )
            self.assertEqual(evidence.validate_external_criterion(
                alternate_self_reported_id, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "PASS")

            wrong_candidate_digest = copy.deepcopy(report)
            wrong_candidate_digest["review"]["candidate_manifest_sha256"] = "f" * 64
            write_report_and_refresh_artifact(wrong_candidate_digest, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                wrong_candidate_digest, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

            wrong_evidence_digest = copy.deepcopy(report)
            wrong_evidence_digest["review"]["reviewed_evidence_manifest_sha256"] = "f" * 64
            write_report_and_refresh_artifact(wrong_evidence_digest, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                wrong_evidence_digest, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

            for field, value in (("collector_id", "different-collector"),):
                with self.subTest(report_field=field):
                    changed_context = copy.deepcopy(report)
                    changed_context[field] = value
                    write_report_and_refresh_artifact(
                        changed_context, report_directory, project_root, artifacts,
                    )
                    self.assertEqual(evidence.validate_external_criterion(
                        changed_context, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                        report_directory=report_directory, verified_artifacts=artifacts,
                        project_root=project_root), "FAIL")

            for field, value in (("os_version", "27.2.2"), ("os_build", "another build"),
                                 ("cpu_architecture", "x86_64")):
                with self.subTest(environment_field=field):
                    changed_context = copy.deepcopy(report)
                    changed_context["environment"][field] = value
                    write_report_and_refresh_artifact(
                        changed_context, report_directory, project_root, artifacts,
                    )
                    self.assertEqual(evidence.validate_external_criterion(
                        changed_context, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                        report_directory=report_directory, verified_artifacts=artifacts,
                        project_root=project_root), "FAIL")

            changed_time = copy.deepcopy(report)
            changed_time["started_utc"] = "2026-12-29T11:59:00+00:00"
            write_report_and_refresh_artifact(changed_time, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                changed_time, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_independent_review_rejects_invalid_schema_fields(self) -> None:
        mutations = (
            ("record_type", "not-a-release-review"),
            ("schema_version", True),
            ("decision", "rejected"),
            ("reviewer_id", "  "),
            ("reviewed_utc", "not-a-time"),
            ("reviewed_criteria", []),
            ("unexpected", "unrecognized"),
            ("reviewed_report_manifest_sha256", None),
        )
        for field, value in mutations:
            with self.subTest(field=field), tempfile.TemporaryDirectory() as temporary:
                root = pathlib.Path(temporary)
                report, candidate, report_directory, artifacts, project_root = (
                    create_complete_fixture(root)
                )
                report["review"][field] = value
                write_report_and_refresh_artifact(
                    report, report_directory, project_root, artifacts,
                )
                self.assertEqual(evidence.validate_external_criterion(
                    report, next(iter(evidence.CRITERIA)), expected_tree=TREE,
                    candidate_manifest=candidate, report_directory=report_directory,
                    verified_artifacts=artifacts, project_root=project_root), "FAIL")

        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            del report["review"]["reviewed_criteria"]
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, next(iter(evidence.CRITERIA)), expected_tree=TREE,
                candidate_manifest=candidate, report_directory=report_directory,
                verified_artifacts=artifacts, project_root=project_root), "FAIL")

    def test_malformed_passing_criterion_is_reported_as_fail_without_raising(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = next(iter(evidence.CRITERIA))
            other_id = next(item for item in evidence.CRITERIA if item != criterion_id)
            report["criteria"][other_id]["checks"] = None
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_invalid_candidate_version_or_digest_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            wrong_version = copy.deepcopy(candidate)
            wrong_version["version"] = "9.9.9"
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=wrong_version,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

            zero_hash_candidate = copy.deepcopy(candidate)
            zero_hash_candidate["app_bundle_sha256"] = "0" * 64
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=zero_hash_candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_unknown_report_field_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            report["synthetic_test_fixture"] = True
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_malformed_structured_observation_json_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            check = report["criteria"][criterion_id]["checks"][0]
            placeholder_relative = check["evidence"][0]
            placeholder_path = report_directory / placeholder_relative
            placeholder_path.write_text("{malformed json", encoding="utf-8")
            placeholder_bytes = placeholder_path.read_bytes()
            artifacts[placeholder_path.relative_to(project_root).as_posix()] = {
                "bytes": len(placeholder_bytes),
                "sha256": hashlib.sha256(placeholder_bytes).hexdigest(),
            }
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_wrong_observation_value_type_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "M8.real.real-desktop-demo-and-installation-review"
            check = report["criteria"][criterion_id]["checks"][0]
            observation = check["observation"]
            observation[next(iter(observation))] = "placeholder"
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "FAIL")

    def test_nonpass_criteria_share_report_without_becoming_pass(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            report, candidate, report_directory, artifacts, project_root = create_complete_fixture(root)
            criterion_id = "R10.formal.signed-notarized-distribution-and-install-upgrade"
            report["criteria"][criterion_id] = {
                "criterion_id": criterion_id, "status": "BLOCKED",
                "reason": "Production notarization evidence is unavailable.", "checks": [],
            }
            refresh_review(report, report_directory)
            write_report_and_refresh_artifact(report, report_directory, project_root, artifacts)
            self.assertEqual(evidence.validate_external_criterion(
                report, criterion_id, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root), "BLOCKED")
            statuses = evidence.validate_external_criteria(
                report, expected_tree=TREE, candidate_manifest=candidate,
                report_directory=report_directory, verified_artifacts=artifacts,
                project_root=project_root,
            )
            self.assertEqual(statuses, {
                "I08.formal.signed-update-chain-and-offline-privacy-validation": "PASS",
                "M8.real.real-desktop-demo-and-installation-review": "PASS",
                "R10.formal.signed-notarized-distribution-and-install-upgrade": "BLOCKED",
            })


if __name__ == "__main__":
    unittest.main(verbosity=2)

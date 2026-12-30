#!/usr/bin/env python3
from __future__ import annotations

import copy
import datetime as dt
import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest.mock import patch

import compatibility_matrix as matrix

TREE = "b" * 64
CANDIDATE = {
    "version": "1.0.0",
    "app_build_sha256": "a" * 64,
    "app_bundle_sha256": "c" * 64,
}


def observation(target_id: str, candidate: dict[str, str] = CANDIDATE) -> dict[str, object]:
    minimum = target_id == "minimum-supported"
    return {
        "record_type": "macos-compatibility-target-observation",
        "schema_version": 1, "source_tree_sha256": TREE,
        "target_id": target_id, "candidate": candidate,
        "os_version": "15.0.1" if minimum else "27.2.1",
        "os_build": "fixture build", "cpu_architecture": "arm64",
        "xcode_version": "fixture Xcode", "sdk_version": "fixture SDK",
        "accessibility_permission_states": ["not-granted", "granted"],
        "input_devices": ["controlled keyboard", "controlled pointer"],
        "display_and_scaling_setup": [{
            "pixel_width": 1920, "pixel_height": 1080,
            "scale_factor": 2, "refresh_hz": 60,
        }],
        "build_status": "PASS", "runtime_status": "PASS",
        "product_pid": 1001 if minimum else 2001,
        "test_host_pid": 1002 if minimum else 2002,
        "observer_pid": 1003 if minimum else 2003,
        "observer_kind": "independent-test-host",
        "observer_method": "separate host process reads runtime and accessibility states",
        "started_utc": "2026-12-29T12:00:00+00:00",
        "finished_utc": "2026-12-29T12:00:01+00:00",
    }


def passing_target(target_id: str, observation_path: str) -> dict[str, str]:
    return {"id": target_id, "status": "PASS", "observation_path": observation_path}


def report(targets: list[dict[str, str]], status: str = "PASS") -> dict[str, object]:
    return {
        "record_type": "macos-runtime-compatibility-results",
        "schema_version": 1, "source_tree_sha256": TREE,
        "candidate": CANDIDATE, "status": status,
        "started_utc": "2026-12-29T12:00:00+00:00",
        "finished_utc": "2026-12-29T12:10:00+00:00",
        "targets": targets,
    }


def artifact_index(directory: pathlib.Path, project_root: pathlib.Path) -> dict[str, dict]:
    result = {}
    for path in sorted(directory.rglob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        data = path.read_bytes()
        result[path.relative_to(project_root).as_posix()] = {
            "bytes": len(data), "sha256": __import__("hashlib").sha256(data).hexdigest(),
        }
    return result


class CompatibilityMatrixContractTests(unittest.TestCase):
    def test_runner_imports_only_current_candidate_bound_typed_host_reports(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            app_path = root / "artifacts/release/PaneSketch.app"
            executable = app_path / "Contents/MacOS/PaneSketch"
            executable.parent.mkdir(parents=True)
            executable.write_bytes(b"candidate executable fixture")
            app_hash = matrix.sha256_tree(app_path)
            executable_hash = matrix.sha256_file(executable)
            manifest = {
                "version": "1.0.0", "source_tree_sha256": TREE,
                "artifacts": {
                    "app_bundle_sha256": app_hash,
                    "app_executable_sha256": executable_hash,
                },
            }
            (root / "artifacts/release/build-manifest.json").write_text(
                json.dumps(manifest), encoding="utf-8")
            candidate = {
                "version": "1.0.0", "app_build_sha256": executable_hash,
                "app_bundle_sha256": app_hash,
            }
            input_directory = root / "host-results"
            input_directory.mkdir()
            targets = []
            for target_id in matrix.TARGET_IDS:
                name = f"{target_id}.json"
                (input_directory / name).write_text(
                    json.dumps(observation(target_id, candidate)), encoding="utf-8")
                targets.append(passing_target(target_id, name))
            input_report = report(targets)
            input_report["candidate"] = candidate
            (input_directory / "compatibility-matrix-results.json").write_text(
                json.dumps(input_report), encoding="utf-8")
            output_directory = root / "artifacts/run/compatibility-matrix"
            original_root = matrix.ROOT
            try:
                matrix.ROOT = root
                with patch.object(matrix, "tree_fingerprint", return_value=(TREE, [])), patch.dict(
                    os.environ, {"PANESKETCH_EVIDENCE_DIR": str(output_directory)}, clear=True
                ), patch.object(sys, "argv", ["compatibility_matrix.py",
                                                 "--runtime-evidence-dir", str(input_directory)]):
                    self.assertEqual(matrix.main(), 0)
            finally:
                matrix.ROOT = original_root
            imported = json.loads(
                (output_directory / "compatibility-matrix-results.json").read_text(encoding="utf-8"))
            self.assertEqual(imported["status"], "PASS")
            self.assertTrue((output_directory / "runtime-evidence/minimum-supported.json").is_file())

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
        broken["required_dimensions"].remove("cpu_architecture")
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_compatibility_metadata(broken)
        broken = copy.deepcopy(matrix.COMPATIBILITY_MATRIX)
        broken["targets"][0]["id"] = []
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_compatibility_metadata(broken)

    def test_pass_requires_bound_candidate_and_typed_independent_observations(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            evidence_root = root / "artifacts/run/compatibility-matrix"
            evidence_root.mkdir(parents=True)
            targets = []
            for target_id in matrix.TARGET_IDS:
                name = f"{target_id}.json"
                (evidence_root / name).write_text(json.dumps(observation(target_id)), encoding="utf-8")
                targets.append(passing_target(target_id, name))
            runtime_report = report(targets)
            matrix.validate_runtime_report(
                runtime_report, expected_tree=TREE, expected_candidate=CANDIDATE,
                evidence_root=evidence_root, verified_artifacts=artifact_index(evidence_root, root),
            )

            wrong_os = copy.deepcopy(runtime_report)
            (evidence_root / "minimum-supported.json").write_text(
                json.dumps({**observation("minimum-supported"), "os_version": "15.0"}),
                encoding="utf-8")
            with self.assertRaises(matrix.HarnessContractError):
                matrix.validate_runtime_report(
                    wrong_os, expected_tree=TREE, expected_candidate=CANDIDATE,
                    evidence_root=evidence_root, verified_artifacts=artifact_index(evidence_root, root),
                )

            wrong_candidate = report(targets)
            wrong_candidate["candidate"] = {**CANDIDATE, "app_build_sha256": "d" * 64}
            with self.assertRaises(matrix.HarnessContractError):
                matrix.validate_runtime_report(
                    wrong_candidate, expected_tree=TREE, expected_candidate=CANDIDATE,
                    evidence_root=evidence_root, verified_artifacts=artifact_index(evidence_root, root),
                )

    def test_synthetic_fixture_marker_is_not_valid_report_content(self) -> None:
        blocked = {"id": matrix.TARGET_IDS[0], "status": "BLOCKED", "reason": "no host"}
        unrun = {"id": matrix.TARGET_IDS[1], "status": "NOT_RUN", "reason": "no host"}
        synthetic = report([blocked, unrun], status="BLOCKED")
        synthetic["synthetic_test_fixture"] = True
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_runtime_report(synthetic, expected_tree=TREE)

    def test_unrun_or_blocked_target_cannot_carry_runtime_claims(self) -> None:
        blocked = {"id": matrix.TARGET_IDS[0], "status": "BLOCKED", "reason": "No isolated host"}
        spoofed = dict(blocked, runtime_status="PASS")
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_target_result(spoofed)
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_target_result({"id": [], "status": "PASS"})

    def test_boolean_or_float_schema_version_is_rejected(self) -> None:
        targets = [
            {"id": target_id, "status": "BLOCKED", "reason": "No isolated host"}
            for target_id in matrix.TARGET_IDS
        ]
        for version in (True, 1.0):
            broken = report(targets, status="BLOCKED")
            broken["schema_version"] = version
            with self.subTest(version=version), self.assertRaises(matrix.HarnessContractError):
                matrix.validate_runtime_report(broken, expected_tree=TREE)

    def test_summary_status_must_match_target_results(self) -> None:
        targets = [
            {"id": target_id, "status": "BLOCKED", "reason": "No isolated host"}
            for target_id in matrix.TARGET_IDS
        ]
        with self.assertRaises(matrix.HarnessContractError):
            matrix.validate_runtime_report(report(targets, status="PASS"))


if __name__ == "__main__":
    unittest.main(verbosity=2)

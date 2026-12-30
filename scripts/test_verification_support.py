#!/usr/bin/env python3
from __future__ import annotations

import copy
import os
import hashlib
import json
import pathlib
import subprocess
import tempfile
import csv
import re
import sys
import time
import shutil
from unittest import mock
import struct
import zlib
import acceptance_index as acceptance_index_module
import snapshot_baseline as snapshot_baseline_module

from verification_support import (
    artifact_manifest, coverage_line_counts, git_metadata, has_verified_mutation_failure,
    parse_seeded_property_evidence, path_tree_digest, tree_fingerprint,
)
from integration_runner import aggregate_exit_codes
from check_runner import redact
from acceptance_index import (
    FACET_APPLICABILITY, FACET_COLUMNS, FACET_TEST_CASES, FACET_CRITERION_REPORT_IDS,
    FACET_TARGETS, FULL_SUMMARY_TARGETS, REQUIRED_ITEMS, _artifact_index, _benchmark_metrics_are_valid,
    _facet_check_state, _performance_matrix_report_is_valid, _schema_version_is_one,
    _png_is_valid, _raw_e2e_observations_are_valid, _scenario_evidence_is_present,
    _validate_unique_scenario_evidence,
    completion_facets_from_checks, completion_status_from_rows, overall_completion_status,
    sync_index, validate_index,
)
from contract_report import ContractReportError, promote_contract_report, read_contract_report
from test_bootstrap_support import main as test_bootstrap_dependency_report
from release_materials_validator import (
    validate_cask_template_text, validate_ci_workflow_text, validate_release_documents,
)
from snapshot_baseline import baseline_manifest_status, compare_png_sets
from performance_matrix import harness_self_test as make_performance_matrix_report


def test_v05_local_harness_evidence_contract() -> None:
    criterion = "e2e-harness-orchestration-control-observation-cleanup-evidence"
    report_id = FACET_CRITERION_REPORT_IDS[("V05", "local", criterion)]
    tree = "c" * 64
    with tempfile.TemporaryDirectory(prefix="panesketch-v05-local-facet-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "artifacts" / "e2e-harness-contract"
        run_directory.mkdir(parents=True)

        def make_check(criterion_status: str, *, include_report: bool = True) -> dict:
            report_path = run_directory / "criterion-results.json"
            if include_report:
                report_path.write_text(json.dumps({
                    "record_type": "acceptance-criterion-results",
                    "schema_version": 1,
                    "source_tree_sha256": tree,
                    "criteria": {report_id: {
                        "criterion_id": report_id, "status": criterion_status,
                    }},
                }), encoding="utf-8")
            else:
                report_path.unlink(missing_ok=True)
            (run_directory / "e2e-harness-readiness.json").write_text("{}\n", encoding="utf-8")
            record = {
                "check": "e2e-harness-contract", "status": "BLOCKED",
                "tree_identity": tree, "tree_sha256_before": tree,
                "tree_sha256_after": tree,
                "artifacts": artifact_manifest(run_directory),
            }
            record_path = run_directory / "result.json"
            record_path.write_text(json.dumps(record), encoding="utf-8")
            relative = record_path.relative_to(root).as_posix()
            return {
                "status": "BLOCKED", "tree_sha256": tree,
                "tree_sha256_before": tree, "tree_sha256_after": tree,
                "evidence": [relative],
                "records": [{"path": relative, **record}],
            }

        blocked_check = make_check("BLOCKED")
        blocked_state = _facet_check_state(
            blocked_check, item="V05", facet="local", criterion=criterion, root=root)
        assert blocked_state[0] == "BLOCKED", blocked_state

        missing_report_check = make_check("BLOCKED", include_report=False)
        missing_report_state = _facet_check_state(
            missing_report_check, item="V05", facet="local", criterion=criterion, root=root)
        assert missing_report_state[0] == "FAIL", missing_report_state

        mismatched_check = make_check("PASS")
        mismatched_state = _facet_check_state(
            mismatched_check, item="V05", facet="local", criterion=criterion, root=root)
        assert mismatched_state[0] == "FAIL", mismatched_state


def make_test_png(width: int, height: int, *, fully_transparent: bool = False) -> bytes:
    rows = bytearray()
    for _ in range(height):
        rows.append(0)
        for x in range(width):
            colour = (255, 255, 255) if x < width // 2 else (24, 80, 160)
            rows.extend((*colour, 0 if fully_transparent else 255))
    compressed = zlib.compress(bytes(rows))

    def chunk(kind: bytes, payload: bytes) -> bytes:
        checksum = zlib.crc32(kind + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", checksum)

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
        + chunk(b"IDAT", compressed) + chunk(b"IEND", b"")
    )


def test_performance_matrix_report_is_only_harness_evidence() -> None:
    report = make_performance_matrix_report()
    assert _performance_matrix_report_is_valid(report)
    assert report["measurements"]["status"] == "NOT_RUN"
    assert report["runtime_compatibility"]["status"] == "NOT_RUN"
    assert report["fixture_values_are_measurements"] is False
    for field, value in (
        ("scope", "product benchmark passed"),
        ("fixture_values_are_measurements", True),
        ("scenario_ids", ["B01"]),
    ):
        malformed = copy.deepcopy(report)
        malformed[field] = value
        assert not _performance_matrix_report_is_valid(malformed), field
    for field in ("measurements", "runtime_compatibility"):
        malformed = copy.deepcopy(report)
        malformed[field]["status"] = "PASS"
        assert not _performance_matrix_report_is_valid(malformed), field


def main() -> None:
    test_v05_local_harness_evidence_contract()
    assert _schema_version_is_one(1)
    assert not _schema_version_is_one(True)
    assert not _schema_version_is_one(1.0)
    project_root = pathlib.Path(__file__).resolve().parents[1]
    test_performance_matrix_report_is_only_harness_evidence()
    workflow_source = (project_root / ".github/workflows/ci.yml").read_text(encoding="utf-8")
    cask_source = (
        project_root / "distribution/homebrew/panesketch.rb.template"
    ).read_text(encoding="utf-8")
    english_source = (project_root / "README.md").read_text(encoding="utf-8")
    chinese_source = (project_root / "README.zh-Hans.md").read_text(encoding="utf-8")
    release_notes_source = (
        project_root / "docs/release-notes-v1.0-candidate.md"
    ).read_text(encoding="utf-8")
    assert validate_ci_workflow_text(workflow_source) == []
    assert validate_cask_template_text(cask_source, "1.0.0") == []
    assert validate_release_documents(
        english_source, chinese_source, release_notes_source, "1.0.0") == []
    commented_workflow = workflow_source.replace(
        "        run: make verify-ci\n", "") + (
            "\n# run: make verify-ci\n# artifacts/*-verify-ci/\n# runs-on: macos-15\n")
    assert validate_ci_workflow_text(commented_workflow)
    assert validate_ci_workflow_text(
        workflow_source.replace("if: always()", "if: success()"))
    assert validate_ci_workflow_text(workflow_source.replace('"on":', "true:"))
    assert validate_ci_workflow_text(workflow_source.replace(
        "pull_request:", "pull_request: false"))
    assert validate_ci_workflow_text(workflow_source.replace(
        "branches: [main]", "branches: main"))
    assert validate_ci_workflow_text(workflow_source.replace(
        '"on":', '"on":\n  push:\n    paths-ignore: ["**"]'))
    assert validate_ci_workflow_text(workflow_source.replace(
        'pull_request:', 'pull_request:\n    branches: [docs-only]'))
    assert validate_ci_workflow_text(
        workflow_source.replace("path: artifacts/*-verify-ci/", "path: /tmp/private/"))
    assert validate_ci_workflow_text(workflow_source + "\nnot: [valid\n")
    release_ready_cask = cask_source.replace(
        'sha256 "REPLACE_WITH_RELEASE_SHA256"',
        'sha256 "' + "a" * 64 + '"')
    assert validate_cask_template_text(
        release_ready_cask + "\n# REPLACE_WITH_RELEASE_SHA256\n", "1.0.0")
    assert validate_cask_template_text(cask_source, "1.1.0")
    assert validate_cask_template_text(cask_source + "\nnot valid ruby syntax !!!\n", "1.0.0")
    hidden_english = english_source.replace(
        "The PaneSketch 1.0.0 candidate uses a free, locally generated self-signed certificate. The certificate is not trusted by default, is not an Apple Developer ID identity, and the package is not notarized. Gatekeeper acceptance, clean installation, and upgrade validation remain unverified.",
        "<!-- The PaneSketch 1.0.0 candidate uses a free, locally generated self-signed certificate. The certificate is not trusted by default, is not an Apple Developer ID identity, and the package is not notarized. Gatekeeper acceptance, clean installation, and upgrade validation remain unverified. -->")
    assert validate_release_documents(
        hidden_english, chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source, chinese_source.replace("本机生成的自签名证书", "已签名"),
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source, chinese_source, release_notes_source, "1.1.0")
    positive_release_claim = (
        "\nThis candidate is signed and notarized, has passed Gatekeeper, "
        "and passed clean-install and upgrade validation.\n")
    assert validate_release_documents(
        english_source + positive_release_claim, chinese_source,
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source,
        chinese_source + "\n该候选版本已签名并已公证，已通过 Gatekeeper、干净安装和升级验证。\n",
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source, chinese_source,
        release_notes_source + positive_release_claim, "1.0.0")
    assert validate_release_documents(
        english_source + "\nThe release has been signed, and it is notarized.\n",
        chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source + "\nThe release passed Gatekeeper.\n",
        chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source + "\nThe candidate is Apple Developer ID signed but has not been notarized.\n",
        chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source, chinese_source + "\n该版本的签名和公证均已完成。\n",
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source + "\nThe candidate is Apple Developer ID signed; notarization remains incomplete.\n",
        chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source,
        chinese_source + "\n该版本尚未签名，但已完成公证。\n",
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source + "\nIt is false that this candidate is signed and notarized.\n",
        chinese_source, release_notes_source, "1.0.0") == []
    assert validate_release_documents(
        english_source,
        chinese_source + "\n这个候选版 is false that signed and notarized.\n",
        release_notes_source, "1.0.0") == []
    assert validate_release_documents(
        english_source,
        chinese_source + "\n并非该候选版本已签名并已公证。\n",
        release_notes_source, "1.0.0") == []
    assert validate_release_documents(
        english_source
        + "\nIt is false that this candidate is signed and notarized, and has passed Gatekeeper and clean-install validation.\n",
        chinese_source, release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source,
        chinese_source
        + "\n这个候选版 is false that signed and notarized, and has passed Gatekeeper.\n",
        release_notes_source, "1.0.0")
    assert validate_release_documents(
        english_source,
        chinese_source + "\n并非该候选版本已签名并已公证，并已通过 Gatekeeper。\n",
        release_notes_source, "1.0.0")
    valid_snapshot_png = make_test_png(401, 301)
    assert _png_is_valid(valid_snapshot_png)
    assert not _png_is_valid(b"")
    assert not _png_is_valid(make_test_png(401, 301, fully_transparent=True))
    damaged_snapshot_png = bytearray(valid_snapshot_png)
    damaged_snapshot_png[-8] ^= 0x01
    assert not _png_is_valid(bytes(damaged_snapshot_png))

    with tempfile.TemporaryDirectory(prefix="panesketch-snapshot-baseline-test-") as temporary:
        root = pathlib.Path(temporary)
        project_root = root / "project"
        project_root.mkdir()
        missing_status, missing_manifest, missing_errors = baseline_manifest_status(
            project_root / "missing.json", project_root=project_root)
        assert (missing_status, missing_manifest, missing_errors) == ("NOT_RUN", None, [])
        malformed_path = project_root / "malformed.json"
        malformed_path.write_text("{invalid", encoding="utf-8")
        malformed_status, malformed_manifest, malformed_errors = baseline_manifest_status(
            malformed_path, project_root=project_root)
        assert malformed_status == "FAIL" and malformed_manifest is None and malformed_errors
        invalid_utf8_path = project_root / "invalid-utf8.json"
        invalid_utf8_path.write_bytes(b"\xff\xfe")
        invalid_utf8_status, invalid_utf8_manifest, invalid_utf8_errors = baseline_manifest_status(
            invalid_utf8_path, project_root=project_root)
        assert (invalid_utf8_status == "FAIL" and invalid_utf8_manifest is None
                and invalid_utf8_errors)
        valid_path = project_root / "valid.json"
        valid_path.write_text(json.dumps({
            "record_type": "panesketch-visual-baseline", "schema_version": 1,
            "platform": "test-platform", "architecture": "test-arch",
            "captured_from_tree": "0" * 64,
            "comparison": "exact PNG SHA-256 within matching OS and architecture",
            "snapshots": [],
        }), encoding="utf-8")
        valid_status, valid_manifest, valid_errors = baseline_manifest_status(
            valid_path, project_root=project_root)
        assert valid_status == "PASS" and valid_manifest is not None and not valid_errors
        for invalid_schema_version in (True, 1.0):
            version_manifest_path = project_root / f"invalid-version-{type(invalid_schema_version).__name__}.json"
            version_manifest = {
                "record_type": "panesketch-visual-baseline", "schema_version": invalid_schema_version,
                "platform": "test-platform", "architecture": "test-arch",
                "captured_from_tree": "0" * 64,
                "comparison": "exact PNG SHA-256 within matching OS and architecture",
                "snapshots": [],
            }
            version_manifest_path.write_text(json.dumps(version_manifest), encoding="utf-8")
            version_status, version_data, version_errors = baseline_manifest_status(
                version_manifest_path, project_root=project_root)
            assert version_status == "FAIL" and version_data is None and version_errors
        outside = root / "outside-baselines"
        outside.mkdir()
        link = project_root / "linked-baselines"
        link.symlink_to(outside, target_is_directory=True)
        linked_status, linked_manifest, linked_errors = baseline_manifest_status(
            link / "macos-test-arch" / "baseline-manifest.json",
            project_root=project_root)
        assert linked_status == "FAIL" and linked_manifest is None and linked_errors
        baseline_directory = project_root / "baselines" / "macos-test-arch"
        baseline_directory.mkdir(parents=True)
        outside_manifest = outside / "manifest.json"
        outside_manifest.write_text(json.dumps({
            "record_type": "panesketch-visual-baseline", "schema_version": 1,
            "platform": "test-platform", "architecture": "test-arch",
            "captured_from_tree": "0" * 64,
            "comparison": "exact PNG SHA-256 within matching OS and architecture",
            "snapshots": [],
        }), encoding="utf-8")
        linked_manifest = baseline_directory / "baseline-manifest.json"
        linked_manifest.symlink_to(outside_manifest)
        manifest_link_status, manifest_link, manifest_link_errors = baseline_manifest_status(
            linked_manifest, project_root=project_root)
        assert manifest_link_status == "FAIL" and manifest_link is None and manifest_link_errors
        actual_directory = root / "actual"
        baseline_directory = root / "baseline"
        actual_directory.mkdir()
        baseline_directory.mkdir()
        snapshot_data = make_test_png(401, 301)
        baseline_path = baseline_directory / "sample.png"
        actual_path = actual_directory / "sample.png"
        baseline_path.write_bytes(snapshot_data)
        actual_path.write_bytes(snapshot_data)
        snapshot_entry = {
            "path": "sample.png", "bytes": len(snapshot_data),
            "sha256": hashlib.sha256(snapshot_data).hexdigest(),
            "pixel_width": 401, "pixel_height": 301,
        }
        baseline_manifest = {
            "platform": "test-platform", "architecture": "test-arch",
            "snapshots": [snapshot_entry],
        }
        assert compare_png_sets(
            actual_directory, baseline_directory, baseline_manifest,
            current_platform="test-platform", current_architecture="test-arch",
            expected_names={"sample.png"}) == []
        actual_path.write_bytes(make_test_png(401, 301, fully_transparent=True))
        assert compare_png_sets(
            actual_directory, baseline_directory, baseline_manifest,
            current_platform="test-platform", current_architecture="test-arch",
            expected_names={"sample.png"})
        assert compare_png_sets(
            actual_directory, baseline_directory, baseline_manifest,
            current_platform="other-platform", current_architecture="test-arch",
            expected_names={"sample.png"})
        actual_path.write_bytes(snapshot_data)
        text_chunk = b"notes\x00changed"
        encoded_chunk = (
            len(text_chunk).to_bytes(4, "big") + b"tEXt" + text_chunk
            + (zlib.crc32(b"tEXt" + text_chunk) & 0xFFFFFFFF).to_bytes(4, "big")
        )
        actual_path.write_bytes(snapshot_data[:-12] + encoded_chunk + snapshot_data[-12:])
        mismatch_errors = compare_png_sets(
            actual_directory, baseline_directory, baseline_manifest,
            current_platform="test-platform", current_architecture="test-arch",
            expected_names={"sample.png"})
        assert any("differs from the source-controlled baseline" in error
                   for error in mismatch_errors), mismatch_errors

    with tempfile.TemporaryDirectory(prefix="panesketch-facet-report-status-test-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "evidence/release-local-artifacts"
        run_directory.mkdir(parents=True)
        tree = "e" * 64
        report_ids = {
            report_id for (mapped_item, mapped_facet, _), report_id
            in FACET_CRITERION_REPORT_IDS.items()
            if (mapped_item, mapped_facet) == ("M8", "local")
        }
        report = {
            "record_type": "acceptance-criterion-results",
            "schema_version": 1,
            "source_tree_sha256": tree,
            "criteria": {
                report_id: {"criterion_id": report_id, "status": "FAIL"}
                for report_id in report_ids
            },
        }
        report_path = run_directory / "criterion-results.json"
        report_path.write_text(json.dumps(report), encoding="utf-8")
        record = {
            "check": "release-local-artifacts", "status": "NOT_RUN",
            "tree_identity": tree, "tree_sha256_before": tree,
            "tree_sha256_after": tree, "artifacts": artifact_manifest(run_directory),
        }
        record_path = run_directory / "result.json"
        record_path.write_text(json.dumps(record), encoding="utf-8")
        check = {
            "status": "NOT_RUN", "tree_sha256": tree,
            "tree_sha256_before": tree, "tree_sha256_after": tree,
            "evidence": [record_path.relative_to(root).as_posix()],
            "records": [{"path": record_path.relative_to(root).as_posix(), **record}],
        }
        state = _facet_check_state(
            check, item="M8", facet="local",
            criterion="ci-release-scripts-and-docs", root=root,
        )
        assert state == ("FAIL", [record_path.relative_to(root).as_posix()]), state

    with tempfile.TemporaryDirectory(prefix="panesketch-formal-criterion-report-required-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "evidence/release-formal"
        run_directory.mkdir(parents=True)
        tree = "f" * 64
        record = {
            "check": "release-materials", "status": "PASS",
            "tree_identity": tree, "tree_sha256_before": tree,
            "tree_sha256_after": tree,
        }
        record_path = run_directory / "result.json"
        record_path.write_text(json.dumps(record), encoding="utf-8")
        check = {
            "status": "PASS", "tree_sha256": tree,
            "tree_sha256_before": tree, "tree_sha256_after": tree,
            "evidence": [record_path.relative_to(root).as_posix()],
            "records": [{"path": record_path.relative_to(root).as_posix(), **record}],
        }
        for item, facet, criterion in (
            ("M8", "real", "real-desktop-demo-and-installation-review"),
            ("R10", "formal", "signed-notarized-distribution-and-install-upgrade"),
            ("I08", "formal", "signed-update-chain-and-offline-privacy-validation"),
        ):
            state = _facet_check_state(
                check, item=item, facet=facet, criterion=criterion, root=root)
            assert state == ("NOT_RUN", []), (item, state)

    with tempfile.TemporaryDirectory(prefix="panesketch-external-release-evidence-required-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "evidence/release-materials"
        run_directory.mkdir(parents=True)
        tree = "a" * 64
        report_ids = {
            report_id for key, report_id in FACET_CRITERION_REPORT_IDS.items()
            if FACET_TARGETS[(key[0], key[1])][key[2]] == "release-check"
        }
        (run_directory / "criterion-results.json").write_text(json.dumps({
            "record_type": "acceptance-criterion-results",
            "schema_version": 1, "source_tree_sha256": tree,
            "criteria": {
                report_id: {"criterion_id": report_id, "status": "PASS"}
                for report_id in report_ids
            },
        }), encoding="utf-8")
        record = {
            "check": "release-materials", "status": "PASS",
            "tree_identity": tree, "tree_sha256_before": tree,
            "tree_sha256_after": tree, "artifacts": artifact_manifest(run_directory),
        }
        record_path = run_directory / "result.json"
        record_path.write_text(json.dumps(record), encoding="utf-8")
        check = {
            "status": "PASS", "tree_sha256": tree,
            "tree_sha256_before": tree, "tree_sha256_after": tree,
            "evidence": [record_path.relative_to(root).as_posix()],
            "records": [{"path": record_path.relative_to(root).as_posix(), **record}],
        }
        for item, facet, criterion in (
            ("M8", "real", "real-desktop-demo-and-installation-review"),
            ("R10", "formal", "signed-notarized-distribution-and-install-upgrade"),
            ("I08", "formal", "signed-update-chain-and-offline-privacy-validation"),
        ):
            state = _facet_check_state(
                check, item=item, facet=facet, criterion=criterion, root=root)
            assert state == ("FAIL", [record_path.relative_to(root).as_posix()]), (item, state)

    with tempfile.TemporaryDirectory(prefix="panesketch-release-criterion-status-propagation-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "artifacts" / "run-id"
        run_directory.mkdir(parents=True)
        tree = "b" * 64
        criterion_ids = {
            report_id for (mapped_item, mapped_facet, _), report_id
            in FACET_CRITERION_REPORT_IDS.items()
            if (mapped_item, mapped_facet) in {("M8", "real"), ("R10", "formal"), ("I08", "formal")}
        }
        statuses = {
            "M8.real.real-desktop-demo-and-installation-review": "PASS",
            "R10.formal.signed-notarized-distribution-and-install-upgrade": "FAIL",
            "I08.formal.signed-update-chain-and-offline-privacy-validation": "FAIL",
        }
        report_path = run_directory / "criterion-results.json"
        report_path.write_text(json.dumps({
            "record_type": "acceptance-criterion-results", "schema_version": 1,
            "source_tree_sha256": tree,
            "criteria": {
                criterion_id: {"criterion_id": criterion_id, "status": statuses[criterion_id]}
                for criterion_id in criterion_ids
            },
        }), encoding="utf-8")
        record = {
            "check": "release-materials", "status": "FAIL",
            "tree_identity": tree, "tree_sha256_before": tree,
            "tree_sha256_after": tree, "artifacts": artifact_manifest(run_directory),
        }
        record_path = run_directory / "result.json"
        record_path.write_text(json.dumps(record), encoding="utf-8")
        relative_record = record_path.relative_to(root).as_posix()
        check = {
            "status": "FAIL", "tree_sha256": tree,
            "tree_sha256_before": tree, "tree_sha256_after": tree,
            "evidence": [relative_record],
            "records": [{"path": relative_record, **record}],
        }
        with mock.patch.object(
            acceptance_index_module, "_release_static_criterion_is_valid", return_value=True,
        ):
            passed_state = _facet_check_state(
                check, item="M8", facet="real",
                criterion="real-desktop-demo-and-installation-review", root=root)
            failed_state = _facet_check_state(
                check, item="R10", facet="formal",
                criterion="signed-notarized-distribution-and-install-upgrade", root=root)
        assert passed_state == ("PASS", [relative_record]), passed_state
        assert failed_state == ("FAIL", [relative_record]), failed_state

        report = json.loads(report_path.read_text(encoding="utf-8"))
        for criterion_id in criterion_ids:
            report["criteria"][criterion_id]["status"] = "NOT_RUN"
        report["criteria"]["M8.real.real-desktop-demo-and-installation-review"]["status"] = "PASS"
        report_path.write_text(json.dumps(report), encoding="utf-8")
        record["status"] = "NOT_RUN"
        record["artifacts"] = artifact_manifest(run_directory)
        record_path.write_text(json.dumps(record), encoding="utf-8")
        check.update({
            "status": "NOT_RUN", "records": [{"path": relative_record, **record}],
        })
        with mock.patch.object(
            acceptance_index_module, "_release_static_criterion_is_valid", return_value=True,
        ):
            passed_state = _facet_check_state(
                check, item="M8", facet="real",
                criterion="real-desktop-demo-and-installation-review", root=root)
        assert passed_state == ("PASS", [relative_record]), passed_state

    with tempfile.TemporaryDirectory(prefix="panesketch-snapshot-baseline-main-test-") as temporary:
        project_root = pathlib.Path(temporary) / "project"
        artifact_root = project_root / "artifacts"
        baseline_root = project_root / "Tests/Fixtures/VisualBaselines"
        project_root.mkdir(parents=True)
        artifact_root.mkdir()
        baseline_root.mkdir(parents=True)
        original_evidence = os.environ.get("PANESKETCH_EVIDENCE_DIR")
        try:
            missing_evidence = artifact_root / "missing"
            missing_evidence.mkdir()
            os.environ["PANESKETCH_EVIDENCE_DIR"] = str(missing_evidence)
            with (
                mock.patch.multiple(
                    snapshot_baseline_module, ROOT=project_root, ARTIFACTS=artifact_root,
                    BASELINE_ROOT=baseline_root),
                mock.patch.object(snapshot_baseline_module.platform, "platform", return_value="test-platform"),
                mock.patch.object(snapshot_baseline_module.platform, "machine", return_value="test-arch"),
                mock.patch.object(snapshot_baseline_module.platform, "mac_ver", return_value=("test-os", ("", "", ""), "arm64")),
            ):
                missing_exit_code = snapshot_baseline_module.main()
                missing_results = json.loads(
                    (missing_evidence / "snapshot-baseline-results.json").read_text(encoding="utf-8"))
                missing_criteria = json.loads(
                    (missing_evidence / "criterion-results.json").read_text(encoding="utf-8"))
                assert missing_exit_code == 11 and missing_results["status"] == "NOT_RUN"
                assert missing_criteria["criteria"][snapshot_baseline_module.CRITERION_ID]["status"] == "NOT_RUN"

                matching_directory = baseline_root / "macos-test-os-test-arch"
                matching_directory.mkdir()
                (matching_directory / "baseline-manifest.json").write_text("{invalid", encoding="utf-8")
                corrupt_evidence = artifact_root / "corrupt"
                corrupt_evidence.mkdir()
                os.environ["PANESKETCH_EVIDENCE_DIR"] = str(corrupt_evidence)
                corrupt_exit_code = snapshot_baseline_module.main()
                corrupt_results = json.loads(
                    (corrupt_evidence / "snapshot-baseline-results.json").read_text(encoding="utf-8"))
                corrupt_criteria = json.loads(
                    (corrupt_evidence / "criterion-results.json").read_text(encoding="utf-8"))
                assert corrupt_exit_code == 1 and corrupt_results["status"] == "FAIL"
                assert corrupt_criteria["criteria"][snapshot_baseline_module.CRITERION_ID]["status"] == "FAIL"
        finally:
            if original_evidence is None:
                os.environ.pop("PANESKETCH_EVIDENCE_DIR", None)
            else:
                os.environ["PANESKETCH_EVIDENCE_DIR"] = original_evidence

    with tempfile.TemporaryDirectory(prefix="panesketch-snapshot-baseline-path-test-") as temporary:
        root = pathlib.Path(temporary)
        project_root = root / "project"
        project_root.mkdir()
        outside = root / "outside-artifacts"
        outside.mkdir()
        linked_artifacts = project_root / "artifacts"
        linked_artifacts.symlink_to(outside, target_is_directory=True)
        evidence = outside / "evidence"
        evidence.mkdir()
        original_evidence = os.environ.get("PANESKETCH_EVIDENCE_DIR")
        try:
            os.environ["PANESKETCH_EVIDENCE_DIR"] = str(evidence)
            with mock.patch.multiple(
                snapshot_baseline_module, ROOT=project_root, ARTIFACTS=linked_artifacts,
                BASELINE_ROOT=project_root / "Tests/Fixtures/VisualBaselines",
            ):
                assert snapshot_baseline_module.main() == 1
        finally:
            if original_evidence is None:
                os.environ.pop("PANESKETCH_EVIDENCE_DIR", None)
            else:
                os.environ["PANESKETCH_EVIDENCE_DIR"] = original_evidence

    with tempfile.TemporaryDirectory(prefix="panesketch-snapshot-baseline-root-link-test-") as temporary:
        root = pathlib.Path(temporary)
        real_project = root / "real-project"
        real_project.mkdir()
        linked_project = root / "project-link"
        linked_project.symlink_to(real_project, target_is_directory=True)
        linked_artifacts = linked_project / "artifacts"
        linked_artifacts.mkdir()
        evidence = linked_artifacts / "evidence"
        evidence.mkdir()
        original_evidence = os.environ.get("PANESKETCH_EVIDENCE_DIR")
        try:
            os.environ["PANESKETCH_EVIDENCE_DIR"] = str(evidence)
            with mock.patch.multiple(
                snapshot_baseline_module, ROOT=linked_project, ARTIFACTS=linked_artifacts,
                BASELINE_ROOT=linked_project / "Tests/Fixtures/VisualBaselines",
            ):
                assert snapshot_baseline_module.main() == 1
        finally:
            if original_evidence is None:
                os.environ.pop("PANESKETCH_EVIDENCE_DIR", None)
            else:
                os.environ["PANESKETCH_EVIDENCE_DIR"] = original_evidence

    with tempfile.TemporaryDirectory(prefix="panesketch-snapshot-preflight-manifest-test-") as temporary:
        root = pathlib.Path(temporary)
        run_directory = root / "preflight"
        run_directory.mkdir()
        tree = "f" * 64
        (run_directory / "snapshot-manifest.json").write_text("[]", encoding="utf-8")
        record = {
            "check": "ui-snapshot-preflight", "requirement": "V06-OFFSCREEN-SNAPSHOT-PREFLIGHT",
            "status": "PASS", "exit_code": 0,
            "tree_sha256_before": tree, "tree_sha256_after": tree,
            "artifacts": [{"path": "snapshot-manifest.json", "bytes": 2,
                            "sha256": hashlib.sha256(b"[]").hexdigest()}],
        }
        with mock.patch.object(snapshot_baseline_module, "ROOT", root):
            _, manifest_errors = snapshot_baseline_module.validate_snapshot_preflight(
                run_directory, record, tree)
        assert any("manifest identity" in error for error in manifest_errors)

    all_pass_levels = {
        "local_engineering": "PASS",
        "real_environment": "PASS",
        "formal_release": "PASS",
    }
    assert overall_completion_status("PASS", all_pass_levels) == "PASS"
    assert overall_completion_status(
        "PASS", {**all_pass_levels, "real_environment": "NOT_RUN"},
    ) == "NOT_RUN"
    assert overall_completion_status(
        "PASS", {**all_pass_levels, "formal_release": "BLOCKED"},
    ) == "BLOCKED"
    assert overall_completion_status("FAIL", all_pass_levels) == "FAIL"
    assert overall_completion_status("PASS", {"local_engineering": "PASS"}) == "FAIL"
    passing_completion_rows = []
    for requirement in sorted(REQUIRED_ITEMS - {"V10"}):
        row = {"item": requirement, "status": "PASS"}
        for facet in FACET_APPLICABILITY.get(requirement, set()):
            row[FACET_COLUMNS[facet][0]] = "PASS"
        passing_completion_rows.append(row)
    all_pass_completion = {
        "local_engineering": "PASS",
        "real_environment": "PASS",
        "formal_release": "PASS",
    }
    assert completion_status_from_rows(passing_completion_rows) == all_pass_completion
    assert "V10" not in {row["item"] for row in passing_completion_rows}
    for requirement in sorted(item for item in REQUIRED_ITEMS if item.startswith(("R", "I"))):
        incomplete_rows = copy.deepcopy(passing_completion_rows)
        incomplete = next(row for row in incomplete_rows if row["item"] == requirement)
        incomplete["status"] = "NOT_RUN"
        for facet in FACET_APPLICABILITY.get(requirement, set()):
            incomplete[FACET_COLUMNS[facet][0]] = "NOT_RUN"
        assert "PASS" not in completion_status_from_rows(incomplete_rows).values(), requirement
    local_preflight_rows = copy.deepcopy(passing_completion_rows)
    local_preflight_v06 = next(row for row in local_preflight_rows if row["item"] == "V06")
    local_preflight_v06["local_status"] = "PASS"
    local_preflight_v06["status"] = "NOT_RUN"
    v06_levels = completion_status_from_rows(local_preflight_rows)
    assert v06_levels["local_engineering"] == "PASS"
    assert v06_levels["real_environment"] == "NOT_RUN"
    v05_local_preflight_rows = copy.deepcopy(passing_completion_rows)
    v05_local_preflight = next(row for row in v05_local_preflight_rows if row["item"] == "V05")
    v05_local_preflight["local_status"] = "BLOCKED"
    v05_local_preflight["status"] = "BLOCKED"
    v05_local_levels = completion_status_from_rows(v05_local_preflight_rows)
    assert v05_local_levels["local_engineering"] == "BLOCKED"
    assert v05_local_levels["real_environment"] == "BLOCKED"
    v05_real_preflight_rows = copy.deepcopy(passing_completion_rows)
    v05_real_preflight = next(row for row in v05_real_preflight_rows if row["item"] == "V05")
    v05_real_preflight["real_status"] = "BLOCKED"
    v05_real_preflight["status"] = "BLOCKED"
    v05_real_levels = completion_status_from_rows(v05_real_preflight_rows)
    assert v05_real_levels["local_engineering"] == "PASS"
    assert v05_real_levels["real_environment"] == "BLOCKED"
    v05_local_criterion = "e2e-harness-orchestration-control-observation-cleanup-evidence"
    assert FACET_TARGETS[("V05", "local")][v05_local_criterion] == "e2e-harness-contract"
    assert FACET_TARGETS[("V05", "local")][v05_local_criterion] != "e2e-test-host-package"
    local_preflight_rows = copy.deepcopy(passing_completion_rows)
    local_preflight_v09 = next(row for row in local_preflight_rows if row["item"] == "V09")
    local_preflight_v09["local_status"] = "PASS"
    local_preflight_v09["status"] = "NOT_RUN"
    v09_levels = completion_status_from_rows(local_preflight_rows)
    assert v09_levels["real_environment"] == "PASS"
    assert v09_levels["formal_release"] == "NOT_RUN"
    assert aggregate_exit_codes([0, 0]) == 0
    assert aggregate_exit_codes([10, 0]) == 2
    assert aggregate_exit_codes([0, 11]) == 2
    assert aggregate_exit_codes([10, 11]) == 2
    assert aggregate_exit_codes([0, 1]) == 1
    test_bootstrap_dependency_report()
    with tempfile.TemporaryDirectory(prefix="panesketch-verification-test-") as temporary:
        root = pathlib.Path(temporary)
        source = root / "source.txt"
        source.write_text("stable\n", encoding="utf-8")
        first_hash, errors = tree_fingerprint(root)
        assert not errors

        source.write_text("changed\n", encoding="utf-8")
        content_hash, errors = tree_fingerprint(root)
        assert not errors and content_hash != first_hash

        source.write_text("stable\n", encoding="utf-8")
        os.chmod(source, 0o600)
        mode_hash, errors = tree_fingerprint(root)
        assert not errors and mode_hash != first_hash

        link = root / "alias.txt"
        link.symlink_to(source.name)
        link_hash, errors = tree_fingerprint(root)
        assert not errors and link_hash != mode_hash
        app_hash = path_tree_digest(root)
        link.unlink()
        link.symlink_to("different-target")
        assert path_tree_digest(root) != app_hash

        selector_key = ("M1", "local", "permission-and-window-ports")
        selector_cases = sorted(FACET_TEST_CASES[selector_key])

        def make_test_case_check(
            case_results: dict[str, str], *, parent_status: str = "PASS",
            evidence_root: pathlib.Path | None = None,
        ) -> dict:
            base_directory = evidence_root or root
            run_directory = base_directory / "criterion-test-run"
            shutil.rmtree(run_directory, ignore_errors=True)
            case_directory = run_directory / "criterion-tests"
            case_directory.mkdir(parents=True)
            all_test_criteria = {
                (item, facet, criterion): sorted(test_cases)
                for (item, facet, criterion), test_cases in FACET_TEST_CASES.items()
                if acceptance_index_module.FACET_TARGETS.get((item, facet), {}).get(criterion) == "test"
            }
            report_cases: dict[str, dict] = {}
            for (item, facet, criterion), case_ids in all_test_criteria.items():
                criterion_key = f"{item}.{facet}.{criterion}"
                statuses = (case_results if (item, facet, criterion) == selector_key
                            else {case_id: "passed" for case_id in case_ids})
                filter_pattern = "^(?:" + "|".join(
                    re.escape(case_id) for case_id in case_ids) + ")$"
                log_path = case_directory / f"{criterion_key}.log"
                output_lines = [
                    f"Test Case '-[{case_id.rsplit('/', 1)[0]} "
                    f"{case_id.rsplit('/', 1)[1]}]' {result}."
                    for case_id, result in sorted(statuses.items())
                ]
                log_path.write_text("\n".join(output_lines) + "\n", encoding="utf-8")
                failure = any(result == "failed" for result in statuses.values())
                report_cases[criterion_key] = {
                    "case_ids": case_ids,
                    "discovered_case_ids": [case_id for case_id in case_ids if case_id in statuses],
                    "filter_pattern": filter_pattern,
                    "process_exit_code": 1 if failure else 0,
                    "started_case_ids": sorted(statuses),
                    "passed_case_ids": sorted(
                        case_id for case_id, result in statuses.items() if result == "passed"),
                    "failed_case_ids": sorted(
                        case_id for case_id, result in statuses.items() if result == "failed"),
                    "skipped_case_ids": sorted(
                        case_id for case_id, result in statuses.items() if result == "skipped"),
                    "log_path": log_path.relative_to(base_directory).as_posix(),
                    "log_sha256": hashlib.sha256(log_path.read_bytes()).hexdigest(),
                }
            tree = "e" * 64
            relative = run_directory.relative_to(base_directory).as_posix() + "/result.json"
            test_results_path = run_directory / "test-case-results.json"
            test_results_path.write_text(json.dumps({
                "record_type": "xctest-process-evidence",
                "schema_version": 1,
                "source_tree_sha256": tree,
                "criteria": report_cases,
            }), encoding="utf-8")
            record = {
                "check": "unit-property-coverage", "status": parent_status,
                "tree_identity": tree, "tree_sha256_before": tree, "tree_sha256_after": tree,
                "artifacts": artifact_manifest(run_directory),
            }
            record_path = run_directory / "result.json"
            record_path.write_text(json.dumps(record), encoding="utf-8")
            return {
                "status": parent_status, "tree_sha256": tree,
                "tree_sha256_before": tree, "tree_sha256_after": tree,
                "evidence": [relative],
                "records": [{"path": relative, **record}],
            }

        complete_cases = make_test_case_check({case_id: "passed" for case_id in selector_cases})
        complete_case_state = _facet_check_state(
            complete_cases, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        )
        assert complete_case_state == ("PASS", ["criterion-test-run/result.json"]), complete_case_state
        missing_case = make_test_case_check({case_id: "passed" for case_id in selector_cases[:-1]})
        assert _facet_check_state(
            missing_case, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        ) == ("NOT_RUN", [])
        failed_cases = make_test_case_check({
            case_id: ("failed" if index == 0 else "passed")
            for index, case_id in enumerate(selector_cases)
        })
        assert _facet_check_state(
            failed_cases, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        ) == ("FAIL", ["criterion-test-run/result.json"])
        spoofed_stdout = make_test_case_check({
            case_id: ("failed" if index == 0 else "passed")
            for index, case_id in enumerate(selector_cases)
        })
        spoof_log = root / "criterion-test-run/criterion-tests/M1.local.permission-and-window-ports.log"
        spoof_log.write_text(
            "\n".join(
                f"Test Case '{case_id}' passed (0.001 seconds)."
                for case_id in selector_cases) + "\n", encoding="utf-8")
        spoof_results_path = root / "criterion-test-run/test-case-results.json"
        spoof_results = json.loads(spoof_results_path.read_text(encoding="utf-8"))
        spoof_results["criteria"][
            "M1.local.permission-and-window-ports"]["log_sha256"] = hashlib.sha256(
                spoof_log.read_bytes()).hexdigest()
        spoof_results_path.write_text(json.dumps(spoof_results), encoding="utf-8")
        spoof_record = root / "criterion-test-run/result.json"
        spoof_payload = json.loads(spoof_record.read_text(encoding="utf-8"))
        spoof_payload["artifacts"] = artifact_manifest(spoof_record.parent)
        spoof_record.write_text(json.dumps(spoof_payload), encoding="utf-8")
        spoofed_stdout["records"] = [{"path": "criterion-test-run/result.json", **spoof_payload}]
        assert _facet_check_state(
            spoofed_stdout, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        ) == ("FAIL", ["criterion-test-run/result.json"])
        passing_child_failed_parent = make_test_case_check(
            {case_id: "passed" for case_id in selector_cases}, parent_status="FAIL")
        assert _facet_check_state(
            passing_child_failed_parent, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        ) == ("FAIL", ["criterion-test-run/result.json"])
        inconsistent_result = make_test_case_check(
            {case_id: "passed" for case_id in selector_cases}, parent_status="PASS")
        inconsistent_disk_record = root / "criterion-test-run/result.json"
        inconsistent_payload = json.loads(inconsistent_disk_record.read_text(encoding="utf-8"))
        inconsistent_payload["status"] = "FAIL"
        inconsistent_disk_record.write_text(json.dumps(inconsistent_payload), encoding="utf-8")
        inconsistent_result["records"][0]["status"] = "FAIL"
        assert _facet_check_state(
            inconsistent_result, item=selector_key[0], facet=selector_key[1],
            criterion=selector_key[2], root=root,
        ) == ("FAIL", ["criterion-test-run/result.json"])

        repository = root / "git-repository"
        repository.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=repository, check=True)
        (repository / "tracked.txt").write_text("tracked\n", encoding="utf-8")
        (repository / "artifacts").mkdir()
        for index in range(50):
            (repository / "artifacts" / f"{index}.json").write_text("{}\n", encoding="utf-8")
        _, git_status = git_metadata(repository)
        assert "untracked_files=51" in git_status
        assert len(git_status) < 300

        evidence = root / "evidence"
        evidence.mkdir()
        output = evidence / "sample.json"
        output.write_text('{"pass":true}\n', encoding="utf-8")
        manifest = artifact_manifest(evidence)
        assert manifest == [{
            "path": "sample.json",
            "bytes": len(output.read_bytes()),
            "sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
        }]

        indexed_tree = "a" * 64
        index_record = evidence / "result.json"
        index_record.write_text(json.dumps({
            "status": "PASS", "tree_identity": indexed_tree,
            "tree_sha256_before": indexed_tree, "tree_sha256_after": indexed_tree,
            "check": "bootstrap",
        }), encoding="utf-8")
        harness_record = evidence / "harness-result.json"
        harness_record.write_text(json.dumps({
            "status": "PASS", "tree_identity": indexed_tree,
            "tree_sha256_before": indexed_tree, "tree_sha256_after": indexed_tree,
            "check": "verification-harness",
        }), encoding="utf-8")
        index_path = root / "acceptance-index.csv"
        index_fields = [
            "item", "status", "expected", "observed", "command", "started_utc",
            "duration_seconds", "evidence", "tree_sha256", "notes",
            *(column for columns in FACET_COLUMNS.values() for column in columns),
        ]
        index_rows = [",".join(index_fields)]
        for item in sorted(REQUIRED_ITEMS):
            fields = {name: "" for name in index_fields}
            fields.update({
                "item": item, "status": "NOT_RUN", "expected": "expected",
                "observed": "observed", "command": "make verify",
                "notes": "notes",
            })
            for facet in FACET_APPLICABILITY.get(item, set()):
                fields[FACET_COLUMNS[facet][0]] = "NOT_RUN"
                fields[FACET_COLUMNS[facet][1]] = "No current-run facet evidence was recorded."
            if item == "V01":
                fields.update({
                    "status": "PASS", "started_utc": "now", "duration_seconds": "0",
                    "evidence": "evidence/result.json;evidence/harness-result.json",
                    "tree_sha256": indexed_tree,
                })
            index_rows.append(",".join(fields[name] for name in index_fields))
        index_path.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert validate_index(root, index_path, current_tree=indexed_tree) == []
        stale_errors = validate_index(root, index_path, current_tree="b" * 64)
        assert any("different source tree" in error for error in stale_errors)
        index_path.write_text(index_path.read_text(encoding="utf-8").replace(indexed_tree, "c" * 64), encoding="utf-8")
        mismatched_errors = validate_index(root, index_path)
        assert any("does not match indexed tree" in error for error in mismatched_errors)

        index_record.write_text(json.dumps({
            "status": "PASS", "tree_identity": indexed_tree,
            "tree_sha256_before": indexed_tree, "tree_sha256_after": "d" * 64,
            "check": "bootstrap",
        }), encoding="utf-8")
        index_path.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        contradictory_errors = validate_index(root, index_path, current_tree=indexed_tree)
        assert any("identity fields disagree" in error for error in contradictory_errors)
        index_record.write_text(json.dumps({
            "status": "PASS", "tree_identity": indexed_tree,
            "check": "bootstrap",
        }), encoding="utf-8")
        missing_end_hash_errors = validate_index(root, index_path, current_tree=indexed_tree)
        assert any("no valid tree_sha256_after" in error for error in missing_end_hash_errors)

        index_record.write_text(json.dumps({
            "status": "FAIL", "tree_identity": indexed_tree,
            "tree_sha256_before": indexed_tree, "tree_sha256_after": indexed_tree,
            "check": "bootstrap",
        }), encoding="utf-8")
        failed_as_not_run = [index_rows[0]] + [
            ("V01,NOT_RUN,expected,observed,make verify,now,0,evidence/result.json,"
             f"{indexed_tree},notes") if row.startswith("V01,") else row
            for row in index_rows[1:]
        ]
        index_path.write_text("\n".join(failed_as_not_run) + "\n", encoding="utf-8")
        hidden_failure_errors = validate_index(root, index_path, current_tree=indexed_tree)
        assert any("cannot conceal failed evidence" in error for error in hidden_failure_errors)

        blocked_as_pass = [index_rows[0]] + [
            ("V01,BLOCKED,expected,observed,make verify,now,0,evidence/result.json,"
             f"{indexed_tree},notes") if row.startswith("V01,") else row
            for row in index_rows[1:]
        ]
        index_path.write_text("\n".join(blocked_as_pass) + "\n", encoding="utf-8")
        unsupported_blocker_errors = validate_index(root, index_path, current_tree=indexed_tree)
        assert any("no blocked or unrun evidence" in error for error in unsupported_blocker_errors)

        incomplete_index = root / "incomplete-index.csv"
        incomplete_index.write_text("\n".join(index_rows[:-1]) + "\n", encoding="utf-8")
        missing_item_errors = validate_index(root, incomplete_index)
        assert any("acceptance index is missing required items" in error for error in missing_item_errors)
        short_row_index = root / "short-row-index.csv"
        short_row_index.write_text(index_rows[0] + "\nV01,PASS\n", encoding="utf-8")
        short_row_errors = validate_index(root, short_row_index)
        assert any("evidence field is missing or malformed" in error for error in short_row_errors)

        forged_record_path = evidence / "forged-pass.json"
        forged_record_path.write_text(json.dumps({
            "status": "PASS", "tree_identity": indexed_tree,
            "tree_sha256_before": indexed_tree, "tree_sha256_after": indexed_tree,
        }), encoding="utf-8")
        for forged_item in ("E01", "V06", "V10"):
            forged_rows = list(index_rows)
            row_index = next(index for index, row in enumerate(forged_rows)
                             if index and row.startswith(forged_item + ","))
            columns = next(csv.reader([forged_rows[row_index]]))
            columns[1] = "PASS"
            columns[7] = "evidence/forged-pass.json"
            columns[8] = indexed_tree
            forged_rows[row_index] = ",".join(columns)
            forged_index = root / f"forged-{forged_item}.csv"
            forged_index.write_text("\n".join(forged_rows) + "\n", encoding="utf-8")
            forged_errors = validate_index(root, forged_index, current_tree=indexed_tree)
            assert any("requires one runner manifest" in error
                       or "requires one structured UI report" in error
                       or "requires all three completion levels" in error
                       or "passing V10 requires exactly one current full summary" in error
                       for error in forged_errors), (forged_item, forged_errors)

        def make_summary(
            summary_root: pathlib.Path, failed_target: str | None = None,
            not_run_target: str | None = None,
            not_run_targets: set[str] | None = None,
            blocked_target: str | None = None,
            criterion_status_override: str | None = None,
        ) -> pathlib.Path:
            assert failed_target is None or not_run_target is None
            assert blocked_target is None or blocked_target != failed_target
            skipped_targets = not_run_targets or set()
            tree = "e" * 64
            checks = []
            mapped_checks = {
                "bootstrap": ("bootstrap",),
                "verification-self-test": ("verification-harness",),
                "lint": ("lint",),
                "architecture-check": ("architecture",),
                "build-debug": ("debug-build",),
                "build-release": ("release-build",),
                "e2e-host-package": ("e2e-test-host-package",),
                "e2e-harness-contract": ("e2e-harness-contract",),
                "test": ("unit-property-coverage",),
                "integration-test": ("configuration-lock-process", "storage-contracts"),
                "packaging-config-test": ("update-config-preflight",),
                "presentation-test": ("preview-revision",),
                "cli-smoke-test": ("cli-safe-commands",),
                "mutation-lock-test": ("mutation-lock-process",),
                "diagnostic-test": ("thread-sanitizer",),
                "package-local-check": ("release-local-artifacts",),
                "release-check": ("release-materials",),
                "ui-test": ("native-ui",),
                "snapshot-preflight": ("ui-snapshot-preflight",),
                "snapshot-baseline": ("snapshot-baseline",),
                "performance-matrix": ("performance-matrix",),
                "compatibility-matrix": ("compatibility-matrix",),
                "e2e": ("cross-app-e2e",),
                "benchmark": ("performance-benchmark",),
            }
            for target in sorted(FULL_SUMMARY_TARGETS):
                status = (
                    "FAIL" if target == failed_target
                    else "BLOCKED" if target == blocked_target
                    else "NOT_RUN" if target == not_run_target or target in skipped_targets else "PASS")
                if target == "test":
                    test_check = make_test_case_check(
                        {case_id: "passed" for case_id in selector_cases},
                        parent_status=status, evidence_root=summary_root)
                    test_check.update({
                        "target": target,
                        "exit_code": {"PASS": 0, "FAIL": 1, "BLOCKED": 10, "NOT_RUN": 11}[status],
                        "started_utc": "now", "duration_seconds": 0,
                    })
                    checks.append(test_check)
                    continue
                (summary_root / "evidence").mkdir(exist_ok=True)
                evidence_paths = []
                for check_name in mapped_checks[target]:
                    if target == "compatibility-matrix":
                        run_directory = summary_root / "evidence/compatibility-matrix"
                        run_directory.mkdir(parents=True, exist_ok=True)
                        compatibility_status = (
                            "NOT_RUN" if status == "PASS" else status)
                        status = compatibility_status
                        if compatibility_status == "PASS":
                            from test_compatibility_matrix import valid_passing_target
                            target_results = [valid_passing_target(target_id) for target_id in (
                                "minimum-supported", "current-stable")]
                            runtime_evidence_path = (
                                "evidence/compatibility-matrix/runtime-observation.json")
                            (run_directory / "runtime-observation.json").write_text(
                                json.dumps({"synthetic_test_fixture": True}), encoding="utf-8")
                            for target_result in target_results:
                                target_result["evidence"] = [runtime_evidence_path]
                        else:
                            target_results = [
                                {"id": target_id, "status": compatibility_status,
                                 "reason": "synthetic contract fixture"}
                                for target_id in ("minimum-supported", "current-stable")
                            ]
                        report = {
                            "record_type": "macos-runtime-compatibility-results",
                            "schema_version": 1, "source_tree_sha256": tree,
                            "candidate": {
                                "version": "1.0.0",
                                "app_build_sha256": "b" * 64,
                                "app_bundle_sha256": "c" * 64,
                            },
                            "status": compatibility_status, "started_utc": "2026-12-29T00:00:00+00:00",
                            "finished_utc": "2026-12-29T00:00:01+00:00",
                            "targets": target_results,
                        }
                        (run_directory / "compatibility-matrix-results.json").write_text(
                            json.dumps(report), encoding="utf-8")
                        (run_directory / "output.log").write_text(
                            f"fixture compatibility status {status}\n", encoding="utf-8")
                        exit_code = {"PASS": 0, "FAIL": 1, "BLOCKED": 10, "NOT_RUN": 11}[compatibility_status]
                        record = {
                            "check": check_name, "status": compatibility_status,
                            "tree_identity": tree, "tree_sha256_before": tree,
                            "tree_sha256_after": tree, "exit_code": exit_code,
                            "artifacts": artifact_manifest(run_directory),
                            "evidence": "evidence/compatibility-matrix/output.log",
                        }
                        evidence_path = "evidence/compatibility-matrix/result.json"
                        (summary_root / evidence_path).write_text(
                            json.dumps(record), encoding="utf-8")
                        evidence_paths.append(evidence_path)
                        continue
                    if target == "performance-matrix":
                        run_directory = summary_root / "evidence/performance-matrix"
                        run_directory.mkdir(parents=True, exist_ok=True)
                        (run_directory / "output.log").write_text(
                            "harness self-test only; measurements NOT_RUN\n", encoding="utf-8")
                        (run_directory / "performance-matrix-preflight.json").write_text(
                            json.dumps(make_performance_matrix_report()), encoding="utf-8")
                        exit_code = {"PASS": 0, "FAIL": 1, "BLOCKED": 10, "NOT_RUN": 11}[status]
                        record = {
                            "check": check_name, "status": status,
                            "tree_identity": tree, "tree_sha256_before": tree,
                            "tree_sha256_after": tree, "exit_code": exit_code,
                            "artifacts": artifact_manifest(run_directory),
                            "evidence": "evidence/performance-matrix/output.log",
                        }
                        evidence_path = "evidence/performance-matrix/result.json"
                        (summary_root / evidence_path).write_text(
                            json.dumps(record), encoding="utf-8")
                        evidence_paths.append(evidence_path)
                        continue
                    if target == "snapshot-baseline":
                        run_directory = summary_root / "evidence/snapshot-baseline"
                        run_directory.mkdir(parents=True, exist_ok=True)
                        (run_directory / "output.log").write_text(
                            f"fixture baseline status {status}\n", encoding="utf-8")
                        (run_directory / "snapshot-baseline-results.json").write_text(
                            json.dumps({
                                "record_type": "visual-baseline-comparison",
                                "schema_version": 1, "source_tree_sha256": tree,
                                "status": status,
                            }), encoding="utf-8")
                        report_id = (
                            "V06.local.source-controlled-ui-snapshot-regressions")
                        (run_directory / "criterion-results.json").write_text(
                            json.dumps({
                                "record_type": "acceptance-criterion-results",
                                "schema_version": 1,
                                "source_tree_sha256": tree,
                                "criteria": {
                                    report_id: {
                                        "criterion_id": report_id,
                                        "status": criterion_status_override or status,
                                    },
                                },
                            }), encoding="utf-8")
                        exit_code = {"PASS": 0, "FAIL": 2, "NOT_RUN": 11}[status]
                        record = {
                            "requirement": "V06-LOCAL-SNAPSHOT-BASELINE",
                            "check": check_name, "status": status,
                            "expected": "Command exits 0 and produces its specified evidence",
                            "actual": f"exit={exit_code}",
                            "command": ["python3", "scripts/snapshot_baseline.py"],
                            "started_utc": "now", "duration_seconds": 0,
                            "tree_identity": tree,
                            "tree_sha256_before": tree, "tree_sha256_after": tree,
                            "exit_code": exit_code,
                            "artifacts": artifact_manifest(run_directory),
                            "evidence": "evidence/snapshot-baseline/output.log",
                        }
                        evidence_path = "evidence/snapshot-baseline/result.json"
                        (summary_root / evidence_path).write_text(
                            json.dumps(record), encoding="utf-8")
                        evidence_paths.append(evidence_path)
                        continue
                    if target == "e2e-harness-contract":
                        run_directory = summary_root / "evidence/e2e-harness-contract"
                        run_directory.mkdir(parents=True, exist_ok=True)
                        report_id = (
                            "V05.local.e2e-harness-orchestration-control-observation-cleanup-evidence"
                        )
                        (run_directory / "e2e-harness-readiness.json").write_text(
                            json.dumps({
                                "record_type": "panesketch-e2e-harness-readiness",
                                "schema_version": 1, "source_tree_sha256": tree,
                                "status": status,
                            }), encoding="utf-8")
                        (run_directory / "criterion-results.json").write_text(
                            json.dumps({
                                "record_type": "acceptance-criterion-results",
                                "schema_version": 1, "source_tree_sha256": tree,
                                "criteria": {report_id: {
                                    "criterion_id": report_id, "status": status,
                                }},
                            }), encoding="utf-8")
                        evidence_path = "evidence/e2e-harness-contract/result.json"
                        record = {
                            "check": "e2e-harness-contract", "status": status,
                            "tree_identity": tree,
                            "tree_sha256_before": tree, "tree_sha256_after": tree,
                            "artifacts": artifact_manifest(run_directory),
                        }
                        (summary_root / evidence_path).write_text(
                            json.dumps(record), encoding="utf-8")
                        evidence_paths.append(evidence_path)
                        continue
                    evidence_path = f"evidence/{target}-{check_name}.json"
                    record = {
                        "status": status, "check": check_name,
                        "tree_identity": tree,
                        "tree_sha256_before": tree, "tree_sha256_after": tree,
                    }
                    (summary_root / evidence_path).write_text(json.dumps(record), encoding="utf-8")
                    evidence_paths.append(evidence_path)
                checks.append({
                    "target": target, "status": status, "tree_sha256": tree,
                    "tree_sha256_before": tree, "tree_sha256_after": tree,
                    "exit_code": {"PASS": 0, "FAIL": 2, "BLOCKED": 10, "NOT_RUN": 11}[status],
                    "evidence": evidence_paths, "started_utc": "now",
                    "duration_seconds": 0,
                    "records": [
                        {"path": path, **json.loads((summary_root / path).read_text(encoding="utf-8"))}
                        for path in evidence_paths
                    ],
                })
            summary_status = acceptance_index_module._strongest_status(
                [check["status"] for check in checks])
            summary = {
                "status": summary_status,
                "mode": "full", "summary_phase": "checks-complete",
                "check_status": summary_status,
                "completion_facets": [],
                "tree_sha256_before": tree, "tree_sha256_after": tree,
                "checks": checks,
            }
            result_path = summary_root / "summary.json"
            summary["completion_facets"] = completion_facets_from_checks(
                {check["target"]: check for check in checks},
                result_path.relative_to(summary_root).as_posix(),
                root=summary_root,
            )
            result_path.write_text(json.dumps(summary), encoding="utf-8")
            return result_path

        summary_root = root / "summary-case"
        summary_root.mkdir()
        summary_path = make_summary(summary_root)
        sync_csv = summary_root / "acceptance-index.csv"
        sync_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        original_index_fingerprinter = acceptance_index_module.tree_fingerprint
        acceptance_index_module.tree_fingerprint = lambda _root: ("e" * 64, [])
        sync_errors = sync_index(summary_root, summary_path, sync_csv)
        assert sync_errors == [], sync_errors

        v04_pass_root = root / "summary-v04-local-pass"
        v04_pass_root.mkdir()
        v04_pass_summary = make_summary(
            v04_pass_root, not_run_targets={"e2e", "release-check"})
        v04_pass_csv = v04_pass_root / "acceptance-index.csv"
        v04_pass_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        v04_pass_errors = sync_index(v04_pass_root, v04_pass_summary, v04_pass_csv)
        assert v04_pass_errors == [], v04_pass_errors
        with v04_pass_csv.open(encoding="utf-8", newline="") as file:
            v04_pass_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert v04_pass_rows["V04"]["status"] == "PASS"
        assert v04_pass_rows["I01"]["local_status"] == "PASS"
        assert v04_pass_rows["I01"]["real_status"] == "NOT_RUN"
        assert v04_pass_rows["I08"]["local_status"] == "PASS"
        assert v04_pass_rows["I08"]["formal_status"] == "NOT_RUN"
        assert validate_index(v04_pass_root, v04_pass_csv, current_tree="e" * 64) == []

        for failure_mode, expected in (("test", "FAIL"), ("test-not-run", "NOT_RUN")):
            failure_root = root / f"summary-v04-{failure_mode}"
            failure_root.mkdir()
            failed_target = "test" if failure_mode == "test" else None
            not_run_target = "test" if failure_mode == "test-not-run" else None
            failure_summary = make_summary(
                failure_root, failed_target=failed_target, not_run_target=not_run_target)
            failure_csv = failure_root / "acceptance-index.csv"
            failure_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
            failure_errors = sync_index(failure_root, failure_summary, failure_csv)
            assert failure_errors == [], failure_errors
            with failure_csv.open(encoding="utf-8", newline="") as file:
                failure_rows = {row["item"]: row for row in csv.DictReader(file)}
            assert failure_rows["V04"]["status"] == expected, failure_rows["V04"]

        blocked_v04_root = root / "summary-v04-local-blocked"
        blocked_v04_root.mkdir()
        blocked_v04_summary = make_summary(
            blocked_v04_root, not_run_targets={"e2e", "release-check"},
            blocked_target="test")
        blocked_v04_csv = blocked_v04_root / "acceptance-index.csv"
        blocked_v04_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        blocked_v04_errors = sync_index(
            blocked_v04_root, blocked_v04_summary, blocked_v04_csv)
        assert blocked_v04_errors == [], blocked_v04_errors
        with blocked_v04_csv.open(encoding="utf-8", newline="") as file:
            blocked_v04_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert blocked_v04_rows["V04"]["status"] == "BLOCKED"

        for facet_status in ("BLOCKED", "FAIL", "NOT_RUN"):
            facet_statuses = {
                key: "PASS" for key in acceptance_index_module.V04_LOCAL_FACETS
            }
            facet_statuses[("I01", "local")] = facet_status
            assert acceptance_index_module._v04_local_contract_status(
                ["PASS"] * 6, facet_statuses) == facet_status
        assert acceptance_index_module._v04_local_contract_status(
            ["PASS"] * 5, {key: "PASS" for key in acceptance_index_module.V04_LOCAL_FACETS}
        ) == "PASS"

        missing_facet_root = root / "summary-v04-missing-facet"
        missing_facet_root.mkdir()
        missing_facet_summary = make_summary(missing_facet_root, not_run_target="e2e")
        missing_facet_payload = json.loads(missing_facet_summary.read_text(encoding="utf-8"))
        missing_facet_payload["completion_facets"] = [
            facet for facet in missing_facet_payload["completion_facets"]
            if (facet["item"], facet["facet"]) != ("I04", "local")
        ]
        missing_facet_summary.write_text(json.dumps(missing_facet_payload), encoding="utf-8")
        missing_facet_csv = missing_facet_root / "acceptance-index.csv"
        missing_facet_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        try:
            sync_index(missing_facet_root, missing_facet_summary, missing_facet_csv)
        except ValueError as error:
            assert "omits completion facets" in str(error)
        else:
            raise AssertionError("V04 accepted a summary missing an I04 local facet")

        missing_runner_root = root / "summary-v04-missing-runner"
        missing_runner_root.mkdir()
        missing_runner_summary = make_summary(missing_runner_root, not_run_target="e2e")
        missing_runner_payload = json.loads(missing_runner_summary.read_text(encoding="utf-8"))
        integration = next(
            check for check in missing_runner_payload["checks"]
            if check["target"] == "integration-test")
        integration["records"] = [
            record for record in integration["records"]
            if record.get("check") != "configuration-lock-process"]
        integration["evidence"] = [record["path"] for record in integration["records"]]
        missing_runner_summary.write_text(json.dumps(missing_runner_payload), encoding="utf-8")
        missing_runner_csv = missing_runner_root / "acceptance-index.csv"
        missing_runner_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        try:
            sync_index(missing_runner_root, missing_runner_summary, missing_runner_csv)
        except ValueError as error:
            assert "cannot be PASS with missing" in str(error)
        else:
            raise AssertionError("V04 accepted missing I05 configuration lock evidence")

        mismatched_tree_rows = [dict(row) for row in v04_pass_rows.values()]
        mismatched_i01 = next(row for row in mismatched_tree_rows if row["item"] == "I01")
        mismatched_i01["local_tree_sha256"] = "f" * 64
        mismatch_csv = root / "summary-v04-mismatched-tree.csv"
        with mismatch_csv.open("w", encoding="utf-8", newline="") as file:
            writer = csv.DictWriter(file, fieldnames=list(mismatched_tree_rows[0]))
            writer.writeheader()
            writer.writerows(mismatched_tree_rows)
        mismatched_tree_errors = validate_index(
            v04_pass_root, mismatch_csv, current_tree="e" * 64)
        assert mismatched_tree_errors, "V04 accepted local facet evidence from a different tree"

        for expected_status in ("NOT_RUN", "FAIL"):
            baseline_status_root = root / f"summary-snapshot-baseline-{expected_status.lower()}"
            baseline_status_root.mkdir()
            baseline_summary_path = make_summary(
                baseline_status_root,
                failed_target="snapshot-baseline" if expected_status == "FAIL" else None,
                not_run_target="snapshot-baseline" if expected_status == "NOT_RUN" else None,
            )
            baseline_index_path = baseline_status_root / "acceptance-index.csv"
            baseline_index_path.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
            baseline_sync_errors = sync_index(
                baseline_status_root, baseline_summary_path, baseline_index_path)
            assert baseline_sync_errors == [], baseline_sync_errors
            baseline_summary = json.loads(baseline_summary_path.read_text(encoding="utf-8"))
            baseline_check = next(
                check for check in baseline_summary["checks"]
                if check["target"] == "snapshot-baseline")
            assert baseline_check["status"] == expected_status
            baseline_local_facet = next(
                facet for facet in baseline_summary["completion_facets"]
                if facet["item"] == "V06" and facet["facet"] == "local")
            baseline_criterion = baseline_local_facet["criteria"][
                "source-controlled-ui-snapshot-regressions"]
            assert baseline_criterion["status"] == expected_status
            assert baseline_criterion["target"] == "snapshot-baseline"

        mismatch_root = root / "summary-snapshot-baseline-report-mismatch"
        mismatch_root.mkdir()
        mismatch_summary_path = make_summary(
            mismatch_root, not_run_target="snapshot-baseline",
            criterion_status_override="FAIL")
        mismatch_index_path = mismatch_root / "acceptance-index.csv"
        mismatch_index_path.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        mismatch_sync_errors = sync_index(
            mismatch_root, mismatch_summary_path, mismatch_index_path)
        assert mismatch_sync_errors == [], mismatch_sync_errors
        with mismatch_index_path.open(encoding="utf-8", newline="") as file:
            mismatch_rows = {row["item"]: row for row in csv.DictReader(file)}
        mismatch_summary = json.loads(mismatch_summary_path.read_text(encoding="utf-8"))
        mismatch_local_facet = next(
            facet for facet in mismatch_summary["completion_facets"]
            if facet["item"] == "V06" and facet["facet"] == "local")
        assert mismatch_local_facet["criteria"][
            "source-controlled-ui-snapshot-regressions"]["status"] == "FAIL"
        assert mismatch_rows["V06"]["status"] == "FAIL"
        failed_release_root = root / "summary-failed-release-report"
        failed_release_root.mkdir()
        failed_release_summary = make_summary(
            failed_release_root, failed_target="package-local-check")
        failed_release = json.loads(failed_release_summary.read_text(encoding="utf-8"))
        failed_release_check = next(
            check for check in failed_release["checks"]
            if check["target"] == "package-local-check")
        failed_release_state = _facet_check_state(
            failed_release_check, item="M8", facet="local",
            criterion="reproducible-app-and-dmg", root=failed_release_root,
        )
        assert failed_release_state == (
            "FAIL", ["evidence/package-local-check-release-local-artifacts.json"]
        ), failed_release_state
        with sync_csv.open(encoding="utf-8", newline="") as file:
            synced = {row["item"]: row for row in csv.DictReader(file)}
        assert synced["V04"]["status"] == "PASS"
        for item in ("V06", "V08", "E01", "B01"):
            assert synced[item]["status"] == "NOT_RUN", item
        assert synced["R09"]["real_status"] == ""
        assert synced["M7"]["real_status"] == "PASS", synced["M7"]
        assert synced["V06"]["local_status"] == "NOT_RUN"

        stable_index_bytes = sync_csv.read_bytes()
        fingerprint_calls = 0
        def tree_changes_during_index_sync(_root: pathlib.Path) -> tuple[str, list[str]]:
            nonlocal fingerprint_calls
            fingerprint_calls += 1
            return (("e" if fingerprint_calls == 1 else "f") * 64, [])
        acceptance_index_module.tree_fingerprint = tree_changes_during_index_sync
        changed_tree_errors = sync_index(summary_root, summary_path, sync_csv)
        assert any("changed while staging" in error for error in changed_tree_errors), changed_tree_errors
        assert sync_csv.read_bytes() == stable_index_bytes, "tree race must leave the prior index untouched"
        fingerprint_calls = 0
        def tree_changes_after_index_swap(_root: pathlib.Path) -> tuple[str, list[str]]:
            nonlocal fingerprint_calls
            fingerprint_calls += 1
            return (("f" if fingerprint_calls == 4 else "e") * 64, [])
        acceptance_index_module.tree_fingerprint = tree_changes_after_index_swap
        replaced_tree_errors = sync_index(summary_root, summary_path, sync_csv)
        assert any("prior index restored" in error for error in replaced_tree_errors), replaced_tree_errors
        assert sync_csv.read_bytes() == stable_index_bytes, "post-swap race must restore the prior index"
        acceptance_index_module.tree_fingerprint = lambda _root: ("e" * 64, [])

        for target, item in (
            ("test", "I03"), ("ui-test", "V06"),
            ("mutation-lock-test", "V08"), ("test", "I06"),
            ("packaging-config-test", "I08"), ("e2e", "E01"),
            ("benchmark", "B01"),
        ):
            case_root = root / f"summary-{target}-{item}"
            case_root.mkdir()
            failed_summary = make_summary(case_root, failed_target=target)
            failed_csv = case_root / "acceptance-index.csv"
            failed_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
            failed_sync_errors = sync_index(case_root, failed_summary, failed_csv)
            assert failed_sync_errors == [], (target, failed_sync_errors)
            with failed_csv.open(encoding="utf-8", newline="") as file:
                failed_rows = {row["item"]: row for row in csv.DictReader(file)}
            expected = (
                "FAIL" if target == "test" else
                "FAIL" if target in {"e2e", "benchmark"} else
                "NOT_RUN" if item == "I08" and target == "packaging-config-test" else
                "NOT_RUN" if item == "I08" else
                "NOT_RUN" if target in {"test", "e2e", "benchmark"} else "FAIL"
            )
            assert failed_rows[item]["status"] == expected, (target, item, failed_rows[item])
            if target == "packaging-config-test":
                assert failed_rows["V04"]["status"] == "FAIL"
        aggregate_failure_root = root / "summary-aggregate-e2e-failure"
        aggregate_failure_root.mkdir()
        aggregate_failure_path = make_summary(aggregate_failure_root, failed_target="e2e")
        aggregate_failure_csv = aggregate_failure_root / "acceptance-index.csv"
        aggregate_failure_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert sync_index(aggregate_failure_root, aggregate_failure_path, aggregate_failure_csv) == []
        with aggregate_failure_csv.open(encoding="utf-8", newline="") as file:
            aggregate_failure_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert aggregate_failure_rows["V05"]["status"] == "FAIL"
        assert aggregate_failure_rows["E01"]["status"] == "FAIL"

        complete_contract_root = root / "summary-complete-contracts"
        complete_contract_root.mkdir()
        complete_contract_path = make_summary(complete_contract_root)
        complete_contract = json.loads(complete_contract_path.read_text(encoding="utf-8"))
        complete_checks = {check["target"]: check for check in complete_contract["checks"]}
        report_tree = "e" * 64

        def attach_report(target: str, report_type: str, report: dict, directory: pathlib.Path) -> None:
            check = complete_checks[target]
            check_name = {
                "ui-test": "native-ui",
                "e2e": "cross-app-e2e",
                "benchmark": "performance-benchmark",
            }[target]
            report_file = directory / "contract-report.json"
            report_file.write_text(json.dumps(report), encoding="utf-8")
            record = {
                "status": "PASS", "check": check_name,
                "synthetic_test_fixture": True,
                "tree_identity": report_tree,
                "tree_sha256_before": report_tree, "tree_sha256_after": report_tree,
                "contract_report": report,
                "artifacts": artifact_manifest(directory),
            }
            record_file = directory / "result.json"
            record_file.write_text(json.dumps(record), encoding="utf-8")
            summary_record = {
                "path": record_file.relative_to(complete_contract_root).as_posix(),
                **record,
            }
            check["evidence"] = [summary_record["path"]]
            check["records"] = [summary_record]
            promoted = promote_contract_report(
                check, [summary_record], expected_type=report_type, tree_identity=report_tree,
            )
            complete_checks[target] = promoted
            complete_contract["checks"] = [
                promoted if entry["target"] == target else entry
                for entry in complete_contract["checks"]
            ]

        ui_directory = complete_contract_root / "evidence/ui-run"
        ui_directory.mkdir(parents=True)
        ui_session_id = "synthetic-ui-session"
        ui_started = "2026-12-29T12:00:00Z"
        ui_finished = "2026-12-29T12:30:00Z"
        ui_runtime = {
            "session_id": ui_session_id,
            "app_bundle_id": "dev.panesketch.PaneSketch",
            "pid": 31415,
            "app_version": "1.0.0",
            "os_version": "27.2.1",
            "architecture": "arm64",
            "display_configuration": "controlled single display",
            "tree_sha256": report_tree,
            "started_utc": ui_started,
            "finished_utc": ui_finished,
        }
        def make_png(width: int = 360, height: int = 240, alpha: int = 255) -> bytes:
            signature = b"\x89PNG\r\n\x1a\n"
            def chunk(kind: bytes, data: bytes) -> bytes:
                return struct.pack(">I", len(data)) + kind + data + struct.pack(
                    ">I", zlib.crc32(kind + data) & 0xffffffff)
            header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
            split_width = width // 2
            pixel_groups = bytes((30, 50, 80, alpha)) * split_width
            pixel_groups += bytes((90, 130, 180, alpha)) * (width - split_width)
            row = b"\0" + pixel_groups
            return (signature + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(row * height))
                    + chunk(b"IEND", b""))

        assert _png_is_valid(make_png())
        assert not _png_is_valid(make_png(1, 1))
        assert not _png_is_valid(make_png(alpha=0))
        task_observations = {
            "onboarding": {"example_layout_completed": True, "authorization_explained": True, "defer_option_available": True},
            "menu_bar": {"pause_resume_available": True, "undo_available": True, "workspace_context_visible": True},
            "snap_overlay": {"hover_has_no_write": True, "escape_cancels": True, "keyboard_supported": True},
            "layout_editor": {"split_merge_completed": True, "keyboard_ratio_adjustment": True, "focus_order_verified": True},
            "workspace": {"affected_windows_reviewed": True, "restore_and_undo_completed": True},
            "settings": {"preferences_reviewed": True, "error_recovery_verified": True},
        }
        ui_task_paths = {}
        for task_name in ("onboarding", "menu_bar", "snap_overlay", "layout_editor", "workspace", "settings"):
            evidence_path = f"{task_name}.json"
            (ui_directory / evidence_path).write_text(json.dumps({
                "record_type": "ui-task-evidence", "task_id": task_name,
                "completed": True,
                "session_id": ui_session_id, "app_bundle_id": ui_runtime["app_bundle_id"],
                "pid": ui_runtime["pid"],
                "interaction_steps": [{
                    "action": "open and complete task", "result": "verified",
                    "started_utc": ui_started, "finished_utc": ui_finished,
                }],
            }), encoding="utf-8")
            ui_task_paths[task_name] = {"completed": True, "observations": task_observations[task_name], "evidence": [
                (ui_directory / evidence_path).relative_to(complete_contract_root).as_posix(),
            ]}
        ui_matrix = []
        for view in ("onboarding", "menu_bar", "snap_overlay", "layout_editor", "workspace", "settings"):
            for locale in ("en", "zh-Hans"):
                for appearance in ("light", "dark"):
                    evidence_path = f"{view}-{locale}-{appearance}.png"
                    (ui_directory / evidence_path).write_bytes(make_png())
                    image_dimensions = (360, 240)
                    ui_matrix.append({
                        "view": view, "locale": locale, "appearance": appearance,
                        "evidence": (ui_directory / evidence_path).relative_to(complete_contract_root).as_posix(),
                        "capture": {
                            "session_id": ui_session_id,
                            "app_bundle_id": ui_runtime["app_bundle_id"],
                            "pid": ui_runtime["pid"], "window_id": 40001,
                            "capture_method": "CGWindowListCreateImage",
                            "captured_utc": "2026-12-29T12:15:00Z",
                            "pixel_width": image_dimensions[0],
                            "pixel_height": image_dimensions[1],
                            "view": view, "locale": locale, "appearance": appearance,
                            "display_configuration": ui_runtime["display_configuration"],
                        },
                    })
        (ui_directory / "ui-overall.json").write_text(json.dumps({
            "record_type": "ui-session-evidence", "completed_tasks": 6,
            "authorization_and_first_run_separate": True,
            "session_id": ui_session_id, "app_bundle_id": ui_runtime["app_bundle_id"],
            "pid": ui_runtime["pid"],
        }), encoding="utf-8")
        (ui_directory / "voiceover.json").write_text(json.dumps({
            "record_type": "voiceover-audit", "views_checked": [
                "onboarding", "menu_bar", "snap_overlay", "layout_editor", "workspace", "settings"],
            "issues_open": 0, "session_id": ui_session_id,
        }), encoding="utf-8")
        (ui_directory / "accessibility.json").write_text(json.dumps({
            "record_type": "accessibility-settings-audit",
            "settings": ["large_text", "increase_contrast", "reduce_transparency", "reduce_motion"],
            "all_combinations_passed": True, "session_id": ui_session_id,
        }), encoding="utf-8")
        (ui_directory / "review.json").write_text(json.dumps({
            "record_type": "independent-ui-review", "reviewer": "independent design review fixture",
            "closed": True, "recheck_completed": True, "findings": [],
            "source_session_id": ui_session_id, "tree_sha256": report_tree,
        }), encoding="utf-8")
        ui_report = {
            "schema_version": 1, "report_type": "ui", "status": "PASS",
            "full_contract_passed": True,
            "six_group_task_paths_passed": True,
            "bilingual_scheme_matrix_passed": True,
            "voiceover_passed": True,
            "accessibility_settings_passed": True,
            "independent_review_closed": True,
            "runtime": ui_runtime,
            "task_paths": ui_task_paths, "bilingual_appearance_matrix": ui_matrix,
            "evidence": [(ui_directory / "ui-overall.json").relative_to(complete_contract_root).as_posix()],
            "voiceover_evidence": [(ui_directory / "voiceover.json").relative_to(complete_contract_root).as_posix()],
            "accessibility_settings_evidence": [
                (ui_directory / "accessibility.json").relative_to(complete_contract_root).as_posix(),
            ],
            "independent_review": {
                "reviewer": "independent design review fixture", "closed": True,
                "findings": [], "accepted_fixes": [], "recheck_completed": True,
                "evidence": [(ui_directory / "review.json").relative_to(complete_contract_root).as_posix()],
            },
        }
        attach_report("ui-test", "ui", ui_report, ui_directory)
        for target, prefix, count in (("e2e", "E", 12), ("benchmark", "B", 8)):
            directory = complete_contract_root / f"evidence/{target}-run"
            directory.mkdir(parents=True)
            scenario_results = {}
            for number in range(1, count + 1):
                item = f"{prefix}{number:02}"
                evidence_path = f"{item}.json"
                scenario = {
                    "scenario_id": item, "status": "PASS",
                    "environment": {
                        "os_version": "15.0", "app_version": "1.0.0",
                        "architecture": "arm64", "display_configuration": "controlled single display",
                        "build_configuration": "Release",
                    },
                    "observations": {
                        "trigger": "controlled input", "independent_observer": "host observer",
                        "outcome": "matched expected behavior", "cleanup": "created windows removed",
                    },
                    "evidence": [(directory / evidence_path).relative_to(complete_contract_root).as_posix()],
                }
                if prefix == "E":
                    observations = {
                        "E01": {"authorization_states": ["denied", "authorized", "revoked", "reauthorized"],
                                 "untrusted_write_count": 0, "recovered_without_reinstall": True},
                        "E02": {"target_frame_verified": True, "unrelated_window_write_count": 0,
                                 "undo_frame_verified": True},
                        "E03": {"hover_write_count": 0, "escape_write_count": 0, "release_write_count": 1,
                                 "keyboard_path_verified": True, "overlay_dismissed": True},
                        "E04": {"completed_steps": ["split", "ratio", "merge", "undo_edit", "save", "restart", "import", "export"],
                                 "export_contains_machine_identity": False, "three_window_geometry_verified": True},
                        "E05": {"ambiguous_match_prompted": True, "explicit_selection_verified": True,
                                 "unrelated_project_write_count": 0},
                        "E06": {"closed_window_handled": True, "constrained_window_failure_reported": True,
                                 "partial_undo_verified": True, "later_manual_move_preserved": True},
                        "E07": {"display_arrangements": ["left_right", "above_below"],
                                 "negative_coordinates_verified": True, "mixed_scale_verified": True,
                                 "dock_positions": ["left", "right", "bottom"]},
                        "E08": {"hotplug_disconnect_reconnect_verified": True, "sleep_wake_verified": True,
                                 "unknown_topology_no_write": True, "trusted_restore_count": 1, "first_apply_confirmed": True},
                        "E09": {"modes_verified": ["Floating", "Tiling", "Hybrid"],
                                 "window_lifecycle_verified": True, "no_reflow_loop": True},
                        "E10": {"custom_trigger_and_target_verified": True, "shortcut_conflict_detected": True,
                                 "paused_input_write_count": 0, "gesture_path_verified": True,
                                 "keyboard_alternative_verified": True},
                        "E11": {"entry_points_verified": ["cli", "url", "shortcuts"],
                                 "preview_write_count": 0, "invalid_input_write_count": 0,
                                 "batch_confirmation_verified": True},
                        "E12": {"application_types_verified": ["system_app", "browser", "electron", "ide"],
                                 "window_states_verified": ["minimized", "hidden", "fullscreen", "different_space"],
                                 "per_application_results_recorded": True},
                    }
                    scenario["observations"].update(observations[item])
                if prefix == "B":
                    scenario["environment"].update(
                        build_configuration="Release", device_power="plugged-in", test_host="isolated host")
                    metrics = {"failure_count": 0, "timeout_count": 0}
                    if item == "B01":
                        metrics.update(startup_samples_seconds=[0.8] * 30, p50_seconds=0.8,
                                       p95_seconds=0.8, maximum_seconds=0.8,
                                       first_authorization_separate=True)
                    if item == "B02":
                        operations = {}
                        for name, value in (("left_snap", 80), ("right_snap", 82),
                                            ("center_snap", 84), ("cross_display", 86)):
                            operations[name] = {"samples_ms": [value] * 100,
                                                "p50_ms": value, "p95_ms": value, "maximum_ms": value}
                        metrics["operation_scenarios"] = operations
                    if item == "B03":
                        metrics.update(
                            input_work_samples_ms=[4] * 100, p50_ms=4,
                            p95_ms=4, maximum_ms=4, input_event_count=100,
                            input_event_ids=[f"input-{index}" for index in range(100)],
                            preview_update_samples_ms=[3] * 100,
                            p50_preview_update_ms=3, p95_preview_update_ms=3,
                            maximum_preview_update_ms=3, preview_update_count=100,
                            preview_update_ids=[f"preview-{index}" for index in range(100)],
                            dropped_event_ids=[], merged_event_ids=[],
                            dropped_events=0, merged_events=0)
                    if item == "B04":
                        metrics.update(duration_seconds=300, cpu_seconds=1.1,
                                       cpu_samples_seconds=[1.1 / 300] * 300)
                    if item == "B05":
                        metrics.update(duration_seconds=300, footprint_samples_mib=[72] * 300,
                                       average_mib=72, p95_mib=72, peak_mib=72)
                    if item == "B06":
                        metrics.update(baseline_samples_mib=[70] * 30, final_samples_mib=[73] * 30,
                                       baseline_mib=70, final_mib=73, net_growth_mib=3,
                                       switch_count=500, settle_seconds=30)
                    if item == "B07":
                        metrics.update(duration_seconds=600, hangs_over_250ms=0)
                    if item == "B08":
                        metrics.update(operation_count=1000, seed=12345, final_state_verified=True,
                                       responsive_after_run=True, cleanup_verified=True,
                                       crash_count=0, deadlock_count=0,
                                       incorrect_move_count=0, unexplained_failure_count=0)
                    scenario["metrics"] = metrics
                scenario["run_context"] = {
                    "session_id": f"synthetic-{item}",
                    "app_bundle_id": "dev.panesketch.PaneSketch",
                    "product_pid": 50000 + number,
                    "test_host_pid": 51000 + number,
                    "observer_pid": 52000 + number,
                    "observer_kind": (
                        "independent-test-host" if prefix == "E" else "external-release-harness"
                    ),
                    "observer_method": (
                        "XCUIApplication and host window frame" if prefix == "E"
                        else "Release process signposts and external resource sampling"
                    ),
                    "started_utc": "2026-12-29T12:00:00Z",
                    "finished_utc": "2026-12-29T12:10:00Z",
                    "source_tree_sha256": report_tree,
                }
                if item == "B07":
                    trace_source_relative = (directory / "B07-instruments.trace").relative_to(
                        complete_contract_root).as_posix()
                    trace_source_bytes = b"synthetic Instruments Hangs trace fixture\n"
                    (directory / "B07-instruments.trace").write_bytes(trace_source_bytes)
                    trace_summary_path = directory / "B07-trace-summary.json"
                    trace_summary_relative = trace_summary_path.relative_to(complete_contract_root).as_posix()
                    scenario["metrics"]["trace_evidence"] = trace_summary_relative
                    trace_summary = {
                        "schema_version": 1,
                        "record_type": "panesketch-main-thread-hang-summary",
                        "scenario_id": item,
                        "session_id": scenario["run_context"]["session_id"],
                        "source_tree_sha256": report_tree,
                        "product_pid": scenario["run_context"]["product_pid"],
                        "observer_pid": scenario["run_context"]["observer_pid"],
                        "observer_kind": scenario["run_context"]["observer_kind"],
                        "observer_method": scenario["run_context"]["observer_method"],
                        "source": {
                            "kind": "Instruments Hangs",
                            "tool_version": "synthetic-fixture-1",
                            "parser": "panesketch-trace-summary",
                            "parser_version": "1",
                            "artifact_path": trace_source_relative,
                            "artifact_sha256": hashlib.sha256(trace_source_bytes).hexdigest(),
                        },
                        "measurement": {
                            "started_utc": "2026-12-29T12:00:00Z",
                            "finished_utc": "2026-12-29T12:10:00Z",
                            "duration_seconds": 600,
                            "main_thread_sample_count": 600,
                            "covered_second_buckets": list(range(600)),
                            "hangs_over_250ms": 0,
                        },
                    }
                    trace_summary_path.write_text(json.dumps(trace_summary) + "\n", encoding="utf-8")
                raw_path = f"raw-{item}.json"
                raw_relative = (directory / raw_path).relative_to(complete_contract_root).as_posix()
                raw_record = {
                    "record_type": (
                        "independent-e2e-observation" if prefix == "E"
                        else "release-performance-samples"
                    ),
                    "scenario_id": item, "session_id": scenario["run_context"]["session_id"],
                    "source_tree_sha256": report_tree,
                    "product_pid": scenario["run_context"]["product_pid"],
                    "observer_pid": scenario["run_context"]["observer_pid"],
                }
                if prefix == "E":
                    raw_record["raw_observations"] = [{
                        "source": scenario["run_context"]["observer_method"],
                        "event": f"observation:{key}",
                        "observed_utc": "2026-12-29T12:05:00Z",
                        "observation_key": key,
                        "observed_value": value,
                    } for key, value in scenario["observations"].items()]
                else:
                    raw_record["raw_samples"] = scenario["metrics"]
                (directory / raw_path).write_text(json.dumps(raw_record), encoding="utf-8")
                scenario["source_evidence"] = [raw_relative]
                if item == "B07":
                    scenario["source_evidence"].append(scenario["metrics"]["trace_evidence"])
                    scenario["source_evidence"].append(trace_source_relative)
                evidence_record = {
                    **scenario, "record_type": "scenario-contract-evidence",
                    "tree_identity": report_tree,
                    "tree_sha256_before": report_tree, "tree_sha256_after": report_tree,
                }
                (directory / evidence_path).write_text(json.dumps(evidence_record), encoding="utf-8")
                scenario_results[item] = scenario
            attach_report(target, prefix == "E" and "e2e" or "benchmark", {
                "schema_version": 1, "report_type": prefix == "E" and "e2e" or "benchmark",
                "status": "PASS", "scenario_results": scenario_results,
            }, directory)
        complete_contract["completion_facets"] = completion_facets_from_checks(
            complete_checks, complete_contract_path.relative_to(complete_contract_root).as_posix(),
            root=complete_contract_root,
        )
        complete_contract_path.write_text(json.dumps(complete_contract), encoding="utf-8")
        complete_csv = complete_contract_root / "acceptance-index.csv"
        complete_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        complete_errors = sync_index(complete_contract_root, complete_contract_path, complete_csv)
        assert complete_errors == [], complete_errors
        with complete_csv.open(encoding="utf-8", newline="") as file:
            complete_rows = {row["item"]: row for row in csv.DictReader(file)}
        for item in ("V05", "V06", "V07", "E01", "E12", "B01", "B08"):
            assert complete_rows[item]["status"] == "NOT_RUN", (item, complete_rows[item])
        assert "synthetic" in complete_rows["E01"]["observed"].lower()
        assert "synthetic" in complete_rows["B01"]["observed"].lower()
        assert complete_rows["V10"]["status"] == "NOT_RUN"
        assert validate_index(complete_contract_root, complete_csv, current_tree=report_tree) == []

        benchmark_scenarios = complete_checks["benchmark"]["scenario_results"]
        benchmark_artifacts = _artifact_index(
            [complete_checks["benchmark"]], complete_contract_root)
        for item in (f"B{number:02}" for number in range(1, 9)):
            scenario = benchmark_scenarios[item]
            if item == "B07":
                assert _benchmark_metrics_are_valid(
                    item, scenario["metrics"], scenario["source_evidence"],
                    root=complete_contract_root, run_context=scenario["run_context"],
                    verified_artifacts=benchmark_artifacts,
                ), item
            else:
                assert _benchmark_metrics_are_valid(
                    item, scenario["metrics"], scenario["source_evidence"],
                ), item

        b07 = benchmark_scenarios["B07"]
        b07_summary_relative = b07["metrics"]["trace_evidence"]
        b07_summary_path = complete_contract_root / b07_summary_relative
        b07_summary_original = b07_summary_path.read_bytes()
        b07_summary = json.loads(b07_summary_original)
        b07_trace_relative = b07_summary["source"]["artifact_path"]
        b07_trace_path = complete_contract_root / b07_trace_relative
        b07_trace_original = b07_trace_path.read_bytes()

        def refreshed_b07_artifacts() -> dict[str, dict]:
            artifacts = {}
            for relative, path in ((b07_summary_relative, b07_summary_path),
                                   (b07_trace_relative, b07_trace_path)):
                data = path.read_bytes()
                artifacts[relative] = {
                    "path": relative, "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                }
            return artifacts

        def b07_metrics_valid() -> bool:
            return _benchmark_metrics_are_valid(
                "B07", b07["metrics"], b07["source_evidence"],
                root=complete_contract_root, run_context=b07["run_context"],
                verified_artifacts=refreshed_b07_artifacts(),
            )

        assert b07_metrics_valid()
        for invalid_summary in (
            b"{}\n",
            b"random trace output\n",
        ):
            b07_summary_path.write_bytes(invalid_summary)
            assert not b07_metrics_valid(), invalid_summary
        b07_summary_path.write_bytes(b07_summary_original)

        for mutate_summary in (
            lambda record: record.update(schema_version=2),
            lambda record: record.update(session_id="different-session"),
            lambda record: record["source"].update(artifact_sha256="0" * 64),
            lambda record: record["measurement"].update(duration_seconds=599),
            lambda record: record["measurement"].update(
                finished_utc="2026-12-29T12:11:00Z"),
            lambda record: record["measurement"].update(
                covered_second_buckets=list(range(599))),
        ):
            invalid_summary = copy.deepcopy(b07_summary)
            mutate_summary(invalid_summary)
            b07_summary_path.write_text(json.dumps(invalid_summary) + "\n", encoding="utf-8")
            assert not b07_metrics_valid(), mutate_summary
        b07_summary_path.write_bytes(b07_summary_original)

        b07_trace_path.write_bytes(b"unrelated random content\n")
        assert not b07_metrics_valid()
        b07_trace_path.write_bytes(b07_trace_original)
        for target, item in (("e2e", "E01"), ("benchmark", "B01"), ("benchmark", "B07")):
            checked = complete_checks[target]
            accepted_view = dict(checked)
            accepted_view["records"] = [
                {key: value for key, value in record.items() if key != "synthetic_test_fixture"}
                for record in checked["records"]
            ]
            scenario = checked["scenario_results"][item]
            assert _scenario_evidence_is_present(
                scenario, item, [accepted_view], complete_contract_root,
            ), item
            assert not _scenario_evidence_is_present(
                scenario, item, [checked], complete_contract_root,
            ), item

        mixed_e2e = copy.deepcopy(complete_checks["e2e"])
        mixed_e2e["records"] = [
            {key: value for key, value in record.items() if key != "synthetic_test_fixture"}
            for record in mixed_e2e["records"]
        ]
        mixed_e2e["status"] = "BLOCKED"
        mixed_scenarios = mixed_e2e["scenario_results"]
        mixed_scenarios["E01"]["status"] = "PASS"
        mixed_scenarios["E02"]["status"] = "NOT_RUN"
        assert acceptance_index_module._scenario_status(
            "E01", [mixed_e2e], ["BLOCKED"], root=complete_contract_root,
        ) == "PASS"
        failed_parent = copy.deepcopy(mixed_e2e)
        failed_parent["status"] = "FAIL"
        failed_parent["records"] = [
            {**record, "status": "FAIL"} for record in failed_parent["records"]
        ]
        assert acceptance_index_module._scenario_status(
            "E01", [failed_parent], ["FAIL"], root=complete_contract_root,
        ) == "PASS"
        assert acceptance_index_module._scenario_status(
            "E02", [mixed_e2e], ["BLOCKED"], root=complete_contract_root,
        ) == "NOT_RUN"

        e01 = complete_checks["e2e"]["scenario_results"]["E01"]
        e01_raw = json.loads(
            (complete_contract_root / e01["source_evidence"][0]).read_text(encoding="utf-8")
        )
        assert _raw_e2e_observations_are_valid(
            e01_raw["raw_observations"], e01["observations"], e01["run_context"],
        )
        invalid_events = copy.deepcopy(e01_raw["raw_observations"])
        invalid_events[0]["observed_utc"] = "not-a-timestamp"
        assert not _raw_e2e_observations_are_valid(
            invalid_events, e01["observations"], e01["run_context"],
        )
        invalid_events = copy.deepcopy(e01_raw["raw_observations"])
        invalid_events[0]["observed_utc"] = "2026-12-29T12:11:00Z"
        assert not _raw_e2e_observations_are_valid(
            invalid_events, e01["observations"], e01["run_context"],
        )
        invalid_events = copy.deepcopy(e01_raw["raw_observations"])
        invalid_events[0]["observed_value"] = 1
        assert not _raw_e2e_observations_are_valid(
            invalid_events, e01["observations"], e01["run_context"],
        )
        invalid_events = copy.deepcopy(e01_raw["raw_observations"])
        invalid_events[0]["observation_key"] = "unrelated_event"
        assert not _raw_e2e_observations_are_valid(
            invalid_events, e01["observations"], e01["run_context"],
        )
        for item, mutate in (
            ("B01", lambda metrics: metrics.update(p95_seconds=0.7)),
            ("B02", lambda metrics: metrics["operation_scenarios"]["cross_display"].update(p95_ms=101)),
            ("B03", lambda metrics: metrics.update(dropped_events=True)),
            ("B03", lambda metrics: metrics.update(preview_update_count=99)),
            ("B03", lambda metrics: metrics.update(p95_preview_update_ms=5.1)),
            ("B03", lambda metrics: metrics["preview_update_ids"].__setitem__(1, metrics["preview_update_ids"][0])),
            ("B04", lambda metrics: metrics.update(cpu_seconds=-0.1)),
            ("B05", lambda metrics: metrics.update(p95_mib=float("nan"))),
            ("B06", lambda metrics: metrics.update(switch_count=499)),
            ("B07", lambda metrics: metrics.update(trace_evidence="artifacts/missing-trace")),
            ("B08", lambda metrics: metrics.update(seed=None)),
        ):
            scenario = copy.deepcopy(benchmark_scenarios[item])
            mutate(scenario["metrics"])
            if item == "B07":
                assert not _benchmark_metrics_are_valid(
                    item, scenario["metrics"], scenario["source_evidence"],
                    root=complete_contract_root, run_context=scenario["run_context"],
                    verified_artifacts=benchmark_artifacts,
                ), item
            else:
                assert not _benchmark_metrics_are_valid(
                    item, scenario["metrics"], scenario["source_evidence"],
                ), item

        huge_integer = 10**400
        huge_integer_metrics = {
            "failure_count": 0, "timeout_count": 0,
            "startup_samples_seconds": [huge_integer] * 30,
            "p50_seconds": huge_integer, "p95_seconds": huge_integer,
            "maximum_seconds": huge_integer, "first_authorization_separate": True,
        }
        assert not _benchmark_metrics_are_valid("B01", huge_integer_metrics)
        huge_sum_metrics = {
            "failure_count": 0, "timeout_count": 0,
            "duration_seconds": 300, "cpu_seconds": 0,
            "cpu_samples_seconds": [10**308] * 300,
        }
        assert not _benchmark_metrics_are_valid("B04", huge_sum_metrics)

        valid_b06_metrics = {
            "failure_count": 0, "timeout_count": 0,
            "baseline_samples_mib": [70] * 30, "final_samples_mib": [73] * 30,
            "baseline_mib": 70, "final_mib": 73, "net_growth_mib": 3,
            "switch_count": 500, "settle_seconds": 30,
        }
        for field in ("baseline_mib", "final_mib", "net_growth_mib"):
            malformed_metrics = dict(valid_b06_metrics)
            malformed_metrics[field] = "not-a-number"
            assert not _benchmark_metrics_are_valid("B06", malformed_metrics), field

        ui_check = complete_checks["ui-test"]
        ui_manifest = {
            "contract_artifacts": ui_check["contract_artifacts"],
            "tree_sha256": report_tree,
        }
        assert __import__("acceptance_index")._ui_evidence_is_present(
            ui_check["contract_report"], ui_manifest, complete_contract_root)
        assert not __import__("acceptance_index")._ui_evidence_is_present(
            ui_check["contract_report"],
            {**ui_manifest, "records": [{"synthetic_test_fixture": True}]},
            complete_contract_root)
        ui_report_copy = copy.deepcopy(ui_check["contract_report"])
        ui_report_copy["task_paths"]["onboarding"]["observations"].pop("example_layout_completed")
        assert not __import__("acceptance_index")._ui_evidence_is_present(ui_report_copy, ui_manifest, complete_contract_root)

        first_e = complete_checks["e2e"]["scenario_results"]["E01"]
        raw_evidence = first_e["source_evidence"][0]
        raw_evidence_path = complete_contract_root / raw_evidence
        original_raw = raw_evidence_path.read_bytes()
        raw_evidence_path.write_bytes(original_raw + b"changed")
        tampered_source_errors = validate_index(complete_contract_root, complete_csv, current_tree=report_tree)
        assert any("content does not match its manifest" in error for error in tampered_source_errors)
        raw_evidence_path.write_bytes(original_raw)
        ui_screenshot = next(entry["evidence"] for entry in ui_check["contract_report"]["bilingual_appearance_matrix"]
                             if entry["view"] == "layout_editor")
        screenshot_path = complete_contract_root / ui_screenshot
        original_screenshot = screenshot_path.read_bytes()
        screenshot_path.unlink()
        missing_screenshot_errors = validate_index(complete_contract_root, complete_csv, current_tree=report_tree)
        assert any("missing or escapes its run directory" in error for error in missing_screenshot_errors)
        screenshot_path.write_bytes(original_screenshot)

        ci_root = root / "summary-ci"
        ci_root.mkdir()
        ci_path = make_summary(ci_root, failed_target="lint")
        ci_summary = json.loads(ci_path.read_text(encoding="utf-8"))
        ci_summary["mode"] = "ci"
        ci_summary["checks"] = [
            check for check in ci_summary["checks"]
            if check["target"] not in {
                "ui-test", "e2e", "benchmark", "release-check",
                "snapshot-baseline", "compatibility-matrix",
            }
        ]
        ci_summary["completion_facets"] = completion_facets_from_checks(
            {check["target"]: check for check in ci_summary["checks"]},
            ci_path.relative_to(ci_root).as_posix(),
            root=ci_root,
        )
        ci_path.write_text(json.dumps(ci_summary), encoding="utf-8")
        ci_csv = ci_root / "acceptance-index.csv"
        ci_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert sync_index(ci_root, ci_path, ci_csv) == []
        with ci_csv.open(encoding="utf-8", newline="") as file:
            ci_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert ci_rows["V10"]["status"] == "NOT_RUN"
        assert ci_rows["V10"]["evidence"] == ""
        assert ci_rows["V06"]["status"] == "NOT_RUN"
        assert "summary.json" in ci_rows["V06"]["evidence"]
        assert ci_rows["R08"]["status"] == "NOT_RUN"
        assert "summary.json" in ci_rows["R08"]["evidence"]
        assert ci_rows["V02"]["status"] == "FAIL"

        passing_ci_root = root / "summary-ci-pass"
        passing_ci_root.mkdir()
        passing_ci_path = make_summary(passing_ci_root)
        passing_ci = json.loads(passing_ci_path.read_text(encoding="utf-8"))
        passing_ci["mode"] = "ci"
        passing_ci["checks"] = [
            check for check in passing_ci["checks"]
            if check["target"] not in {
                "ui-test", "e2e", "benchmark", "release-check",
                "snapshot-baseline", "compatibility-matrix",
            }
        ]
        passing_ci["completion_facets"] = completion_facets_from_checks(
            {check["target"]: check for check in passing_ci["checks"]},
            passing_ci_path.relative_to(passing_ci_root).as_posix(),
            root=passing_ci_root,
        )
        passing_ci["check_status"] = "PASS"
        passing_ci.pop("completion_status", None)
        passing_ci["status"] = "PASS"
        passing_ci_path.write_text(json.dumps(passing_ci), encoding="utf-8")
        passing_ci_csv = passing_ci_root / "acceptance-index.csv"
        passing_ci_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert sync_index(passing_ci_root, passing_ci_path, passing_ci_csv) == []
        assert sync_index(passing_ci_root, passing_ci_path, passing_ci_csv) == []
        stable_ci = json.loads(passing_ci_path.read_text(encoding="utf-8"))
        assert stable_ci["status"] == "PASS"
        assert "completion_status" not in stable_ci
        with passing_ci_csv.open(encoding="utf-8", newline="") as file:
            passing_ci_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert passing_ci_rows["V06"]["status"] == "NOT_RUN"
        assert passing_ci_rows["R08"]["status"] == "NOT_RUN"
        assert passing_ci_rows["V10"]["status"] == "NOT_RUN"

        final_summary_root = root / "summary-final"
        final_summary_root.mkdir()
        final_summary_path = make_summary(final_summary_root)
        final_index = final_summary_root / "acceptance-index.csv"
        final_index.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert sync_index(final_summary_root, final_summary_path, final_index) == []
        final_summary = json.loads(final_summary_path.read_text(encoding="utf-8"))
        with final_index.open(encoding="utf-8", newline="") as file:
            final_rows_before_report = list(csv.DictReader(file))
        exact_levels = completion_status_from_rows(
            [row for row in final_rows_before_report if row.get("item") != "V10"]
        )
        final_summary["summary_phase"] = "final"
        final_summary["completion_status"] = exact_levels
        final_summary["status"] = overall_completion_status(
            final_summary["check_status"], exact_levels,
        )
        final_summary_path.write_text(json.dumps(final_summary), encoding="utf-8")
        exact_final_errors = sync_index(final_summary_root, final_summary_path, final_index)
        assert exact_final_errors == [], exact_final_errors

        wrong_final = copy.deepcopy(final_summary)
        wrong_final["completion_status"] = {
            "local_engineering": "PASS",
            "real_environment": "NOT_RUN",
            "formal_release": "NOT_RUN",
        }
        wrong_final["status"] = overall_completion_status(
            wrong_final["check_status"], wrong_final["completion_status"],
        )
        assert wrong_final["status"] == final_summary["status"]
        final_summary_path.write_text(json.dumps(wrong_final), encoding="utf-8")
        wrong_level_errors = sync_index(final_summary_root, final_summary_path, final_index)
        assert any("local_engineering disagrees" in error for error in wrong_level_errors), wrong_level_errors

        missing_level_root = root / "summary-final-missing-level"
        missing_level_root.mkdir()
        missing_level_path = make_summary(missing_level_root)
        missing_level_index = missing_level_root / "acceptance-index.csv"
        missing_level_index.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        assert sync_index(missing_level_root, missing_level_path, missing_level_index) == []
        missing_level_summary = json.loads(missing_level_path.read_text(encoding="utf-8"))
        missing_level_summary["summary_phase"] = "final"
        missing_level_summary["completion_status"] = {
            "local_engineering": "NOT_RUN", "real_environment": "NOT_RUN",
        }
        missing_level_summary["status"] = "NOT_RUN"
        missing_level_path.write_text(json.dumps(missing_level_summary), encoding="utf-8")
        try:
            sync_index(missing_level_root, missing_level_path, missing_level_index)
        except ValueError as error:
            assert "exactly three valid completion levels" in str(error)
        else:
            raise AssertionError("final summary with missing completion level was accepted")

        contradictory_root = root / "summary-contradictory"
        contradictory_root.mkdir()
        contradictory_path = make_summary(contradictory_root)
        contradictory_summary = json.loads(contradictory_path.read_text(encoding="utf-8"))
        contradictory_summary["checks"][0]["status"] = "FAIL"
        contradictory_path.write_text(json.dumps(contradictory_summary), encoding="utf-8")
        contradictory_csv = contradictory_root / "acceptance-index.csv"
        contradictory_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        try:
            sync_index(contradictory_root, contradictory_path, contradictory_csv)
        except ValueError as error:
            assert "status disagrees" in str(error) or "cannot be FAIL" in str(error)
        else:
            raise AssertionError("summary status contradictory to checks was accepted")
        contradictory_mode_root = root / "summary-mode-mismatch"
        contradictory_mode_root.mkdir()
        mode_path = make_summary(contradictory_mode_root)
        mode_summary = json.loads(mode_path.read_text(encoding="utf-8"))
        mode_summary["mode"] = "ci"
        mode_path.write_text(json.dumps(mode_summary), encoding="utf-8")
        mode_csv = contradictory_mode_root / "acceptance-index.csv"
        mode_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        try:
            sync_index(contradictory_mode_root, mode_path, mode_csv)
        except ValueError as error:
            assert "target set is incomplete" in str(error)
        else:
            raise AssertionError("full target set was accepted as a CI summary")

        missing_columns = root / "missing-columns.csv"
        missing_columns.write_text("item,status\nV01,PASS\n", encoding="utf-8")
        malformed_columns_root = root / "summary-missing-columns"
        malformed_columns_root.mkdir()
        malformed_columns_summary = make_summary(malformed_columns_root)
        try:
            sync_index(malformed_columns_root, malformed_columns_summary, missing_columns)
        except ValueError as error:
            assert "required columns" in str(error)
        else:
            raise AssertionError("CSV missing required columns was accepted")

        mixed_scenario_root = root / "summary-mixed-scenarios"
        mixed_scenario_root.mkdir()
        mixed_path = make_summary(mixed_scenario_root)
        mixed = json.loads(mixed_path.read_text(encoding="utf-8"))
        mixed_e2e = next(check for check in mixed["checks"] if check["target"] == "e2e")
        mixed_directory = mixed_scenario_root / "evidence/mixed-run"
        mixed_directory.mkdir(parents=True)
        mixed_scenarios = {}
        for number in range(1, 13):
            item = f"E{number:02}"
            status = "FAIL" if item == "E01" else "PASS"
            evidence_path = f"{item}.json"
            raw_path = f"raw-{item}.json"
            (mixed_directory / raw_path).write_text(json.dumps({"scenario_id": item, "status": status}), encoding="utf-8")
            scenario = {
                "scenario_id": item, "status": status,
                "environment": {"os_version": "15.0", "app_version": "1.0.0",
                                "architecture": "arm64", "display_configuration": "isolated"},
                "observations": {"trigger": "input", "independent_observer": "host",
                                 "outcome": status, "cleanup": "complete"},
                "evidence": [(mixed_directory / evidence_path).relative_to(mixed_scenario_root).as_posix()],
                "source_evidence": [(mixed_directory / raw_path).relative_to(mixed_scenario_root).as_posix()],
            }
            (mixed_directory / evidence_path).write_text(json.dumps({
                **scenario, "record_type": "scenario-contract-evidence",
                "tree_identity": "e" * 64,
                "tree_sha256_before": "e" * 64, "tree_sha256_after": "e" * 64,
            }), encoding="utf-8")
            mixed_scenarios[item] = scenario
        mixed_e2e["scenario_results"] = mixed_scenarios
        mixed_e2e["contract_artifacts"] = [
            {**entry, "path": f"evidence/mixed-run/{entry['path']}"}
            for entry in artifact_manifest(mixed_directory)
        ]
        mixed_path.write_text(json.dumps(mixed), encoding="utf-8")
        mixed_csv = mixed_scenario_root / "acceptance-index.csv"
        mixed_csv.write_text("\n".join(index_rows) + "\n", encoding="utf-8")
        mixed_errors = sync_index(mixed_scenario_root, mixed_path, mixed_csv)
        assert mixed_errors == [], mixed_errors
        with mixed_csv.open(encoding="utf-8", newline="") as file:
            mixed_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert mixed_rows["V05"]["status"] == "FAIL", mixed_rows["V05"]
        assert mixed_rows["E01"]["status"] == "FAIL"
        assert mixed_rows["E02"]["status"] == "FAIL"

        malformed_root = root / "summary-malformed"
        malformed_root.mkdir()
        malformed_path = make_summary(malformed_root)
        malformed = json.loads(malformed_path.read_text(encoding="utf-8"))
        malformed["checks"].append(malformed["checks"][0])
        malformed_path.write_text(json.dumps(malformed), encoding="utf-8")
        try:
            sync_index(malformed_root, malformed_path, malformed_root / "index.csv")
        except ValueError as error:
            assert "duplicate target" in str(error)
        else:
            raise AssertionError("duplicate verification target was accepted")

        incomplete_root = root / "summary-incomplete"
        incomplete_root.mkdir()
        incomplete_path = make_summary(incomplete_root)
        incomplete = json.loads(incomplete_path.read_text(encoding="utf-8"))
        incomplete["checks"] = incomplete["checks"][:-1]
        incomplete_path.write_text(json.dumps(incomplete), encoding="utf-8")
        try:
            sync_index(incomplete_root, incomplete_path, incomplete_root / "index.csv")
        except ValueError as error:
            assert "target set is incomplete" in str(error)
        else:
            raise AssertionError("incomplete verification target set was accepted")

        redacted = redact(
            f"tool $HOME output at {root}/file and /Applications/Xcode.app/Contents/Developer "
            "or /var/folders/ab/cd/T/test.log, "
            "file:///Users/alice/Work/My%20Project/private.log and "
            "/Users/alice/Work/My Project/private file.txt, while "
            "https://example.com/path remains a URL")
        assert str(root) not in redacted
        assert "/Applications/Xcode.app" not in redacted
        assert "/var/folders/" not in redacted
        assert "file:///Users/" not in redacted
        assert "/Users/alice/Work/" not in redacted
        assert "Project/private" not in redacted
        assert "https://example.com/path" in redacted

        report_dir = root / "runner-report"
        report_dir.mkdir()
        report_path = report_dir / "contract-report.json"
        report_path.write_text(json.dumps({
            "schema_version": 1, "report_type": "e2e", "status": "NOT_RUN",
            "scenario_results": {"E01": {"status": "NOT_RUN"}},
        }), encoding="utf-8")
        report = read_contract_report(report_path, expected_type="e2e")
        summary_check = {"target": "e2e", "status": "NOT_RUN"}
        promoted = promote_contract_report(summary_check, [{
            "path": "artifacts/sample/result.json", "artifacts": [],
            "tree_identity": indexed_tree, "tree_sha256_before": indexed_tree,
            "tree_sha256_after": indexed_tree, "contract_report": report,
        }], expected_type="e2e", tree_identity=indexed_tree)
        assert promoted["scenario_results"]["E01"]["status"] == "NOT_RUN"
        try:
            promote_contract_report(summary_check, [{
                "path": "artifacts/sample/result.json", "artifacts": [],
                "tree_identity": "f" * 64, "tree_sha256_before": "f" * 64,
                "tree_sha256_after": "f" * 64, "contract_report": report,
            }], expected_type="e2e", tree_identity=indexed_tree)
        except ContractReportError as error:
            assert "tree" in str(error)
        else:
            raise AssertionError("contract report from another tree was accepted")

        invalid_pass_report = report_dir / "invalid-pass-report.json"
        invalid_pass_report.write_text(json.dumps({
            "schema_version": 1, "report_type": "e2e", "status": "PASS",
            "scenario_results": {"E01": {"status": "PASS", "scenario_id": "E02"}},
        }), encoding="utf-8")
        try:
            read_contract_report(invalid_pass_report, expected_type="e2e")
        except ContractReportError:
            pass
        else:
            raise AssertionError("incomplete or mismatched passing scenario report was accepted")

        shared_scenario = {
            "E01": {"evidence": ["artifacts/run/shared.json"]},
            "E02": {"evidence": ["artifacts/run/shared.json"]},
        }
        try:
            _validate_unique_scenario_evidence({"e2e": {"scenario_results": shared_scenario}})
        except ValueError as error:
            assert "shared" in str(error)
        else:
            raise AssertionError("one evidence path was reused by two scenarios")
        shared_source_scenarios = {
            "E01": {"evidence": ["artifacts/run/E01-wrapper.json"],
                     "source_evidence": ["artifacts/run/shared-raw.json"]},
            "E02": {"evidence": ["artifacts/run/E02-wrapper.json"],
                     "source_evidence": ["artifacts/run/shared-raw.json"]},
        }
        try:
            _validate_unique_scenario_evidence({"e2e": {"scenario_results": shared_source_scenarios}})
        except ValueError as error:
            assert "shared" in str(error)
        else:
            raise AssertionError("raw scenario evidence was reused by two scenarios")
        assert not _benchmark_metrics_are_valid("B01", {
            "failure_count": 0, "timeout_count": 0,
            "startup_samples_seconds": [0.7] * 29,
            "p50_seconds": 0.7, "p95_seconds": 0.8, "maximum_seconds": 0.9,
            "first_authorization_separate": True,
        })
        assert not _benchmark_metrics_are_valid("B02", {
            "failure_count": 0, "timeout_count": 0,
            "operation_samples_ms": [90] * 99,
            "p50_ms": 90, "p95_ms": 95, "maximum_ms": 99,
        })

        property_expectations = {
            "layout-test": {"samples": 1000, "seed": "0x1234ABCD"},
            "display-test": {"samples": 1000, "seed": "0x5678EF90"},
        }
        property_log = (
            "PANESKETCH_PROPERTY name=layout-test samples=1000 seed=0x1234ABCD\n"
            "PANESKETCH_PROPERTY name=display-test samples=1000 seed=0x5678EF90\n")
        parsed = parse_seeded_property_evidence(property_log, property_expectations)
        assert parsed["layout-test"]["samples"] == 1000
        for invalid_log in (
            property_log.replace("samples=1000", "samples=999", 1),
            property_log.replace("seed=0x5678EF90", "seed=0x5678EF91"),
            property_log.replace("PANESKETCH_PROPERTY name=display-test samples=1000 seed=0x5678EF90\n", ""),
            property_log + "PANESKETCH_PROPERTY name=layout-test samples=1000 seed=0x1234ABCD\n",
        ):
            try:
                parse_seeded_property_evidence(invalid_log, property_expectations)
            except ValueError:
                pass
            else:
                raise AssertionError("invalid property evidence was accepted")

        production_a = root / "Sources/PaneSketchDomain/Geometry.swift"
        production_b = root / "Sources/PaneSketchDomain/Matching.swift"
        excluded = root / "Sources/WindowTestHost/main.swift"
        unexpected = root / "Sources/PaneSketchDomain/Unlisted.swift"
        executable = {production_a.resolve(): {"covered": 8, "count": 10}}
        measured = {production_a.resolve(): {"covered": 8, "count": 10}}
        counts, mapping_errors = coverage_line_counts(
            [production_a, production_b, excluded], executable, measured,
            {excluded.resolve(): "isolated test host"}, root)
        assert counts["PaneSketchDomain"] == {"covered": 8, "count": 10}
        assert mapping_errors == [
            "missing executable source mapping: Sources/PaneSketchDomain/Matching.swift"]

        executable[production_b.resolve()] = {"covered": 0, "count": 4}
        counts, mapping_errors = coverage_line_counts(
            [production_a, production_b, excluded], executable, measured,
            {excluded.resolve(): "isolated test host"}, root)
        assert counts["PaneSketchDomain"] == {"covered": 8, "count": 14}
        assert mapping_errors == [
            "missing measured source mapping: Sources/PaneSketchDomain/Matching.swift"]

        measured[production_b.resolve()] = {"covered": 3, "count": 5}
        measured[unexpected.resolve()] = {"covered": 1, "count": 1}
        _, mapping_errors = coverage_line_counts(
            [production_a, production_b, excluded], executable, measured,
            {excluded.resolve(): "isolated test host"}, root)
        assert any("executable-line mismatch" in error for error in mapping_errors)
        assert any("unexpected source path" in error for error in mapping_errors)

        mutation_log = (
            "Test Case '-[Tests LayoutTests testGeometry]' started.\n"
            "/tmp/LayoutTests.swift:10: error: -[Tests LayoutTests testGeometry] : XCTAssertTrue failed\n"
            "Test Case '-[Tests LayoutTests testGeometry]' failed (0.001 seconds).\n")
        assert has_verified_mutation_failure(mutation_log, "testGeometry")
        for invalid_mutation_log in (
            mutation_log.replace("XCTAssertTrue failed", "fatal error: unexpectedly found nil"),
            mutation_log.replace("testGeometry", "testDifferentCase"),
            "error: Swift compiler error\nTest Case 'testGeometry' failed (0.001 seconds).\n",
        ):
            assert not has_verified_mutation_failure(invalid_mutation_log, "testGeometry")

        project_root = pathlib.Path(__file__).resolve().parents[1]
        artifacts_root = project_root / "artifacts"
        prior_results = set(artifacts_root.rglob("result.json"))
        child_code = r'''import json, os, pathlib
out = pathlib.Path(os.environ["PANESKETCH_EVIDENCE_DIR"])
scenarios = {}
for number in range(1, 13):
    item = f"E{number:02}"
    record = {
        "scenario_id": item, "status": "PASS",
        "environment": {"os_version": "15.0", "app_version": "1.0.0",
                        "architecture": "arm64", "display_configuration": "isolated test desktop"},
        "observations": {"trigger": "controlled input", "independent_observer": "test host",
                         "outcome": "expected frame observed", "cleanup": "created windows removed"},
        "evidence": [f"{item}.json"],
    }
    (out / f"{item}.json").write_text(json.dumps(record) + "\n", encoding="utf-8")
    scenarios[item] = record
(out / "contract-report.json").write_text(json.dumps({
    "schema_version": 1, "report_type": "e2e", "status": "PASS",
    "scenario_results": scenarios,
}) + "\n", encoding="utf-8")
'''
        runner_command = [
            sys.executable, str(project_root / "scripts/check_runner.py"),
            "--requirement", "TEST-STRUCTURED-E2E", "--name", "cross-app-e2e",
            "--synthetic-test-fixture", "--",
            sys.executable, "-c", child_code,
        ]
        runner_result = subprocess.run(
            runner_command, cwd=project_root, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False,
        )
        if runner_result.returncode != 0:
            raise AssertionError("synthetic check_runner contract failed: " + runner_result.stdout)
        new_results = sorted(set(artifacts_root.rglob("result.json")) - prior_results)
        e2e_result_paths = [path for path in new_results if "cross-app-e2e" in path.parent.name]
        assert len(e2e_result_paths) == 1
        e2e_result_path = e2e_result_paths[0]
        e2e_record = json.loads(e2e_result_path.read_text(encoding="utf-8"))
        e2e_record["path"] = e2e_result_path.relative_to(project_root).as_posix()
        assert e2e_record.get("synthetic_test_fixture") is True
        assert e2e_record["status"] == "PASS"
        assert e2e_record["contract_report"]["report_type"] == "e2e"
        pipeline_tree, pipeline_tree_errors = tree_fingerprint(project_root)
        assert not pipeline_tree_errors
        invalid_runner_code = (
            'import os,pathlib; pathlib.Path(os.environ["PANESKETCH_EVIDENCE_DIR"], '
            '"contract-report.json").write_text("{\\\"broken\\\":true}", encoding="utf-8")'
        )
        prior_invalid_results = set(artifacts_root.rglob("result.json"))
        invalid_runner_result = subprocess.run(
            [sys.executable, str(project_root / "scripts/check_runner.py"),
             "--requirement", "TEST-STRUCTURED-E2E", "--name", "cross-app-e2e",
             "--synthetic-test-fixture", "--",
             sys.executable, "-c", invalid_runner_code],
            cwd=project_root, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False,
        )
        assert invalid_runner_result.returncode == 1, invalid_runner_result.stdout
        invalid_result_paths = sorted(set(artifacts_root.rglob("result.json")) - prior_invalid_results)
        invalid_result_path = next(path for path in invalid_result_paths
                                   if "cross-app-e2e" in path.parent.name)
        invalid_record = json.loads(invalid_result_path.read_text(encoding="utf-8"))
        assert invalid_record["status"] == "FAIL"
        assert "Invalid structured contract report" in (invalid_result_path.parent / "output.log").read_text(
            encoding="utf-8")
        shutil.rmtree(invalid_result_path.parent)
        pipeline_id = f"verification-pipeline-{os.getpid()}-{time.time_ns()}"
        pipeline_directory = artifacts_root / pipeline_id
        pipeline_directory.mkdir()
        pipeline_checks = []
        for target in sorted(FULL_SUMMARY_TARGETS):
            if target == "e2e":
                check = {
                    "target": target, "status": "PASS", "tree_sha256": pipeline_tree,
                    "tree_sha256_before": pipeline_tree, "tree_sha256_after": pipeline_tree,
                    "exit_code": 0,
                    "evidence": [e2e_record["path"]], "started_utc": "now",
                    "duration_seconds": 0, "records": [e2e_record],
                }
                check = promote_contract_report(
                    check, [e2e_record], expected_type="e2e", tree_identity=pipeline_tree,
                )
            else:
                pipeline_names = {
                    "bootstrap": ("bootstrap",),
                    "verification-self-test": ("verification-harness",),
                    "lint": ("lint",),
                    "architecture-check": ("architecture",),
                    "build-debug": ("debug-build",),
                    "build-release": ("release-build",),
                    "e2e-host-package": ("e2e-test-host-package",),
                    "e2e-harness-contract": ("e2e-harness-contract",),
                    "test": ("unit-property-coverage",),
                    "integration-test": ("configuration-lock-process", "storage-contracts"),
                    "packaging-config-test": ("update-config-preflight",),
                    "presentation-test": ("preview-revision",),
                    "cli-smoke-test": ("cli-safe-commands",),
                    "mutation-lock-test": ("mutation-lock-process",),
                    "diagnostic-test": ("thread-sanitizer",),
                    "package-local-check": ("release-local-artifacts",),
                    "release-check": ("release-materials",),
                    "ui-test": ("native-ui",),
                    "snapshot-preflight": ("ui-snapshot-preflight",),
                    "snapshot-baseline": ("snapshot-baseline",),
                    "performance-matrix": ("performance-matrix",),
                    "compatibility-matrix": ("compatibility-matrix",),
                    "benchmark": ("performance-benchmark",),
                }[target]
                if target == "performance-matrix":
                    run_directory = artifacts_root / f"{pipeline_id}/performance-matrix"
                    run_directory.mkdir(parents=True, exist_ok=True)
                    (run_directory / "output.log").write_text(
                        "harness self-test only; measurements NOT_RUN\n", encoding="utf-8")
                    (run_directory / "performance-matrix-preflight.json").write_text(
                        json.dumps(make_performance_matrix_report()), encoding="utf-8")
                    evidence_relative = f"{pipeline_id}/performance-matrix/result.json"
                    evidence_file = artifacts_root / evidence_relative
                    matrix_record = {
                        "status": "PASS", "check": "performance-matrix",
                        "tree_identity": pipeline_tree,
                        "tree_sha256_before": pipeline_tree,
                        "tree_sha256_after": pipeline_tree,
                        "exit_code": 0,
                        "artifacts": artifact_manifest(run_directory),
                        "evidence": f"{pipeline_id}/performance-matrix/output.log",
                    }
                    evidence_file.write_text(json.dumps(matrix_record), encoding="utf-8")
                    evidence_records = [{
                        "path": f"artifacts/{evidence_relative}", **matrix_record,
                    }]
                    check = {
                        "target": target, "status": "PASS", "tree_sha256": pipeline_tree,
                        "tree_sha256_before": pipeline_tree, "tree_sha256_after": pipeline_tree,
                        "exit_code": 0,
                        "evidence": [f"artifacts/{evidence_relative}"],
                        "started_utc": "now", "duration_seconds": 0,
                        "records": evidence_records,
                    }
                    pipeline_checks.append(check)
                    continue
                if target == "compatibility-matrix":
                    run_directory = artifacts_root / f"{pipeline_id}/compatibility-matrix"
                    run_directory.mkdir(parents=True, exist_ok=True)
                    observation_relative = (
                        f"artifacts/{pipeline_id}/compatibility-matrix/runtime-observation.json")
                    (run_directory / "runtime-observation.json").write_text(
                        json.dumps({"synthetic_test_fixture": True}), encoding="utf-8")
                    report = {
                        "record_type": "macos-runtime-compatibility-results",
                        "schema_version": 1, "source_tree_sha256": pipeline_tree,
                        "status": "PASS", "started_utc": "2026-12-29T00:00:00+00:00",
                        "finished_utc": "2026-12-29T00:00:01+00:00",
                        "targets": [
                            {"id": "minimum-supported", "status": "PASS",
                             "observation_path": observation_relative},
                            {"id": "current-stable", "status": "PASS",
                             "observation_path": observation_relative},
                        ],
                    }
                    for target_result in report["targets"]:
                        target_result["evidence"] = [observation_relative]
                    (run_directory / "compatibility-matrix-results.json").write_text(
                        json.dumps(report), encoding="utf-8")
                    evidence_relative = f"{pipeline_id}/compatibility-matrix/result.json"
                    evidence_file = artifacts_root / evidence_relative
                    matrix_record = {
                        "status": "PASS", "check": "compatibility-matrix",
                        "synthetic_test_fixture": True,
                        "tree_identity": pipeline_tree,
                        "tree_sha256_before": pipeline_tree,
                        "tree_sha256_after": pipeline_tree, "exit_code": 0,
                        "artifacts": artifact_manifest(run_directory),
                        "evidence": f"{pipeline_id}/compatibility-matrix/output.log",
                    }
                    (run_directory / "output.log").write_text("fixture PASS\n", encoding="utf-8")
                    matrix_record["artifacts"] = artifact_manifest(run_directory)
                    evidence_file.write_text(json.dumps(matrix_record), encoding="utf-8")
                    check = {
                        "target": target, "status": "PASS",
                        "tree_sha256": pipeline_tree,
                        "tree_sha256_before": pipeline_tree,
                        "tree_sha256_after": pipeline_tree, "exit_code": 0,
                        "evidence": [f"artifacts/{evidence_relative}"],
                        "started_utc": "now", "duration_seconds": 0,
                        "records": [{"path": f"artifacts/{evidence_relative}", **matrix_record}],
                    }
                    pipeline_checks.append(check)
                    continue
                evidence_paths = []
                evidence_records = []
                for check_name in pipeline_names:
                    evidence_relative = f"{pipeline_id}/{target}-{check_name}.json"
                    evidence_file = artifacts_root / evidence_relative
                    evidence_file.write_text(json.dumps({
                        "status": "PASS", "check": check_name,
                        "tree_identity": pipeline_tree,
                        "tree_sha256_before": pipeline_tree,
                        "tree_sha256_after": pipeline_tree,
                    }), encoding="utf-8")
                    evidence_paths.append(f"artifacts/{evidence_relative}")
                    evidence_records.append({
                        "path": f"artifacts/{evidence_relative}",
                        **json.loads(evidence_file.read_text(encoding="utf-8")),
                    })
                check = {
                    "target": target, "status": "PASS", "tree_sha256": pipeline_tree,
                    "tree_sha256_before": pipeline_tree, "tree_sha256_after": pipeline_tree,
                    "tree_identity": pipeline_tree,
                    "exit_code": 0,
                    "evidence": evidence_paths,
                    "started_utc": "now", "duration_seconds": 0,
                    "records": evidence_records,
                }
            pipeline_checks.append(check)
        pipeline_summary = {
            "run_id": pipeline_id, "mode": "full",
            "summary_phase": "checks-complete", "status": "PASS",
            "check_status": "PASS", "completion_facets": [],
            "tree_sha256_before": pipeline_tree, "tree_sha256_after": pipeline_tree,
            "checks": pipeline_checks,
        }
        pipeline_summary_path = pipeline_directory / "summary.json"
        pipeline_summary["completion_facets"] = completion_facets_from_checks(
            {check["target"]: check for check in pipeline_checks},
            pipeline_summary_path.relative_to(project_root).as_posix(),
            root=project_root,
        )
        pipeline_summary_path.write_text(json.dumps(pipeline_summary), encoding="utf-8")
        pipeline_index = root / "pipeline-index.csv"
        pipeline_index.write_text(
            (project_root / "docs/acceptance-index.csv").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        acceptance_index_module.tree_fingerprint = original_index_fingerprinter
        pipeline_errors = sync_index(project_root, pipeline_summary_path, pipeline_index)
        assert pipeline_errors == [], pipeline_errors
        with pipeline_index.open(encoding="utf-8", newline="") as file:
            pipeline_rows = {row["item"]: row for row in csv.DictReader(file)}
        assert pipeline_rows["V05"]["status"] == "NOT_RUN"
        assert pipeline_rows["E01"]["status"] == "NOT_RUN"
        assert pipeline_rows["E12"]["status"] == "NOT_RUN"
        assert pipeline_rows["R09"]["real_status"] == ""
        assert pipeline_rows["M7"]["real_status"] == "PASS"
        assert pipeline_rows["V10"]["status"] == "NOT_RUN"
        shutil.rmtree(pipeline_directory)
        shutil.rmtree(e2e_result_path.parent)

    print("PASS: tree identities, runner-to-index contract propagation, acceptance status boundaries, redaction, seeded properties, coverage mapping, and mutation classification are validated")


if __name__ == "__main__":
    main()

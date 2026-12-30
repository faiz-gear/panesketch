#!/usr/bin/env python3
from __future__ import annotations

import json
import pathlib
import subprocess
import tempfile
import unittest
from datetime import datetime as DateTime
from types import SimpleNamespace
from unittest import mock

import package_e2e_host as packaging


class TestHostPackagingTests(unittest.TestCase):
    def test_info_dictionary_matches_fixed_test_host_identity(self) -> None:
        info = packaging.info_dictionary()
        self.assertEqual(info["CFBundleIdentifier"], "dev.panesketch.WindowTestHost")
        self.assertEqual(packaging.validate_info_dictionary(info), [])
        info["CFBundleIdentifier"] = "dev.panesketch.PaneSketch"
        self.assertEqual(len(packaging.validate_info_dictionary(info)), 1)

    def test_package_builds_atomic_unlaunched_bundle_and_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            root.mkdir()
            build_root = root / ".build" / "E2EHost"
            output_root = root / "artifacts" / "e2e-host-packages"
            evidence_root = root / "artifacts" / "evidence" / "run"
            evidence_root.mkdir(parents=True)
            binary_root = pathlib.Path(temporary_directory) / "swift-bin"
            binary_root.mkdir()
            calls: list[list[str]] = []

            def fake_run(command: list[str]) -> subprocess.CompletedProcess[str]:
                calls.append(command)
                if command[:2] == ["swift", "build"] and "--show-bin-path" in command:
                    (binary_root / packaging.PRODUCT_NAME).write_bytes(b"fixture executable")
                    return subprocess.CompletedProcess(command, 0, str(binary_root), "")
                if command == ["swift", "--version"]:
                    return subprocess.CompletedProcess(command, 0, "Swift version fixture", "")
                if command[:2] == ["codesign", "--display"]:
                    details = (
                        f"Identifier={packaging.BUNDLE_IDENTIFIER}{chr(10)}"
                        "CodeDirectory flags=0x2(adhoc)"
                    )
                    return subprocess.CompletedProcess(command, 0, details, "")
                return subprocess.CompletedProcess(command, 0, "", "")

            with (
                mock.patch.object(packaging, "ROOT", root),
                mock.patch.object(packaging, "BUILD_ROOT", build_root),
                mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                mock.patch.object(packaging, "tree_fingerprint", return_value=("a" * 64, [])),
                mock.patch.object(packaging, "run", side_effect=fake_run),
                mock.patch.object(packaging.platform, "system", return_value="Darwin"),
                mock.patch.object(packaging.platform, "mac_ver", return_value=("27.2.1", (), "arm64")),
                mock.patch.object(packaging.platform, "machine", return_value="arm64"),
                mock.patch.dict(packaging.os.environ, {"PANESKETCH_EVIDENCE_DIR": str(evidence_root)}),
            ):
                app_path = packaging.package_test_host()

            manifest_path = app_path.parent / "package-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            evidence_manifest_path = evidence_root / "e2e-host-package-manifest.json"
            self.assertEqual(evidence_manifest_path.read_bytes(), manifest_path.read_bytes())
            self.assertEqual(manifest["app_relative_path"], app_path.relative_to(root).as_posix())
            self.assertEqual(manifest["signature_identifier"], packaging.BUNDLE_IDENTIFIER)
            self.assertFalse(manifest["launched"])
            self.assertEqual(manifest["build_environment"]["architecture"], "arm64")
            self.assertTrue(app_path.joinpath("Contents", "Info.plist").is_file())
            self.assertEqual(len(calls), 6)
            self.assertTrue(build_root.is_dir())
            self.assertEqual(list(build_root.iterdir()), [])
            self.assertEqual(list(output_root.glob(".partial-*")), [])

    def test_signing_failure_removes_staged_package_and_scratch(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            root.mkdir()
            build_root = root / ".build" / "E2EHost"
            output_root = root / "artifacts" / "e2e-host-packages"
            binary_root = pathlib.Path(temporary_directory) / "swift-bin"
            binary_root.mkdir()
            calls = 0

            def failing_run(command: list[str]) -> subprocess.CompletedProcess[str]:
                nonlocal calls
                calls += 1
                if command[:2] == ["swift", "build"] and "--show-bin-path" in command:
                    (binary_root / packaging.PRODUCT_NAME).write_bytes(b"fixture executable")
                    return subprocess.CompletedProcess(command, 0, str(binary_root), "")
                if command[:2] == ["codesign", "--force"]:
                    raise subprocess.CalledProcessError(1, command, stderr="fixture failure")
                return subprocess.CompletedProcess(command, 0, "", "")

            with (
                mock.patch.object(packaging, "ROOT", root),
                mock.patch.object(packaging, "BUILD_ROOT", build_root),
                mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                mock.patch.object(packaging, "tree_fingerprint", return_value=("b" * 64, [])),
                mock.patch.object(packaging, "run", side_effect=failing_run),
                mock.patch.object(packaging.platform, "system", return_value="Darwin"),
                mock.patch.dict(packaging.os.environ, {}, clear=True),
            ):
                with self.assertRaises(subprocess.CalledProcessError):
                    packaging.package_test_host()

            self.assertGreater(calls, 0)
            self.assertEqual(list(output_root.iterdir()), [])
            self.assertTrue(build_root.is_dir())
            self.assertEqual(list(build_root.iterdir()), [])

    def test_collision_never_removes_directories_not_created_by_this_run(self) -> None:
        class FixedDateTime:
            @staticmethod
            def now(tz: object) -> DateTime:
                return DateTime(2026, 12, 30, tzinfo=tz)

        token = "20261230T000000.000000Z-0123456789ab"
        fixed_uuid = SimpleNamespace(hex="0123456789abcdef")
        for collision_kind in ("staging", "scratch"):
            with self.subTest(collision_kind=collision_kind):
                with tempfile.TemporaryDirectory() as temporary_directory:
                    root = pathlib.Path(temporary_directory) / "repo"
                    root.mkdir()
                    build_root = root / ".build" / "E2EHost"
                    output_root = root / "artifacts" / "e2e-host-packages"
                    output_root.mkdir(parents=True)
                    if collision_kind == "staging":
                        collision = output_root / f".partial-{token}"
                    else:
                        collision = build_root / token
                    collision.mkdir(parents=True)
                    sentinel = collision / "keep.txt"
                    sentinel.write_text("owned by another run", encoding="utf-8")
                    with (
                        mock.patch.object(packaging, "ROOT", root),
                        mock.patch.object(packaging, "BUILD_ROOT", build_root),
                        mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                        mock.patch.object(packaging, "tree_fingerprint", return_value=("c" * 64, [])),
                        mock.patch.object(packaging, "run") as run_command,
                        mock.patch.object(packaging.platform, "system", return_value="Darwin"),
                        mock.patch.object(packaging.dt, "datetime", FixedDateTime),
                        mock.patch.object(packaging.uuid, "uuid4", return_value=fixed_uuid),
                        mock.patch.dict(packaging.os.environ, {}, clear=True),
                    ):
                        with self.assertRaises(FileExistsError):
                            packaging.package_test_host()
                    self.assertEqual(sentinel.read_text(encoding="utf-8"), "owned by another run")
                    run_command.assert_not_called()
                    partial_paths = list(output_root.glob(".partial-*"))
                    if collision_kind == "staging":
                        self.assertEqual(partial_paths, [collision])
                    else:
                        self.assertEqual(partial_paths, [])

    def test_final_publication_collision_preserves_existing_destination(self) -> None:
        class FixedDateTime:
            @staticmethod
            def now(tz: object) -> DateTime:
                return DateTime(2026, 12, 30, tzinfo=tz)

        token = "20261230T000000.000000Z-0123456789ab"
        fixed_uuid = SimpleNamespace(hex="0123456789abcdef")
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            root.mkdir()
            build_root = root / ".build" / "E2EHost"
            output_root = root / "artifacts" / "e2e-host-packages"
            binary_root = pathlib.Path(temporary_directory) / "swift-bin"
            binary_root.mkdir()
            output_root.mkdir(parents=True)
            existing_destination = output_root / token
            existing_destination.mkdir()
            existing_identity = (
                existing_destination.stat().st_dev,
                existing_destination.stat().st_ino,
            )

            def fake_run(command: list[str]) -> subprocess.CompletedProcess[str]:
                if command[:2] == ["swift", "build"] and "--show-bin-path" in command:
                    (binary_root / packaging.PRODUCT_NAME).write_bytes(b"fixture executable")
                    return subprocess.CompletedProcess(command, 0, str(binary_root), "")
                if command == ["swift", "--version"]:
                    return subprocess.CompletedProcess(command, 0, "Swift version fixture", "")
                if command[:2] == ["codesign", "--display"]:
                    signature = (
                        f"Identifier={packaging.BUNDLE_IDENTIFIER}{chr(10)}"
                        "CodeDirectory flags=0x2(adhoc)"
                    )
                    return subprocess.CompletedProcess(command, 0, signature, "")
                return subprocess.CompletedProcess(command, 0, "", "")

            with (
                mock.patch.object(packaging, "ROOT", root),
                mock.patch.object(packaging, "BUILD_ROOT", build_root),
                mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                mock.patch.object(packaging, "tree_fingerprint", return_value=("d" * 64, [])),
                mock.patch.object(packaging, "run", side_effect=fake_run),
                mock.patch.object(packaging.platform, "system", return_value="Darwin"),
                mock.patch.object(packaging.platform, "mac_ver", return_value=("27.2.1", (), "arm64")),
                mock.patch.object(packaging.platform, "machine", return_value="arm64"),
                mock.patch.object(packaging.dt, "datetime", FixedDateTime),
                mock.patch.object(packaging.uuid, "uuid4", return_value=fixed_uuid),
                mock.patch.dict(packaging.os.environ, {}, clear=True),
            ):
                with self.assertRaises(FileExistsError):
                    packaging.package_test_host()

            self.assertEqual(list(existing_destination.iterdir()), [])
            self.assertEqual(
                (existing_destination.stat().st_dev, existing_destination.stat().st_ino),
                existing_identity,
            )
            self.assertEqual(list(output_root.glob(".partial-*")), [])
            self.assertEqual(list(build_root.iterdir()), [])

    def test_existing_evidence_manifest_is_never_overwritten(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            root.mkdir()
            output_root = root / "artifacts" / "e2e-host-packages"
            evidence_root = root / "artifacts" / "evidence" / "run"
            evidence_root.mkdir(parents=True)
            evidence_manifest = evidence_root / "e2e-host-package-manifest.json"
            evidence_manifest.write_bytes(b"previous evidence")
            with (
                mock.patch.object(packaging, "ROOT", root),
                mock.patch.object(packaging, "BUILD_ROOT", root / ".build" / "E2EHost"),
                mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                mock.patch.object(packaging, "tree_fingerprint", return_value=("e" * 64, [])),
                mock.patch.object(packaging, "run") as run_command,
                mock.patch.object(packaging.platform, "system", return_value="Darwin"),
                mock.patch.dict(packaging.os.environ, {"PANESKETCH_EVIDENCE_DIR": str(evidence_root)}),
            ):
                with self.assertRaises(FileExistsError):
                    packaging.package_test_host()
            self.assertEqual(evidence_manifest.read_bytes(), b"previous evidence")
            self.assertFalse(output_root.exists())
            run_command.assert_not_called()

    def test_rejects_symlinked_ancestor(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            outside = pathlib.Path(temporary_directory) / "outside"
            root.mkdir()
            outside.mkdir()
            (root / "artifacts").symlink_to(outside, target_is_directory=True)
            with mock.patch.object(packaging, "ROOT", root):
                with self.assertRaisesRegex(OSError, "symbolic link"):
                    packaging.checked_project_directory(root / "artifacts" / "host", root)

    def test_refuses_non_macos_before_writing_artifacts(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = pathlib.Path(temporary_directory) / "repo"
            root.mkdir()
            output_root = root / "artifacts" / "e2e-host-packages"
            with (
                mock.patch.object(packaging, "ROOT", root),
                mock.patch.object(packaging, "BUILD_ROOT", root / ".build" / "E2EHost"),
                mock.patch.object(packaging, "OUTPUT_ROOT", output_root),
                mock.patch.object(packaging.platform, "system", return_value="Linux"),
            ):
                with self.assertRaisesRegex(OSError, "only be packaged on macOS"):
                    packaging.package_test_host()
            self.assertFalse(output_root.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)

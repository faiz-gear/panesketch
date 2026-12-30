#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import ctypes
import hashlib
import json
import os
import pathlib
import plistlib
import platform
import shutil
import subprocess
import tempfile
import uuid

from verification_support import path_tree_digest, tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
PRODUCT_NAME = "PaneSketchWindowTestHost"
BUNDLE_IDENTIFIER = "dev.panesketch.WindowTestHost"
VERSION = "1.0.0"
BUILD_ROOT = ROOT / ".build/PaneSketchE2EHostPackaging"
OUTPUT_ROOT = ROOT / "artifacts/e2e-host-packages"


def info_dictionary() -> dict[str, object]:
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleDisplayName": "PaneSketch test host",
        "CFBundleExecutable": PRODUCT_NAME,
        "CFBundleIdentifier": BUNDLE_IDENTIFIER,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": PRODUCT_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleSignature": "PSWH",
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "CFBundleVersion": VERSION,
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
    }


def validate_info_dictionary(info: object) -> list[str]:
    if not isinstance(info, dict):
        return ["Info.plist root is not a dictionary"]
    expected = info_dictionary()
    return [
        f"Info.plist {key} does not match the test-host contract"
        for key, value in expected.items()
        if info.get(key) != value
    ]


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def atomic_write(path: pathlib.Path, data: bytes, mode: int) -> None:
    descriptor, temporary_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    temporary_path = pathlib.Path(temporary_name)
    try:
        with os.fdopen(descriptor, "wb") as destination:
            destination.write(data)
            destination.flush()
            os.fsync(destination.fileno())
        temporary_path.chmod(mode)
        os.replace(temporary_path, path)
    except BaseException:
        try:
            temporary_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def exclusive_write(path: pathlib.Path, data: bytes, mode: int) -> None:
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        with os.fdopen(descriptor, "wb") as destination:
            destination.write(data)
            destination.flush()
            os.fsync(destination.fileno())
    except BaseException:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def rename_without_replacing(source: pathlib.Path, destination: pathlib.Path) -> None:
    system_library = ctypes.CDLL(None, use_errno=True)
    rename_exclusive = getattr(system_library, "renamex_np", None)
    if rename_exclusive is None:
        raise OSError("macOS exclusive directory rename is unavailable")
    rename_exclusive.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename_exclusive.restype = ctypes.c_int
    rename_exclusive_name_flag = 0x00000004
    result = rename_exclusive(
        os.fsencode(source), os.fsencode(destination), rename_exclusive_name_flag)
    if result != 0:
        error_number = ctypes.get_errno()
        raise OSError(error_number, os.strerror(error_number), str(destination))


def run(command: list[str]) -> subprocess.CompletedProcess[str]:
    print("$ " + " ".join(command), flush=True)
    return subprocess.run(
        command, cwd=ROOT, check=True, text=True, capture_output=True)


def checked_project_directory(path: pathlib.Path, parent: pathlib.Path) -> pathlib.Path:
    root = pathlib.Path(os.path.abspath(parent))
    candidate = pathlib.Path(os.path.abspath(path))
    project_root = pathlib.Path(os.path.abspath(ROOT))
    if root.is_symlink() or candidate.is_symlink():
        raise OSError("test-host package path contains a symbolic link")
    try:
        root_relative = root.relative_to(project_root)
    except ValueError as error:
        raise OSError("test-host package directory is outside the project") from error
    current = project_root
    for component in root_relative.parts:
        current = current / component
        if current.is_symlink():
            raise OSError("test-host package path contains a symbolic link")
    try:
        relative = candidate.relative_to(root)
    except ValueError as error:
        raise OSError("test-host package path is outside its staging directory") from error
    current = root
    for component in relative.parts:
        current = current / component
        if current.is_symlink():
            raise OSError("test-host package path contains a symbolic link")
    return candidate


def package_test_host() -> pathlib.Path:
    if platform.system() != "Darwin":
        raise OSError("the macOS test-host bundle can only be packaged on macOS")
    evidence_manifest_path: pathlib.Path | None = None
    evidence_directory_text = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if evidence_directory_text:
        evidence_directory = pathlib.Path(evidence_directory_text)
        checked_project_directory(evidence_directory, ROOT / "artifacts")
        if not evidence_directory.is_dir():
            raise OSError("test-host evidence directory does not exist")
        evidence_manifest_path = evidence_directory / "e2e-host-package-manifest.json"
        if evidence_manifest_path.exists() or evidence_manifest_path.is_symlink():
            raise FileExistsError("test-host evidence manifest already exists")
    identity_before, errors = tree_fingerprint(ROOT)
    if errors:
        raise OSError("project source tree could not be fingerprinted")
    checked_project_directory(OUTPUT_ROOT, ROOT)
    OUTPUT_ROOT.mkdir(parents=True, exist_ok=True)
    run_id = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    run_token = f"{run_id}-{uuid.uuid4().hex[:12]}"
    run_directory = checked_project_directory(OUTPUT_ROOT / run_token, OUTPUT_ROOT)
    staging_directory = checked_project_directory(
        OUTPUT_ROOT / f".partial-{run_token}", OUTPUT_ROOT)
    app_path = staging_directory / f"{PRODUCT_NAME}.app"
    contents = app_path / "Contents"
    executable_directory = contents / "MacOS"
    if BUILD_ROOT.is_symlink():
        raise OSError("test-host build scratch directory is a symbolic link")
    checked_project_directory(BUILD_ROOT, ROOT)
    build_directory = checked_project_directory(BUILD_ROOT / run_token, ROOT)
    staging_created = False
    build_created = False
    try:
        staging_directory.mkdir(parents=True, exist_ok=False)
        staging_created = True
        build_directory.mkdir(parents=True, exist_ok=False)
        build_created = True
        executable_directory.mkdir(parents=True, exist_ok=False)
        run([
            "swift", "build", "-c", "release", "--scratch-path", str(build_directory),
            "--product", PRODUCT_NAME, "-Xswiftc", "-warnings-as-errors",
        ])
        binary_directory = pathlib.Path(run([
            "swift", "build", "-c", "release", "--scratch-path", str(build_directory),
            "--product", PRODUCT_NAME, "--show-bin-path",
        ]).stdout.strip())
        executable = binary_directory / PRODUCT_NAME
        if executable.is_symlink() or not executable.is_file():
            raise FileNotFoundError("built test-host executable is missing or linked")
        app_executable = executable_directory / PRODUCT_NAME
        shutil.copy2(executable, app_executable)
        app_executable.chmod(0o755)
        info_path = contents / "Info.plist"
        info_bytes = plistlib.dumps(
            info_dictionary(), fmt=plistlib.FMT_XML, sort_keys=True)
        atomic_write(info_path, info_bytes, 0o644)
        with info_path.open("rb") as source:
            info_errors = validate_info_dictionary(plistlib.load(source))
        if info_errors:
            raise RuntimeError("; ".join(info_errors))

        run(["codesign", "--force", "--deep", "--sign", "-", str(app_path)])
        run(["codesign", "--verify", "--strict", "--deep", str(app_path)])
        signature = run(["codesign", "--display", "--verbose=2", str(app_path)])
        signature_text = signature.stdout + signature.stderr
        signature_lines = signature_text.splitlines()
        identifier_line = next(
            (line for line in signature_lines if line.startswith("Identifier=")), "")
        flags_line = next(
            (line for line in signature_lines if "flags=" in line and "adhoc" in line), "")
        if identifier_line != f"Identifier={BUNDLE_IDENTIFIER}" or not flags_line:
            raise RuntimeError("ad-hoc code signature identity does not match the package contract")
        swift_version = run(["swift", "--version"]).stdout.strip()
        identity_after, after_errors = tree_fingerprint(ROOT)
        if after_errors or identity_after != identity_before:
            raise RuntimeError("project inputs changed while packaging the test host")

        manifest = {
            "record_type": "panesketch-e2e-host-package",
            "schema_version": 1,
            "source_tree_sha256": identity_before,
            "bundle_identifier": BUNDLE_IDENTIFIER,
            "version": VERSION,
            "signature_kind": "local ad-hoc",
            "launched": False,
            "app_relative_path": (run_directory / app_path.name).relative_to(ROOT).as_posix(),
            "app_bundle_sha256": path_tree_digest(app_path),
            "executable_sha256": sha256_file(app_executable),
            "minimum_system_version": "14.0",
            "signature_identifier": identifier_line.removeprefix("Identifier="),
            "signature_flags": flags_line.strip(),
            "build_environment": {
                "macos_version": platform.mac_ver()[0],
                "architecture": platform.machine(),
                "swift_version": swift_version,
            },
        }
        manifest_path = staging_directory / "package-manifest.json"
        atomic_write(
            manifest_path,
            (json.dumps(manifest, indent=2) + "\n").encode("utf-8"),
            0o600,
        )
        rename_without_replacing(staging_directory, run_directory)
    except BaseException:
        if staging_created and staging_directory.exists() and not staging_directory.is_symlink():
            shutil.rmtree(staging_directory)
        raise
    finally:
        if build_created and build_directory.exists() and not build_directory.is_symlink():
            shutil.rmtree(build_directory)
    app_path = run_directory / app_path.name
    manifest_path = run_directory / "package-manifest.json"
    if evidence_manifest_path is not None:
        exclusive_write(evidence_manifest_path, manifest_path.read_bytes(), 0o600)
        print(f"Evidence manifest: {evidence_manifest_path.relative_to(ROOT)}")
    print(f"PASS: packaged test host without launching it: {app_path.relative_to(ROOT)}")
    print(f"Bundle identifier: {BUNDLE_IDENTIFIER}")
    print(f"Manifest: {manifest_path.relative_to(ROOT)}")
    return app_path


def main() -> int:
    try:
        package_test_host()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"FAIL: {type(error).__name__}: test host package validation failed")
        if isinstance(error, subprocess.CalledProcessError):
            if error.stdout:
                print(error.stdout.rstrip())
            if error.stderr:
                print(error.stderr.rstrip())
        else:
            print(str(error))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

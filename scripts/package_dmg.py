#!/usr/bin/env python3
from __future__ import annotations
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
from verification_support import path_tree_digest, tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
RELEASES = ROOT / "artifacts" / "release"
APP = RELEASES / "PaneSketch.app"
MANIFEST = RELEASES / "build-manifest.json"


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_tree(path: pathlib.Path) -> str:
    return path_tree_digest(path)


def source_tree_identity() -> str:
    identity, errors = tree_fingerprint(ROOT)
    if errors:
        raise OSError("Unable to fingerprint package inputs: " + "; ".join(errors))
    return identity


def validate_dmg(dmg: pathlib.Path, expected_app_sha256: str) -> dict[str, str]:
    if not dmg.is_file():
        raise FileNotFoundError(f"Disk image is missing: {dmg}")
    verify = subprocess.run(
        ["hdiutil", "verify", str(dmg)], cwd=ROOT, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60, check=True)
    image_info_bytes = subprocess.check_output(
        ["hdiutil", "imageinfo", "-plist", str(dmg)], cwd=ROOT, timeout=30)
    image_info = plistlib.loads(image_info_bytes)
    if image_info.get("Format") != "UDZO":
        raise ValueError(f"Expected a read-only compressed UDZO image, found {image_info.get('Format')}")

    with tempfile.TemporaryDirectory(prefix="panesketch-dmg-verify-") as temporary:
        mountpoint = pathlib.Path(temporary) / "mounted"
        mountpoint.mkdir()
        attached = False
        try:
            subprocess.run(
                ["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                 "-mountpoint", str(mountpoint), str(dmg)],
                cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                timeout=60, check=True)
            attached = True
            mounted_app = mountpoint / APP.name
            if not mounted_app.is_dir():
                raise FileNotFoundError("Mounted DMG does not contain PaneSketch.app at its root")
            mounted_app_sha256 = sha256_tree(mounted_app)
            if mounted_app_sha256 != expected_app_sha256:
                raise ValueError("The App bundle in the DMG differs from the manifested App bundle")
            applications_link = mountpoint / "Applications"
            if not applications_link.is_symlink() or str(applications_link.readlink()) != "/Applications":
                raise ValueError("The DMG is missing its expected /Applications shortcut")
            mounted_info = mounted_app / "Contents/Info.plist"
            if not mounted_info.is_file():
                raise FileNotFoundError("Mounted App is missing Contents/Info.plist")
            metadata = mounted_app / "Contents/Resources/Metadata.appintents/extract.actionsdata"
            if not metadata.is_file():
                raise FileNotFoundError("Mounted App is missing extracted App Intents metadata")
            actions = json.loads(metadata.read_text(encoding="utf-8"))
            expected_actions = {"PaneSketchPreviewLayoutIntent", "PaneSketchPreviewWorkspaceIntent"}
            if expected_actions - actions.get("actions", {}).keys():
                raise ValueError("Mounted App Intents metadata is incomplete")
        finally:
            if attached or os.path.ismount(mountpoint):
                subprocess.run(
                    ["hdiutil", "detach", "-quiet", str(mountpoint)], cwd=ROOT,
                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    timeout=60, check=True)

    return {
        "dmg_sha256": sha256_file(dmg),
        "dmg_app_bundle_sha256": mounted_app_sha256,
        "dmg_format": str(image_info["Format"]),
        "dmg_verified": "true",
        "hdiutil_verify_output": verify.stdout.strip().splitlines()[-1],
    }


def main() -> int:
    version = os.environ.get("PANESKETCH_VERSION", "1.0.0")
    if not APP.is_dir() or not MANIFEST.is_file():
        subprocess.run([sys.executable, str(ROOT / "scripts/package_app.py")], cwd=ROOT, check=True)
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if manifest.get("version") != version:
        raise ValueError("App bundle version does not match PANESKETCH_VERSION")
    if manifest.get("source_tree_sha256") != source_tree_identity():
        raise ValueError("App bundle was built from a different source tree. Rebuild it first.")
    current_app_sha256 = sha256_tree(APP)
    if manifest.get("artifacts", {}).get("app_bundle_sha256") != current_app_sha256:
        raise ValueError("App bundle does not match its build manifest. Rebuild it first.")

    signing_mode = manifest.get("signing", {}).get("mode", "unsigned")
    suffix = {"adhoc": "adhoc-local", "self-signed": "self-signed-local"}.get(signing_mode, "unsigned-local")
    dmg = RELEASES / f"PaneSketch-{version}-{suffix}.dmg"
    with tempfile.TemporaryDirectory(prefix="panesketch-dmg-stage-") as temporary:
        staging = pathlib.Path(temporary)
        # Sparkle.framework relies on version and XPC symlinks. Preserve them in the
        # disk image instead of dereferencing them into a different bundle tree.
        shutil.copytree(APP, staging / APP.name, symlinks=True)
        (staging / "Applications").symlink_to("/Applications")
        if dmg.exists():
            dmg.unlink()
        source_tree_before = source_tree_identity()
        subprocess.run(
            ["hdiutil", "create", "-volname", "PaneSketch", "-srcfolder", str(staging),
             "-format", "UDZO", "-ov", str(dmg)],
            cwd=ROOT, timeout=180, check=True)
        source_tree_after = source_tree_identity()
        if source_tree_after != source_tree_before:
            raise RuntimeError("Project inputs changed while the DMG was being built")

    mounted = validate_dmg(dmg, current_app_sha256)
    checksum = mounted["dmg_sha256"]
    (RELEASES / "checksums.sha256").write_text(
        f"{checksum}  {dmg.name}\n", encoding="utf-8")
    manifest.setdefault("artifacts", {}).update(
        {
            "dmg_name": dmg.name,
            "dmg_sha256": checksum,
            "dmg_app_bundle_sha256": current_app_sha256,
            "dmg_format": mounted["dmg_format"],
            "dmg_contents_verified": True,
        })
    temporary_manifest = MANIFEST.with_suffix(".json.tmp")
    temporary_manifest.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    temporary_manifest.replace(MANIFEST)
    print(f"Created and verified {signing_mode} local disk image {dmg}")
    print(f"DMG SHA-256 {checksum}")
    print(f"Mounted App bundle SHA-256 {current_app_sha256}")
    print("Signing, notarization and Gatekeeper acceptance remain unverified.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError, RuntimeError) as error:
        print(f"DMG packaging failed: {error}", file=sys.stderr)
        raise SystemExit(1)

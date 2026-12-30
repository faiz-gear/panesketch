#!/usr/bin/env python3
from __future__ import annotations
import datetime as dt
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import urllib.parse
import base64
from verification_support import path_tree_digest, tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]
RELEASES = ROOT / "artifacts" / "release"
APP = RELEASES / "PaneSketch.app"
PACKAGE_SCRATCH = ROOT / ".build" / "PaneSketchPackaging"


def run(command: list[str]) -> None:
    print("$ " + " ".join(command), flush=True)
    subprocess.run(command, cwd=ROOT, check=True)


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


def build_app_intents_metadata(resources: pathlib.Path) -> dict[str, object]:
    metadata_root = ROOT / ".build" / "PaneSketchAppIntentsMetadata"
    processor_output = metadata_root / "PaneSketchApp.appintents"
    source_list = metadata_root / "sources.list"
    const_values_list = metadata_root / "const-values.list"
    metadata_root.mkdir(parents=True, exist_ok=True)

    sources = sorted((ROOT / "Sources/PaneSketchApp").rglob("*.swift"))
    if not sources:
        raise FileNotFoundError("PaneSketchApp Swift sources are missing")
    source_list.write_text("".join(f"{path}\n" for path in sources), encoding="utf-8")

    const_values = sorted(PACKAGE_SCRATCH.rglob("PaneSketchDesktop-primary.swiftconstvalues"))
    if len(const_values) != 1:
        raise FileNotFoundError(
            f"Expected one constant-values file from the isolated Release build, found {len(const_values)}")
    const_values_data = json.loads(const_values[0].read_text(encoding="utf-8"))
    intent_types = {"PaneSketchApp.PaneSketchPreviewLayoutIntent",
                    "PaneSketchApp.PaneSketchPreviewWorkspaceIntent"}
    present_types = {item.get("typeName") for item in const_values_data}
    if not intent_types <= present_types:
        raise RuntimeError("Release constant-values data is missing the App Intents types")
    strings_data = const_values[0].parent / "PaneSketchShortcuts.stringsdata"
    if not strings_data.is_file():
        raise FileNotFoundError("App Intents localization data is missing from the Release build")
    const_values_list.write_text(f"{const_values[0]}\n", encoding="utf-8")

    if processor_output.exists():
        shutil.rmtree(processor_output)
    xcode_version = subprocess.check_output(["xcodebuild", "-version"], cwd=ROOT, text=True)
    build_version = next(
        (line.split()[-1] for line in xcode_version.splitlines() if line.startswith("Build version ")),
        None,
    )
    if not build_version:
        raise RuntimeError("Could not determine the installed Xcode build version")
    toolchain = pathlib.Path(
        subprocess.check_output(["xcode-select", "-p"], cwd=ROOT, text=True).strip()
    ) / "Toolchains/XcodeDefault.xctoolchain"
    sdk_root = pathlib.Path(
        subprocess.check_output(
            ["xcrun", "--show-sdk-path", "--sdk", "macosx"], cwd=ROOT, text=True
        ).strip()
    )
    architecture = subprocess.check_output(["uname", "-m"], cwd=ROOT, text=True).strip()
    run(
        [
            "xcrun", "appintentsmetadataprocessor",
            "--output", str(processor_output),
            "--toolchain-dir", str(toolchain),
            "--module-name", "PaneSketchApp",
            "--sdk-root", str(sdk_root),
            "--xcode-version", build_version,
            "--platform-family", "macOS",
            "--deployment-target", "15.0",
            "--target-triple", f"{architecture}-apple-macos15.0",
            "--source-file-list", str(source_list),
            "--swift-const-vals-list", str(const_values_list),
            "--stringsdata-file", str(strings_data),
            "--deployment-aware-processing", "--force",
        ]
    )
    metadata = processor_output / "Metadata.appintents"
    actions_path = metadata / "extract.actionsdata"
    actions_data = json.loads(actions_path.read_text(encoding="utf-8"))
    expected_intents = {"PaneSketchPreviewLayoutIntent", "PaneSketchPreviewWorkspaceIntent"}
    if expected_intents - actions_data.get("actions", {}).keys():
        raise RuntimeError("App Intents metadata is missing one or more preview actions")
    shortcuts = actions_data.get("autoShortcuts", [])
    shortcuts_by_action = {item.get("actionIdentifier"): item for item in shortcuts}
    if set(shortcuts_by_action) != expected_intents:
        raise RuntimeError("App Intents metadata does not map shortcuts to both preview actions")
    expected_phrases = {
        "PaneSketchPreviewLayoutIntent": {
            "Preview a layout in ${applicationName}", "在 ${applicationName} 中预览布局",
        },
        "PaneSketchPreviewWorkspaceIntent": {
            "Preview a workspace in ${applicationName}", "在 ${applicationName} 中预览工作区",
        },
    }

    for identifier, required in expected_phrases.items():
        actual = {
            phrase.get("key")
            for phrase in shortcuts_by_action[identifier].get("phraseTemplates", [])
        }
        if not required <= actual:
            raise RuntimeError(f"App Shortcut phrases are incomplete for {identifier}")
    if len(shortcuts) != 2:
        raise RuntimeError("App Intents metadata is missing one or more App Shortcuts")
    destination = resources / "Metadata.appintents"
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(metadata, destination)
    return {
        "intent_ids": sorted(expected_intents),
        "shortcuts_count": 2,
        "phrase_templates_verified": 4,
        "metadata_sha256": sha256_tree(destination),
    }


def sparkle_configuration() -> tuple[str | None, str | None]:
    feed_url = os.environ.get("PANESKETCH_SPARKLE_FEED_URL")
    public_key = os.environ.get("PANESKETCH_SPARKLE_PUBLIC_ED_KEY")
    if (feed_url is None) != (public_key is None):
        raise ValueError("Sparkle requires both PANESKETCH_SPARKLE_FEED_URL and PANESKETCH_SPARKLE_PUBLIC_ED_KEY")
    if feed_url is None:
        return None, None
    parsed = urllib.parse.urlsplit(feed_url)
    try:
        key_bytes = base64.b64decode(public_key or "", validate=True)
    except (ValueError, base64.binascii.Error) as error:
        raise ValueError("Sparkle public EdDSA key must be valid Base64") from error
    if (
        parsed.scheme.lower() != "https" or not parsed.hostname or parsed.username
        or parsed.password or parsed.fragment or len(key_bytes) != 32
    ):
        raise ValueError("Sparkle feed must be an HTTPS URL without credentials or fragment and the EdDSA key must decode to 32 bytes")
    return feed_url, public_key


def sparkle_bundle_configuration_error(
    info: dict[str, object], configured: object,
) -> str | None:
    has_feed = "SUFeedURL" in info
    has_public_key = "SUPublicEDKey" in info
    if has_feed != has_public_key:
        return "Sparkle bundle configuration must contain both SUFeedURL and SUPublicEDKey"
    if type(configured) is not bool or configured != (has_feed and has_public_key):
        return "Sparkle manifest configuration status disagrees with the App Info.plist"
    if configured and info.get("SURequireSignedFeed") is not True:
        return "configured Sparkle feeds must require signed appcast metadata"
    if configured and info.get("SURequireFeedBundleIdentifier") is not True:
        return "configured Sparkle feeds must require a matching app bundle identifier"
    return None


def embed_sparkle_framework(binary_directory: pathlib.Path, frameworks: pathlib.Path) -> dict[str, str]:
    scratch_root = binary_directory.parents[2]
    source = binary_directory / "Sparkle.framework"
    if not source.is_dir():
        raise FileNotFoundError(f"Expected resolved Sparkle macOS framework at {source}")
    destination = frameworks / "Sparkle.framework"
    run(["ditto", str(source), str(destination)])
    if not (destination / "Versions/Current").is_symlink() or not (destination / "Sparkle").is_symlink():
        raise RuntimeError("Sparkle framework version symlink was not preserved during embedding")
    if not (destination / "XPCServices").is_symlink():
        raise RuntimeError("Sparkle framework XPC service symlink was not preserved during embedding")
    run(["codesign", "--verify", "--strict", "--deep", str(destination)])
    framework_sha256 = sha256_tree(destination)
    license_source = scratch_root / "checkouts/Sparkle/LICENSE"
    if not license_source.is_file():
        raise FileNotFoundError("Resolved Sparkle MIT license is missing")
    notices = destination.parent.parent / "Resources/ThirdPartyNotices"
    notices.mkdir(parents=True, exist_ok=True)
    shutil.copy2(license_source, notices / "Sparkle-LICENSE.txt")
    return {"version": "2.11.0", "framework_sha256": framework_sha256}


def sign_application_bundle(app: pathlib.Path, mode: str) -> dict[str, object]:
    if mode == "unsigned":
        return {"signed": False, "mode": "unsigned", "verification": "NOT_RUN"}
    if mode == "adhoc":
        run(["codesign", "--force", "--deep", "--sign", "-", "--timestamp=none", str(app)])
        identity = "-"
    elif mode == "self-signed":
        identity = os.environ.get("PANESKETCH_SIGNING_IDENTITY", "").strip().upper()
        keychain = pathlib.Path(os.environ.get("PANESKETCH_SIGNING_KEYCHAIN", ""))
        certificate = pathlib.Path(os.environ.get("PANESKETCH_SIGNING_CERTIFICATE", ""))
        if not re.fullmatch(r"[0-9A-F]{40}", identity):
            raise ValueError("self-signed mode requires a 40-character signing certificate fingerprint")
        if not keychain.is_file() or not certificate.is_file():
            raise ValueError("self-signed mode requires its temporary keychain and public certificate")
        fingerprint_text = subprocess.check_output(
            ["openssl", "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1"],
            cwd=ROOT, text=True,
        ).strip()
        certificate_fingerprint = fingerprint_text.rsplit("=", 1)[-1].replace(":", "").upper()
        if certificate_fingerprint != identity:
            raise ValueError("signing identity does not match the supplied public certificate")
        run([
            "codesign", "--force", "--deep", "--sign", identity,
            "--keychain", str(keychain), "--timestamp=none", str(app),
        ])
    else:
        raise ValueError("PANESKETCH_SIGN_MODE must be unsigned, adhoc, or self-signed")
    run(["codesign", "--verify", "--strict", "--deep", str(app)])
    details = subprocess.check_output(
        ["codesign", "--display", "--verbose=4", str(app)],
        cwd=ROOT, text=True, stderr=subprocess.STDOUT,
    )
    if mode == "adhoc" and "Signature=adhoc" not in details:
        raise RuntimeError("The requested local App signature is not an ad-hoc signature")
    if mode == "self-signed" and ("Signature=adhoc" in details or "Authority=PaneSketch Local Release" not in details):
        raise RuntimeError("The requested local App signature is not from the PaneSketch self-signed identity")
    result: dict[str, object] = {
        "signed": True,
        "mode": mode,
        "verification": "PASS",
        "signature_details": details.strip(),
    }
    if mode == "self-signed":
        certificate = pathlib.Path(os.environ["PANESKETCH_SIGNING_CERTIFICATE"])
        result.update({
            "identity_sha1": identity,
            "certificate_sha256": sha256_file(certificate),
            "certificate_file": "PaneSketch-Local-Signing-Certificate.pem",
            "trust": "self-signed-untrusted-by-default",
        })
    return result


def main() -> int:
    version = os.environ.get("PANESKETCH_VERSION", "1.0.0")
    signing_mode = os.environ.get("PANESKETCH_SIGN_MODE", "unsigned").strip().lower()
    source_tree_before = source_tree_identity()
    sparkle_feed_url, sparkle_public_key = sparkle_configuration()
    if PACKAGE_SCRATCH.exists():
        shutil.rmtree(PACKAGE_SCRATCH)
    run([
        "swift", "build", "-c", "release", "--scratch-path",
        str(PACKAGE_SCRATCH), "-Xswiftc", "-warnings-as-errors",
    ])
    binary_directory = pathlib.Path(subprocess.check_output(
        ["swift", "build", "-c", "release", "--scratch-path",
         str(PACKAGE_SCRATCH), "--show-bin-path"], cwd=ROOT, text=True
    ).strip())
    if APP.exists():
        shutil.rmtree(APP)
    contents = APP / "Contents"
    macos, resources, helpers, frameworks = (contents / item for item in ("MacOS", "Resources", "Helpers", "Frameworks"))
    for directory in (macos, resources, helpers, frameworks):
        directory.mkdir(parents=True, exist_ok=True)
    shutil.copy2(binary_directory / "PaneSketchDesktop", macos / "PaneSketch")
    (macos / "PaneSketch").chmod(0o755)
    for name in ("PaneSketch_PaneSketchApp.bundle", "PaneSketch_PaneSketchPresentation.bundle", "PaneSketch_PaneSketchCLI.bundle"):
        bundle = binary_directory / name
        if not bundle.is_dir():
            raise FileNotFoundError(f"Missing SwiftPM resource bundle {bundle}")
        shutil.copytree(bundle, resources / name)
    app_intents_metadata = build_app_intents_metadata(resources)
    sparkle_metadata = embed_sparkle_framework(binary_directory, frameworks)
    shutil.copy2(binary_directory / "PaneSketchCLI", helpers / "panesketch")
    (helpers / "panesketch").chmod(0o755)
    shutil.copytree(binary_directory / "PaneSketch_PaneSketchCLI.bundle", helpers / "PaneSketch_PaneSketchCLI.bundle")

    icon_png = ROOT / ".build" / "PaneSketchIcon.png"
    iconset = ROOT / ".build" / "PaneSketch.iconset"
    if iconset.exists():
        shutil.rmtree(iconset)
    iconset.mkdir(parents=True)
    run(["swift", str(ROOT / "scripts" / "make_app_icon.swift"), str(icon_png)])
    for pixels in (16, 32, 64, 128, 256, 512):
        for scale in (1, 2):
            size = pixels * scale
            suffix = "@2x" if scale == 2 else ""
            output = iconset / f"icon_{pixels}x{pixels}{suffix}.png"
            run(["sips", "-z", str(size), str(size), str(icon_png), "--out", str(output)])
    run(["iconutil", "-c", "icns", str(iconset), "-o", str(resources / "PaneSketch.icns")])

    info = {
        "CFBundleDevelopmentRegion": "en", "CFBundleDisplayName": "PaneSketch",
        "CFBundleExecutable": "PaneSketch", "CFBundleIconFile": "PaneSketch.icns",
        "CFBundleIdentifier": "dev.panesketch.PaneSketch", "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "PaneSketch", "CFBundlePackageType": "APPL",
        "CFBundleURLTypes": [{
            "CFBundleURLName": "dev.panesketch.PaneSketch",
            "CFBundleURLSchemes": ["panesketch"],
        }],
        "CFBundleShortVersionString": version, "CFBundleVersion": version,
        "LSMinimumSystemVersion": "15.0", "LSUIElement": True,
        "SUEnableAutomaticChecks": False,
        "NSInputMonitoringUsageDescription": (
            "PaneSketch reads global keyboard events only after you enable keyboard controls "
            "for the snap selector. Events are never intercepted or recorded."
        ),
        "NSHighResolutionCapable": True, "NSHumanReadableCopyright": "MIT License",
    }
    if sparkle_feed_url is not None and sparkle_public_key is not None:
        info.update({
            "SUFeedURL": sparkle_feed_url,
            "SUPublicEDKey": sparkle_public_key,
            "SURequireSignedFeed": True,
            "SURequireFeedBundleIdentifier": True,
        })
    for locale in ("en", "zh-Hans"):
        localized_folder = f"{locale}.lproj"
        source = ROOT / "Sources/PaneSketchApp/Resources" / localized_folder / "InfoPlist.strings"
        localized_destination = resources / localized_folder / "InfoPlist.strings"
        localized_destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, localized_destination)
    with (contents / "Info.plist").open("wb") as handle:
        plistlib.dump(info, handle, fmt=plistlib.FMT_XML, sort_keys=True)
    source_tree_after = source_tree_identity()
    if source_tree_after != source_tree_before:
        raise RuntimeError("Project inputs changed while the App bundle was being built")
    signing = sign_application_bundle(APP, signing_mode)
    sparkle_metadata["framework_sha256"] = sha256_tree(frameworks / "Sparkle.framework")
    manifest = {
        "version": version, "created_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "git_revision": subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT,
            text=True, capture_output=True, check=False).stdout.strip() or "uncommitted-tree",
        "signed": signing["signed"], "notarized": False,
        "signing": signing,
        "architecture": subprocess.check_output(["uname", "-m"], text=True).strip(),
        "app_intents_metadata": app_intents_metadata,
        "sparkle": {**sparkle_metadata, "configured": sparkle_feed_url is not None},
        "build_configuration": "Release",
        "source_tree_sha256": source_tree_before,
        "artifacts": {
            "app_bundle_sha256": sha256_tree(APP),
            "app_executable_sha256": sha256_file(macos / "PaneSketch"),
        },
    }
    RELEASES.mkdir(parents=True, exist_ok=True)
    (RELEASES / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Created {signing_mode} local app bundle {APP}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError, RuntimeError, ValueError) as error:
        print(f"App packaging failed: {error}", file=sys.stderr)
        raise SystemExit(1)

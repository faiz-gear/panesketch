#!/usr/bin/env python3
from __future__ import annotations
import json
import argparse
import pathlib
import os
import plistlib
import subprocess
import sys

from package_dmg import sha256_file, sha256_tree, source_tree_identity, validate_dmg
from package_app import sparkle_bundle_configuration_error
from criterion_report import write_criterion_results
from release_materials_validator import (
    validate_cask_template_text, validate_ci_workflow_text, validate_packaged_json_shapes,
    validate_release_documents,
)
from verification_support import artifact_manifest
from external_release_evidence import (
    EXTERNAL_CRITERION_IDS, copy_external_release_input, validate_candidate_manifest,
    validate_external_criteria,
)

ROOT = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--local-only", action="store_true")
parser.add_argument(
    "--external-evidence-dir",
    default=os.environ.get("PANESKETCH_EXTERNAL_RELEASE_EVIDENCE_DIR"),
    help="directory containing external-release-evidence.json and its referenced raw evidence",
)
args = parser.parse_args()
required = [
    ".github/workflows/ci.yml", "README.md", "README.zh-Hans.md", "LICENSE",
    "docs/ARCHITECTURE.md", "docs/CONTRIBUTING.md", "docs/ROADMAP.md", "docs/DEPENDENCIES.md",
    "distribution/homebrew/panesketch.rb.template", "distribution/SIGNING.md",
    "distribution/SPARKLE.md", "docs/release-notes-v1.0-candidate.md",
    "docs/RELEASE_EVIDENCE.md", "docs/RELEASE_EVIDENCE.zh-Hans.md",
    "scripts/package_app.py", "scripts/package_dmg.py",
]
missing = [path for path in required if not (ROOT / path).is_file()]
if missing:
    print("FAIL: required local release material is missing: " + ", ".join(missing))
    raise SystemExit(1)
version = os.environ.get("PANESKETCH_VERSION", "1.0.0")
cask_draft = (ROOT / "distribution/homebrew/panesketch.rb.template").read_text(encoding="utf-8")
workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
english_readme = (ROOT / "README.md").read_text(encoding="utf-8")
chinese_readme = (ROOT / "README.zh-Hans.md").read_text(encoding="utf-8")
release_notes = (ROOT / "docs/release-notes-v1.0-candidate.md").read_text(encoding="utf-8")
material_errors = [
    *validate_ci_workflow_text(workflow),
    *validate_cask_template_text(cask_draft, version),
    *validate_release_documents(english_readme, chinese_readme, release_notes, version),
]
if material_errors:
    print("FAIL: release materials do not satisfy their structural contract:")
    for error in material_errors:
        print(f"- {error}")
    raise SystemExit(1)
evidence_directory = pathlib.Path(os.environ.get("PANESKETCH_EVIDENCE_DIR", ROOT / "artifacts/release-check"))
evidence_directory.mkdir(parents=True, exist_ok=True)
material_validation_path = evidence_directory / "release-materials-validation.json"
material_validation_path.write_text(json.dumps({
    "record_type": "release-material-structural-validation",
    "schema_version": 1,
    "source_tree_sha256": source_tree_identity(),
    "status": "PASS",
    "version": version,
    "checks": {
        "workflow_structure": "PASS",
        "cask_template_syntax_and_fields": "PASS",
        "bilingual_release_documents": "PASS",
    },
}, indent=2) + "\n", encoding="utf-8")
print("Checking the local App and DMG candidate...")
app = ROOT / "artifacts/release/PaneSketch.app"
manifest_path = ROOT / "artifacts/release/build-manifest.json"
signing_mode = os.environ.get("PANESKETCH_SIGN_MODE", "unsigned").strip().lower()
suffix = {"adhoc": "adhoc-local", "self-signed": "self-signed-local"}.get(signing_mode, "unsigned-local")
dmg = ROOT / f"artifacts/release/PaneSketch-{version}-{suffix}.dmg"
reusable_package = False
try:
    existing_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    existing_artifacts = existing_manifest.get("artifacts") if isinstance(existing_manifest, dict) else None
    signing_mode = os.environ.get(
        "PANESKETCH_SIGN_MODE", existing_manifest.get("signing", {}).get("mode", "unsigned"),
    ).strip().lower()
    suffix = {"adhoc": "adhoc-local", "self-signed": "self-signed-local"}.get(signing_mode, "unsigned-local")
    dmg = ROOT / f"artifacts/release/PaneSketch-{version}-{suffix}.dmg"
    executable = app / "Contents/MacOS/PaneSketch"
    reusable_package = (
        isinstance(existing_artifacts, dict)
        and existing_manifest.get("version") == version
        and existing_manifest.get("source_tree_sha256") == source_tree_identity()
        and app.is_dir() and executable.is_file() and dmg.is_file()
        and existing_artifacts.get("app_bundle_sha256") == sha256_tree(app)
        and existing_artifacts.get("app_executable_sha256") == sha256_file(executable)
        and existing_artifacts.get("dmg_sha256") == sha256_file(dmg)
    )
    if reusable_package:
        validate_dmg(dmg, existing_artifacts["app_bundle_sha256"])
except (OSError, UnicodeDecodeError, json.JSONDecodeError, KeyError, TypeError, ValueError, subprocess.CalledProcessError):
    reusable_package = False
if reusable_package:
    print("Reusing the current source-bound local candidate and validating its DMG.")
else:
    print("Rebuilding the local candidate because no matching verified package is available.")
    package_target = "self-signed-dmg" if signing_mode == "self-signed" else "dmg"
    result = subprocess.run(["make", package_target], cwd=ROOT)
    if result.returncode:
        print(f"FAIL: make dmg returned {result.returncode}")
        raise SystemExit(result.returncode)
    manifest_after_rebuild = json.loads(manifest_path.read_text(encoding="utf-8"))
    signing_mode = manifest_after_rebuild.get("signing", {}).get("mode", "unsigned")
    suffix = {"adhoc": "adhoc-local", "self-signed": "self-signed-local"}.get(signing_mode, "unsigned-local")
    dmg = ROOT / f"artifacts/release/PaneSketch-{version}-{suffix}.dmg"
if not app.is_dir() or not (app / "Contents/Info.plist").is_file() or not dmg.is_file():
    print("FAIL: local app bundle or DMG is incomplete")
    raise SystemExit(1)
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
signing_mode = manifest.get("signing", {}).get("mode", "unsigned")
suffix = {"adhoc": "adhoc-local", "self-signed": "self-signed-local"}.get(signing_mode, "unsigned-local")
dmg = ROOT / f"artifacts/release/PaneSketch-{version}-{suffix}.dmg"
if manifest_shape_errors := validate_packaged_json_shapes(
    manifest, {"actions": {}, "autoShortcuts": []}
):
    print("FAIL: " + "; ".join(manifest_shape_errors))
    raise SystemExit(1)
if manifest.get("version") != version:
    print("FAIL: packaged App version does not match PANESKETCH_VERSION")
    raise SystemExit(1)
if manifest.get("source_tree_sha256") != source_tree_identity():
    print("FAIL: package manifest is bound to a different source tree")
    raise SystemExit(1)
artifacts = manifest["artifacts"]
app_sha256 = sha256_tree(app)
executable_sha256 = sha256_file(app / "Contents/MacOS/PaneSketch")
if artifacts.get("app_bundle_sha256") != app_sha256:
    print("FAIL: App bundle SHA-256 does not match its manifest")
    raise SystemExit(1)
if artifacts.get("app_executable_sha256") != executable_sha256:
    print("FAIL: App executable SHA-256 does not match its manifest")
    raise SystemExit(1)
checksum_lines = (ROOT / "artifacts/release/checksums.sha256").read_text(encoding="utf-8").splitlines()
expected_assets = {dmg.name: sha256_file(dmg)}
for name_key, digest_key in (("app_archive_name", "app_archive_sha256"),
                             ("signing_certificate_name", "signing_certificate_sha256")):
    name = artifacts.get(name_key)
    digest = artifacts.get(digest_key)
    if name is not None or digest is not None:
        if not isinstance(name, str) or not isinstance(digest, str):
            print(f"FAIL: release asset metadata is incomplete for {name_key}")
            raise SystemExit(1)
        asset = ROOT / "artifacts/release" / name
        if not asset.is_file() or sha256_file(asset) != digest:
            print(f"FAIL: release asset hash does not match its manifest: {name}")
            raise SystemExit(1)
        expected_assets[name] = digest
expected_checksum_lines = [f"{expected_assets[name]}  {name}" for name in sorted(expected_assets)]
if checksum_lines != expected_checksum_lines:
    print("FAIL: checksums.sha256 does not match the packaged release assets")
    raise SystemExit(1)
disk_image = validate_dmg(dmg, app_sha256)
if artifacts.get("dmg_sha256") != disk_image["dmg_sha256"]:
    print("FAIL: DMG SHA-256 does not match its build manifest")
    raise SystemExit(1)
if artifacts.get("dmg_app_bundle_sha256") != app_sha256:
    print("FAIL: manifest does not bind the DMG to this App bundle")
    raise SystemExit(1)
if artifacts.get("dmg_format") != disk_image["dmg_format"] or disk_image["dmg_format"] != "UDZO":
    print("FAIL: DMG format does not match the manifest")
    raise SystemExit(1)
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
if info.get("LSMinimumSystemVersion") != "15.0" or "panesketch" not in str(
    info.get("CFBundleURLTypes", [])
):
    print("FAIL: packaged app metadata does not declare the expected platform and URL scheme")
    raise SystemExit(1)
actions_path = app / "Contents/Resources/Metadata.appintents/extract.actionsdata"
try:
    actions_data = json.loads(actions_path.read_text(encoding="utf-8"))
except (OSError, json.JSONDecodeError) as error:
    print(f"FAIL: packaged App Intents metadata is missing or invalid: {error}")
    raise SystemExit(1)
expected_intents = {"PaneSketchPreviewLayoutIntent", "PaneSketchPreviewWorkspaceIntent"}
if (validate_packaged_json_shapes(manifest, actions_data)
        or expected_intents - actions_data["actions"].keys()
        or len(actions_data["autoShortcuts"]) != 2):
    print("FAIL: packaged App Intents metadata is incomplete")
    raise SystemExit(1)
if not artifacts.get("dmg_contents_verified"):
    print("FAIL: manifest does not record DMG content verification")
    raise SystemExit(1)
if signing_mode in {"adhoc", "self-signed"}:
    signature = subprocess.run(
        ["codesign", "--verify", "--strict", "--deep", str(app)], cwd=ROOT,
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False,
    )
    if signature.returncode != 0 or manifest.get("signed") is not True:
        print(f"FAIL: local {signing_mode} signature verification failed")
        raise SystemExit(1)
    if signing_mode == "self-signed":
        signing = manifest.get("signing", {})
        certificate = ROOT / "artifacts/release/PaneSketch-Local-Signing-Certificate.pem"
        if not certificate.is_file() or sha256_file(certificate) != signing.get("certificate_sha256"):
            print("FAIL: local self-signed public certificate does not match its build manifest")
            raise SystemExit(1)
        fingerprint_text = subprocess.check_output(
            ["openssl", "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1"],
            cwd=ROOT, text=True,
        ).strip()
        fingerprint = fingerprint_text.rsplit("=", 1)[-1].replace(":", "").upper()
        details = subprocess.check_output(
            ["codesign", "--display", "--verbose=4", str(app)],
            cwd=ROOT, text=True, stderr=subprocess.STDOUT,
        )
        if fingerprint != signing.get("identity_sha1") or "Authority=PaneSketch Local Release" not in details:
            print("FAIL: App signature identity does not match the published self-signed certificate")
            raise SystemExit(1)
elif signing_mode != "unsigned":
    print("FAIL: App uses an unrecognized signing mode")
    raise SystemExit(1)
sparkle = manifest["sparkle"]
framework = app / "Contents/Frameworks/Sparkle.framework"
if sparkle.get("version") != "2.11.0" or not framework.is_dir():
    print("FAIL: packaged Sparkle 2.11.0 framework is missing")
    raise SystemExit(1)
if sha256_tree(framework) != sparkle.get("framework_sha256"):
    print("FAIL: embedded Sparkle framework hash differs from the build manifest")
    raise SystemExit(1)
if not (app / "Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt").is_file():
    print("FAIL: Sparkle MIT license notice is missing")
    raise SystemExit(1)
try:
    app_dependencies = subprocess.check_output(
        ["otool", "-L", str(app / "Contents/MacOS/PaneSketch")], text=True)
    app_load_commands = subprocess.check_output(
        ["otool", "-l", str(app / "Contents/MacOS/PaneSketch")], text=True)
    cli_dependencies = subprocess.check_output(
        ["otool", "-L", str(app / "Contents/Helpers/panesketch")], text=True)
except subprocess.CalledProcessError as error:
    print(f"FAIL: could not inspect packaged executable load commands: {error}")
    raise SystemExit(1)
if "@rpath/Sparkle.framework/Versions/B/Sparkle" not in app_dependencies:
    print("FAIL: desktop executable does not declare the embedded Sparkle framework")
    raise SystemExit(1)
if "@executable_path/../Frameworks" not in app_load_commands:
    print("FAIL: desktop executable lacks the required Frameworks runpath")
    raise SystemExit(1)
if "Sparkle.framework" in cli_dependencies:
    print("FAIL: CLI helper unexpectedly depends on Sparkle")
    raise SystemExit(1)
sparkle_configuration_error = sparkle_bundle_configuration_error(
    info, sparkle.get("configured"))
if sparkle_configuration_error:
    print("FAIL: " + sparkle_configuration_error)
    raise SystemExit(1)
if info.get("SUEnableAutomaticChecks") is not False:
    print("FAIL: Sparkle automatic checks do not default to off")
    raise SystemExit(1)
print("Sparkle bundle settings are consistent; configured feeds require signed metadata and a matching app bundle identifier.")
print(f"Local App bundle and read-only mounted DMG passed: {app.relative_to(ROOT)} and {dmg.relative_to(ROOT)}")
print(f"App bundle SHA-256 {app_sha256}; executable SHA-256 {executable_sha256}")
print(f"DMG SHA-256 {disk_image['dmg_sha256']}; format {disk_image['dmg_format']}")
print("Mounted DMG App matches the App bundle and contains both App Intents")
candidate_manifest = {
    "record_type": "panesketch-release-candidate-artifacts",
    "schema_version": 1,
    "source_tree_sha256": source_tree_identity(),
    "version": version,
    "app_build_sha256": executable_sha256,
    "app_bundle_sha256": app_sha256,
    "dmg_sha256": disk_image["dmg_sha256"],
    "signed": manifest.get("signed") is True,
    "notarized": manifest.get("notarized") is True,
    "update_feed_configured": sparkle.get("configured") is True,
}
if not validate_candidate_manifest(candidate_manifest, candidate_manifest["source_tree_sha256"]):
    print("FAIL: candidate artifact manifest does not satisfy the v1.0.0 identity contract")
    raise SystemExit(1)
(evidence_directory / "candidate-artifact-manifest.json").write_text(
    json.dumps(candidate_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")

external_statuses = {criterion_id: "BLOCKED" for criterion_id in EXTERNAL_CRITERION_IDS}
if args.external_evidence_dir and not args.local_only:
    try:
        copied_report = copy_external_release_input(
            pathlib.Path(args.external_evidence_dir), evidence_directory, project_root=ROOT,
        )
        run_artifacts = {}
        evidence_prefix = evidence_directory.resolve().relative_to(ROOT.resolve()).as_posix()
        for entry in artifact_manifest(evidence_directory):
            root_relative = (pathlib.PurePosixPath(evidence_prefix) / entry["path"]).as_posix()
            run_artifacts[root_relative] = {**entry, "path": root_relative}
        external_statuses = validate_external_criteria(
            copied_report,
            expected_tree=candidate_manifest["source_tree_sha256"],
            candidate_manifest=candidate_manifest, report_directory=evidence_directory,
            verified_artifacts=run_artifacts, project_root=ROOT,
        )
    except (OSError, ValueError, UnicodeDecodeError, json.JSONDecodeError, TypeError) as error:
        print(f"FAIL: supplied external release evidence is invalid: {error}")
        external_statuses = {criterion_id: "FAIL" for criterion_id in EXTERNAL_CRITERION_IDS}
else:
    if not args.local_only:
        print("External release evidence was not supplied. Real and formal criteria remain BLOCKED.")

if args.local_only:
    write_criterion_results({
        "M8.local.ci-release-scripts-and-docs": "PASS",
        "M8.local.reproducible-app-and-dmg": "PASS",
        "M8.local.update-preparation-and-cask-draft": "PASS",
        "M8.local.versioned-release-materials": "PASS",
        "V09.local.app-bundle-build-and-manifest": "PASS",
        "V09.local.dmg-readonly-validation": "PASS",
        "V09.local.ci-and-cask-consistency": "PASS",
        "V09.local.install-docs-and-release-notes": "PASS",
    })
    print("PASS: local app bundle, DMG, manifests and release materials are reproducible.")
    raise SystemExit(0)
write_criterion_results(external_statuses)
if "FAIL" in external_statuses.values():
    print("FAIL: supplied external release criteria did not all pass: "
          + ", ".join(f"{key}={value}" for key, value in sorted(external_statuses.items())))
    raise SystemExit(1)
if "BLOCKED" in external_statuses.values():
    print("BLOCKED: supplied external release criteria remain blocked: "
          + ", ".join(f"{key}={value}" for key, value in sorted(external_statuses.items())))
    raise SystemExit(10)
if "NOT_RUN" in external_statuses.values():
    print("NOT_RUN: supplied external release criteria are incomplete: "
          + ", ".join(f"{key}={value}" for key, value in sorted(external_statuses.items())))
    raise SystemExit(11)
print("PASS: local and supplied external release evidence passed strict candidate-bound validation.")
raise SystemExit(0)

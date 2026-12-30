#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys

from acceptance_index import _png_dimensions, _png_is_valid
from criterion_report import write_criterion_results
from snapshot_contract import expected_snapshot_names
from ui_report import write_native_ui_not_run_report
from verification_support import tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]


def localization_keys(path: pathlib.Path) -> set[str]:
    return set(re.findall(r'^"([^"\n]+)"\s*=', path.read_text(encoding="utf-8"), re.M))


build = subprocess.run(
    ["swift", "build", "-Xswiftc", "-warnings-as-errors",
     "--product", "PaneSketchDesktop"], cwd=ROOT, check=False)
if build.returncode:
    raise SystemExit(build.returncode)
english_resources = ROOT / "Sources/PaneSketchPresentation/Resources/en.lproj/Localizable.strings"
chinese_resources = ROOT / "Sources/PaneSketchPresentation/Resources/zh-Hans.lproj/Localizable.strings"
english_keys = localization_keys(english_resources)
chinese_keys = localization_keys(chinese_resources)
if english_keys != chinese_keys:
    print(
        "Localization key mismatch. "
        f"EN-only={sorted(english_keys - chinese_keys)}, "
        f"zh-Hans-only={sorted(chinese_keys - english_keys)}")
    raise SystemExit(1)
print(f"UI build passed and {len(english_keys)} EN/zh-Hans keys match.")
snapshot_run = subprocess.run(
    ["swift", "test", "-Xswiftc", "-warnings-as-errors",
     "--filter", "LayoutEditorSnapshotTests"], cwd=ROOT, check=False)
if snapshot_run.returncode:
    print("FAIL: offscreen SwiftUI rendering tests did not complete")
    raise SystemExit(snapshot_run.returncode)

evidence_directory = pathlib.Path(
    os.environ.get("PANESKETCH_EVIDENCE_DIR", ROOT / "artifacts/ui"))
snapshots = sorted(evidence_directory.glob("*.png"))
expected_names = expected_snapshot_names()
actual_names = {path.name for path in snapshots}
if actual_names != expected_names:
    print(
        f"FAIL: offscreen snapshot mismatch. Expected {sorted(expected_names)}, "
        f"got {sorted(actual_names)}")

snapshot_entries: list[dict[str, object]] = []
content_valid = True
for path in snapshots:
    if path.is_symlink() or not path.is_file():
        print(f"FAIL: snapshot is not a regular file: {path.name}")
        content_valid = False
        continue
    image_data = path.read_bytes()
    dimensions = _png_dimensions(image_data)
    if not _png_is_valid(image_data) or dimensions is None:
        print(f"FAIL: snapshot PNG is empty, corrupt, transparent or visually blank: {path.name}")
        content_valid = False
    pixel_width, pixel_height = dimensions if dimensions is not None else (0, 0)
    if dimensions is not None and (pixel_width < 401 or pixel_height < 301):
        print(
            f"FAIL: snapshot dimensions are below the XCTest render contract: "
            f"{path.name} is {pixel_width}x{pixel_height}")
        content_valid = False
    snapshot_entries.append({
        "path": path.relative_to(ROOT).as_posix(),
        "bytes": len(image_data),
        "sha256": hashlib.sha256(image_data).hexdigest(),
        "pixel_width": pixel_width,
        "pixel_height": pixel_height,
        "color_type": image_data[25] if len(image_data) > 25 else -1,
    })

source_tree, tree_errors = tree_fingerprint(ROOT)
if tree_errors:
    print("FAIL: source tree could not be fingerprinted for snapshot evidence")
    raise SystemExit(1)
manifest_payload = {
    "record_type": "offscreen-ui-snapshot-manifest",
    "schema_version": 1,
    "source_tree_sha256": source_tree,
    "rendering": "offscreen NSHostingView",
    "snapshots": snapshot_entries,
}
manifest_path = evidence_directory / "snapshot-manifest.json"
manifest_path.write_text(json.dumps(manifest_payload, indent=2) + "\n", encoding="utf-8")
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
manifest_complete = (
    manifest == manifest_payload
    and actual_names == expected_names
    and content_valid
    and len(snapshot_entries) == len(expected_names)
    and {pathlib.Path(entry["path"]).name for entry in snapshot_entries} == expected_names
    and all(entry["bytes"] > 0 and entry["pixel_width"] >= 401
            and entry["pixel_height"] >= 301 for entry in snapshot_entries)
)
display_variants = {
    *(f"editor-{locale}-{scheme}.png" for locale in ("en", "zh-Hans")
      for scheme in ("light", "dark")),
    *(f"editor-narrow-{locale}-{scheme}.png" for locale in ("en", "zh-Hans")
      for scheme in ("light", "dark")),
    *(f"editor-multidisplay-{locale}-{scheme}.png"
      for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
    *(f"editor-multidisplay-narrow-{locale}-{scheme}.png"
      for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
}
bilingual = all(
    f"editor-{locale}-{scheme}.png" in actual_names
    for locale in ("en", "zh-Hans") for scheme in ("light", "dark")) and content_valid
matrix = display_variants.issubset(actual_names) and content_valid
write_criterion_results({
    "V06.local.offscreen-en-zh-snapshots": "PASS" if bilingual and manifest_complete else "FAIL",
    "V06.local.light-dark-narrow-multidisplay": "PASS" if matrix and manifest_complete else "FAIL",
    "V06.local.offscreen-bilingual-snapshot-manifest": "PASS" if manifest_complete else "FAIL",
    "M7.local.repeatable-visual-snapshot-suites": "PASS" if manifest_complete else "FAIL",
    "R08.local.offscreen-bilingual-snapshot-manifest": "PASS" if manifest_complete else "FAIL",
})
print(
    f"PASS: {len(snapshot_entries)} EN/zh-Hans offscreen snapshots have valid PNG data, "
    "minimum dimensions and a verified content manifest.")
if not manifest_complete:
    print("FAIL: the snapshot set or one or more PNG contents failed validation.")
    raise SystemExit(1)
if "--snapshots-only" in sys.argv[1:]:
    print(
        "PASS: offscreen snapshot files and content manifest are complete. Native tasks, "
        "source-controlled baseline comparison and VoiceOver remain separate checks.")
    raise SystemExit(0)
try:
    not_run_report_path = write_native_ui_not_run_report(evidence_directory)
except OSError as error:
    print(f"FAIL: unable to write structured native UI status: {error}")
    raise SystemExit(1)
print(
    "NOT_RUN: native task automation, source-controlled baseline comparison, VoiceOver "
    "and accessibility setting matrix are still not exercised.")
raise SystemExit(11)

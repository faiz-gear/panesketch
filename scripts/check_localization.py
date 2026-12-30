#!/usr/bin/env python3
from __future__ import annotations
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
PREFIXES = (
    "app", "display", "inspector", "layout", "menu", "permission", "plan",
    "result", "snap", "status", "undo", "window", "workspace", "cli",
    "shortcuts",
)
KEY_RE = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$', re.M)
SOURCE_RE = re.compile(r'"((?:app|display|inspector|layout|menu|permission|plan|result|snap|status|undo|window|workspace|cli|shortcuts)\.[A-Za-z0-9_.]+)"')
DYNAMIC_REFERENCES = {
    "PaneSketchPresentation": {
        "workspace.mode.floating", "workspace.mode.tiling", "workspace.mode.hybrid",
        "workspace.mode.description.floating", "workspace.mode.description.tiling",
        "workspace.mode.description.hybrid",
    },
    "PaneSketchApp": {"menu.modeFloating", "menu.modeTiling", "menu.modeHybrid"},
    "PaneSketchCLI": set(),
}


def read_strings(path: pathlib.Path) -> tuple[dict[str, str], list[str]]:
    text = path.read_text(encoding="utf-8")
    matches = KEY_RE.findall(text)
    values: dict[str, str] = {}
    errors: list[str] = []
    for key, value in matches:
        if key in values:
            errors.append(f"{path.relative_to(ROOT)}: duplicate key {key}")
        values[key] = value
    if not matches:
        errors.append(f"{path.relative_to(ROOT)}: no valid string entries")
    return values, errors


def main() -> int:
    errors: list[str] = []
    targets = {
        "PaneSketchPresentation": ROOT / "Sources/PaneSketchPresentation",
        "PaneSketchApp": ROOT / "Sources/PaneSketchApp",
        "PaneSketchCLI": ROOT / "Sources/PaneSketchCLI",
    }
    for target, source_root in targets.items():
        swift_files = sorted(source_root.rglob("*.swift"))
        references: set[str] = set()
        for source in swift_files:
            text = source.read_text(encoding="utf-8")
            for match in SOURCE_RE.finditer(text):
                if re.search(r"\b(?:systemImage|systemName):\s*$", text[max(0, match.start() - 64) : match.start()]):
                    continue
                references.add(match.group(1))
        resource_root = source_root / "Resources"
        locales = {}
        for locale in ("en", "zh-Hans"):
            path = resource_root / f"{locale}.lproj/Localizable.strings"
            if not path.is_file():
                errors.append(f"{target}: missing {locale} resource")
                continue
            entries, parse_errors = read_strings(path)
            errors.extend(parse_errors)
            locales[locale] = entries
        if len(locales) == 2:
            required = references | DYNAMIC_REFERENCES[target]
            for locale, entries in locales.items():
                for key in sorted(required - entries.keys()):
                    errors.append(f"{target}/{locale}: missing referenced key {key}")
            if set(locales["en"]) != set(locales["zh-Hans"]):
                errors.append(f"{target}: en and zh-Hans key sets differ")
            for key in sorted(set(locales["en"]) & set(locales["zh-Hans"])):
                en_formats = re.findall(r"%(?:[0-9]+\$)?(?:@|d|ld|f)", locales["en"][key])
                zh_formats = re.findall(r"%(?:[0-9]+\$)?(?:@|d|ld|f)", locales["zh-Hans"][key])
                if en_formats != zh_formats:
                    errors.append(f"{target}: format placeholders differ for {key}")
        print(f"{target}: {len(references)} referenced localization keys")
    system_prompts = {
        locale: read_strings(
            ROOT / "Sources/PaneSketchApp/Resources" / f"{locale}.lproj/InfoPlist.strings")
        for locale in ("en", "zh-Hans")
    }
    for locale, (entries, parse_errors) in system_prompts.items():
        errors.extend(parse_errors)
        if "NSInputMonitoringUsageDescription" not in entries:
            errors.append(f"PaneSketchApp/{locale}: missing Input Monitoring usage description")
    if errors:
        print("Localization findings:")
        print("\n".join(f"- {error}" for error in errors))
        return 1
    print("Localization references, resources, and format placeholders are consistent")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

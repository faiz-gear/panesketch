#!/usr/bin/env python3
from __future__ import annotations
import json, pathlib, re, subprocess, sys
ROOT = pathlib.Path(__file__).resolve().parents[1]
EXPECTED = {
    "PaneSketchDomain": set(),
    "PaneSketchApplication": {"PaneSketchDomain"},
    "PaneSketchInfrastructure": {"PaneSketchApplication", "PaneSketchDomain"},
    "PaneSketchUpdateInfrastructure": {"PaneSketchApplication"},
    "PaneSketchPresentation": {"PaneSketchApplication", "PaneSketchDomain"},
    "PaneSketchE2EHarness": set(),
    "PaneSketchApp": {"PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure", "PaneSketchPresentation"},
    "PaneSketchCLI": {"PaneSketchApplication", "PaneSketchDomain", "PaneSketchInfrastructure"},
    "WindowTestHost": {"PaneSketchE2EHarness"},
    "PaneSketchMutationLockProbe": {"PaneSketchInfrastructure"},
}
EXPECTED["PaneSketchApp"].add("PaneSketchUpdateInfrastructure")
EXTERNAL_PRODUCTS = {"PaneSketchUpdateInfrastructure": {"Sparkle"}}
ALLOWED_IMPORTS = {
    "PaneSketchDomain": {"Foundation", "CoreFoundation"},
    "PaneSketchApplication": {"Foundation", "PaneSketchDomain"},
    "PaneSketchInfrastructure": {"Foundation", "CoreFoundation", "CoreGraphics", "AppKit", "ApplicationServices", "Darwin", "os", "PaneSketchApplication", "PaneSketchDomain"},
    "PaneSketchUpdateInfrastructure": {"Foundation", "PaneSketchApplication", "Sparkle"},
    "PaneSketchPresentation": {"Foundation", "Combine", "SwiftUI", "AppKit", "UniformTypeIdentifiers", "PaneSketchApplication", "PaneSketchDomain"},
    "PaneSketchE2EHarness": {"Foundation", "CryptoKit", "Darwin"},
    "PaneSketchApp": {"Foundation", "SwiftUI", "AppKit", "AppIntents", "PaneSketchApplication", "PaneSketchInfrastructure", "PaneSketchPresentation", "PaneSketchDomain", "PaneSketchUpdateInfrastructure"},
    "PaneSketchCLI": {"Foundation", "Darwin", "PaneSketchApplication", "PaneSketchInfrastructure", "PaneSketchDomain"},
    "WindowTestHost": {"Foundation", "AppKit", "PaneSketchE2EHarness"},
    "PaneSketchMutationLockProbe": {"Foundation", "Darwin", "PaneSketchInfrastructure"},
}
PROJECT_MODULES = set(EXPECTED)
IMPORT_RE = re.compile(r"^\s*(?:@(?:preconcurrency|_exported|_implementationOnly)\s+)?import\s+(?:class\s+|struct\s+|enum\s+|protocol\s+)?([A-Za-z_][A-Za-z0-9_]*)", re.M)

def cycle_exists(graph: dict[str, set[str]]) -> bool:
    visiting: set[str] = set(); visited: set[str] = set()
    def visit(node: str) -> bool:
        if node in visiting: return True
        if node in visited: return False
        visiting.add(node)
        for child in graph.get(node, set()):
            if child in graph and visit(child): return True
        visiting.remove(node); visited.add(node); return False
    return any(visit(node) for node in graph)

def check_graph(graph: dict[str, set[str]]) -> list[str]:
    errors: list[str] = []
    for target, expected in EXPECTED.items():
        if target not in graph:
            errors.append(f"missing target {target}")
            continue
        actual = graph[target] & PROJECT_MODULES
        if actual != expected: errors.append(f"{target} dependencies expected {sorted(expected)}, got {sorted(actual)}")
    if cycle_exists(graph): errors.append("target dependency cycle detected")
    return errors

def parse_target_dependencies(target: str, items: list[dict[str, object]]) -> tuple[set[str], list[str]]:
    dependencies: set[str] = set()
    errors: list[str] = []
    for item in items:
        by_name = item.get("byName")
        product = item.get("product")
        if isinstance(by_name, list) and by_name and isinstance(by_name[0], str):
            name = by_name[0]
            if name not in PROJECT_MODULES:
                errors.append(f"unapproved by-name dependency {target} -> {name}")
            else:
                dependencies.add(name)
        elif isinstance(product, list) and product and isinstance(product[0], str):
            product_name = product[0]
            if product_name not in EXTERNAL_PRODUCTS.get(target, set()):
                errors.append(f"unapproved SwiftPM product dependency {target} -> {product_name}")
        else:
            errors.append(f"unrecognized SwiftPM dependency form in {target}: {item}")
    return dependencies, errors

def check_import_fixture(target: str, source: str) -> list[str]:
    errors = []
    for module in IMPORT_RE.findall(source):
        if module in PROJECT_MODULES and module not in EXPECTED[target]: errors.append(f"forbidden internal import {target} -> {module}")
        if module not in PROJECT_MODULES and module not in ALLOWED_IMPORTS[target]: errors.append(f"forbidden system import {target} -> {module}")
    if target == "PaneSketchPresentation" and re.search(
        r"\bSnapDragSessionCoordinator\s*\(", source
    ):
        errors.append("Presentation must receive the snap session coordinator from an assembly root")
    if target == "PaneSketchPresentation" and re.search(
        r"securityScopedResource", source, re.IGNORECASE
    ):
        errors.append("Presentation must delegate security-scoped resource access to Infrastructure")
    return errors

def self_test() -> None:
    fixtures = ROOT / "fixtures" / "architecture"
    valid = fixtures / "valid" / "Domain.swift"
    assert not check_import_fixture("PaneSketchDomain", valid.read_text()), "legal fixture rejected"
    assert not check_import_fixture("PaneSketchApp", "import AppIntents\n"), "App target AppIntents integration rejected"
    assert not check_import_fixture("PaneSketchUpdateInfrastructure", "import Sparkle\n"), "Updater adapter Sparkle import rejected"
    assert check_import_fixture("PaneSketchInfrastructure", "import Sparkle\n"), "Shared infrastructure must not import Sparkle"
    illegal_domain = fixtures / "domain-imports-appkit" / "Illegal.swift"
    assert check_import_fixture("PaneSketchDomain", illegal_domain.read_text()), "Domain -> AppKit fixture was not rejected"
    illegal_ui = fixtures / "presentation-imports-infrastructure" / "Illegal.swift"
    assert check_import_fixture("PaneSketchPresentation", illegal_ui.read_text()), "Presentation -> Infrastructure fixture was not rejected"
    assert check_import_fixture(
        "PaneSketchPresentation", "let coordinator = SnapDragSessionCoordinator(windows: windows, displays: displays)"
    ), "Presentation dependency assembly was not rejected"
    assert check_import_fixture(
        "PaneSketchPresentation", "url.startAccessingSecurityScopedResource()"
    ), "Presentation security-scoped file access was not rejected"
    cycle_data = json.loads((fixtures / "cycle" / "graph.json").read_text())
    graph = {name: set(dependencies) for name, dependencies in cycle_data.items()}
    assert cycle_exists(graph), "cycle fixture does not contain a cycle"
    assert check_graph(graph), "cycle fixture was not rejected by the architecture contract"
    valid_graph = {name: deps.copy() for name, deps in EXPECTED.items()}
    assert not check_graph(valid_graph), "valid graph fixture rejected"
    product_edges, product_errors = parse_target_dependencies(
        "PaneSketchApplication", [{"product": ["ExternalProduct", "ExternalPackage", None]}])
    assert not product_edges and product_errors, "unapproved product dependency was not rejected"
    print("Architecture fixtures: valid graph/import accepted; Domain/AppKit, Presentation/Infrastructure and cycle rejected")
    updater_edges, updater_errors = parse_target_dependencies(
        "PaneSketchUpdateInfrastructure", [{"product": ["Sparkle", "Sparkle", None]}])
    assert not updater_edges and not updater_errors, "Sparkle updater product was not isolated"
    _, shared_errors = parse_target_dependencies(
        "PaneSketchInfrastructure", [{"product": ["Sparkle", "Sparkle", None]}])
    assert shared_errors, "Shared infrastructure unexpectedly accepts Sparkle"

def main() -> int:
    if "--self-test" in sys.argv: self_test()
    package = json.loads(subprocess.check_output(["swift", "package", "dump-package"], cwd=ROOT, text=True))
    graph: dict[str, set[str]] = {}
    errors: list[str] = []
    for target in package.get("targets", []):
        name = target.get("name")
        dependencies, dependency_errors = parse_target_dependencies(
            name, target.get("dependencies", []))
        errors.extend(dependency_errors)
        graph[name] = dependencies
    errors.extend(check_graph(graph))
    for target in EXPECTED:
        base = ROOT / "Sources" / target
        if not base.exists():
            errors.append(f"missing source directory for target {target}")
            continue
        for source_file in sorted(base.rglob("*.swift")):
            for error in check_import_fixture(target, source_file.read_text(encoding="utf-8")):
                errors.append(f"{source_file.relative_to(ROOT)}: {error}")
    if errors:
        print("Architecture violations:")
        print("\n".join(f"- {error}" for error in errors))
        return 1
    print("SwiftPM graph and production imports match the allowed dependency table")
    return 0

if __name__ == "__main__": raise SystemExit(main())

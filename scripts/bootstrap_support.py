#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import pathlib
from urllib.parse import urlsplit


class DependencyReportError(ValueError):
    pass


def _json_object(raw: str, description: str) -> dict:
    try:
        value = json.loads(raw)
    except json.JSONDecodeError as error:
        raise DependencyReportError(f"invalid {description} JSON") from error
    if not isinstance(value, dict):
        raise DependencyReportError(f"{description} must be a JSON object")
    return value


def _safe_source(location: str) -> str:
    try:
        parsed = urlsplit(location)
        hostname = parsed.hostname
        parsed_port = parsed.port
    except ValueError as error:
        raise DependencyReportError("dependency source URL is malformed") from error
    if parsed.scheme not in {"https", "ssh", "git"} or not hostname:
        raise DependencyReportError("dependency source must use a remote URL")
    if parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise DependencyReportError("dependency source contains sensitive URL fields")
    host = hostname.lower()
    port = f":{parsed_port}" if parsed_port else ""
    path = parsed.path.rstrip("/")
    return f"{parsed.scheme}://{host}{port}{path}"


def _pin_map(lock: dict) -> dict[str, tuple[str, str, dict]]:
    pins = lock.get("pins")
    if not isinstance(pins, list):
        raise DependencyReportError("lockfile has no pins array")
    result: dict[str, tuple[str, str, dict]] = {}
    for pin in pins:
        if not isinstance(pin, dict):
            raise DependencyReportError("lockfile contains an invalid pin")
        identity = pin.get("identity")
        state = pin.get("state")
        location = pin.get("location")
        if not isinstance(state, dict):
            state = {}
        version = state.get("version") or state.get("branch") or state.get("revision")
        if not all(isinstance(item, str) and item for item in (identity, location, version)):
            raise DependencyReportError("lockfile pin lacks identity, source, or version")
        key = identity.lower()
        if key in result:
            raise DependencyReportError(f"duplicate lockfile identity: {key}")
        result[key] = (version, _safe_source(location), state)
    return result


def _graph_map(graph: dict) -> dict[str, tuple[str, str]]:
    result: dict[str, tuple[str, str]] = {}
    pending = [(graph, True)]
    while pending:
        node, is_root = pending.pop()
        if not isinstance(node, dict):
            raise DependencyReportError("resolved dependency graph contains an invalid node")
        identity = node.get("identity")
        version = node.get("version")
        url = node.get("url")
        if not is_root:
            if not isinstance(identity, str):
                raise DependencyReportError("resolved dependency lacks an identity")
            if not isinstance(version, str) or not version or not isinstance(url, str) or not url:
                raise DependencyReportError(f"resolved dependency lacks version or source: {identity}")
            key = identity.lower()
            resolved = (version, _safe_source(url))
            previous = result.get(key)
            if previous is not None and previous != resolved:
                raise DependencyReportError(f"dependency graph has conflicting nodes: {key}")
            result[key] = resolved
        children = node.get("dependencies", [])
        if not isinstance(children, list):
            raise DependencyReportError("resolved dependency children must be an array")
        pending.extend((child, False) for child in children)
    return result


def _manifest_direct_map(manifest: dict) -> dict[str, tuple[str, dict]]:
    dependencies = manifest.get("dependencies")
    if not isinstance(dependencies, list):
        raise DependencyReportError("package manifest has no dependencies array")
    result: dict[str, tuple[str, dict]] = {}
    for entry in dependencies:
        controls = entry.get("sourceControl") if isinstance(entry, dict) else None
        if not isinstance(controls, list) or len(controls) != 1:
            raise DependencyReportError("unsupported or malformed package dependency declaration")
        control = controls[0]
        if not isinstance(control, dict):
            raise DependencyReportError("package dependency source control is malformed")
        identity = control.get("identity")
        location = control.get("location")
        if not isinstance(location, dict):
            raise DependencyReportError("package dependency location is malformed")
        locations = location.get("remote")
        if not isinstance(identity, str) or not isinstance(locations, list) or len(locations) != 1:
            raise DependencyReportError("package dependency declaration lacks identity or source")
        location = locations[0].get("urlString") if isinstance(locations[0], dict) else None
        if not isinstance(location, str):
            raise DependencyReportError(f"dependency {identity} lacks a remote source")
        requirement = control.get("requirement")
        if not isinstance(requirement, dict) or len(requirement) != 1:
            raise DependencyReportError(f"dependency {identity} has an unsupported requirement")
        requirement_kind, requirement_values = next(iter(requirement.items()))
        if requirement_kind not in {"exact", "range", "branch", "revision"}:
            raise DependencyReportError(f"dependency {identity} has an unsupported requirement")
        if not isinstance(requirement_values, list) or not requirement_values:
            raise DependencyReportError(f"dependency {identity} has an empty requirement")
        if not all(isinstance(value, (str, dict)) for value in requirement_values):
            raise DependencyReportError(f"dependency {identity} has a malformed requirement")
        key = identity.lower()
        source = _safe_source(location)
        if key in result:
            raise DependencyReportError(f"duplicate manifest dependency: {key}")
        result[key] = (source, requirement)
    return result


def _semantic_version(value: str) -> tuple[int, int, int] | None:
    parts = value.split(".")
    if len(parts) != 3 or any(not part.isdigit() for part in parts):
        return None
    return tuple(int(part) for part in parts)


def _requirement_matches(identity: str, requirement: dict, state: dict) -> bool:
    kind, values = next(iter(requirement.items()))
    if kind in {"branch", "revision"}:
        state_value = state.get(kind)
        return isinstance(state_value, str) and state_value == values[0]
    version = state.get("version")
    if not isinstance(version, str):
        return False
    if kind == "exact":
        return version == values[0]
    bounds = values[0]
    if isinstance(bounds, dict):
        lower = bounds.get("lowerBound")
        upper = bounds.get("upperBound")
    elif len(values) == 2:
        lower, upper = values
    else:
        return False
    if not isinstance(lower, str) or not isinstance(upper, str):
        return False
    resolved_version = _semantic_version(version)
    lower_version = _semantic_version(lower)
    upper_version = _semantic_version(upper)
    return (
        resolved_version is not None and lower_version is not None and upper_version is not None
        and lower_version <= resolved_version < upper_version
    )


def dependency_report(
    lock_text: str | None, manifest_text: str, graph_text: str,
) -> tuple[list[dict[str, str]], str]:
    if lock_text is None:
        raise DependencyReportError("Package.resolved is missing")
    lock = _json_object(lock_text, "Package.resolved")
    manifest = _json_object(manifest_text, "swift package dump-package")
    graph = _json_object(graph_text, "swift package show-dependencies")
    pins = _pin_map(lock)
    resolved = _graph_map(graph)
    direct = _manifest_direct_map(manifest)
    pin_graph = {key: (value[0], value[1]) for key, value in pins.items()}
    if pin_graph != resolved:
        missing = sorted(set(pins) - set(resolved))
        extra = sorted(set(resolved) - set(pins))
        mismatched = sorted(key for key in set(pins) & set(resolved) if pin_graph[key] != resolved[key])
        raise DependencyReportError(
            f"lockfile and resolved graph differ (missing={missing}, extra={extra}, mismatched={mismatched})")
    graph_direct: dict[str, str] = {}
    graph_children = graph.get("dependencies", [])
    if not isinstance(graph_children, list):
        raise DependencyReportError("resolved direct dependencies must be an array")
    for node in graph_children:
        if not isinstance(node, dict):
            raise DependencyReportError("resolved direct dependency is malformed")
        identity = node.get("identity")
        url = node.get("url")
        if not isinstance(identity, str) or not identity or not isinstance(url, str) or not url:
            raise DependencyReportError("resolved direct dependency lacks identity or source")
        key = identity.lower()
        if key in graph_direct:
            raise DependencyReportError(f"duplicate resolved direct dependency: {key}")
        graph_direct[key] = _safe_source(url)
    direct_expected = {identity: declaration[0] for identity, declaration in direct.items()}
    if direct_expected != graph_direct:
        raise DependencyReportError("manifest direct dependencies do not exactly match resolved direct dependencies")
    for identity, (declaration_source, requirement) in direct.items():
        pinned = pins.get(identity)
        if pinned is None:
            raise DependencyReportError(f"manifest dependency source or lock pin differs: {identity}")
        version, source, state = pinned
        if (
            declaration_source != source
            or version is None
            or not _requirement_matches(identity, requirement, state)
        ):
            raise DependencyReportError(
                f"manifest dependency requirement or source differs from lock pin: {identity}")
    records = [
        {"identity": key, "version": version, "source": source}
        for key, (version, source, _) in sorted(pins.items())
    ]
    lock_digest = hashlib.sha256(lock_text.encode("utf-8")).hexdigest()
    return records, lock_digest


def read_dependency_report(root: pathlib.Path, run_command) -> tuple[list[dict[str, str]], str]:
    lock_path = root / "Package.resolved"
    lock_text = lock_path.read_text(encoding="utf-8") if lock_path.is_file() else None
    manifest_text = run_command(["swift", "package", "dump-package"])
    graph_text = run_command(["swift", "package", "show-dependencies", "--format", "json"])
    return dependency_report(lock_text, manifest_text, graph_text)

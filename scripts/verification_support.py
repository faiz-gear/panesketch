#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import os
import pathlib
import re
import stat
import subprocess

TREE_EXCLUSIONS = {".git", ".build", "__pycache__", "artifacts", "PLAN.md", "PROGRESS.md"}
INDEX_RELATIVE_PATH = pathlib.Path("docs/acceptance-index.csv")


def tree_fingerprint(root: pathlib.Path) -> tuple[str, list[str]]:
    hasher = hashlib.sha256()
    errors: list[str] = []
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root)
        if any(part in TREE_EXCLUSIONS for part in relative.parts) or relative == INDEX_RELATIVE_PATH:
            continue
        try:
            info = path.lstat()
            hasher.update(relative.as_posix().encode("utf-8"))
            hasher.update(b"\0")
            if stat.S_ISLNK(info.st_mode):
                hasher.update(b"symlink\0")
                hasher.update(os.fsencode(os.readlink(path)))
            elif stat.S_ISREG(info.st_mode):
                hasher.update(f"file:{stat.S_IMODE(info.st_mode):o}\0".encode("ascii"))
                data = path.read_bytes()
                hasher.update(len(data).to_bytes(8, "big"))
                hasher.update(data)
            else:
                hasher.update(b"other\0")
                hasher.update(f"{stat.S_IFMT(info.st_mode):o}:{stat.S_IMODE(info.st_mode):o}".encode())
        except OSError as error:
            errors.append(f"{relative}: {type(error).__name__}, errno={error.errno}")
    return hasher.hexdigest(), errors


def path_tree_digest(root: pathlib.Path) -> str:
    hasher = hashlib.sha256()
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root)
        info = path.lstat()
        hasher.update(relative.as_posix().encode("utf-8"))
        hasher.update(b"\0")
        if stat.S_ISLNK(info.st_mode):
            hasher.update(b"symlink\0")
            hasher.update(os.fsencode(os.readlink(path)))
        elif stat.S_ISDIR(info.st_mode):
            hasher.update(f"directory:{stat.S_IMODE(info.st_mode):o}\0".encode("ascii"))
        elif stat.S_ISREG(info.st_mode):
            data = path.read_bytes()
            hasher.update(f"file:{stat.S_IMODE(info.st_mode):o}\0".encode("ascii"))
            hasher.update(len(data).to_bytes(8, "big"))
            hasher.update(data)
        else:
            hasher.update(f"other:{stat.S_IFMT(info.st_mode):o}:{stat.S_IMODE(info.st_mode):o}".encode())
    return hasher.hexdigest()


def git_metadata(root: pathlib.Path) -> tuple[str, str]:
    try:
        revision = subprocess.check_output(
            ["git", "rev-parse", "--short", "HEAD"], cwd=root,
            stderr=subprocess.DEVNULL, text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        try:
            subprocess.check_output(
                ["git", "rev-parse", "--show-toplevel"], cwd=root,
                stderr=subprocess.DEVNULL, text=True)
            revision = "uncommitted-tree"
        except (OSError, subprocess.CalledProcessError):
            revision = "unavailable"
    try:
        porcelain = subprocess.check_output(
            ["git", "status", "--short", "--untracked-files=all"], cwd=root,
            stderr=subprocess.DEVNULL, text=True).splitlines()
    except (OSError, subprocess.CalledProcessError):
        return revision, "unavailable"
    if not porcelain:
        status = "clean"
    else:
        tracked = [line for line in porcelain if not line.startswith("?? ")]
        untracked = [line[3:] for line in porcelain if line.startswith("?? ")]
        groups: dict[str, int] = {}
        for path in untracked:
            top_level = pathlib.PurePosixPath(path).parts[0]
            groups[top_level] = groups.get(top_level, 0) + 1
        group_summary = ",".join(
            f"{name}:{count}" for name, count in sorted(groups.items())) or "none"
        tracked_summary = ",".join(tracked[:20]) or "none"
        status = (
            f"tracked_changes={len(tracked)} [{tracked_summary}]; "
            f"untracked_files={len(untracked)} by_top_level=[{group_summary}]")
    return revision, status


def artifact_manifest(directory: pathlib.Path) -> list[dict[str, int | str]]:
    records: list[dict[str, int | str]] = []
    for path in sorted(directory.rglob("*")):
        try:
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or path.name in {"output.log", "result.json"}:
                continue
            data = path.read_bytes()
        except OSError:
            continue
        records.append({
            "path": path.relative_to(directory).as_posix(),
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
        })
    return records


def parse_seeded_property_evidence(
    log: str, expected: dict[str, dict[str, int | str]],
) -> dict[str, dict[str, int | str]]:
    marker = re.compile(
        r"^PANESKETCH_PROPERTY name=([^ ]+) samples=([0-9]+) seed=(0x[0-9A-Fa-f]+)$",
        re.MULTILINE)
    found: dict[str, dict[str, int | str]] = {}
    for name, raw_samples, seed in marker.findall(log):
        if name not in expected:
            raise ValueError(f"unexpected property evidence marker: {name}")
        if name in found:
            raise ValueError(f"duplicate property evidence marker: {name}")
        found[name] = {"samples": int(raw_samples), "seed": seed.upper()}
    missing = sorted(set(expected) - set(found))
    if missing:
        raise ValueError("missing property evidence markers: " + ", ".join(missing))
    for name, requirements in expected.items():
        observed = found[name]
        if observed["samples"] != requirements["samples"]:
            raise ValueError(
                f"{name} executed {observed['samples']} samples, expected {requirements['samples']}")
        if observed["seed"] != str(requirements["seed"]).upper():
            raise ValueError(
                f"{name} used seed {observed['seed']}, expected {requirements['seed']}")
    return found


def coverage_line_counts(
    sources: list[pathlib.Path],
    executable_files: dict[pathlib.Path, dict[str, int]],
    measured_files: dict[pathlib.Path, dict[str, int]],
    excluded_sources: dict[pathlib.Path, str],
    root: pathlib.Path,
) -> tuple[dict[str, dict[str, int]], list[str]]:
    """Aggregate coverage while requiring every production source to map to LLVM data."""
    root = root.resolve()
    excluded = {path.resolve() for path in excluded_sources}
    all_known = {path.resolve() for path in sources}
    counts_by_module: dict[str, dict[str, int]] = {}
    errors: list[str] = []

    for source in sources:
        normalized = source.resolve()
        if normalized in excluded:
            continue
        relative = normalized.relative_to(root).as_posix()
        executable = executable_files.get(normalized)
        if executable is None:
            errors.append(f"missing executable source mapping: {relative}")
            continue
        executable_count = executable["count"]
        measured = measured_files.get(normalized)
        if measured is None:
            if executable_count > 0:
                errors.append(f"missing measured source mapping: {relative}")
            measured_count = executable_count
            measured_covered = 0
        else:
            measured_count = measured["count"]
            measured_covered = measured["covered"]
            if measured_count != executable_count:
                errors.append(
                    f"executable-line mismatch for {relative}: "
                    f"measured={measured_count}, executable={executable_count}")

        try:
            module = normalized.relative_to(root / "Sources").parts[0]
        except (ValueError, IndexError):
            errors.append(f"source is outside Sources/: {relative}")
            continue
        module_counts = counts_by_module.setdefault(module, {"covered": 0, "count": 0})
        module_counts["covered"] += min(measured_covered, executable_count)
        module_counts["count"] += executable_count

    for path in measured_files:
        normalized = path.resolve()
        if normalized in all_known or normalized in excluded:
            continue
        if (root / "Sources") in normalized.parents:
            errors.append(
                f"unexpected source path in LLVM coverage data: "
                f"{normalized.relative_to(root).as_posix()}")
    return counts_by_module, errors


def has_verified_mutation_failure(output: str, test_name: str) -> bool:
    """Require the selected XCTest itself to fail through an assertion diagnostic."""
    escaped = re.escape(test_name)
    lines = output.splitlines()
    started = [
        line for line in lines
        if "Test Case" in line and test_name in line and " started." in line
    ]
    failed = [
        line for line in lines
        if "Test Case" in line and test_name in line and " failed (" in line
    ]
    diagnostics = [
        line for line in lines
        if test_name in line and "error:" in line
        and re.search(r"(?:XCTAssert[A-Za-z0-9_]* failed\b|failed - )", line)
    ]
    if len(started) != 1 or len(failed) != 1 or not diagnostics:
        return False
    return re.search(rf"\b{escaped}\b", started[0]) is not None

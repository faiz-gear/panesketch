#!/usr/bin/env python3
from __future__ import annotations

import pathlib
import re

FORBIDDEN_DIAGNOSTIC_LOG_APIS = {
    "Foundation NSLog": re.compile(r"\bNSLogv?\s*\("),
    "Unified Logging Logger": re.compile(r"\bLogger\s*\("),
    "os_log": re.compile(r"\b(?:os_log(?:_[A-Za-z0-9_]+)?|os_logv)\s*\("),
    "stdout print": re.compile(r"\bprint\s*\("),
    "stdout debugPrint": re.compile(r"\bdebugPrint\s*\("),
    "stdout dump": re.compile(r"\bdump\s*\("),
    "C printf family": re.compile(r"\b(?:printf|fprintf|vprintf|vfprintf)\s*\("),
    "C puts family": re.compile(r"\b(?:puts|fputs|putchar|putchar_unlocked)\s*\("),
}


def privacy_logging_findings(
    sources: list[pathlib.Path], *, project_root: pathlib.Path | None = None,
) -> list[str]:
    findings: list[str] = []
    for path in sources:
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            label = path.as_posix()
            if project_root is not None:
                try:
                    label = path.relative_to(project_root).as_posix()
                except ValueError:
                    pass
            findings.append(f"{label}: unreadable production source ({type(error).__name__})")
            continue
        label = path.as_posix()
        if project_root is not None:
            try:
                label = path.relative_to(project_root).as_posix()
            except ValueError:
                pass
        for api_name, pattern in FORBIDDEN_DIAGNOSTIC_LOG_APIS.items():
            for match in pattern.finditer(source):
                line = source.count("\n", 0, match.start()) + 1
                findings.append(f"{label}:{line}: production diagnostic logging API {api_name}")
    return findings

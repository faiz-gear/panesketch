#!/usr/bin/env python3
from __future__ import annotations

import pathlib
import tempfile
import unittest

from privacy_source_contract import privacy_logging_findings


class PrivacyLoggingContractTests(unittest.TestCase):
    def test_production_source_without_logging_apis_has_no_findings(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            source = pathlib.Path(temporary) / "Safe.swift"
            source.write_text("struct Safe { let statusCode = \"window-timeout\" }\n", encoding="utf-8")
            self.assertEqual(privacy_logging_findings([source]), [])

    def test_logging_apis_are_rejected_with_source_line_evidence(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            source = pathlib.Path(temporary) / "Unsafe.swift"
            source.write_text(
                "import OSLog\nlet logger = Logger(subsystem: \"test\", category: \"window\")\n"
                "NSLog(\"Window title: %@\", title)\nprint(title)\n",
                encoding="utf-8")
            findings = privacy_logging_findings([source], project_root=pathlib.Path(temporary))
            self.assertEqual(len(findings), 3)
            self.assertIn("Unsafe.swift:2: production diagnostic logging API Unified Logging Logger", findings)
            self.assertIn("Unsafe.swift:3: production diagnostic logging API Foundation NSLog", findings)
            self.assertIn("Unsafe.swift:4: production diagnostic logging API stdout print", findings)

    def test_logging_api_families_are_rejected(self) -> None:
        calls = [
            "os_log(\"message\")",
            "os_log_debug(\"message\")",
            "os_log_info(\"message\")",
            "os_log_error(\"message\")",
            "os_log_fault(\"message\")",
            "os_log_format(\"message\")",
            "os_log_with_type(\"message\")",
            "os_logv(\"message\")",
            "NSLogv(\"message\")",
        ]
        with tempfile.TemporaryDirectory() as temporary:
            source = pathlib.Path(temporary) / "Unsafe.swift"
            source.write_text("\n".join(calls), encoding="utf-8")
            findings = privacy_logging_findings([source], project_root=pathlib.Path(temporary))
            self.assertEqual(len(findings), len(calls))
            self.assertTrue(all("production diagnostic logging API" in finding for finding in findings))

    def test_swift_debug_and_c_standard_output_apis_are_rejected(self) -> None:
        calls = [
            "debugPrint(windowTitle)", "dump(windowTitle)",
            "fprintf(stderr, \"%s\", windowTitle)",
            "fputs(windowTitle, stdout)", "printf(\"%s\", windowTitle)",
            "puts(windowTitle)", "vfprintf(stderr, format, args)",
        ]
        with tempfile.TemporaryDirectory() as temporary:
            source = pathlib.Path(temporary) / "Unsafe.swift"
            source.write_text("\n".join(calls), encoding="utf-8")
            findings = privacy_logging_findings([source])
            self.assertEqual(len(findings), len(calls))
            self.assertTrue(all("production diagnostic logging API" in finding for finding in findings))


if __name__ == "__main__":
    unittest.main(verbosity=2)

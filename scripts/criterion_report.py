#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import pathlib

from verification_support import tree_fingerprint

ROOT = pathlib.Path(__file__).resolve().parents[1]


def write_criterion_results(results: dict[str, str]) -> pathlib.Path:
    output_value = os.environ.get("PANESKETCH_EVIDENCE_DIR")
    if not output_value:
        raise RuntimeError("PANESKETCH_EVIDENCE_DIR is required for criterion evidence")
    if not isinstance(results, dict) or not results:
        raise ValueError("criterion results must be a non-empty mapping")
    if any(status not in {"PASS", "FAIL", "BLOCKED", "NOT_RUN"}
           for status in results.values()):
        raise ValueError("criterion result has an invalid status")
    tree, errors = tree_fingerprint(ROOT)
    if errors:
        raise RuntimeError("cannot fingerprint source tree for criterion report")
    report = {
        "record_type": "acceptance-criterion-results",
        "schema_version": 1,
        "source_tree_sha256": tree,
        "criteria": {
            criterion_id: {"criterion_id": criterion_id, "status": status}
            for criterion_id, status in sorted(results.items())
        },
    }
    path = pathlib.Path(output_value) / "criterion-results.json"
    path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return path

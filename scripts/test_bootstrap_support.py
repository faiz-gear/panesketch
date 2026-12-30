#!/usr/bin/env python3
from __future__ import annotations

import json
import hashlib

from bootstrap_support import DependencyReportError, dependency_report


def main() -> None:
    source = "https://github.com/sparkle-project/Sparkle.git"
    lock = {
        "version": 3,
        "pins": [{
            "identity": "sparkle", "kind": "remoteSourceControl", "location": source,
            "state": {"revision": "bef2743ccad93e1c04e70c44cd80252d90d2637f", "version": "2.11.0"},
        }],
    }
    manifest = {
        "dependencies": [{"sourceControl": [{
            "identity": "sparkle", "location": {"remote": [{"urlString": source}]},
            "requirement": {"exact": ["2.11.0"]},
        }]}],
    }
    graph = {
        "identity": "panesketch", "name": "PaneSketch", "url": "/private/work/project",
        "version": "unspecified", "dependencies": [{
            "identity": "sparkle", "name": "Sparkle", "url": source, "version": "2.11.0",
            "dependencies": [],
        }],
    }
    lock_text = json.dumps(lock)
    records, digest = dependency_report(lock_text, json.dumps(manifest), json.dumps(graph))
    assert records == [{
        "identity": "sparkle", "version": "2.11.0",
        "source": "https://github.com/sparkle-project/Sparkle.git",
    }]
    assert digest == hashlib.sha256(lock_text.encode("utf-8")).hexdigest()
    assert "/private/work/project" not in json.dumps(records)

    for invalid_lock, invalid_graph in (
        (None, json.dumps(graph)),
        (json.dumps(lock), json.dumps({**graph, "dependencies": []})),
        (json.dumps({**lock, "pins": [{**lock["pins"][0], "state": {"version": "2.10.0"}}]}), json.dumps(graph)),
    ):
        try:
            dependency_report(invalid_lock, json.dumps(manifest), invalid_graph)
        except DependencyReportError:
            pass
        else:
            raise AssertionError("invalid lock or dependency graph was accepted")

    mismatched_manifest = json.dumps({
        "dependencies": [{"sourceControl": [{
            "identity": "sparkle", "location": {
                "remote": [{"urlString": "https://github.com/other/Sparkle.git"}],
            },
            "requirement": {"exact": ["2.11.0"]},
        }]}],
    })
    try:
        dependency_report(json.dumps(lock), mismatched_manifest, json.dumps(graph))
    except DependencyReportError:
        pass
    else:
        raise AssertionError("manifest and resolved source mismatch was accepted")

    mismatched_requirement_manifest = json.dumps({
        "dependencies": [{"sourceControl": [{
            "identity": "sparkle", "location": {"remote": [{"urlString": source}]},
            "requirement": {"exact": ["2.10.0"]},
        }]}],
    })
    try:
        dependency_report(json.dumps(lock), mismatched_requirement_manifest, json.dumps(graph))
    except DependencyReportError as error:
        assert "requirement" in str(error)
    else:
        raise AssertionError("lock pin outside the manifest exact requirement was accepted")

    transitive_source = "https://github.com/example/transitive.git"
    transitive_lock = {
        **lock,
        "pins": lock["pins"] + [{
            "identity": "transitive", "kind": "remoteSourceControl",
            "location": transitive_source,
            "state": {"revision": "a" * 40, "version": "1.4.0"},
        }],
    }
    transitive_graph = {
        **graph,
        "dependencies": [{
            **graph["dependencies"][0],
            "dependencies": [{
                "identity": "transitive", "name": "Transitive",
                "url": transitive_source, "version": "1.4.0",
                "dependencies": [],
            }],
        }],
    }
    transitive_records, _ = dependency_report(
        json.dumps(transitive_lock), json.dumps(manifest), json.dumps(transitive_graph))
    assert {record["identity"] for record in transitive_records} == {"sparkle", "transitive"}

    for unsafe_source in (
        "https://github.com:invalid/Sparkle.git",
        "https://[broken/Sparkle.git",
        "https://user:secret@github.com/example/Sparkle.git",
        "https://github.com/example/Sparkle.git?token=secret",
        "https://github.com/example/Sparkle.git#credential",
    ):
        unsafe_lock = {
            **lock,
            "pins": [{**lock["pins"][0], "location": unsafe_source}],
        }
        try:
            dependency_report(json.dumps(unsafe_lock), json.dumps(manifest), json.dumps(graph))
        except DependencyReportError:
            pass
        else:
            raise AssertionError("unsafe or malformed dependency URL was accepted")

    malformed_manifest = json.dumps({
        "dependencies": [{"sourceControl": [
            {"identity": "sparkle", "location": []},
        ]}],
    })
    try:
        dependency_report(lock_text, malformed_manifest, json.dumps(graph))
    except DependencyReportError:
        pass
    else:
        raise AssertionError("malformed manifest location was accepted")

    print("PASS: bootstrap validates the manifest, complete resolved graph, lock pins, source URLs, and digest")


if __name__ == "__main__":
    main()

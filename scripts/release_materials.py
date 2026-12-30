#!/usr/bin/env python3
from __future__ import annotations


def ci_workflow_contract_error(source: str) -> str | None:
    """Read the small workflow subset PaneSketch relies on, ignoring YAML comments."""
    jobs: dict[str, dict] = {}
    in_jobs = False
    current_job: dict | None = None
    current_step: dict | None = None
    in_steps = False
    in_step_with = False

    for raw_line in source.splitlines():
        active = raw_line.split("#", 1)[0].rstrip()
        if not active.strip():
            continue
        indent = len(active) - len(active.lstrip(" "))
        content = active[indent:]
        if indent == 0:
            in_jobs = content == "jobs:"
            current_job = None
            current_step = None
            in_steps = False
            in_step_with = False
            continue
        if not in_jobs:
            continue
        if indent == 2 and content.endswith(":") and not content.startswith("-"):
            job_name = content[:-1]
            current_job = {"name": job_name, "steps": []}
            jobs[job_name] = current_job
            current_step = None
            in_steps = False
            in_step_with = False
            continue
        if current_job is None:
            continue
        if indent == 4:
            if content.startswith("runs-on:"):
                current_job["runs_on"] = content.partition(":")[2].strip()
            elif content == "steps:":
                in_steps = True
                current_step = None
            else:
                in_steps = False
                current_step = None
            continue
        if not in_steps:
            continue
        if indent == 6 and content.startswith("- name:"):
            current_step = {"name": content.partition(":")[2].strip()}
            current_job["steps"].append(current_step)
            in_step_with = False
            continue
        if current_step is None:
            continue
        if indent == 8:
            if content == "with:":
                current_step["with"] = {}
                in_step_with = True
            else:
                in_step_with = False
                key, separator, value = content.partition(":")
                if separator:
                    current_step[key.strip()] = value.strip()
            continue
        if indent == 10 and in_step_with:
            key, separator, value = content.partition(":")
            if separator:
                current_step["with"][key.strip()] = value.strip()

    job = jobs.get("isolated-macos")
    if not isinstance(job, dict) or job.get("runs_on") != "macos-15":
        return "CI must run the isolated-macos job on macos-15"
    steps = job.get("steps")
    if not isinstance(steps, list):
        return "CI isolated-macos job has no step list"
    verify_steps = [step for step in steps if step.get("name") == "Run local verification contract"]
    if len(verify_steps) != 1 or verify_steps[0].get("run") != "make verify-ci":
        return "CI must execute make verify-ci in one active step"
    upload_steps = [step for step in steps if step.get("name") == "Upload verification evidence"]
    if len(upload_steps) != 1:
        return "CI must upload its run-scoped verification evidence"
    upload = upload_steps[0]
    settings = upload.get("with")
    if (upload.get("uses") != "actions/upload-artifact@v4"
            or not isinstance(settings, dict)
            or settings.get("path") != "artifacts/*-verify-ci/"):
        return "CI must use actions/upload-artifact@v4 for run-scoped verify-ci evidence"
    return None

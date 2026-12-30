#!/usr/bin/env python3
from __future__ import annotations

import json
import re
import subprocess
from typing import Any


_RUBY_YAML_TO_JSON = r'''
require "yaml"
require "json"
require "psych"
source = STDIN.read
def validate_node(node)
  case node
  when Psych::Nodes::Mapping
    keys = []
    node.children.each_slice(2) do |key, value|
      raise "non-scalar YAML mapping key" unless key.is_a?(Psych::Nodes::Scalar)
      raise "duplicate YAML mapping key #{key.value.inspect}" if keys.include?(key.value)
      keys << key.value
      validate_node(value)
    end
  when Psych::Nodes::Sequence
    node.children.each { |child| validate_node(child) }
  when Psych::Nodes::Alias
    raise "YAML aliases are not allowed"
  end
end
tree = Psych.parse(source, filename: "<workflow>")
raise "empty YAML document" unless tree && tree.root
validate_node(tree.root)
document = YAML.safe_load(source, permitted_classes: [], aliases: false)
puts JSON.generate(document)
'''


def _parse_yaml(text: str, ruby: str) -> tuple[dict[str, Any] | None, list[str]]:
    try:
        result = subprocess.run(
            [ruby, "-e", _RUBY_YAML_TO_JSON], input=text, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as error:
        return None, [f"YAML parser could not run: {type(error).__name__}"]
    if result.returncode != 0:
        return None, ["CI workflow YAML is invalid or uses an unsupported YAML construct"]
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError:
        return None, ["CI workflow YAML parser did not return structured JSON"]
    if not isinstance(payload, dict):
        return None, ["CI workflow root must be a mapping"]
    return payload, []


def validate_ci_workflow_text(text: str, *, ruby: str = "ruby") -> list[str]:
    document, errors = _parse_yaml(text, ruby)
    if errors or document is None:
        return errors
    if set(document) - {"name", "on", "permissions", "jobs"}:
        errors.append("CI workflow contains an unsupported root key")
    if document.get("name") != "PaneSketch CI":
        errors.append("CI workflow name does not match the project")
    triggers = document.get("on")
    if not isinstance(triggers, dict) or "pull_request" not in triggers:
        errors.append("CI workflow must run for pull requests")
    elif triggers["pull_request"] is not None:
        errors.append("pull_request must be unfiltered for the verification contract")
    push = triggers.get("push") if isinstance(triggers, dict) else None
    push_branches = push.get("branches") if isinstance(push, dict) else None
    if (push != {"branches": ["main"]} or not isinstance(push_branches, list)
            or any(not isinstance(branch, str) or not branch for branch in push_branches)):
        errors.append("CI workflow must run for pushes to main")
    permissions = document.get("permissions")
    if permissions != {"contents": "read"}:
        errors.append("CI workflow must grant only read access to repository contents")
    jobs = document.get("jobs")
    if not isinstance(jobs, dict) or set(jobs) != {"isolated-macos"}:
        errors.append("CI workflow must define exactly the isolated-macos job")
        job: dict[str, Any] = {}
    else:
        candidate = jobs["isolated-macos"]
        job = candidate if isinstance(candidate, dict) else {}
        if not isinstance(candidate, dict):
            errors.append("isolated-macos job must be a mapping")
    if job.get("runs-on") != "macos-15":
        errors.append("isolated-macos job must use macos-15")
    if job.get("timeout-minutes") != 60:
        errors.append("isolated-macos job must have the 60-minute timeout")
    if set(job) != {"runs-on", "timeout-minutes", "steps"}:
        errors.append("isolated-macos job contains unsupported or gating fields")
    if job.get("continue-on-error") is True:
        errors.append("isolated-macos job cannot ignore failures")
    steps = job.get("steps")
    if not isinstance(steps, list):
        errors.append("isolated-macos job must define a steps list")
        steps = []
    if len(steps) != 3:
        errors.append("CI workflow must contain exactly checkout, verification and evidence upload steps")
    elif (steps[0] != {"uses": "actions/checkout@v4"}
          or steps[1] != {"name": "Run local verification contract", "run": "make verify-ci"}
          or steps[2] != {
              "name": "Upload verification evidence", "if": "always()",
              "uses": "actions/upload-artifact@v4",
              "with": {
                  "name": "panesketch-verification-evidence",
                  "path": "artifacts/*-verify-ci/",
                  "if-no-files-found": "error",
              },
          }):
        errors.append("CI step order or active command fields do not match the verification contract")
    actions = [step for step in steps if isinstance(step, dict) and "uses" in step]
    checkouts = [step for step in actions if step.get("uses") == "actions/checkout@v4"]
    if len(checkouts) != 1:
        errors.append("CI workflow requires exactly one actions/checkout@v4 step")
    verifications = [step for step in steps if isinstance(step, dict) and "run" in step
                     and step.get("run") == "make verify-ci"]
    if len(verifications) != 1:
        errors.append("CI workflow requires exactly one active make verify-ci step")
    elif verifications[0].get("continue-on-error") is True:
        errors.append("CI verification step cannot ignore failures")
    uploads = [step for step in actions
               if step.get("uses") == "actions/upload-artifact@v4"]
    if len(uploads) != 1:
        errors.append("CI workflow requires exactly one actions/upload-artifact@v4 step")
    else:
        upload = uploads[0]
        settings = upload.get("with")
        if (upload.get("if") != "always()" or not isinstance(settings, dict)
                or settings.get("name") != "panesketch-verification-evidence"
                or settings.get("path") != "artifacts/*-verify-ci/"
                or settings.get("if-no-files-found") != "error"):
            errors.append("CI artifact upload must preserve the current run evidence on every outcome")
    unsupported_steps = [
        step for step in steps if not isinstance(step, dict)
        or set(step) - {"uses", "name", "run", "if", "with"}
    ]
    if unsupported_steps:
        errors.append("CI workflow contains unsupported step settings")
    if len(actions) + len(verifications) != len(steps):
        errors.append("CI workflow contains an unexpected step")
    if len(actions) != 2:
        errors.append("CI workflow must contain only checkout and evidence-upload actions")
    if len(verifications) == 1 and len(uploads) == 1:
        try:
            if steps.index(verifications[0]) >= steps.index(uploads[0]):
                errors.append("CI verification must run before evidence upload")
        except ValueError:
            errors.append("CI workflow step order is invalid")
    return errors


def validate_cask_template_text(
    text: str, version: str, *, ruby: str = "ruby",
) -> list[str]:
    errors: list[str] = []
    try:
        syntax = subprocess.run(
            [ruby, "-c", "-"], input=text, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as error:
        return [f"Ruby syntax checker could not run: {type(error).__name__}"]
    if syntax.returncode != 0:
        errors.append("Homebrew Cask template is not valid Ruby")
    lines = [line.strip() for line in text.splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    expected = [
        'cask "panesketch" do',
        f'version "{version}"',
        'sha256 "REPLACE_WITH_RELEASE_SHA256"',
        'url "https://github.com/REPLACE_OWNER/REPLACE_REPOSITORY/releases/download/v#{version}/PaneSketch-#{version}.dmg"',
        'name "PaneSketch"',
        'desc "Local-first macOS window layout editor"',
        'homepage "https://github.com/REPLACE_OWNER/REPLACE_REPOSITORY"',
        'app "PaneSketch.app"',
        'binary "PaneSketch.app/Contents/Helpers/panesketch"',
        'caveats do',
        "\"Accessibility access must be enabled in System Settings before moving other applications' windows.\"",
        'end',
        'uninstall quit: "dev.panesketch.PaneSketch"',
        'end',
    ]
    if lines != expected:
        errors.append("Homebrew Cask active statements do not match the single unconfigured candidate template")
    if not re.search(r"(?m)^# Draft only\. Replace the repository owner, exact release URL and SHA-256", text):
        errors.append("Homebrew Cask template must state that it is a draft")
    return errors


def _visible_markdown(text: str) -> str:
    if text.count("<!--") != text.count("-->"):
        return ""
    visible = re.sub(r"(?s)<!--.*?-->", " ", text)
    visible = re.sub(r"(?ms)^(```|~~~).*?^\1[ \t]*$", " ", visible)
    return visible


def validate_release_documents(
    english: str, simplified_chinese: str, release_notes: str, version: str,
) -> list[str]:
    errors: list[str] = []
    english_text = _visible_markdown(english)
    chinese_text = _visible_markdown(simplified_chinese)
    notes_text = _visible_markdown(release_notes)
    if not english_text or not chinese_text or not notes_text:
        return ["Release documentation contains an unclosed hidden comment or has no visible content"]
    if (f"{version} candidate" not in english_text.lower()
            or "make self-signed-dmg" not in english_text
            or "artifacts/release/" not in english_text
            or "locally generated self-signed certificate" not in english_text.lower()
            or "not an apple developer id" not in english_text.lower()
            or "not notarized" not in english_text.lower()
            or "gatekeeper acceptance" not in english_text.lower()
            or "clean installation" not in english_text.lower()
            or "upgrade validation" not in english_text.lower()):
        errors.append("English README must describe the candidate commands and unsigned install limits")
    if (f"{version} 候选版本" not in chinese_text
            or "make self-signed-dmg" not in chinese_text
            or "artifacts/release/" not in chinese_text
            or "本机生成的自签名证书" not in chinese_text
            or "不是 Apple Developer ID 签名" not in chinese_text
            or "公证" not in chinese_text
            or "Gatekeeper" not in chinese_text
            or "干净安装" not in chinese_text
            or "升级验证" not in chinese_text):
        errors.append("Simplified Chinese README must describe the candidate commands and unsigned install limits")
    expected_title = f"# PaneSketch {version} candidate · release notes draft"
    expected_state = "**State:** self-signed local candidate. Do not publish these notes as a completed release."
    if (expected_title not in notes_text or expected_state not in notes_text
            or "artifacts/release/" not in notes_text
            or "not notarized" not in notes_text.lower()
            or "public release provides a DMG" not in notes_text
            or "public download URL or release checksum is provided" in notes_text):
        errors.append("Release notes must match the self-signed candidate and its version")
    def has_positive_claim(text: str) -> bool:
        # Strip only the exact refuted signing predicate. Any following claim,
        # including another release gate joined with “and”, remains visible.
        text = re.sub(
            r"\b(?:it\s+is\s+)?(?:false|untrue|incorrect)\s+that\s+"
            r"(?:(?:(?:this|the)\s+)?candidate\s+is\s+)?signed"
            r"(?:\s+and\s+(?:is\s+)?notarized)?\b",
            " ", text, flags=re.IGNORECASE)
        text = re.sub(
            r"(?:并非|不属实(?:的是)?)\s*(?:(?:该|此|这个)\s*)?候选(?:版本|版)?"
            r"(?:已|已经)?签名(?:并(?:已|已经)?公证)?",
            " ", text)
        text = re.sub(r"self-signed with a free local identity|not signed by apple developer id|not signed|notarized,?\s+and have not passed", " ", text, flags=re.IGNORECASE)
        text = re.sub(r"a signed test update chain has not been run", " ", text, flags=re.IGNORECASE)
        text = re.sub(r"signed distribution,?\s+notarization,?\s+gatekeeper acceptance.*?remain incomplete", " ", text, flags=re.IGNORECASE)
        text = re.sub(r"signing and notarization:\s*", " ", text, flags=re.IGNORECASE)
        text = re.sub(r"尚未签名、公证|签名和公证分发仍待完成|签名与公证：", " ", text)
        clauses = re.split(r"[.!?;。！？；\n]|\s+but\s+|\s+and\s+|\s+但\s+|\s+而且\s+|、", text, flags=re.IGNORECASE)
        checks = (
            (r"Apple Developer ID(?: Application)? signed|由 Apple Developer ID 签名", r"(?:not signed by Apple Developer ID|不是 Apple Developer ID 签名|不属于 Apple Developer ID 签名|unsigned|未签名)"),
            (r"\bnotarized\b|公证", r"(?:not\s+notarized|unnotarized|尚未\s*公证|未\s*公证|仍待完成|仍未完成|未完成|outstanding|remain(?:s)?\s+incomplete)"),
            (r"passed?\s+(?:the\s+)?gatekeeper|通过(?:了)?\s*Gatekeeper", r"(?:not\s+passed|尚未\s*通过|未\s*通过|没有\s*通过|仍待完成|仍未完成|未完成|outstanding|remain(?:s)?\s+incomplete)"),
            (r"passed?\s+(?:the\s+)?(?:clean[- ]install|upgrade)(?:\s+validation)?|(?:干净安装|安装|升级)(?:验证|检查)?(?:已|已经)?通过", r"(?:not\s+passed|尚未\s*通过|未\s*通过|没有\s*通过|仍待完成|仍未完成|未完成|outstanding|remain(?:s)?\s+incomplete)"),
        )
        return any(
            re.search(term, clause, re.IGNORECASE)
            and not re.search(negative, clause, re.IGNORECASE)
            for clause in clauses for term, negative in checks
        )
    if has_positive_claim(english_text + "\n" + notes_text) or has_positive_claim(chinese_text):
        errors.append("Release documentation contains a positive signing, notarization, Gatekeeper or installation claim that contradicts the candidate state")
    return errors


def validate_packaged_json_shapes(manifest: object, actions_data: object) -> list[str]:
    """Reject valid JSON whose shape would cause unsafe release parsing."""
    errors: list[str] = []
    if not isinstance(manifest, dict):
        errors.append("package build manifest must be a JSON object")
    else:
        if not isinstance(manifest.get("artifacts"), dict):
            errors.append("package build manifest artifacts must be a JSON object")
        if not isinstance(manifest.get("sparkle"), dict):
            errors.append("package build manifest Sparkle metadata must be a JSON object")
    if not isinstance(actions_data, dict):
        errors.append("App Intents metadata must be a JSON object")
    else:
        if not isinstance(actions_data.get("actions"), dict):
            errors.append("App Intents actions must be a JSON object")
        if not isinstance(actions_data.get("autoShortcuts"), list):
            errors.append("App Intents autoShortcuts must be a JSON array")
    return errors

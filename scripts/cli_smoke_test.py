#!/usr/bin/env python3
from __future__ import annotations
import hashlib, json, os, pathlib, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main() -> int:
    environment = dict(os.environ)
    with tempfile.TemporaryDirectory(prefix="panesketch-cli-test-") as directory:
        environment["PANESKETCH_CONFIG_PATH"] = str(pathlib.Path(directory) / "config.json")
        binary = environment.get("PANESKETCH_CLI_BINARY")
        if binary:
            executable = pathlib.Path(binary)
            if not executable.is_file():
                print("PANESKETCH_CLI_BINARY does not name a built CLI executable")
                return 1
        else:
            build = subprocess.run(
                ["swift", "build", "-c", "release", "--product", "PaneSketchCLI"], cwd=ROOT,
                env=environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if build.returncode != 0:
                print("Could not build PaneSketchCLI for the isolated smoke test")
                print(build.stdout)
                return 1
            bin_path = subprocess.run(
                ["swift", "build", "-c", "release", "--show-bin-path"],
                cwd=ROOT, env=environment, text=True, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE)
            if bin_path.returncode != 0:
                print(f"Could not locate the built CLI: {bin_path.stderr}")
                return 1
            executable = pathlib.Path(bin_path.stdout.strip()) / "PaneSketchCLI"

        executable = executable.resolve()
        try:
            binary_path = executable.relative_to(ROOT.resolve())
        except ValueError:
            print("CLI smoke tests only accept a binary built inside this project")
            return 1
        if ".build" not in binary_path.parts:
            print("CLI smoke-test binary is outside the project build directory")
            return 1
        rejected_environment = dict(environment)
        rejected_environment["PANESKETCH_CLI_BINARY"] = "/usr/bin/true"
        rejected_override = subprocess.run(
            [sys.executable, str(pathlib.Path(__file__).resolve())],
            cwd=ROOT, env=rejected_environment, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=5)
        if rejected_override.returncode != 1 or "inside this project" not in rejected_override.stdout:
            print("CLI smoke test did not reject an unrelated external binary override")
            return 1
        binary_digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        print(f"CLI smoke-test binary: {binary_path}")
        print(f"CLI smoke-test binary SHA-256: {binary_digest}")

        def invoke(
            arguments: list[str], expected_status: int, timeout: float = 10.0
        ) -> subprocess.CompletedProcess[str]:
            result = subprocess.run(
                [str(executable), *arguments], cwd=ROOT, env=environment, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
            if result.returncode != expected_status:
                raise AssertionError(
                    f"CLI {arguments!r} returned {result.returncode}, expected {expected_status}; "
                    f"stdout={result.stdout!r} stderr={result.stderr!r}")
            return result

        commands = [
            ([], 2),
            (["--help"], 0),
            (["layouts", "list", "--json"], 0),
            (["config", "check", "--json"], 0),
            (["layouts", "export"], 2),
            (["layouts", "import"], 2),
            (["workspace", "apply"], 2),
            (["unknown"], 2),
        ]
        outputs: list[str] = []
        for command, expected_status in commands:
            result = invoke(command, expected_status)
            outputs.append(result.stdout + result.stderr)
        if "panesketch <command>" not in outputs[1]:
            print("CLI help did not include the command grammar")
            return 1
        layouts = json.loads(outputs[2])
        if {layout["id"] for layout in layouts} != {
            "developer-60-20-20", "halves", "thirds"
        }:
            print(f"Unexpected built-in layout identifiers: {layouts}")
            return 1
        config = json.loads(outputs[3])
        if not config["valid"] or config["layoutCount"] != 3:
            print(f"Unexpected config check result: {config}")
            return 1
        exported = pathlib.Path(directory) / "layout.json"
        export_result = invoke(
            ["layouts", "export", "--id", "thirds", "--output", str(exported)], 0)
        if not exported.exists():
            print(f"Layout export reported success without writing the file: {export_result.stdout}")
            return 1
        exported_text = exported.read_text(encoding="utf-8")
        for private_key in ("processSession", "windowToken", "displayID", "titleEquals"):
            if private_key in exported_text:
                print(f"Layout-only export unexpectedly included {private_key}")
                return 1
        import_result = invoke(
            ["layouts", "import", "--input", str(exported), "--json"], 0)
        imported = json.loads(import_result.stdout)
        if imported["name"] != "Thirds" or imported["id"] == "thirds":
            print(f"Unexpected imported layout: {imported}")
            return 1
        if invoke(["layouts", "export", "--id", "missing", "--output",
                   str(pathlib.Path(directory) / "missing.json")], 4).returncode != 4:
            return 1
        malformed = pathlib.Path(directory) / "malformed.json"
        malformed.write_text("{bad-json", encoding="utf-8")
        invoke(["layouts", "import", "--input", str(malformed)], 4)
        transfer_document = json.loads(exported_text)
        transfer_document["formatVersion"] = 2
        unknown_version = pathlib.Path(directory) / "unknown-version.json"
        unknown_version.write_text(json.dumps(transfer_document), encoding="utf-8")
        unknown_version_result = invoke(
            ["layouts", "import", "--input", str(unknown_version)], 4)
        if "layout-transfer-version-unsupported-2" not in unknown_version_result.stderr:
            print(f"Unsupported layout version was not reported clearly: {unknown_version_result.stderr}")
            return 1
        invalid_geometry_document = json.loads(exported_text)
        invalid_geometry_document["layout"]["root"]["split"]["ratio"] = 1.0
        invalid_geometry = pathlib.Path(directory) / "invalid-geometry.json"
        invalid_geometry.write_text(json.dumps(invalid_geometry_document), encoding="utf-8")
        invalid_geometry_result = invoke(
            ["layouts", "import", "--input", str(invalid_geometry)], 4)
        if "layout-transfer-invalid-layout" not in invalid_geometry_result.stderr:
            print(f"Invalid imported geometry was not rejected clearly: {invalid_geometry_result.stderr}")
            return 1
        oversized = pathlib.Path(directory) / "too-large.json"
        oversized.write_bytes(b" " * (1_048_577))
        oversized_result = invoke(
            ["layouts", "import", "--input", str(oversized)], 2)
        if "1 MiB" not in oversized_result.stderr:
            print(f"Oversized layout was not rejected safely: {oversized_result.stderr}")
            return 1
        fifo = pathlib.Path(directory) / "layout.fifo"
        os.mkfifo(fifo, 0o600)
        try:
            fifo_result = invoke(["layouts", "import", "--input", str(fifo)], 2, timeout=2.0)
        except subprocess.TimeoutExpired:
            print("CLI blocked while opening a FIFO as layout import input")
            return 1
        if "regular file" not in fifo_result.stderr.lower():
            print(f"Non-regular import input was not clearly rejected: {fifo_result.stderr}")
            return 1
        linked = pathlib.Path(directory) / "linked-layout.json"
        linked.symlink_to(exported)
        linked_result = invoke(
            ["layouts", "import", "--input", str(linked)], 2)
        if "regular file" not in linked_result.stderr.lower():
            print(f"Symbolic-link import was not rejected clearly: {linked_result.stderr}")
            return 1
        if pathlib.Path(environment["PANESKETCH_CONFIG_PATH"]).exists() is False:
            print("CLI did not persist the isolated initial layout catalog")
            return 1
    print("CLI help, catalog, config, import/export privacy, malformed/oversize/FIFO/symlink input, and exit codes passed")
    print("Accessibility/window commands were not invoked by this isolated smoke test")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
from __future__ import annotations

import os
import pathlib
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
PROBE = ROOT / ".build/debug/PaneSketchMutationLockProbe"


def wait_for_file(path: pathlib.Path, process: subprocess.Popen[bytes], timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and not path.exists():
        if process.poll() is not None:
            return False
        time.sleep(0.01)
    return path.exists()


def main() -> int:
    build = subprocess.run(
        [
            "swift", "build", "--target", "PaneSketchMutationLockProbe",
            "-Xswiftc", "-warnings-as-errors",
        ],
        cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    if build.returncode != 0:
        print(build.stdout)
        return build.returncode
    if not PROBE.is_file():
        print("SwiftPM did not produce the configuration-lock probe executable")
        return 1

    with tempfile.TemporaryDirectory(prefix="panesketch-document-lock-") as temporary:
        directory = pathlib.Path(temporary)
        lock = directory / "configuration.json.lock"
        ready = directory / "ready"
        release = directory / "release"
        holder = subprocess.Popen(
            [str(PROBE), "hold-document", str(lock), str(ready), str(release)])
        try:
            if not wait_for_file(ready, holder, 5):
                print("document-lock holder did not publish readiness")
                return 1
            started = time.monotonic()
            contender = subprocess.run(
                [str(PROBE), "try-document", str(lock), str(ready), str(release)],
                cwd=ROOT, check=False)
            elapsed = time.monotonic() - started
            if contender.returncode != 30:
                print(
                    f"contender returned {contender.returncode}, expected bounded timeout 30"
                )
                return 1
            if elapsed > 1.0:
                print(f"document-lock timeout exceeded one second: {elapsed:.3f}s")
                return 1

            release.write_text("release", encoding="utf-8")
            if holder.wait(timeout=5) != 0:
                print(f"document-lock holder returned {holder.returncode} after release")
                return 1
            after_release = subprocess.run(
                [str(PROBE), "once-document", str(lock), str(ready), str(release)],
                cwd=ROOT, check=False)
            if after_release.returncode != 0:
                print(f"document lock remained unavailable after release: {after_release.returncode}")
                return 1

            fifo = directory / "configuration.json"
            os.mkfifo(fifo, 0o600)
            try:
                fifo_read = subprocess.run(
                    [str(PROBE), "read-config", str(lock), str(ready), str(release)],
                    cwd=ROOT, check=False, timeout=2)
            except subprocess.TimeoutExpired:
                print("configuration read blocked on a FIFO")
                return 1
            if fifo_read.returncode != 40:
                print(
                    "configuration store did not promptly reject a FIFO: "
                    f"probe returned {fifo_read.returncode}"
                )
                return 1
        finally:
            if holder.poll() is None:
                release.touch()
                try:
                    holder.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    holder.kill()
                    holder.wait()

    print(
        "A separate process holding the configuration lock causes a finite timeout, and later "
        "configuration access succeeds after release, and FIFO configuration paths are rejected")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

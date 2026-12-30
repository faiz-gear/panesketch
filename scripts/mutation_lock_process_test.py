#!/usr/bin/env python3
from __future__ import annotations

import pathlib
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
PROBE = ROOT / ".build/debug/PaneSketchMutationLockProbe"


def main() -> int:
    build = subprocess.run(
        ["swift", "build", "--target", "PaneSketchMutationLockProbe", "-Xswiftc", "-warnings-as-errors"],
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if build.returncode != 0:
        print(build.stdout)
        return build.returncode
    if not PROBE.exists():
        print("SwiftPM did not produce the mutation lock probe executable")
        return 1

    with tempfile.TemporaryDirectory(prefix="panesketch-lock-process-") as temporary:
        directory = pathlib.Path(temporary)
        lock = directory / "commands.lock"
        ready = directory / "locked"
        release = directory / "release"
        hold = subprocess.Popen([str(PROBE), "hold", str(lock), str(ready), str(release)])
        try:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and not ready.exists():
                if hold.poll() is not None:
                    print(f"lock-holder exited early with {hold.returncode}")
                    return 1
                time.sleep(0.01)
            if not ready.exists():
                print("lock-holder did not publish its readiness marker")
                return 1

            contender = subprocess.run(
                [str(PROBE), "try", str(lock), str(ready), str(release)],
                cwd=ROOT,
                check=False,
            )
            if contender.returncode != 20:
                print(f"independent lock contender returned {contender.returncode}, expected 20")
                return 1

            release.write_text("release", encoding="utf-8")
            if hold.wait(timeout=5) != 0:
                print(f"lock-holder exited with {hold.returncode} after release")
                return 1
            after_release = subprocess.run(
                [str(PROBE), "once", str(lock), str(ready), str(release)],
                cwd=ROOT,
                check=False,
            )
            if after_release.returncode != 0:
                print(f"post-release lock acquisition returned {after_release.returncode}")
                return 1

        finally:
            if hold.poll() is None:
                release.touch()
                try:
                    hold.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    hold.kill()
                    hold.wait()

        killed_lock = directory / "killed-holder.lock"
        killed_ready = directory / "killed-holder-ready"
        killed_release = directory / "killed-holder-release"
        killed_holder = subprocess.Popen(
            [str(PROBE), "hold", str(killed_lock), str(killed_ready), str(killed_release)])
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and not killed_ready.exists():
            if killed_holder.poll() is not None:
                print(f"kill-probe lock-holder exited early with {killed_holder.returncode}")
                return 1
            time.sleep(0.01)
        if not killed_ready.exists():
            killed_holder.kill()
            killed_holder.wait()
            print("kill-probe lock-holder did not publish its readiness marker")
            return 1
        killed_holder.kill()
        killed_holder.wait(timeout=5)
        after_kill = subprocess.run(
            [str(PROBE), "once", str(killed_lock), str(killed_ready), str(killed_release)],
            cwd=ROOT,
            check=False,
        )
        if after_kill.returncode != 0:
            print(f"lock was not released after holder termination: {after_kill.returncode}")
            return 1

    print(
        "Independent processes serialize on the production mutation lock, release it normally, "
        "and recover it after holder termination")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

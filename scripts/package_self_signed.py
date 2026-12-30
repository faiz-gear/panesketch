#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import os
import pathlib
import secrets
import shutil
import subprocess
import sys
import tempfile
import platform
import json
from datetime import datetime, timezone

ROOT = pathlib.Path(__file__).resolve().parents[1]
RELEASES = ROOT / "artifacts/release"
BUILD = ROOT / ".build"


def run(command: list[str], *, capture: bool = False) -> str:
    result = subprocess.run(
        command, cwd=ROOT, text=True, check=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )
    return result.stdout.strip() if capture and result.stdout else ""


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def main() -> int:
    BUILD.mkdir(parents=True, exist_ok=True)
    RELEASES.mkdir(parents=True, exist_ok=True)
    password = secrets.token_urlsafe(36)
    with tempfile.TemporaryDirectory(prefix="panesketch-self-signing-", dir=BUILD) as temporary:
        work = pathlib.Path(temporary)
        key = work / "private-key.pem"
        certificate = work / "PaneSketch-Local-Signing-Certificate.pem"
        identity_file = work / "identity.p12"
        keychain = work / "panesketch-signing.keychain-db"
        run([
            "openssl", "req", "-new", "-x509", "-newkey", "rsa:3072",
            "-sha256", "-days", "825", "-nodes",
            "-keyout", str(key), "-out", str(certificate),
            "-subj", "/CN=PaneSketch Local Release/O=PaneSketch/C=US",
            "-addext", "basicConstraints=critical,CA:FALSE",
            "-addext", "keyUsage=critical,digitalSignature",
            "-addext", "extendedKeyUsage=codeSigning",
        ])
        key.chmod(0o600)
        run([
            "openssl", "pkcs12", "-export", "-out", str(identity_file),
            "-inkey", str(key), "-in", str(certificate),
            "-passout", f"pass:{password}", "-name", "PaneSketch Local Release",
        ])
        run(["security", "create-keychain", "-p", password, str(keychain)])
        run(["security", "unlock-keychain", "-p", password, str(keychain)])
        run([
            "security", "import", str(identity_file), "-k", str(keychain),
            "-P", password, "-T", "/usr/bin/codesign",
        ])
        fingerprint_output = run([
            "openssl", "x509", "-in", str(certificate), "-noout",
            "-fingerprint", "-sha1",
        ], capture=True)
        identity = fingerprint_output.rsplit("=", 1)[-1].replace(":", "").upper()
        if len(identity) != 40:
            raise RuntimeError("OpenSSL returned an invalid signing-certificate fingerprint")
        environment = os.environ.copy()
        environment.update({
            "PANESKETCH_SIGN_MODE": "self-signed",
            "PANESKETCH_SIGNING_IDENTITY": identity,
            "PANESKETCH_SIGNING_KEYCHAIN": str(keychain),
            "PANESKETCH_SIGNING_CERTIFICATE": str(certificate),
        })
        for script in ("package_app.py", "package_dmg.py"):
            subprocess.run([sys.executable, str(ROOT / "scripts" / script)], cwd=ROOT, env=environment, check=True)
        public_certificate = RELEASES / "PaneSketch-Local-Signing-Certificate.pem"
        shutil.copy2(certificate, public_certificate)
        public_certificate.chmod(0o644)
        app = RELEASES / "PaneSketch.app"
        version = os.environ.get("PANESKETCH_VERSION", "1.0.0")
        architecture = platform.machine()
        app_archive = RELEASES / f"PaneSketch-{version}-macos-{architecture}-self-signed.zip"
        subprocess.run([
            "ditto", "-c", "-k", "--sequesterRsrc", "--keepParent",
            str(app), str(app_archive),
        ], cwd=ROOT, check=True)
        manifest_path = RELEASES / "build-manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["artifacts"].update({
            "app_archive_name": app_archive.name,
            "app_archive_sha256": sha256_file(app_archive),
            "signing_certificate_name": public_certificate.name,
            "signing_certificate_sha256": sha256_file(public_certificate),
        })
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        dmg_name = manifest["artifacts"]["dmg_name"]
        checksum_names = sorted((dmg_name, app_archive.name, public_certificate.name))
        (RELEASES / "checksums.sha256").write_text(
            "".join(f"{sha256_file(RELEASES / name)}  {name}\n" for name in checksum_names),
            encoding="utf-8",
        )
        created = datetime.now(timezone.utc).isoformat()
        print(f"Self-signed identity fingerprint {identity}")
        print(f"Public certificate SHA-256 {sha256_file(public_certificate)}")
        print(f"Public certificate copied to {public_certificate}")
        print(f"Identity created at {created}; private key remains in a temporary Keychain only")
    print("The package is cryptographically self-signed but is not trusted by default, notarized, or Apple Developer ID signed.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError, RuntimeError) as error:
        print(f"Self-signed package creation failed: {error}", file=sys.stderr)
        raise SystemExit(1)

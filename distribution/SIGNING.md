# Signing and notarization

## Local self-signed candidate

Run `make self-signed-dmg` to build the local release candidate. The script generates a short-lived self-signed code-signing certificate, imports it into a temporary Keychain, signs the App, verifies the signature, creates the DMG and app ZIP, and publishes the public certificate and SHA-256 checksums under `artifacts/release/`. It does not change the user's system trust settings. The temporary Keychain and private key are deleted when packaging ends.

The public certificate can be used to inspect the signing identity. macOS does not trust this self-signed certificate by default. The package is not an Apple Developer ID artifact, is not notarized, and has not passed Gatekeeper, clean-install, upgrade, or production update validation. Do not bypass Gatekeeper globally.

The local manifest records the identity fingerprint, public-certificate hash, package hashes, and `codesign --verify --strict --deep` result. This verifies that the bundle was signed with the corresponding private key and that its sealed contents remain intact. It does not establish trust on another Mac.

## Developer ID distribution

For a future notarized release, the owner must provide a Developer ID Application identity and notarization credentials in a trusted environment. Build from a clean, reviewed tree. Sign nested code and helper executables before the app bundle, enable hardened runtime and only the minimum entitlements, submit with `notarytool`, wait for an accepted result, staple the ticket, then assess with Gatekeeper on a clean account. Keep credentials out of the repository and never expose them to pull-request jobs.

Sparkle 2.11.0 includes XPC services and an Autoupdate component. Its security documentation states that signed components may require the connecting client to have the same Team ID. A Developer ID workflow must therefore inspect every nested Sparkle executable and service, re-sign the embedded Sparkle code with the PaneSketch release identity in the supported order, then sign the containing app. Framework hash checks and successful verification of Sparkle's upstream signature do not prove this Team ID relationship. Validate the signed result with an isolated test feed and test key before using production update material.

Required formal evidence includes certificate identity and expiry, exact tree revision, build manifest, signing output, notarization submission and acceptance logs, stapling result, Gatekeeper assessment, codesign verification, and clean install, upgrade, and uninstall records. These Developer ID and notarization steps have not been performed. Sparkle's Team ID compatibility, update IPC, signed update application, and production update endpoint remain unverified.

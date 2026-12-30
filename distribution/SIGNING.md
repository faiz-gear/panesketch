# Signing and notarization

The package scripts create unsigned local artifacts. They do not access signing identities, submit notarization requests, staple tickets or modify Keychain state.

For a future release, the owner must provide a Developer ID Application identity and notarization credentials in a trusted environment. Build from a clean, reviewed tree. Sign nested code and helper executables before the app bundle, enable hardened runtime and only the minimum entitlements, submit with notarytool, wait for an accepted result, staple the ticket and validate with Gatekeeper on a clean account. Keep credentials out of the repository and never expose them to pull-request jobs.

Sparkle 2.11.0 includes XPC services and an Autoupdate component. Its security documentation states that signed components may require the connecting client to have the same Team ID. The final signing workflow must therefore inspect every nested Sparkle executable and service, re-sign the embedded Sparkle code with the PaneSketch release identity in the supported order, then sign the containing app. Framework hash checks and successful verification of Sparkle's upstream signature do not prove this Team ID relationship. Validate the signed result with an isolated test feed and test key before using production update material.

Required evidence includes the certificate identity and expiry, exact tree revision, build manifest, signing command output, notarization submission and acceptance logs, stapling result, spctl assessment, codesign verification, and a clean install / upgrade / uninstall record. None of these production steps has been run for this tree.

The local candidate manifest deliberately states signed=false and notarized=false. Sparkle's Team ID compatibility, update IPC, signed update application and production update endpoint have not been verified for this candidate.

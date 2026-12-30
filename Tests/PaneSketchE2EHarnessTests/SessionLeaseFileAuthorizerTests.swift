import CryptoKit
import Darwin
import Foundation
import PaneSketchE2EHarness
import XCTest

private actor MutableLeaseContextProvider: LeaseRuntimeContextProviding {
  var value: LeaseRuntimeContext
  init(_ value: LeaseRuntimeContext) { self.value = value }
  func context(
    for identity: HarnessRunIdentity, executionPlanSHA256: String
  ) async throws -> LeaseRuntimeContext { value }
  func update(_ context: LeaseRuntimeContext) { value = context }
}

final class SessionLeaseFileAuthorizerTests: XCTestCase {
  private let executionPlan = String(repeating: "d", count: 64)
  private let runIdentity = HarnessRunIdentity(
    runID: "run-file-authorization", sourceTreeSHA256: String(repeating: "c", count: 64),
    scenarioID: "E02")
  private let currentTime: Int64 = 1_798_620_000_000
  private let display = LeaseDisplay(
    identifierDigest: String(repeating: "a", count: 64),
    x: 0, y: 0, width: 1_440, height: 900, scale: 2)

  private func context(
    accessibilityTrusted: Bool = true, inputAuthorized: Bool = true
  ) -> LeaseRuntimeContext {
    LeaseRuntimeContext(
      runID: runIdentity.runID, sourceTreeSHA256: runIdentity.sourceTreeSHA256,
      executionPlanSHA256: executionPlan, auditSessionID: 42, runnerPID: 1_234,
      hostBundleIdentifier: "dev.panesketch.WindowTestHost",
      productBundleIdentifier: "dev.panesketch.PaneSketch",
      accessibilityTrusted: accessibilityTrusted, inputAuthorized: inputAuthorized,
      scenarioID: runIdentity.scenarioID, displays: [display])
  }

  private func signedLease(
    with issuer: P256.Signing.PrivateKey
  ) throws -> AuthenticatedSessionLease {
    let payload = SessionLeasePayload(
      runID: runIdentity.runID, sourceTreeSHA256: runIdentity.sourceTreeSHA256,
      executionPlanSHA256: executionPlan, auditSessionID: 42,
      issuedAtUnixMilliseconds: currentTime - 1_000,
      expiresAtUnixMilliseconds: currentTime + 60_000, runnerPID: 1_234,
      hostBundleIdentifier: "dev.panesketch.WindowTestHost",
      productBundleIdentifier: "dev.panesketch.PaneSketch",
      accessibilityTrusted: true, inputAuthorized: true,
      authorizedScenarioIDs: [runIdentity.scenarioID], displays: [display])
    let signature = try issuer.signature(for: SessionLeaseCanonicalEncoding.encode(payload))
    return AuthenticatedSessionLease(
      payload: payload,
      signatureHex: signature.rawRepresentation.map { String(format: "%02x", $0) }.joined())
  }

  private func writeLease(_ lease: AuthenticatedSessionLease, to url: URL, mode: Int = 0o600) throws
  {
    try SessionLeaseCodec.encode(lease).write(to: url)
    try FileManager.default.setAttributes(
      [.posixPermissions: mode], ofItemAtPath: url.path)
  }

  func testSecureLeaseFileIsRevalidatedAgainstCurrentRuntimeContextEachPhase() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLease-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("lease.json")
    let issuer = P256.Signing.PrivateKey()
    try writeLease(signedLease(with: issuer), to: url)
    let provider = MutableLeaseContextProvider(context())
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let fixedCurrentTime = currentTime
    let authorizer = SessionLeaseFileAuthorizer(
      fileURL: url, verifier: verifier, contextProvider: provider,
      now: { fixedCurrentTime })

    try await authorizer.authorize(
      runIdentity, executionPlanSHA256: executionPlan, phase: .beforeProcessLaunch)
    do {
      try await authorizer.authorize(
        runIdentity, executionPlanSHA256: String(repeating: "e", count: 64),
        phase: .beforeHostMutation)
      XCTFail("A different execution plan must not reuse this lease")
    } catch let error as SessionLeaseError {
      XCTAssertEqual(error, .executionPlanMismatch)
    }
    await provider.update(context(accessibilityTrusted: false))
    do {
      try await authorizer.authorize(
        runIdentity, executionPlanSHA256: executionPlan, phase: .beforeInput)
      XCTFail("A revoked live permission state must be rejected")
    } catch let error as SessionLeaseError {
      XCTAssertEqual(error, .permissionRevoked)
    }
  }

  func testLeaseFileRejectsSymlinkWrongPermissionsAndOversizedContents() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLeaseUnsafe-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let issuer = P256.Signing.PrivateKey()
    let lease = try signedLease(with: issuer)
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let provider = MutableLeaseContextProvider(context())
    let fixedCurrentTime = currentTime
    let regular = directory.appendingPathComponent("lease.json")
    let authorizer = SessionLeaseFileAuthorizer(
      fileURL: regular, verifier: verifier, contextProvider: provider,
      now: { fixedCurrentTime })
    try writeLease(lease, to: regular, mode: 0o640)
    do {
      try await authorizer.authorize(
        runIdentity, executionPlanSHA256: executionPlan, phase: .beforeProcessLaunch)
      XCTFail("Group-readable lease files must be rejected")
    } catch let error as LeaseFileAuthorizationError {
      XCTAssertEqual(error, .unsafeFile)
    }

    let target = directory.appendingPathComponent("actual.json")
    try writeLease(lease, to: target)
    let link = directory.appendingPathComponent("linked.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let symlinkAuthorizer = SessionLeaseFileAuthorizer(
      fileURL: link, verifier: verifier, contextProvider: provider,
      now: { fixedCurrentTime })
    do {
      try await symlinkAuthorizer.authorize(
        runIdentity, executionPlanSHA256: executionPlan, phase: .beforeProcessLaunch)
      XCTFail("A symlinked lease file must be rejected")
    } catch let error as LeaseFileAuthorizationError {
      XCTAssertEqual(error, .unavailable)
    }

    let oversized = directory.appendingPathComponent("oversized.json")
    try Data(repeating: 0x20, count: SessionLeaseCodec.maximumMessageBytes + 1).write(to: oversized)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oversized.path)
    let oversizedAuthorizer = SessionLeaseFileAuthorizer(
      fileURL: oversized, verifier: verifier, contextProvider: provider,
      now: { fixedCurrentTime })
    do {
      try await oversizedAuthorizer.authorize(
        runIdentity, executionPlanSHA256: executionPlan, phase: .beforeProcessLaunch)
      XCTFail("Oversized lease files must be rejected before reading")
    } catch let error as LeaseFileAuthorizationError {
      XCTAssertEqual(error, .unsafeFile)
    }
  }

  func testLeaseFileRejectsFIFOWithoutWaitingForAWriter() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLeaseFIFO-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fifo = directory.appendingPathComponent("lease.fifo")
    let createStatus = fifo.path.withCString { Darwin.mkfifo($0, 0o600) }
    XCTAssertEqual(createStatus, 0)
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let fixedCurrentTime = currentTime
    let authorizer = SessionLeaseFileAuthorizer(
      fileURL: fifo, verifier: verifier, contextProvider: MutableLeaseContextProvider(context()),
      now: { fixedCurrentTime })

    do {
      try await authorizer.authorize(
        runIdentity, executionPlanSHA256: executionPlan, phase: .beforeProcessLaunch)
      XCTFail("FIFO paths must be rejected before reading lease contents")
    } catch let error as LeaseFileAuthorizationError {
      XCTAssertEqual(error, .unsafeFile)
    }
  }
}

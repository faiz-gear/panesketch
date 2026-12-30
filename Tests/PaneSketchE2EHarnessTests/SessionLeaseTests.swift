import CryptoKit
import Foundation
import PaneSketchE2EHarness
import XCTest

final class SessionLeaseTests: XCTestCase {
  private let now: Int64 = 1_798_610_000_000
  private let sourceTree = String(repeating: "c", count: 64)
  private let executionPlan = String(repeating: "d", count: 64)
  private let display = LeaseDisplay(
    identifierDigest: String(repeating: "a", count: 64),
    x: -1_920, y: 0, width: 1_920, height: 1_080, scale: 2)

  private func payload(
    runID: String = "run-20261230-b2", source: String? = nil, plan: String? = nil,
    auditSessionID: UInt32 = 42,
    issued: Int64? = nil, expires: Int64? = nil, runnerPID: Int32 = 12_345,
    accessibilityTrusted: Bool = true, inputAuthorized: Bool = true,
    scenarios: [String] = ["E02"], displays: [LeaseDisplay]? = nil
  ) -> SessionLeasePayload {
    SessionLeasePayload(
      runID: runID, sourceTreeSHA256: source ?? sourceTree,
      executionPlanSHA256: plan ?? executionPlan, auditSessionID: auditSessionID,
      issuedAtUnixMilliseconds: issued ?? now - 5_000,
      expiresAtUnixMilliseconds: expires ?? now + 300_000,
      runnerPID: runnerPID, hostBundleIdentifier: "dev.panesketch.WindowTestHost",
      productBundleIdentifier: "dev.panesketch.PaneSketch",
      accessibilityTrusted: accessibilityTrusted, inputAuthorized: inputAuthorized,
      authorizedScenarioIDs: scenarios, displays: displays ?? [display])
  }

  private func context(
    runID: String = "run-20261230-b2", source: String? = nil, plan: String? = nil,
    auditSessionID: UInt32 = 42,
    runnerPID: Int32 = 12_345, accessibilityTrusted: Bool = true,
    inputAuthorized: Bool = true, scenarioID: String = "E02",
    displays: [LeaseDisplay]? = nil
  ) -> LeaseRuntimeContext {
    LeaseRuntimeContext(
      runID: runID, sourceTreeSHA256: source ?? sourceTree,
      executionPlanSHA256: plan ?? executionPlan,
      auditSessionID: auditSessionID, runnerPID: runnerPID,
      hostBundleIdentifier: "dev.panesketch.WindowTestHost",
      productBundleIdentifier: "dev.panesketch.PaneSketch",
      accessibilityTrusted: accessibilityTrusted, inputAuthorized: inputAuthorized,
      scenarioID: scenarioID, displays: displays ?? [display])
  }

  private func signed(
    _ payload: SessionLeasePayload, with issuer: P256.Signing.PrivateKey
  ) throws -> AuthenticatedSessionLease {
    let bytes = try SessionLeaseCanonicalEncoding.encode(payload)
    let signature = try issuer.signature(for: bytes)
    let hex = signature.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    return AuthenticatedSessionLease(payload: payload, signatureHex: hex)
  }

  func testValidLeaseIsVerifiedByPublicKeyOnlyVerifier() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let lease = try signed(payload(), with: issuer)
    XCTAssertNoThrow(try verifier.validate(lease, against: context(), nowUnixMilliseconds: now))
    XCTAssertEqual(try SessionLeaseCodec.decode(SessionLeaseCodec.encode(lease)), lease)
  }

  func testTamperedPayloadAndMalformedSignatureFailVerification() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let issued = try signed(payload(), with: issuer)
    let forged = AuthenticatedSessionLease(
      payload: payload(runnerPID: 99), signatureHex: issued.signatureHex)
    XCTAssertThrowsError(
      try verifier.validate(forged, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidSignature)
    }
    let truncated = AuthenticatedSessionLease(payload: issued.payload, signatureHex: "00")
    XCTAssertThrowsError(
      try verifier.validate(truncated, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidSignature)
    }
  }

  func testLeaseRejectsWrongRunSessionPIDBundleAndUnauthorizedScenario() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let lease = try signed(payload(), with: issuer)
    let wrongContexts = [
      context(runID: "other-run"), context(auditSessionID: 91),
      context(source: String(repeating: "b", count: 64)),
      context(plan: String(repeating: "b", count: 64)),
      context(runnerPID: 99), context(scenarioID: "E07"),
    ]
    let expectedErrors: [SessionLeaseError] = [
      .invalidRunBinding, .invalidSessionBinding, .sourceTreeMismatch,
      .executionPlanMismatch, .invalidProcessBinding, .scenarioNotAuthorized,
    ]
    for (runtime, expected) in zip(wrongContexts, expectedErrors) {
      XCTAssertThrowsError(try verifier.validate(lease, against: runtime, nowUnixMilliseconds: now))
      {
        XCTAssertEqual($0 as? SessionLeaseError, expected)
      }
    }
    let original = payload()
    let badBundle = SessionLeasePayload(
      runID: original.runID, sourceTreeSHA256: original.sourceTreeSHA256,
      executionPlanSHA256: original.executionPlanSHA256, auditSessionID: original.auditSessionID,
      issuedAtUnixMilliseconds: original.issuedAtUnixMilliseconds,
      expiresAtUnixMilliseconds: original.expiresAtUnixMilliseconds,
      runnerPID: original.runnerPID, hostBundleIdentifier: "other.host/../../process",
      productBundleIdentifier: original.productBundleIdentifier,
      accessibilityTrusted: true, inputAuthorized: true,
      authorizedScenarioIDs: original.authorizedScenarioIDs, displays: original.displays)
    XCTAssertThrowsError(
      try verifier.validate(
        try signed(badBundle, with: issuer), against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidBundleBinding)
    }
  }

  func testExpiredOverlongFutureAndOverflowLeasesAreRejected() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let expired = try signed(payload(issued: now - 20_000, expires: now - 1), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(expired, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .leaseExpired)
    }
    let overlong = try signed(
      payload(
        issued: now - 10,
        expires: now + P256SessionLeaseVerifier.maximumLifetimeMilliseconds + 1), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(overlong, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidLifetime)
    }
    let future = try signed(payload(issued: now + 10_000, expires: now + 20_000), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(future, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidLifetime)
    }
    let overflow = try signed(payload(issued: Int64.min, expires: Int64.max), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(overflow, against: context(), nowUnixMilliseconds: Int64.max)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidLifetime)
    }
  }

  func testLeaseRequiresLivePermissionStateAndExactDisplayInventory() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    let lease = try signed(payload(), with: issuer)
    let noAXClaim = try signed(payload(accessibilityTrusted: false), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(noAXClaim, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .permissionNotPreauthorized)
    }
    XCTAssertThrowsError(
      try verifier.validate(
        lease, against: context(accessibilityTrusted: false), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .permissionRevoked)
    }
    XCTAssertThrowsError(
      try verifier.validate(
        lease, against: context(inputAuthorized: false), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .permissionRevoked)
    }
    let changed = LeaseDisplay(
      identifierDigest: String(repeating: "b", count: 64),
      x: -1_920, y: 0, width: 1_920, height: 1_080, scale: 2)
    XCTAssertThrowsError(
      try verifier.validate(
        lease, against: context(displays: [changed]), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .displayInventoryChanged)
    }
    let duplicate = try signed(payload(displays: [display, display]), with: issuer)
    XCTAssertThrowsError(
      try verifier.validate(duplicate, against: context(), nowUnixMilliseconds: now)
    ) {
      XCTAssertEqual($0 as? SessionLeaseError, .invalidDisplayInventory)
    }
  }

  func testUnknownDuplicateAndExcessiveScenarioListsAreRejected() throws {
    let issuer = P256.Signing.PrivateKey()
    let verifier = try P256SessionLeaseVerifier(
      publicKeyRepresentation: issuer.publicKey.x963Representation)
    for scenarios in [["E02", "E02"], ["E02", "E99"], Array(repeating: "E02", count: 13)] {
      let lease = try signed(payload(scenarios: scenarios), with: issuer)
      XCTAssertThrowsError(
        try verifier.validate(lease, against: context(), nowUnixMilliseconds: now)
      ) {
        XCTAssertEqual($0 as? SessionLeaseError, .scenarioNotAuthorized)
      }
    }
  }

  func testMalformedPinnedPublicKeyIsRejected() {
    XCTAssertThrowsError(try P256SessionLeaseVerifier(publicKeyRepresentation: Data([0, 1, 2]))) {
      XCTAssertEqual($0 as? SessionLeaseError, .malformedPublicKey)
    }
  }

  func testLeaseCodecRejectsUnknownFieldsMalformedPayloadAndOversizedInput() throws {
    let issuer = P256.Signing.PrivateKey()
    let lease = try signed(payload(), with: issuer)
    var envelope = try XCTUnwrap(
      JSONSerialization.jsonObject(with: SessionLeaseCodec.encode(lease)) as? [String: Any])
    envelope["observedFrame"] = ["x": 0, "y": 0, "width": 100, "height": 100]
    XCTAssertThrowsError(
      try SessionLeaseCodec.decode(JSONSerialization.data(withJSONObject: envelope))
    ) {
      XCTAssertEqual($0 as? SessionLeaseCodecError, .unexpectedFields)
    }
    XCTAssertThrowsError(try SessionLeaseCodec.decode(Data("{\"payload\":null}".utf8))) {
      XCTAssertEqual($0 as? SessionLeaseCodecError, .unexpectedFields)
    }
    XCTAssertThrowsError(
      try SessionLeaseCodec.decode(
        Data(repeating: 0x20, count: SessionLeaseCodec.maximumMessageBytes + 1))
    ) {
      XCTAssertEqual($0 as? SessionLeaseCodecError, .messageTooLarge)
    }
  }
}

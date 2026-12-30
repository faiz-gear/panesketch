import CryptoKit
import Darwin
import Foundation

public struct LeaseDisplay: Codable, Equatable, Sendable {
  /// A per-run salted identifier hash. Raw display names and serials are excluded.
  public let identifierDigest: String
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double
  public let scale: Double

  public init(
    identifierDigest: String, x: Double, y: Double, width: Double, height: Double, scale: Double
  ) {
    self.identifierDigest = identifierDigest
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.scale = scale
  }
}

public struct SessionLeasePayload: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let sourceTreeSHA256: String
  public let executionPlanSHA256: String
  public let auditSessionID: UInt32
  public let issuedAtUnixMilliseconds: Int64
  public let expiresAtUnixMilliseconds: Int64
  public let runnerPID: Int32
  public let hostBundleIdentifier: String
  public let productBundleIdentifier: String
  public let accessibilityTrusted: Bool
  public let inputAuthorized: Bool
  public let authorizedScenarioIDs: [String]
  public let displays: [LeaseDisplay]

  public init(
    runID: String, sourceTreeSHA256: String, executionPlanSHA256: String,
    auditSessionID: UInt32, issuedAtUnixMilliseconds: Int64,
    expiresAtUnixMilliseconds: Int64, runnerPID: Int32, hostBundleIdentifier: String,
    productBundleIdentifier: String, accessibilityTrusted: Bool, inputAuthorized: Bool,
    authorizedScenarioIDs: [String], displays: [LeaseDisplay]
  ) {
    self.schemaVersion = 1
    self.runID = runID
    self.sourceTreeSHA256 = sourceTreeSHA256
    self.executionPlanSHA256 = executionPlanSHA256
    self.auditSessionID = auditSessionID
    self.issuedAtUnixMilliseconds = issuedAtUnixMilliseconds
    self.expiresAtUnixMilliseconds = expiresAtUnixMilliseconds
    self.runnerPID = runnerPID
    self.hostBundleIdentifier = hostBundleIdentifier
    self.productBundleIdentifier = productBundleIdentifier
    self.accessibilityTrusted = accessibilityTrusted
    self.inputAuthorized = inputAuthorized
    self.authorizedScenarioIDs = authorizedScenarioIDs
    self.displays = displays
  }
}

public struct AuthenticatedSessionLease: Codable, Equatable, Sendable {
  public let payload: SessionLeasePayload
  public let signatureHex: String

  public init(payload: SessionLeasePayload, signatureHex: String) {
    self.payload = payload
    self.signatureHex = signatureHex
  }
}

public struct LeaseRuntimeContext: Equatable, Sendable {
  public let runID: String
  public let sourceTreeSHA256: String
  public let executionPlanSHA256: String
  public let auditSessionID: UInt32
  public let runnerPID: Int32
  public let hostBundleIdentifier: String
  public let productBundleIdentifier: String
  public let accessibilityTrusted: Bool
  public let inputAuthorized: Bool
  public let scenarioID: String
  public let displays: [LeaseDisplay]

  public init(
    runID: String, sourceTreeSHA256: String, executionPlanSHA256: String,
    auditSessionID: UInt32, runnerPID: Int32,
    hostBundleIdentifier: String, productBundleIdentifier: String,
    accessibilityTrusted: Bool, inputAuthorized: Bool,
    scenarioID: String, displays: [LeaseDisplay]
  ) {
    self.runID = runID
    self.sourceTreeSHA256 = sourceTreeSHA256
    self.executionPlanSHA256 = executionPlanSHA256
    self.auditSessionID = auditSessionID
    self.runnerPID = runnerPID
    self.hostBundleIdentifier = hostBundleIdentifier
    self.productBundleIdentifier = productBundleIdentifier
    self.accessibilityTrusted = accessibilityTrusted
    self.inputAuthorized = inputAuthorized
    self.scenarioID = scenarioID
    self.displays = displays
  }
}

public enum SessionLeaseError: Error, Equatable, Sendable {
  case malformedPublicKey
  case invalidSignature
  case invalidRunBinding
  case sourceTreeMismatch
  case executionPlanMismatch
  case invalidSessionBinding
  case invalidProcessBinding
  case invalidBundleBinding
  case invalidLifetime
  case leaseExpired
  case permissionNotPreauthorized
  case permissionRevoked
  case scenarioNotAuthorized
  case invalidDisplayInventory
  case displayInventoryChanged
}

/// Canonical bytes signed by the isolated-session lease issuer.
public enum SessionLeaseCanonicalEncoding {
  public static func encode(_ payload: SessionLeasePayload) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(payload)
  }
}

/// The runner receives only a pinned issuer public key. Signing authority belongs outside this module.
public struct P256SessionLeaseVerifier: Sendable {
  private let publicKeyRepresentation: Data
  public static let maximumLifetimeMilliseconds: Int64 = 15 * 60 * 1_000
  public static let clockSkewAllowanceMilliseconds: Int64 = 5_000
  private static let validScenarioIDs = Set((1...12).map { String(format: "E%02d", $0) })

  public init(publicKeyRepresentation: Data) throws {
    do { _ = try P256.Signing.PublicKey(x963Representation: publicKeyRepresentation) } catch {
      throw SessionLeaseError.malformedPublicKey
    }
    self.publicKeyRepresentation = publicKeyRepresentation
  }

  public func validate(
    _ lease: AuthenticatedSessionLease, against context: LeaseRuntimeContext,
    nowUnixMilliseconds: Int64
  ) throws {
    let publicKey: P256.Signing.PublicKey
    do { publicKey = try P256.Signing.PublicKey(x963Representation: publicKeyRepresentation) } catch
    { throw SessionLeaseError.malformedPublicKey }
    let signedBytes = try SessionLeaseCanonicalEncoding.encode(lease.payload)
    guard let signatureData = Self.data(fromLowercaseHex: lease.signatureHex),
      let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signatureData),
      publicKey.isValidSignature(signature, for: signedBytes)
    else { throw SessionLeaseError.invalidSignature }

    let payload = lease.payload
    guard payload.schemaVersion == 1, payload.runID == context.runID,
      Self.isValidToken(payload.runID)
    else { throw SessionLeaseError.invalidRunBinding }
    guard Self.validDigest(payload.sourceTreeSHA256),
      payload.sourceTreeSHA256 == context.sourceTreeSHA256
    else { throw SessionLeaseError.sourceTreeMismatch }
    guard Self.validDigest(payload.executionPlanSHA256),
      payload.executionPlanSHA256 == context.executionPlanSHA256
    else { throw SessionLeaseError.executionPlanMismatch }
    guard payload.auditSessionID > 0, payload.auditSessionID == context.auditSessionID else {
      throw SessionLeaseError.invalidSessionBinding
    }
    guard payload.runnerPID > 0, payload.runnerPID == context.runnerPID else {
      throw SessionLeaseError.invalidProcessBinding
    }
    guard payload.hostBundleIdentifier == context.hostBundleIdentifier,
      payload.productBundleIdentifier == context.productBundleIdentifier,
      Self.isValidBundleIdentifier(payload.hostBundleIdentifier),
      Self.isValidBundleIdentifier(payload.productBundleIdentifier)
    else { throw SessionLeaseError.invalidBundleBinding }

    let (lifetime, lifetimeOverflow) = payload.expiresAtUnixMilliseconds
      .subtractingReportingOverflow(payload.issuedAtUnixMilliseconds)
    let (latestIssueTime, skewOverflow) =
      nowUnixMilliseconds
      .addingReportingOverflow(Self.clockSkewAllowanceMilliseconds)
    guard !lifetimeOverflow, !skewOverflow, lifetime > 0,
      lifetime <= Self.maximumLifetimeMilliseconds,
      payload.issuedAtUnixMilliseconds <= latestIssueTime
    else { throw SessionLeaseError.invalidLifetime }
    guard nowUnixMilliseconds <= payload.expiresAtUnixMilliseconds else {
      throw SessionLeaseError.leaseExpired
    }

    guard payload.accessibilityTrusted, payload.inputAuthorized else {
      throw SessionLeaseError.permissionNotPreauthorized
    }
    guard context.accessibilityTrusted, context.inputAuthorized else {
      throw SessionLeaseError.permissionRevoked
    }
    guard Self.validScenarioSet(payload.authorizedScenarioIDs),
      payload.authorizedScenarioIDs.contains(context.scenarioID),
      Self.validScenarioIDs.contains(context.scenarioID)
    else { throw SessionLeaseError.scenarioNotAuthorized }
    guard Self.validDisplayInventory(payload.displays),
      Self.validDisplayInventory(context.displays)
    else { throw SessionLeaseError.invalidDisplayInventory }
    guard
      payload.displays.sorted(by: { $0.identifierDigest < $1.identifierDigest })
        == context.displays.sorted(by: { $0.identifierDigest < $1.identifierDigest })
    else { throw SessionLeaseError.displayInventoryChanged }
  }

  private static func data(fromLowercaseHex hex: String) -> Data? {
    guard hex.utf8.count == 128 else { return nil }
    let bytes = Array(hex.utf8)
    var result = Data(capacity: bytes.count / 2)
    for index in stride(from: 0, to: bytes.count, by: 2) {
      guard let high = nibble(bytes[index]), let low = nibble(bytes[index + 1]) else { return nil }
      result.append((high << 4) | low)
    }
    return result
  }

  private static func nibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: byte - 48
    case 97...102: byte - 87
    default: nil
    }
  }

  private static func validScenarioSet(_ scenarios: [String]) -> Bool {
    !scenarios.isEmpty && scenarios.count <= validScenarioIDs.count
      && Set(scenarios).count == scenarios.count
      && scenarios.allSatisfy { validScenarioIDs.contains($0) }
  }

  private static func validDisplayInventory(_ displays: [LeaseDisplay]) -> Bool {
    guard !displays.isEmpty, displays.count <= 8 else { return false }
    let digests = displays.map(\.identifierDigest)
    guard Set(digests).count == displays.count else { return false }
    return displays.allSatisfy { display in
      display.identifierDigest.count == 64
        && display.identifierDigest.unicodeScalars.allSatisfy {
          CharacterSet(charactersIn: "0123456789abcdef").contains($0)
        }
        && display.x.isFinite && abs(display.x) <= 1_000_000
        && display.y.isFinite && abs(display.y) <= 1_000_000
        && display.width.isFinite && display.width >= 320 && display.width <= 16_384
        && display.height.isFinite && display.height >= 240 && display.height <= 16_384
        && display.scale.isFinite && display.scale >= 0.5 && display.scale <= 4
    }
  }

  private static func isValidToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
      }
  }

  private static func isValidBundleIdentifier(_ value: String) -> Bool {
    let components = value.split(separator: ".")
    return value.count >= 3 && value.count <= 255 && components.count >= 2
      && components.allSatisfy { component in
        !component.isEmpty
          && component.unicodeScalars.allSatisfy {
            CharacterSet(
              charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-"
            )
            .contains($0)
          }
      }
  }

  private static func validDigest(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }
}

public protocol LeaseRuntimeContextProviding: Sendable {
  /// This port must read fresh OS process, session, permission and display state on every call.
  func context(
    for identity: HarnessRunIdentity, executionPlanSHA256: String
  ) async throws -> LeaseRuntimeContext
}

public enum LeaseFileAuthorizationError: Error, Equatable, Sendable {
  case unavailable
  case unsafeFile
  case invalidContents
  case identityMismatch
}

/// Reads a mode-0600 lease through a no-follow descriptor and verifies its current runtime context.
public struct SessionLeaseFileAuthorizer: HarnessSessionAuthorizing, Sendable {
  private let fileURL: URL
  private let verifier: P256SessionLeaseVerifier
  private let contextProvider: any LeaseRuntimeContextProviding
  private let now: @Sendable () -> Int64

  public init(
    fileURL: URL, verifier: P256SessionLeaseVerifier,
    contextProvider: any LeaseRuntimeContextProviding,
    now: @escaping @Sendable () -> Int64
  ) {
    self.fileURL = fileURL
    self.verifier = verifier
    self.contextProvider = contextProvider
    self.now = now
  }

  public func authorize(
    _ identity: HarnessRunIdentity, executionPlanSHA256: String,
    phase: HarnessRunnerPhase
  ) async throws {
    let data = try readSecureLeaseFile()
    let lease: AuthenticatedSessionLease
    do { lease = try SessionLeaseCodec.decode(data) } catch {
      throw LeaseFileAuthorizationError.invalidContents
    }
    guard lease.payload.sourceTreeSHA256 == identity.sourceTreeSHA256 else {
      throw SessionLeaseError.sourceTreeMismatch
    }
    guard lease.payload.executionPlanSHA256 == executionPlanSHA256 else {
      throw SessionLeaseError.executionPlanMismatch
    }
    let context = try await contextProvider.context(
      for: identity, executionPlanSHA256: executionPlanSHA256)
    guard context.runID == identity.runID, context.sourceTreeSHA256 == identity.sourceTreeSHA256,
      context.executionPlanSHA256 == executionPlanSHA256, context.scenarioID == identity.scenarioID
    else {
      throw LeaseFileAuthorizationError.identityMismatch
    }
    try verifier.validate(lease, against: context, nowUnixMilliseconds: now())
    _ = phase
  }

  private func readSecureLeaseFile() throws -> Data {
    guard fileURL.isFileURL, fileURL.path.hasPrefix("/") else {
      throw LeaseFileAuthorizationError.unavailable
    }
    // A FIFO must reach fstat and fail the regular-file check without waiting for a writer.
    let descriptor = Darwin.open(fileURL.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw LeaseFileAuthorizationError.unavailable }
    defer { _ = Darwin.close(descriptor) }
    var information = stat()
    guard Darwin.fstat(descriptor, &information) == 0 else {
      throw LeaseFileAuthorizationError.unavailable
    }
    let fileType = information.st_mode & mode_t(S_IFMT)
    let owner = uid_t(Darwin.geteuid())
    let permissions = information.st_mode & 0o777
    guard fileType == mode_t(S_IFREG), information.st_uid == owner,
      permissions == 0o600, information.st_size > 0,
      information.st_size <= off_t(SessionLeaseCodec.maximumMessageBytes)
    else { throw LeaseFileAuthorizationError.unsafeFile }

    let expectedCount = Int(information.st_size)
    var bytes = [UInt8](repeating: 0, count: expectedCount)
    var offset = 0
    while offset < expectedCount {
      let count = bytes.withUnsafeMutableBytes { buffer -> Int in
        guard let baseAddress = buffer.baseAddress else { return -1 }
        return Darwin.read(descriptor, baseAddress.advanced(by: offset), expectedCount - offset)
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw LeaseFileAuthorizationError.unavailable }
      offset += count
    }
    var finalInformation = stat()
    guard Darwin.fstat(descriptor, &finalInformation) == 0,
      finalInformation.st_size == information.st_size,
      finalInformation.st_mtimespec.tv_sec == information.st_mtimespec.tv_sec,
      finalInformation.st_mtimespec.tv_nsec == information.st_mtimespec.tv_nsec
    else { throw LeaseFileAuthorizationError.unavailable }
    return Data(bytes)
  }
}

public enum SessionLeaseCodecError: Error, Equatable, Sendable {
  case messageTooLarge
  case malformedJSON
  case unexpectedFields
}

public enum SessionLeaseCodec {
  public static let maximumMessageBytes = 65_536
  private static let envelopeKeys: Set<String> = ["payload", "signatureHex"]
  private static let payloadKeys: Set<String> = [
    "schemaVersion", "runID", "sourceTreeSHA256", "executionPlanSHA256",
    "auditSessionID", "issuedAtUnixMilliseconds",
    "expiresAtUnixMilliseconds", "runnerPID", "hostBundleIdentifier",
    "productBundleIdentifier", "accessibilityTrusted", "inputAuthorized",
    "authorizedScenarioIDs", "displays",
  ]
  private static let displayKeys: Set<String> = [
    "identifierDigest", "x", "y", "width", "height", "scale",
  ]

  public static func encode(_ lease: AuthenticatedSessionLease) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(lease)
    guard data.count <= maximumMessageBytes else { throw SessionLeaseCodecError.messageTooLarge }
    return data
  }

  public static func decode(_ data: Data) throws -> AuthenticatedSessionLease {
    guard data.count <= maximumMessageBytes else { throw SessionLeaseCodecError.messageTooLarge }
    let object: Any
    do { object = try JSONSerialization.jsonObject(with: data) } catch {
      throw SessionLeaseCodecError.malformedJSON
    }
    guard let envelope = object as? [String: Any] else {
      throw SessionLeaseCodecError.malformedJSON
    }
    guard Set(envelope.keys) == envelopeKeys,
      let payload = envelope["payload"] as? [String: Any],
      Set(payload.keys) == payloadKeys,
      let displays = payload["displays"] as? [[String: Any]], displays.count <= 8,
      displays.allSatisfy({ Set($0.keys) == displayKeys })
    else { throw SessionLeaseCodecError.unexpectedFields }
    do { return try JSONDecoder().decode(AuthenticatedSessionLease.self, from: data) } catch {
      throw SessionLeaseCodecError.malformedJSON
    }
  }
}

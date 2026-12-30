import CryptoKit
import Darwin
import Foundation

public enum HarnessRunRegistryError: Error, Equatable, Sendable {
  case invalidReservation
  case alreadyReserved
  case unsafeDirectory
  case storageFailure
}

/// Permanently consumes a run identifier and its channel nonce before any external side effect.
/// The exclusive files are private, redacted tombstones. They intentionally remain after a run so
/// a crashed or completed run cannot make its signed lease reusable.
public protocol HarnessRunReserving: Sendable {
  func reserve(
    identity: HarnessRunIdentity, runNonce: String, executionPlanSHA256: String
  ) async throws
}

/// Cross-process, fail-closed one-shot run and channel-nonce reservation.
public actor FileHarnessRunRegistry: HarnessRunReserving {
  private let directoryDescriptor: Int32

  public init(artifactsRootURL: URL) throws {
    let rootPath = artifactsRootURL.path
    let components = rootPath.split(separator: "/", omittingEmptySubsequences: true)
    guard artifactsRootURL.isFileURL, rootPath.hasPrefix("/"), !rootPath.contains("\0"),
      !rootPath.hasSuffix("/"), !components.contains("."), !components.contains("..")
    else { throw HarnessRunRegistryError.unsafeDirectory }
    let rootDescriptor = try Self.openDirectoryPathWithoutFollowingComponents(rootPath)
    defer { _ = Darwin.close(rootDescriptor) }
    var rootInformation = stat()
    guard Darwin.fstat(rootDescriptor, &rootInformation) == 0,
      rootInformation.st_uid == uid_t(Darwin.geteuid()),
      rootInformation.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      rootInformation.st_mode & 0o022 == 0
    else { throw HarnessRunRegistryError.unsafeDirectory }

    let registryName = "e2e-run-registry"
    let createStatus = registryName.withCString {
      Darwin.mkdirat(rootDescriptor, $0, 0o700)
    }
    if createStatus != 0, errno != EEXIST {
      throw HarnessRunRegistryError.storageFailure
    }
    let registryDescriptor = registryName.withCString {
      Darwin.openat(rootDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard registryDescriptor >= 0 else { throw HarnessRunRegistryError.unsafeDirectory }
    var registryInformation = stat()
    guard Darwin.fstat(registryDescriptor, &registryInformation) == 0,
      registryInformation.st_uid == uid_t(Darwin.geteuid()),
      registryInformation.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      registryInformation.st_mode & 0o777 == 0o700
    else {
      _ = Darwin.close(registryDescriptor)
      throw HarnessRunRegistryError.unsafeDirectory
    }
    self.directoryDescriptor = registryDescriptor
  }

  deinit { _ = Darwin.close(directoryDescriptor) }

  public func reserve(
    identity: HarnessRunIdentity, runNonce: String, executionPlanSHA256: String
  ) throws {
    guard Self.isValidToken(identity.runID), Self.isValidToken(runNonce),
      Self.isValidDigest(identity.sourceTreeSHA256),
      identity.scenarioID.range(of: "^E(0[1-9]|1[0-2])$", options: .regularExpression) != nil,
      Self.isValidDigest(executionPlanSHA256)
    else { throw HarnessRunRegistryError.invalidReservation }

    let runFilename = "run-\(Self.sha256(identity.runID)).used"
    let nonceFilename = "nonce-\(Self.sha256(runNonce)).used"
    try createExclusiveMarker(runFilename)
    // If this second marker conflicts, the first remains consumed. This favors replay safety over
    // recovering a partially reserved identity after a nonce collision.
    try createExclusiveMarker(nonceFilename)
    guard Darwin.fsync(directoryDescriptor) == 0 else {
      throw HarnessRunRegistryError.storageFailure
    }
  }

  private func createExclusiveMarker(_ filename: String) throws {
    let descriptor = filename.withCString {
      Darwin.openat(
        directoryDescriptor, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }
    guard descriptor >= 0 else {
      if errno == EEXIST { throw HarnessRunRegistryError.alreadyReserved }
      throw HarnessRunRegistryError.storageFailure
    }
    guard Darwin.fsync(descriptor) == 0 else {
      _ = Darwin.close(descriptor)
      throw HarnessRunRegistryError.storageFailure
    }
    guard Darwin.close(descriptor) == 0 else { throw HarnessRunRegistryError.storageFailure }
  }

  private static func openDirectoryPathWithoutFollowingComponents(_ path: String) throws -> Int32 {
    var current = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard current >= 0 else { throw HarnessRunRegistryError.unsafeDirectory }
    for component in path.dropFirst().split(separator: "/") {
      let next = component.withCString {
        Darwin.openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard next >= 0 else {
        _ = Darwin.close(current)
        throw HarnessRunRegistryError.unsafeDirectory
      }
      _ = Darwin.close(current)
      current = next
    }
    return current
  }

  private static func sha256(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static func isValidToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet(
          charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        ).contains($0)
      }
  }

  private static func isValidDigest(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }
}

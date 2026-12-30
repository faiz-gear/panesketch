import Darwin
import Foundation

public enum RunOwnedConfigurationReadError: Error, Equatable, Sendable {
  case invalidPath
  case unsafeRoot
  case unsafeRunDirectory
  case unsafeFile
  case fileTooLarge
  case readFailed
  case changedDuringRead
}

/// Reads only a direct child of a private run directory through no-follow descriptors.
/// Callers may pass these bytes to a process adapter which publishes a fresh private copy.
public actor RunOwnedConfigurationFileReader {
  public static let maximumConfigurationBytes = 1_048_576

  private let rootDescriptor: Int32
  private let rootPath: String

  public init(artifactsRootURL: URL) throws {
    guard artifactsRootURL.isFileURL else {
      throw RunOwnedConfigurationReadError.invalidPath
    }
    let path = artifactsRootURL.path
    guard path.hasPrefix("/"), !path.contains("\0"), path != "/", !path.hasSuffix("/"),
      !path.split(separator: "/").contains("."), !path.split(separator: "/").contains("..")
    else {
      throw RunOwnedConfigurationReadError.invalidPath
    }
    let descriptor = try Self.openDirectoryPathWithoutFollowingComponents(path)
    var information = stat()
    guard Darwin.fstat(descriptor, &information) == 0,
      information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      information.st_uid == uid_t(Darwin.geteuid()),
      information.st_mode & 0o022 == 0
    else {
      _ = Darwin.close(descriptor)
      throw RunOwnedConfigurationReadError.unsafeRoot
    }
    self.rootDescriptor = descriptor
    self.rootPath = path
  }

  deinit { _ = Darwin.close(rootDescriptor) }

  public func read(runID: String, directoryURL: URL, fileURL: URL) throws -> Data {
    guard Self.isValidRunID(runID), directoryURL.isFileURL, fileURL.isFileURL else {
      throw RunOwnedConfigurationReadError.invalidPath
    }
    let expectedDirectory = rootPath + "/" + runID
    let directoryPath = directoryURL.path
    let filePath = fileURL.path
    guard directoryPath == expectedDirectory,
      filePath.hasPrefix(directoryPath + "/")
    else { throw RunOwnedConfigurationReadError.invalidPath }
    let fileName = String(filePath.dropFirst(directoryPath.count + 1))
    guard !fileName.isEmpty, !fileName.contains("/"), fileName != ".", fileName != ".." else {
      throw RunOwnedConfigurationReadError.invalidPath
    }

    let runDescriptor = runID.withCString {
      Darwin.openat(rootDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard runDescriptor >= 0 else { throw RunOwnedConfigurationReadError.unsafeRunDirectory }
    defer { _ = Darwin.close(runDescriptor) }
    var directoryInformation = stat()
    guard Darwin.fstat(runDescriptor, &directoryInformation) == 0,
      directoryInformation.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      directoryInformation.st_uid == uid_t(Darwin.geteuid()),
      directoryInformation.st_mode & 0o777 == 0o700
    else { throw RunOwnedConfigurationReadError.unsafeRunDirectory }

    let fileDescriptor = fileName.withCString {
      Darwin.openat(runDescriptor, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fileDescriptor >= 0 else { throw RunOwnedConfigurationReadError.unsafeFile }
    defer { _ = Darwin.close(fileDescriptor) }
    var before = stat()
    guard Darwin.fstat(fileDescriptor, &before) == 0,
      before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      before.st_uid == uid_t(Darwin.geteuid()),
      before.st_mode & 0o077 == 0,
      before.st_nlink == 1
    else { throw RunOwnedConfigurationReadError.unsafeFile }
    guard before.st_size >= 0, before.st_size <= off_t(Self.maximumConfigurationBytes) else {
      throw RunOwnedConfigurationReadError.fileTooLarge
    }

    var data = Data()
    data.reserveCapacity(Int(before.st_size))
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
      let count = buffer.withUnsafeMutableBytes { bytes in
        Darwin.read(fileDescriptor, bytes.baseAddress, bytes.count)
      }
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw RunOwnedConfigurationReadError.readFailed
      }
      guard data.count <= Self.maximumConfigurationBytes - count else {
        throw RunOwnedConfigurationReadError.fileTooLarge
      }
      data.append(contentsOf: buffer.prefix(count))
    }
    var after = stat()
    guard Darwin.fstat(fileDescriptor, &after) == 0 else {
      throw RunOwnedConfigurationReadError.readFailed
    }
    guard before.st_dev == after.st_dev, before.st_ino == after.st_ino,
      before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
      before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
      data.count == Int(after.st_size)
    else { throw RunOwnedConfigurationReadError.changedDuringRead }
    return data
  }

  private static func openDirectoryPathWithoutFollowingComponents(_ path: String) throws -> Int32 {
    var current = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard current >= 0 else { throw RunOwnedConfigurationReadError.unsafeRoot }
    for component in path.dropFirst().split(separator: "/") {
      let next = component.withCString {
        Darwin.openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard next >= 0 else {
        _ = Darwin.close(current)
        throw RunOwnedConfigurationReadError.unsafeRoot
      }
      _ = Darwin.close(current)
      current = next
    }
    return current
  }

  private static func isValidRunID(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet(
          charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        )
        .contains($0)
      }
  }
}

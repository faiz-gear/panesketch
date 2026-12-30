import Darwin
import Foundation
import PaneSketchInfrastructure

@main
enum PaneSketchMutationLockProbe {
  static func main() async {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count == 4 else { exit(2) }
    let mode = arguments[0]
    let lockURL = URL(fileURLWithPath: arguments[1])
    let readyURL = URL(fileURLWithPath: arguments[2])
    let releaseURL = URL(fileURLWithPath: arguments[3])
    let store = FileConfigurationStore(
      fileURL: readyURL.deletingLastPathComponent().appendingPathComponent("configuration.json"),
      mutationLockFileURLForTesting: lockURL)

    do {
      switch mode {
      case "hold":
        try await store.withWindowMutationLock(timeout: .seconds(10)) {
          try Data("locked".utf8).write(to: readyURL, options: .atomic)
          while !FileManager.default.fileExists(atPath: releaseURL.path) {
            try await Task.sleep(for: .milliseconds(5))
          }
        }
        exit(0)
      case "try":
        do {
          let _: Void = try await store.withWindowMutationLock(timeout: .milliseconds(120)) {}
          exit(1)
        } catch let error as ConfigurationStoreError {
          if case .windowMutationLockTimedOut = error { exit(20) }
          exit(21)
        }
      case "once":
        try await store.withWindowMutationLock(timeout: .seconds(2)) {}
        exit(0)
      case "hold-document":
        try await holdDocumentLock(at: lockURL, readyURL: readyURL, releaseURL: releaseURL)
        exit(0)
      case "try-document":
        let documentStore = FileConfigurationStore(
          fileURL: readyURL.deletingLastPathComponent().appendingPathComponent(
            "configuration.json"),
          documentLockTimeoutForTesting: .milliseconds(150))
        do {
          _ = try await documentStore.allLayouts()
          exit(1)
        } catch let error as ConfigurationStoreError {
          if case .configurationLockTimedOut = error { exit(30) }
          exit(31)
        }
      case "once-document":
        let documentStore = FileConfigurationStore(
          fileURL: readyURL.deletingLastPathComponent().appendingPathComponent(
            "configuration.json"),
          documentLockTimeoutForTesting: .seconds(2))
        _ = try await documentStore.allLayouts()
        exit(0)
      case "read-config":
        let documentStore = FileConfigurationStore(
          fileURL: readyURL.deletingLastPathComponent().appendingPathComponent(
            "configuration.json"),
          documentLockTimeoutForTesting: .seconds(2))
        do {
          _ = try await documentStore.allLayouts()
          exit(1)
        } catch let error as ConfigurationStoreError {
          if case .corruptConfiguration = error { exit(40) }
          exit(41)
        }
      default:
        exit(2)
      }
    } catch {
      exit(22)
    }
  }

  private static func holdDocumentLock(
    at lockURL: URL, readyURL: URL, releaseURL: URL
  ) async throws {
    let descriptor = lockURL.path.withCString {
      Darwin.open($0, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
    }
    guard descriptor >= 0 else { throw POSIXError(.EIO) }
    defer { _ = Darwin.close(descriptor) }
    var fileLock = flock(
      l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    guard Darwin.fcntl(descriptor, F_SETLK, &fileLock) == 0 else { throw POSIXError(.EIO) }
    defer {
      fileLock.l_type = Int16(F_UNLCK)
      _ = Darwin.fcntl(descriptor, F_SETLK, &fileLock)
    }
    try Data("locked".utf8).write(to: readyURL, options: .atomic)
    while !FileManager.default.fileExists(atPath: releaseURL.path) {
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

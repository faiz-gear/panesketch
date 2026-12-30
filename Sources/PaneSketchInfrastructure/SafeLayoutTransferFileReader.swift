import Darwin
import Foundation
import PaneSketchApplication

public struct SafeLayoutTransferFileReader: LayoutTransferFilePort {
  public init() {}

  public func readRegularFile(at url: URL, maximumBytes: Int) async throws -> Data {
    let didStartAccessing = url.startAccessingSecurityScopedResource()
    defer {
      if didStartAccessing { url.stopAccessingSecurityScopedResource() }
    }
    let readTask = Task.detached(priority: .userInitiated) {
      try Self.readRegularFile(at: url, maximumBytes: maximumBytes)
    }
    return try await withTaskCancellationHandler {
      try await readTask.value
    } onCancel: {
      readTask.cancel()
    }
  }

  private static func readRegularFile(at url: URL, maximumBytes: Int) throws -> Data {
    guard maximumBytes > 0 else { throw LayoutTransferFileReadError.tooLarge }
    let descriptor = url.path.withCString {
      Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    }
    guard descriptor >= 0 else {
      if errno == ELOOP { throw LayoutTransferFileReadError.nonRegularFile }
      throw LayoutTransferFileReadError.unavailable
    }
    defer { _ = Darwin.close(descriptor) }

    var fileStatus = stat()
    guard Darwin.fstat(descriptor, &fileStatus) == 0 else {
      throw LayoutTransferFileReadError.unavailable
    }
    guard fileStatus.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      throw LayoutTransferFileReadError.nonRegularFile
    }
    guard fileStatus.st_size >= 0, fileStatus.st_size <= maximumBytes else {
      throw LayoutTransferFileReadError.tooLarge
    }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    while data.count <= maximumBytes {
      try Task.checkCancellation()
      let requested = min(buffer.count, maximumBytes + 1 - data.count)
      let count = buffer.withUnsafeMutableBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return 0 }
        return Darwin.read(descriptor, baseAddress, requested)
      }
      if count < 0 {
        if errno == EINTR { continue }
        throw LayoutTransferFileReadError.unavailable
      }
      if count == 0 { return data }
      data.append(contentsOf: buffer.prefix(count))
    }
    throw LayoutTransferFileReadError.tooLarge
  }
}

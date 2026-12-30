import Darwin
import Foundation
import PaneSketchE2EHarness
import XCTest

final class RunOwnedConfigurationFileReaderTests: XCTestCase {
  private func makeRunDirectory() throws -> (root: URL, directory: URL, runID: String) {
    let temporaryPath = FileManager.default.temporaryDirectory.path
    let canonicalTemporaryPath =
      temporaryPath.hasPrefix("/var/") ? "/private\(temporaryPath)" : temporaryPath
    let root = URL(fileURLWithPath: canonicalTemporaryPath, isDirectory: true)
      .appendingPathComponent("PaneSketchRunConfig-\(UUID().uuidString)", isDirectory: true)
    let runID = "run-config-\(UUID().uuidString.lowercased())"
    let directory = root.appendingPathComponent(runID, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    return (root, directory, runID)
  }

  func testReadsPrivateRegularFileFromExactRunDirectory() async throws {
    let paths = try makeRunDirectory()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let file = paths.directory.appendingPathComponent("config.json")
    let expected = Data("{\"version\":1}".utf8)
    XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: expected))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

    let reader = try RunOwnedConfigurationFileReader(artifactsRootURL: paths.root)
    let actual = try await reader.read(
      runID: paths.runID, directoryURL: paths.directory, fileURL: file)
    XCTAssertEqual(actual, expected)
  }

  func testRejectsRunAndFileSymlinksWithoutFollowingThem() async throws {
    let paths = try makeRunDirectory()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let outside = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchOutsideConfig-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outside) }
    let outsideFile = outside.appendingPathComponent("config.json")
    try Data("sensitive".utf8).write(to: outsideFile)

    let linkedRun = paths.root.appendingPathComponent("run-config-linked", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: linkedRun, withDestinationURL: outside)
    let reader = try RunOwnedConfigurationFileReader(artifactsRootURL: paths.root)
    await assertReadFails(
      .unsafeRunDirectory, reader: reader, runID: "run-config-linked", directory: linkedRun,
      file: linkedRun.appendingPathComponent("config.json"))

    let linkedFile = paths.directory.appendingPathComponent("linked.json")
    try FileManager.default.createSymbolicLink(at: linkedFile, withDestinationURL: outsideFile)
    await assertReadFails(
      .unsafeFile, reader: reader, runID: paths.runID, directory: paths.directory,
      file: linkedFile)
  }

  func testRejectsFIFOWorldReadableHardLinkedAndOversizedFiles() async throws {
    let paths = try makeRunDirectory()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let reader = try RunOwnedConfigurationFileReader(artifactsRootURL: paths.root)

    let fifo = paths.directory.appendingPathComponent("config.fifo")
    XCTAssertEqual(fifo.path.withCString { Darwin.mkfifo($0, 0o600) }, 0)
    await assertReadFails(
      .unsafeFile, reader: reader, runID: paths.runID, directory: paths.directory, file: fifo)

    let publicFile = paths.directory.appendingPathComponent("public.json")
    XCTAssertTrue(
      FileManager.default.createFile(atPath: publicFile.path, contents: Data("{}".utf8)))
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: publicFile.path)
    await assertReadFails(
      .unsafeFile, reader: reader, runID: paths.runID, directory: paths.directory,
      file: publicFile)

    let linkedFile = paths.directory.appendingPathComponent("hard-link.json")
    XCTAssertEqual(
      publicFile.path.withCString { source in
        linkedFile.path.withCString { destination in Darwin.link(source, destination) }
      }, 0)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: publicFile.path)
    await assertReadFails(
      .unsafeFile, reader: reader, runID: paths.runID, directory: paths.directory,
      file: linkedFile)

    let largeFile = paths.directory.appendingPathComponent("large.json")
    let contents = Data(
      repeating: 0x61, count: RunOwnedConfigurationFileReader.maximumConfigurationBytes + 1)
    XCTAssertTrue(FileManager.default.createFile(atPath: largeFile.path, contents: contents))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: largeFile.path)
    await assertReadFails(
      .fileTooLarge, reader: reader, runID: paths.runID, directory: paths.directory,
      file: largeFile)
  }

  func testRejectsMismatchedRunPathsAndUntrustedRoot() async throws {
    let paths = try makeRunDirectory()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let file = paths.directory.appendingPathComponent("config.json")
    XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data("{}".utf8)))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    let reader = try RunOwnedConfigurationFileReader(artifactsRootURL: paths.root)
    await assertReadFails(
      .invalidPath, reader: reader, runID: "other", directory: paths.directory, file: file)
    XCTAssertThrowsError(
      try RunOwnedConfigurationFileReader(
        artifactsRootURL: paths.root.appendingPathComponent("missing", isDirectory: true)))
  }
  private func assertReadFails(
    _ expected: RunOwnedConfigurationReadError, reader: RunOwnedConfigurationFileReader,
    runID: String, directory: URL, file: URL
  ) async {
    do {
      _ = try await reader.read(runID: runID, directoryURL: directory, fileURL: file)
      XCTFail("Expected run configuration read to fail with \(expected)")
    } catch let error as RunOwnedConfigurationReadError {
      XCTAssertEqual(error, expected)
    } catch {
      XCTFail("Unexpected configuration read error: \(error)")
    }
  }

}

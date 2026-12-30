import Foundation
import PaneSketchE2EHarness
import XCTest

final class HarnessRunRegistryTests: XCTestCase {
  private let sourceTree = String(repeating: "c", count: 64)
  private let plan = String(repeating: "d", count: 64)

  private func canonicalTemporaryDirectory() -> URL {
    let temporaryPath = FileManager.default.temporaryDirectory.path
    let canonicalPath =
      temporaryPath.hasPrefix("/var/") ? "/private\(temporaryPath)" : temporaryPath
    return URL(fileURLWithPath: canonicalPath, isDirectory: true)
  }

  private func temporaryRoot() throws -> URL {
    let root = canonicalTemporaryDirectory()
      .appendingPathComponent("PaneSketchRunRegistry-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    return root
  }

  private func identity(_ runID: String) -> HarnessRunIdentity {
    HarnessRunIdentity(runID: runID, sourceTreeSHA256: sourceTree, scenarioID: "E02")
  }

  func testIndependentRegistriesAtomicallyRejectConcurrentReplay() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let firstRegistry = try FileHarnessRunRegistry(artifactsRootURL: root)
    let secondRegistry = try FileHarnessRunRegistry(artifactsRootURL: root)
    let sharedIdentity = identity("shared-run")
    let sharedNonce = "shared-nonce"
    let sharedPlan = plan

    let results = await withTaskGroup(of: Int.self, returning: [Int].self) { group in
      for registry in [firstRegistry, secondRegistry] {
        group.addTask {
          do {
            try await registry.reserve(
              identity: sharedIdentity, runNonce: sharedNonce,
              executionPlanSHA256: sharedPlan)
            return 0
          } catch HarnessRunRegistryError.alreadyReserved {
            return 1
          } catch {
            return 2
          }
        }
      }
      var values: [Int] = []
      for await value in group { values.append(value) }
      return values
    }
    XCTAssertEqual(results.filter { $0 == 0 }.count, 1)
    XCTAssertEqual(results.filter { $0 == 1 }.count, 1)
    XCTAssertEqual(results.filter { $0 == 2 }.count, 0)

    let registryDirectory = root.appendingPathComponent("e2e-run-registry", isDirectory: true)
    let markers = try FileManager.default.contentsOfDirectory(atPath: registryDirectory.path)
    XCTAssertEqual(markers.count, 2)
    XCTAssertTrue(markers.allSatisfy { $0.hasSuffix(".used") })
    for marker in markers {
      let attributes = try FileManager.default.attributesOfItem(
        atPath: registryDirectory.appendingPathComponent(marker).path)
      XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
      XCTAssertEqual((attributes[.size] as? NSNumber)?.intValue, 0)
    }
  }

  func testRunIDAndChannelNonceAreEachSingleUse() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let registry = try FileHarnessRunRegistry(artifactsRootURL: root)
    try await registry.reserve(
      identity: identity("run-one"), runNonce: "nonce-one", executionPlanSHA256: plan)

    do {
      try await registry.reserve(
        identity: identity("run-one"), runNonce: "nonce-two", executionPlanSHA256: plan)
      XCTFail("A used run identifier must not be accepted with a fresh nonce")
    } catch let error as HarnessRunRegistryError {
      XCTAssertEqual(error, .alreadyReserved)
    }
    do {
      try await registry.reserve(
        identity: identity("run-two"), runNonce: "nonce-one", executionPlanSHA256: plan)
      XCTFail("A used channel nonce must not be accepted under a fresh run identifier")
    } catch let error as HarnessRunRegistryError {
      XCTAssertEqual(error, .alreadyReserved)
    }
  }

  func testRegistryRejectsSymlinkedArtifactsRoot() throws {
    let target = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: target) }
    let parent = canonicalTemporaryDirectory()
      .appendingPathComponent("PaneSketchRunRegistryLink-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: parent) }
    let link = parent.appendingPathComponent("artifacts", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    XCTAssertThrowsError(try FileHarnessRunRegistry(artifactsRootURL: link)) { error in
      XCTAssertEqual(error as? HarnessRunRegistryError, .unsafeDirectory)
    }
  }
}

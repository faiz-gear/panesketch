import Foundation
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import XCTest

final class ConfigurationContractTests: XCTestCase {
  func testSnapDragModifierPreferenceRoundTripsAndLegacyDocumentUsesSafeDefault() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapModifier-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("config.json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let legacyDocument =
      #"{"schemaVersion":1,"layouts":[],"workspaces":[],"undoRecords":[],"consumedUndoRecordIDs":[]}"#
    try Data(legacyDocument.utf8).write(to: fileURL)

    let store = FileConfigurationStore(fileURL: fileURL)
    let defaultModifier = try await store.snapDragModifier()
    XCTAssertEqual(defaultModifier, .controlShift)
    try await store.saveSnapDragModifier(.commandOption)
    let reloadedStore = FileConfigurationStore(fileURL: fileURL)
    let persistedModifier = try await reloadedStore.snapDragModifier()
    XCTAssertEqual(persistedModifier, .commandOption)
    let savedData = try Data(contentsOf: fileURL)
    let savedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: savedData) as? [String: Any])
    XCTAssertEqual(savedObject["snapDragModifier"] as? String, "commandOption")
  }

  func testLayoutConfigurationRoundTripsDeterministically() throws {
    let layout = LayoutDefinition.developerWorkspace
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let first = try encoder.encode(layout)
    let decoded = try JSONDecoder().decode(LayoutDefinition.self, from: first)
    let second = try encoder.encode(decoded)
    XCTAssertEqual(first, second)
    XCTAssertEqual(decoded, layout)
  }

  func testWorkspaceStoreRejectsWhitespaceOnlyNames() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchBlankWorkspace-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let workspace = WorkspaceDefinition(
      id: "blank-workspace", name: " \n ", layoutID: "layout",
      displayID: "display", bindings: [])

    do {
      try await store.saveWorkspace(workspace)
      XCTFail("Expected storage to reject an empty workspace name")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .invalidWorkspaceName)
    }
    let stored = try await store.allWorkspaces()
    XCTAssertTrue(stored.isEmpty)
  }

  func testWorkspaceManagementModeRoundTripsAndLegacyDefaultsToFloating() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchWorkspaceMode-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let workspace = WorkspaceDefinition(
      id: "hybrid-workspace", name: "Hybrid", layoutID: "layout",
      displayID: "display", bindings: [], mode: .hybrid, automaticReflowEnabled: true)
    try await store.saveWorkspace(workspace)
    let stored = try await store.allWorkspaces()
    XCTAssertEqual(stored.first?.mode, .hybrid)
    XCTAssertEqual(stored.first?.automaticReflowEnabled, true)

    let legacyJSON =
      "{\"id\":\"legacy\",\"name\":\"Legacy\","
      + "\"layoutID\":\"layout\",\"displayID\":\"display\","
      + "\"bindings\":[]}"
    let legacy = Data(legacyJSON.utf8)
    XCTAssertEqual(try JSONDecoder().decode(WorkspaceDefinition.self, from: legacy).mode, .floating)
    XCTAssertEqual(
      try JSONDecoder().decode(WorkspaceDefinition.self, from: legacy).automaticReflowEnabled,
      false)
  }

  func testUnknownLayoutTreeRatioFailsAtResolution() throws {
    let layout = LayoutDefinition(
      id: "bad-import", name: "Bad Import",
      root: .split(
        axis: .horizontal, ratio: 5, gap: 0, first: .region(RegionID("a")),
        second: .region(RegionID("b"))))
    XCTAssertThrowsError(
      try LayoutResolver.resolve(layout, in: Rect2D(x: 0, y: 0, width: 500, height: 500)))
  }

  func testLayoutTreeDepthLimitIsDeterministic() throws {
    var root: LayoutNode = .region(RegionID("leaf"))
    for _ in 0...LayoutResolver.maximumDepth {
      root = .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: root,
        second: .region(RegionID(UUID().uuidString)))
    }
    let layout = LayoutDefinition(id: "deep", name: "Deep", root: root)
    XCTAssertThrowsError(
      try LayoutResolver.resolve(layout, in: Rect2D(x: 0, y: 0, width: 800, height: 600))
    ) { error in
      XCTAssertEqual(error as? LayoutError, .excessiveComplexity)
    }
  }

  func testStructureValidationCoversRatiosGapsAndNodeCountWithoutDisplayAssumptions() throws {
    let largeGap = LayoutDefinition(
      id: "large-gap", name: "Large Gap",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 2_000,
        first: .region(RegionID("a")), second: .region(RegionID("b"))))
    XCTAssertNoThrow(try LayoutResolver.validateStructure(largeGap))

    let badGap = LayoutDefinition(
      id: "bad-gap", name: "Bad Gap",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: .infinity,
        first: .region(RegionID("a")), second: .region(RegionID("b"))))
    XCTAssertThrowsError(try LayoutResolver.validateStructure(badGap)) {
      XCTAssertEqual($0 as? LayoutError, .invalidGap)
    }

    let badRatio = LayoutDefinition(
      id: "bad-ratio", name: "Bad Ratio",
      root: .split(
        axis: .horizontal, ratio: .nan, gap: 0,
        first: .region(RegionID("a")), second: .region(RegionID("b"))))
    XCTAssertThrowsError(try LayoutResolver.validateStructure(badRatio)) {
      XCTAssertEqual($0 as? LayoutError, .invalidRatio)
    }

    var root: LayoutNode = .region(RegionID("node-0"))
    for index in 1...LayoutResolver.maximumNodeCount {
      root = .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: root, second: .region(RegionID("node-\(index)")))
    }
    let excessive = LayoutDefinition(id: "too-many", name: "Too Many", root: root)
    XCTAssertThrowsError(try LayoutResolver.validateStructure(excessive)) {
      XCTAssertEqual($0 as? LayoutError, .excessiveComplexity)
    }
  }

  func testLayoutExportImportRoundTripIsLocalIdentityFreeAndDoesNotOverwrite() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchTransfer-\(UUID().uuidString)", isDirectory: true)
    defer {
      if FileManager.default.fileExists(atPath: directory.path) {
        try? FileManager.default.removeItem(at: directory)
      }
    }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let useCases = LayoutWorkspaceUseCases(store: store)
    let original = LayoutDefinition.developerWorkspace
    try await useCases.saveLayout(original)
    let data = try await useCases.exportLayout(id: original.id)
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(text.contains("bundleIdentifier"))
    XCTAssertFalse(text.contains("processSession"))
    XCTAssertFalse(text.contains("displayID"))
    XCTAssertFalse(text.contains("title"))

    let imported = try await useCases.importLayout(data)
    XCTAssertNotEqual(imported.id, original.id)
    XCTAssertEqual(imported.root, original.root)
    XCTAssertEqual(imported.name, original.name)
    let stored = try await store.allLayouts()
    XCTAssertEqual(stored.count, 2)
  }

  func testLayoutImportRejectsMalformedUnknownVersionAndInvalidGeometry() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchBadTransfer-\(UUID().uuidString)", isDirectory: true)
    defer {
      if FileManager.default.fileExists(atPath: directory.path) {
        try? FileManager.default.removeItem(at: directory)
      }
    }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let useCases = LayoutWorkspaceUseCases(store: store)
    do {
      _ = try await useCases.importLayout(Data("[]".utf8))
      XCTFail("Expected malformed envelope to fail")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .malformed)
    }
    let encoder = JSONEncoder()
    let envelope = try encoder.encode(
      VersionedTestTransfer(formatVersion: 77, layout: .developerWorkspace))
    do {
      _ = try await useCases.importLayout(envelope)
      XCTFail("Expected unknown transfer version to fail")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .unsupportedVersion(77))
    }
    let invalid = LayoutDefinition(
      id: "bad", name: "Bad",
      root: .split(
        axis: .horizontal, ratio: 1.5, gap: 0, first: .region(RegionID("a")),
        second: .region(RegionID("b"))))
    let invalidEnvelope = try encoder.encode(
      VersionedTestTransfer(formatVersion: 1, layout: invalid))
    do {
      _ = try await useCases.importLayout(invalidEnvelope)
      XCTFail("Expected invalid geometry to fail")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .invalidLayout)
    }
    let savedLayouts = try await store.allLayouts()
    XCTAssertTrue(savedLayouts.isEmpty)

    let invalidName = LayoutDefinition(
      id: "named", name: " \n ", root: .region(RegionID("main")))
    let invalidNameEnvelope = try encoder.encode(
      VersionedTestTransfer(formatVersion: 1, layout: invalidName))
    do {
      _ = try await useCases.importLayout(invalidNameEnvelope)
      XCTFail("Expected whitespace-only layout name to fail")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .invalidLayout)
    }
  }

  func testCatalogDeletesLayoutAndWorkspaceByStableID() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchCatalogDeletes-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let useCases = LayoutWorkspaceUseCases(store: store)
    let layout = LayoutDefinition(
      id: "delete-me", name: "Delete Me", root: .region(RegionID("main")))
    let workspace = WorkspaceDefinition(
      id: "workspace-delete-me", name: "Delete Me", layoutID: layout.id, displayID: "display",
      bindings: [])
    try await useCases.saveLayout(layout)
    try await useCases.saveWorkspace(workspace)

    try await useCases.deleteLayout(id: layout.id)
    try await useCases.deleteWorkspace(id: workspace.id)

    let savedLayouts = try await store.allLayouts()
    let savedWorkspaces = try await store.allWorkspaces()
    XCTAssertTrue(savedLayouts.isEmpty)
    XCTAssertTrue(savedWorkspaces.isEmpty)
  }

  func testLayoutImportRejectsOversizedAndExcessivelyNestedInputBeforeDecode() async throws {
    let store = FileConfigurationStore(
      fileURL: FileManager.default.temporaryDirectory
        .appendingPathComponent("PaneSketchImportBounds-\(UUID().uuidString)")
        .appendingPathExtension("json"))
    let useCases = LayoutWorkspaceUseCases(store: store)
    do {
      _ = try await useCases.importLayout(Data(repeating: 0x20, count: 1_048_577))
      XCTFail("Expected transfer size to be rejected")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .tooLarge)
    }
    let nested = Data(
      (String(repeating: "[", count: 100) + String(repeating: "]", count: 100)).utf8)
    do {
      _ = try await useCases.importLayout(nested)
      XCTFail("Expected excessive JSON depth to be rejected")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .excessiveNesting)
    }
    do {
      _ = try await useCases.importLayout(Data("}".utf8))
      XCTFail("Expected unbalanced input to fail the depth scan")
    } catch let error as LayoutTransferError {
      XCTAssertEqual(error, .excessiveNesting)
    }
  }
}

private struct VersionedTestTransfer: Codable {
  var formatVersion: Int
  var layout: LayoutDefinition
}

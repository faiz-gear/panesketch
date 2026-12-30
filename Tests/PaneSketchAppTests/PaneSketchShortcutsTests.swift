import AppIntents
import Foundation
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import XCTest

@testable import PaneSketchApp

final class PaneSketchShortcutsTests: XCTestCase {
  func testLayoutQueryListsOnlyPersistedLayoutsAndResolvesRequestedIDs() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchShortcuts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("config.json", isDirectory: false))
    let layout = LayoutDefinition(
      id: "development-layout", name: "Development", root: .region(RegionID("main")))
    try await store.saveLayout(layout)
    let query = PaneSketchLayoutQuery(catalog: LayoutWorkspaceUseCases(store: store))

    let suggestions = try await query.suggestedEntities()
    let selected = try await query.entities(for: [layout.id, "missing"])

    XCTAssertEqual(suggestions.map(\.id), [layout.id])
    XCTAssertEqual(suggestions.map(\.name), [layout.name])
    XCTAssertEqual(selected.map(\.id), [layout.id])
  }

  func testLayoutQuerySeedsStarterPresetsForAShortcutsFirstRun() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchShortcuts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("config.json", isDirectory: false))
    let query = PaneSketchLayoutQuery(catalog: LayoutWorkspaceUseCases(store: store))

    let suggestions = try await query.suggestedEntities()

    XCTAssertEqual(suggestions.map(\.id), ["developer-60-20-20", "halves", "thirds"])
    let storedLayouts = try await store.allLayouts()
    XCTAssertEqual(storedLayouts.count, 3)
  }

  func testWorkspaceQueryListsOnlyPersistedWorkspacesAndResolvesRequestedIDs() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchShortcuts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("config.json", isDirectory: false))
    let workspace = WorkspaceDefinition(
      id: "editor-workspace", name: "Editor Workspace", layoutID: "layout",
      displayID: "display", bindings: [])
    try await store.saveWorkspace(workspace)
    let query = PaneSketchWorkspaceQuery(catalog: LayoutWorkspaceUseCases(store: store))

    let suggestions = try await query.suggestedEntities()
    let selected = try await query.entities(for: [workspace.id, "missing"])

    XCTAssertEqual(suggestions.map(\.id), [workspace.id])
    XCTAssertEqual(suggestions.map(\.name), [workspace.name])
    XCTAssertEqual(selected.map(\.id), [workspace.id])
  }

  func testShortcutRoutesUseTheValidatedPreviewURLBuilder() throws {
    let layout = try PaneSketchShortcutRunner.route(for: .previewLayout("development-layout"))
    let workspace = try PaneSketchShortcutRunner.route(for: .previewWorkspace("editor-workspace"))

    XCTAssertEqual(
      try PaneSketchExternalCommandParser.parse(layout), .previewLayout("development-layout"))
    XCTAssertEqual(
      try PaneSketchExternalCommandParser.parse(workspace), .previewWorkspace("editor-workspace"))
    XCTAssertThrowsError(
      try PaneSketchShortcutRunner.route(for: .previewLayout("hidden\u{202E}name")))
  }

  func testShortcutOpenUsesOnlyValidatedPreviewURLsAndSurfacesOpenFailure() async throws {
    let openedURL = try await MainActor.run {
      var capturedURL: URL?
      try PaneSketchShortcutRunner.open(.previewLayout("development-layout")) { url in
        capturedURL = url
        return true
      }
      return capturedURL
    }
    XCTAssertEqual(
      try PaneSketchExternalCommandParser.parse(XCTUnwrap(openedURL)),
      .previewLayout("development-layout"))

    do {
      try await MainActor.run {
        try PaneSketchShortcutRunner.open(.previewWorkspace("editor-workspace")) { _ in false }
      }
      XCTFail("A failed URL handoff should be reported")
    } catch {
      XCTAssertNotNil(error as? LocalizedError)
    }
  }

  func testShortcutMetadataAndDisplayRepresentationsCanBeLoaded() {
    let entity = PaneSketchLayoutEntity(id: "layout-id", name: "Layout name")
    _ = entity.displayRepresentation
    _ = PaneSketchLayoutEntity.typeDisplayRepresentation
    _ = PaneSketchWorkspaceEntity.typeDisplayRepresentation
    let shortcuts = PaneSketchAppShortcuts.appShortcuts

    XCTAssertEqual(shortcuts.count, 2)
    XCTAssertTrue(PaneSketchPreviewLayoutIntent.openAppWhenRun)
    XCTAssertTrue(PaneSketchPreviewWorkspaceIntent.openAppWhenRun)
  }

  func testDuplicatePersistedIdentifiersReturnErrorsInsteadOfTrapping() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchShortcuts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("config.json", isDirectory: false)
    let layout = LayoutDefinition(
      id: "duplicate", name: "Duplicate", root: .region(RegionID("main")))
    let workspace = WorkspaceDefinition(
      id: "duplicate-workspace", name: "Duplicate", layoutID: layout.id,
      displayID: "display", bindings: [])
    let layoutValue = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))
    let workspaceValue = try JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace))
    let document: [String: Any] = [
      "schemaVersion": 1,
      "layouts": [layoutValue, layoutValue],
      "workspaces": [workspaceValue, workspaceValue],
      "undoRecords": [],
      "consumedUndoRecordIDs": [],
    ]
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: document).write(to: fileURL, options: .atomic)
    let store = FileConfigurationStore(fileURL: fileURL)

    do {
      _ = try await PaneSketchLayoutQuery(catalog: LayoutWorkspaceUseCases(store: store))
        .suggestedEntities()
      XCTFail("Duplicate layout IDs must be surfaced as an error")
    } catch {
      XCTAssertNotNil(error as? LocalizedError)
    }
    do {
      _ = try await PaneSketchWorkspaceQuery(catalog: LayoutWorkspaceUseCases(store: store))
        .suggestedEntities()
      XCTFail("Duplicate workspace IDs must be surfaced as an error")
    } catch {
      XCTAssertNotNil(error as? LocalizedError)
    }
  }
}

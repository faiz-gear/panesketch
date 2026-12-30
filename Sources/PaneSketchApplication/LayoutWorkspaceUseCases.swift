import Foundation
import PaneSketchDomain

private struct LayoutTransferEnvelope: Codable {
  var formatVersion: Int
  var layout: LayoutDefinition
}

public enum LayoutTransferError: Error, Equatable, Sendable {
  case tooLarge
  case excessiveNesting
  case malformed
  case unsupportedVersion(Int)
  case invalidLayout
}

public enum LayoutWorkspaceError: Error, Equatable, Sendable {
  case invalidWorkspaceName
}

public struct LayoutWorkspaceCatalog: Sendable {
  public var layouts: [LayoutDefinition]
  public var workspaces: [WorkspaceDefinition]

  public init(layouts: [LayoutDefinition], workspaces: [WorkspaceDefinition]) {
    self.layouts = layouts
    self.workspaces = workspaces
  }
}

public struct ConfigurationCheckResult: Sendable {
  public var schemaVersion: Int
  public var layoutCount: Int
  public var workspaceCount: Int
  public var snapZoneCount: Int
  public var hasUndoRecord: Bool

  public init(
    schemaVersion: Int, layoutCount: Int, workspaceCount: Int, snapZoneCount: Int = 0,
    hasUndoRecord: Bool
  ) {
    self.schemaVersion = schemaVersion
    self.layoutCount = layoutCount
    self.workspaceCount = workspaceCount
    self.snapZoneCount = snapZoneCount
    self.hasUndoRecord = hasUndoRecord
  }
}

/// Application use cases for the user's local layout and workspace catalog.
public actor LayoutWorkspaceUseCases {
  private let store: any WindowConfigurationPort

  public init(store: any WindowConfigurationPort) {
    self.store = store
  }

  public func loadCatalog() async throws -> LayoutWorkspaceCatalog {
    var layouts = try await store.allLayouts()
    if layouts.isEmpty {
      layouts = [
        LayoutDefinition.developerWorkspace, LayoutPresets.halfAndHalf, LayoutPresets.thirds,
      ]
      for layout in layouts { try await store.saveLayout(layout) }
    }
    let workspaces = try await store.allWorkspaces()
    return LayoutWorkspaceCatalog(layouts: layouts, workspaces: workspaces)
  }

  public func snapDragModifier() async throws -> SnapDragModifier {
    try await store.snapDragModifier()
  }

  public func saveSnapDragModifier(_ modifier: SnapDragModifier) async throws {
    try await store.saveSnapDragModifier(modifier)
  }

  public func snapZones() async throws -> [SnapZoneDefinition] {
    try await store.snapZones()
  }

  public func saveSnapZones(_ zones: [SnapZoneDefinition]) async throws {
    try SnapZoneDefinition.validateCollection(zones)
    try await store.saveSnapZones(zones)
  }

  public func saveLayout(_ layout: LayoutDefinition) async throws {
    try await store.saveLayout(layout)
  }

  public func deleteLayout(id: String) async throws {
    try await store.deleteLayout(id: id)
  }

  /// Exports a layout-only document. No window title, binding, display or process data is included.
  public func exportLayout(id: String) async throws -> Data {
    guard let layout = try await store.allLayouts().first(where: { $0.id == id }) else {
      throw LayoutTransferError.invalidLayout
    }
    return try exportLayout(layout)
  }

  /// Exports the editor's current value, including changes the user has not saved locally.
  public func exportLayout(_ layout: LayoutDefinition) throws -> Data {
    guard !layout.id.isEmpty, layout.id.count <= 128,
      !layout.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      layout.name.count <= 128
    else { throw LayoutTransferError.invalidLayout }
    do {
      try LayoutResolver.validateStructure(layout)
    } catch {
      throw LayoutTransferError.invalidLayout
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(LayoutTransferEnvelope(formatVersion: 1, layout: layout))
  }

  /// Imports and validates a shareable layout. Existing IDs are replaced with a new ID so import
  /// cannot overwrite a user's local layout without a separate explicit edit operation.
  public func importLayout(_ data: Data) async throws -> LayoutDefinition {
    guard data.count <= 1_048_576 else { throw LayoutTransferError.tooLarge }
    guard JSONDepthScanner.isWithinLimit(data, maximumDepth: 72) else {
      throw LayoutTransferError.excessiveNesting
    }
    let envelope: LayoutTransferEnvelope
    do {
      envelope = try JSONDecoder().decode(LayoutTransferEnvelope.self, from: data)
    } catch {
      throw LayoutTransferError.malformed
    }
    guard envelope.formatVersion == 1 else {
      throw LayoutTransferError.unsupportedVersion(envelope.formatVersion)
    }
    var layout = envelope.layout
    let trimmedName = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !layout.id.isEmpty, layout.id.count <= 128, !trimmedName.isEmpty,
      trimmedName.count <= 128
    else { throw LayoutTransferError.invalidLayout }
    do {
      try LayoutResolver.validateStructure(layout)
    } catch {
      throw LayoutTransferError.invalidLayout
    }
    layout.name = trimmedName
    return try await store.insertImportedLayout(layout)
  }

  public func saveWorkspace(_ workspace: WorkspaceDefinition) async throws {
    let name = workspace.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 128 else {
      throw LayoutWorkspaceError.invalidWorkspaceName
    }
    let normalized = WorkspaceDefinition(
      id: workspace.id, name: name, layoutID: workspace.layoutID,
      displayID: workspace.displayID, displayTopologyShape: workspace.displayTopologyShape,
      bindings: workspace.bindings, mode: workspace.mode,
      exclusionRules: workspace.exclusionRules,
      automaticReflowEnabled: workspace.automaticReflowEnabled)
    try await store.saveWorkspace(normalized)
  }

  public func deleteWorkspace(id: String) async throws {
    try await store.deleteWorkspace(id: id)
  }

  public func checkConfiguration() async throws -> ConfigurationCheckResult {
    let layouts = try await store.allLayouts()
    let workspaces = try await store.allWorkspaces()
    let snapZones = try await store.snapZones()
    let undo = try await store.latestUndoRecord()
    return ConfigurationCheckResult(
      schemaVersion: 1, layoutCount: layouts.count, workspaceCount: workspaces.count,
      snapZoneCount: snapZones.count,
      hasUndoRecord: undo != nil)
  }
}

private enum JSONDepthScanner {
  static func isWithinLimit(_ data: Data, maximumDepth: Int) -> Bool {
    var depth = 0
    var insideString = false
    var escaped = false
    for byte in data {
      if insideString {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          insideString = false
        }
        continue
      }
      if byte == 0x22 {
        insideString = true
      } else if byte == 0x7B || byte == 0x5B {
        depth += 1
        if depth > maximumDepth { return false }
      } else if byte == 0x7D || byte == 0x5D {
        depth -= 1
        if depth < 0 { return false }
      }
    }
    return depth == 0 && !insideString
  }
}

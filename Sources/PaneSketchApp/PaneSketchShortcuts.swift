import AppIntents
import AppKit
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure

public struct PaneSketchLayoutEntity: AppEntity, Identifiable, Hashable, Sendable {
  public var id: String
  public var name: String

  public static var typeDisplayRepresentation: TypeDisplayRepresentation {
    TypeDisplayRepresentation(
      name: LocalizedStringResource("shortcuts.layout.type", bundle: .module))
  }
  public static var defaultQuery: PaneSketchLayoutQuery { PaneSketchLayoutQuery() }

  public var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(id)")
  }
}

public struct PaneSketchWorkspaceEntity: AppEntity, Identifiable, Hashable, Sendable {
  public var id: String
  public var name: String

  public static var typeDisplayRepresentation: TypeDisplayRepresentation {
    TypeDisplayRepresentation(
      name: LocalizedStringResource("shortcuts.workspace.type", bundle: .module))
  }
  public static var defaultQuery: PaneSketchWorkspaceQuery { PaneSketchWorkspaceQuery() }

  public var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(id)")
  }
}

public struct PaneSketchLayoutQuery: EntityQuery {
  private let catalog: LayoutWorkspaceUseCases

  public init() { catalog = PaneSketchAppConfiguration.makeCatalog() }

  init(catalog: LayoutWorkspaceUseCases) { self.catalog = catalog }

  public func entities(for identifiers: [PaneSketchLayoutEntity.ID]) async throws
    -> [PaneSketchLayoutEntity]
  {
    let loaded = try await catalog.loadCatalog()
    let layouts = try PaneSketchShortcutEntityProjection.layouts(from: loaded.layouts)
    let indexed = Dictionary(uniqueKeysWithValues: layouts.map { ($0.id, $0) })
    return identifiers.compactMap { id in
      indexed[id].map { PaneSketchLayoutEntity(id: $0.id, name: $0.name) }
    }
  }

  public func suggestedEntities() async throws -> [PaneSketchLayoutEntity] {
    let loaded = try await catalog.loadCatalog()
    return try PaneSketchShortcutEntityProjection.layouts(from: loaded.layouts)
  }
}

public struct PaneSketchWorkspaceQuery: EntityQuery {
  private let catalog: LayoutWorkspaceUseCases

  public init() { catalog = PaneSketchAppConfiguration.makeCatalog() }

  init(catalog: LayoutWorkspaceUseCases) { self.catalog = catalog }

  public func entities(for identifiers: [PaneSketchWorkspaceEntity.ID]) async throws
    -> [PaneSketchWorkspaceEntity]
  {
    let loaded = try await catalog.loadCatalog()
    let workspaces = try PaneSketchShortcutEntityProjection.workspaces(from: loaded.workspaces)
    let indexed = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
    return identifiers.compactMap { id in
      indexed[id].map { PaneSketchWorkspaceEntity(id: $0.id, name: $0.name) }
    }
  }

  public func suggestedEntities() async throws -> [PaneSketchWorkspaceEntity] {
    let loaded = try await catalog.loadCatalog()
    return try PaneSketchShortcutEntityProjection.workspaces(from: loaded.workspaces)
  }
}

private enum PaneSketchShortcutEntityProjection {
  static func layouts(from values: [LayoutDefinition]) throws -> [PaneSketchLayoutEntity] {
    guard Set(values.map(\.id)).count == values.count else {
      throw PaneSketchShortcutError.duplicateStoredIdentifier
    }
    return values.compactMap { value in
      guard PaneSketchExternalCommand.previewLayout(value.id).previewURL != nil else { return nil }
      return PaneSketchLayoutEntity(id: value.id, name: value.name)
    }
  }

  static func workspaces(from values: [WorkspaceDefinition]) throws
    -> [PaneSketchWorkspaceEntity]
  {
    guard Set(values.map(\.id)).count == values.count else {
      throw PaneSketchShortcutError.duplicateStoredIdentifier
    }
    return values.compactMap { value in
      guard PaneSketchExternalCommand.previewWorkspace(value.id).previewURL != nil else {
        return nil
      }
      return PaneSketchWorkspaceEntity(id: value.id, name: value.name)
    }
  }
}

private enum PaneSketchShortcutError: Error, LocalizedError {
  case invalidIdentifier
  case duplicateStoredIdentifier
  case openFailed

  var errorDescription: String? {
    switch self {
    case .invalidIdentifier:
      return String(localized: "shortcuts.error.invalidIdentifier", bundle: .module)
    case .duplicateStoredIdentifier:
      return String(localized: "shortcuts.error.duplicateIdentifiers", bundle: .module)
    case .openFailed:
      return String(localized: "shortcuts.error.openFailed", bundle: .module)
    }
  }
}

public struct PaneSketchPreviewLayoutIntent: AppIntent {
  public static var title: LocalizedStringResource {
    LocalizedStringResource("shortcuts.previewLayout.title", bundle: .module)
  }
  public static var description: IntentDescription {
    IntentDescription(
      LocalizedStringResource("shortcuts.previewLayout.description", bundle: .module))
  }
  public static var openAppWhenRun: Bool { true }

  @Parameter(title: LocalizedStringResource("shortcuts.layout.parameter", bundle: .module))
  public var layout: PaneSketchLayoutEntity

  public init() {}

  public func perform() async throws -> some IntentResult {
    try await MainActor.run {
      try PaneSketchShortcutRunner.open(.previewLayout(layout.id))
    }
    return .result(
      dialog: IntentDialog(
        LocalizedStringResource("shortcuts.result.previewRequested", bundle: .module)))
  }
}

public struct PaneSketchPreviewWorkspaceIntent: AppIntent {
  public static var title: LocalizedStringResource {
    LocalizedStringResource("shortcuts.previewWorkspace.title", bundle: .module)
  }
  public static var description: IntentDescription {
    IntentDescription(
      LocalizedStringResource("shortcuts.previewWorkspace.description", bundle: .module))
  }
  public static var openAppWhenRun: Bool { true }

  @Parameter(title: LocalizedStringResource("shortcuts.workspace.parameter", bundle: .module))
  public var workspace: PaneSketchWorkspaceEntity

  public init() {}

  public func perform() async throws -> some IntentResult {
    try await MainActor.run {
      try PaneSketchShortcutRunner.open(.previewWorkspace(workspace.id))
    }
    return .result(
      dialog: IntentDialog(
        LocalizedStringResource("shortcuts.result.previewRequested", bundle: .module)))
  }
}

enum PaneSketchShortcutRunner {
  @MainActor
  static func open(
    _ command: PaneSketchExternalCommand,
    using openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) throws {
    let url = try route(for: command)
    guard openURL(url) else { throw PaneSketchShortcutError.openFailed }
  }

  static func route(for command: PaneSketchExternalCommand) throws -> URL {
    guard let url = command.previewURL else { throw PaneSketchShortcutError.invalidIdentifier }
    return url
  }
}

enum PaneSketchAppConfiguration {
  static func makeStore() -> FileConfigurationStore {
    let fileURL = ProcessInfo.processInfo.environment["PANESKETCH_CONFIG_PATH"]
      .map { URL(fileURLWithPath: $0, isDirectory: false) }
    return FileConfigurationStore(fileURL: fileURL)
  }

  static func makeCatalog() -> LayoutWorkspaceUseCases {
    LayoutWorkspaceUseCases(store: makeStore())
  }
}

public struct PaneSketchAppShortcuts: AppShortcutsProvider {
  public static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: PaneSketchPreviewLayoutIntent(),
      phrases: [
        "Preview a layout in \(.applicationName)",
        "在 \(.applicationName) 中预览布局",
      ],
      shortTitle: LocalizedStringResource(
        "shortcuts.previewLayout.shortTitle", bundle: .module),
      systemImageName: "rectangle.split.2x1")
    AppShortcut(
      intent: PaneSketchPreviewWorkspaceIntent(),
      phrases: [
        "Preview a workspace in \(.applicationName)",
        "在 \(.applicationName) 中预览工作区",
      ],
      shortTitle: LocalizedStringResource(
        "shortcuts.previewWorkspace.shortTitle", bundle: .module),
      systemImageName: "square.grid.2x2")
  }
}

import Foundation

public struct WindowBinding: Codable, Hashable, Sendable {
  public var regionID: RegionID
  public var rule: WindowMatchRule

  public init(regionID: RegionID, rule: WindowMatchRule) {
    self.regionID = regionID
    self.rule = rule
  }
}

/// Determines which visible windows an explicitly previewed workspace operation may include.
/// Floating is the safe default and never implies background reflow.
public enum WindowManagementMode: String, Codable, CaseIterable, Hashable, Sendable {
  case floating
  case tiling
  case hybrid
}

public struct WorkspaceDefinition: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var layoutID: String
  public var displayID: String
  /// A privacy-preserving topology guard captured when this workspace was saved.
  /// A missing value denotes a legacy workspace that has no trusted topology record.
  public var displayTopologyShape: DisplayTopologyShape?
  public var bindings: [WindowBinding]
  public var exclusionRules: [WindowMatchRule]
  public var mode: WindowManagementMode
  public var automaticReflowEnabled: Bool

  private enum CodingKeys: String, CodingKey {
    case id, name, layoutID, displayID, displayTopologyShape, bindings, exclusionRules, mode,
      automaticReflowEnabled
  }

  public init(
    id: String, name: String, layoutID: String, displayID: String,
    displayTopologyShape: DisplayTopologyShape? = nil, bindings: [WindowBinding],
    mode: WindowManagementMode = .floating, exclusionRules: [WindowMatchRule] = [],
    automaticReflowEnabled: Bool = false
  ) {
    self.id = id
    self.name = name
    self.layoutID = layoutID
    self.displayID = displayID
    self.displayTopologyShape = displayTopologyShape
    self.mode = mode
    self.automaticReflowEnabled = automaticReflowEnabled
    let legacyExclusions = bindings.filter { $0.rule.isExcluded }.map(\.rule)
    self.bindings = bindings.filter { !$0.rule.isExcluded }.map(Self.persistableBinding)
    self.exclusionRules = Self.uniqueExclusionRules(exclusionRules + legacyExclusions)
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    layoutID = try values.decode(String.self, forKey: .layoutID)
    displayID = try values.decode(String.self, forKey: .displayID)
    displayTopologyShape = try values.decodeIfPresent(
      DisplayTopologyShape.self, forKey: .displayTopologyShape)
    mode = try values.decodeIfPresent(WindowManagementMode.self, forKey: .mode) ?? .floating
    automaticReflowEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .automaticReflowEnabled) ?? false
    let decodedBindings = try values.decodeIfPresent([WindowBinding].self, forKey: .bindings) ?? []
    let decodedExclusions =
      try values.decodeIfPresent([WindowMatchRule].self, forKey: .exclusionRules) ?? []
    let legacyExclusions = decodedBindings.filter { $0.rule.isExcluded }.map(\.rule)
    bindings = decodedBindings.filter { !$0.rule.isExcluded }.map(Self.persistableBinding)
    exclusionRules = Self.uniqueExclusionRules(decodedExclusions + legacyExclusions)
  }

  private static func persistableBinding(_ binding: WindowBinding) -> WindowBinding {
    let rule = binding.rule
    return WindowBinding(
      regionID: binding.regionID,
      rule: WindowMatchRule(
        bundleIdentifier: rule.bundleIdentifier ?? rule.explicitReference?.bundleIdentifier,
        role: rule.role, titleContains: rule.titleContains, titleEquals: rule.titleEquals))
  }

  private static func uniqueExclusionRules(_ rules: [WindowMatchRule]) -> [WindowMatchRule] {
    var seenRules: Set<WindowMatchRule> = []
    return rules.map(persistableExclusionRule).filter { seenRules.insert($0).inserted }
  }

  private static func persistableExclusionRule(_ rule: WindowMatchRule) -> WindowMatchRule {
    WindowMatchRule(
      bundleIdentifier: rule.bundleIdentifier ?? rule.explicitReference?.bundleIdentifier,
      role: rule.role, titleContains: rule.titleContains, titleEquals: rule.titleEquals,
      isExcluded: true)
  }
}

public struct DisplaySnapshot: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var usableFrame: Rect2D
  /// Complete display bounds in PaneSketch's global AX coordinate space.
  /// Older stored and test snapshots may omit this value.
  public var fullFrame: Rect2D?
  public var scale: Double

  public init(
    id: String, name: String, usableFrame: Rect2D, fullFrame: Rect2D? = nil, scale: Double
  ) {
    self.id = id
    self.name = name
    self.usableFrame = usableFrame
    self.fullFrame = fullFrame
    self.scale = scale
  }
}

public struct DisplayTopology: Codable, Hashable, Sendable {
  public var version: UInt64
  public var displays: [DisplaySnapshot]

  public init(version: UInt64, displays: [DisplaySnapshot]) {
    self.version = version
    self.displays = displays
  }
}

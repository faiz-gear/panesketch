import Foundation

public struct WindowRef: Codable, Hashable, Sendable, CustomStringConvertible {
  public let bundleIdentifier: String
  public let processSession: String
  public let windowToken: String

  public init(bundleIdentifier: String, processSession: String, windowToken: String) {
    self.bundleIdentifier = bundleIdentifier
    self.processSession = processSession
    self.windowToken = windowToken
  }

  public var description: String { "\(bundleIdentifier):\(processSession):\(windowToken)" }
}

/// A platform-neutral classification used by matching and window-management policy.
public enum WindowKind: String, Codable, Hashable, Sendable {
  case standard
  case auxiliary
}

public struct WindowSnapshot: Codable, Hashable, Sendable {
  public var reference: WindowRef
  public var frame: Rect2D
  public var role: String?
  public var kind: WindowKind
  public var title: String?
  public var isResizable: Bool
  public var isMovable: Bool
  public var isVisible: Bool
  public var isFullScreen: Bool
  public var processIdentifier: Int32?

  public init(
    reference: WindowRef, frame: Rect2D, role: String? = nil, kind: WindowKind = .standard,
    title: String? = nil,
    isResizable: Bool, isMovable: Bool = true, isVisible: Bool = true, isFullScreen: Bool = false,
    processIdentifier: Int32? = nil
  ) {
    self.reference = reference
    self.frame = frame
    self.role = role
    self.kind = kind
    self.title = title
    self.isResizable = isResizable
    self.isMovable = isMovable
    self.isVisible = isVisible
    self.isFullScreen = isFullScreen
    self.processIdentifier = processIdentifier
  }

  public var isStandardWindow: Bool { kind == .standard }
}

public struct WindowMatchRule: Codable, Hashable, Sendable {
  public var explicitReference: WindowRef?
  public var bundleIdentifier: String?
  public var role: String?
  public var titleContains: String?
  public var titleEquals: String?
  public var isExcluded: Bool

  public init(
    explicitReference: WindowRef? = nil,
    bundleIdentifier: String? = nil,
    role: String? = nil,
    titleContains: String? = nil,
    titleEquals: String? = nil,
    isExcluded: Bool = false
  ) {
    self.explicitReference = explicitReference
    self.bundleIdentifier = bundleIdentifier
    self.role = role
    self.titleContains = titleContains
    self.titleEquals = titleEquals
    self.isExcluded = isExcluded
  }

  public func matches(_ window: WindowSnapshot) -> Bool {
    guard !isExcluded, window.isStandardWindow else { return false }
    return matchesIgnoringExclusion(window)
  }

  /// Matches identifying fields while ignoring the exclusion marker.
  /// Exclusion rules use this path to identify windows that must be left alone.
  public func matchesIgnoringExclusion(_ window: WindowSnapshot) -> Bool {
    guard window.isStandardWindow else { return false }
    if let explicitReference, explicitReference != window.reference { return false }
    if let bundleIdentifier, bundleIdentifier != window.reference.bundleIdentifier { return false }
    if let role, role != window.role { return false }
    if let titleContains {
      guard let title = window.title, title.localizedCaseInsensitiveContains(titleContains) else {
        return false
      }
    }
    if let titleEquals {
      guard let title = window.title,
        title.localizedCaseInsensitiveCompare(titleEquals) == .orderedSame
      else { return false }
    }
    return explicitReference != nil || bundleIdentifier != nil || role != nil
      || titleContains != nil || titleEquals != nil
  }
}

public enum WindowMatchResult: Equatable, Sendable {
  case selected(WindowRef)
  case needsSelection([WindowRef])
  case notFound
  case excluded
}

public enum WindowMatcher {
  public static func match(_ rule: WindowMatchRule, among windows: [WindowSnapshot])
    -> WindowMatchResult
  {
    if rule.isExcluded { return .excluded }
    let matches = windows.filter(rule.matches)
    guard !matches.isEmpty else { return .notFound }
    let references = matches.map(\.reference)
    guard Set(references).count == references.count else {
      let uniqueReferences = Array(Set(references)).sorted { $0.description < $1.description }
      return .needsSelection(uniqueReferences)
    }
    if let explicit = rule.explicitReference, references.contains(explicit) {
      return .selected(explicit)
    }
    guard matches.count == 1 else { return .needsSelection(matches.map(\.reference)) }
    guard let only = matches.first else { return .notFound }
    return .selected(only.reference)
  }
}

public enum WindowOperationStatus: String, Codable, Sendable {
  case pending
  case succeeded
  case skipped
  case failed
  case needsSelection
}

public struct WindowPlanEntry: Codable, Hashable, Sendable {
  public var regionID: RegionID
  public var reference: WindowRef?
  public var originalFrame: Rect2D?
  public var originalDisplayID: String?
  public var originalDisplayUsableFrame: Rect2D?
  public var windowRole: String?
  public var windowTitle: String?
  public var targetFrame: Rect2D
  public var status: WindowOperationStatus
  public var reasonCode: String?
  public var candidates: [WindowRef]

  public init(
    regionID: RegionID, reference: WindowRef?, originalFrame: Rect2D?, targetFrame: Rect2D,
    status: WindowOperationStatus, reasonCode: String? = nil, candidates: [WindowRef] = [],
    originalDisplayID: String? = nil, originalDisplayUsableFrame: Rect2D? = nil,
    windowRole: String? = nil, windowTitle: String? = nil
  ) {
    self.regionID = regionID
    self.reference = reference
    self.originalFrame = originalFrame
    self.originalDisplayID = originalDisplayID
    self.originalDisplayUsableFrame = originalDisplayUsableFrame
    self.windowRole = windowRole
    self.windowTitle = windowTitle
    self.targetFrame = targetFrame
    self.status = status
    self.reasonCode = reasonCode
    self.candidates = candidates
  }
}

/// Describes a window the preview deliberately leaves where it is because no usable region is
/// available or an exclusion rule applies. It is informational and never creates a write.
public struct UnassignedWindowNotice: Codable, Hashable, Sendable, Identifiable {
  public var reference: WindowRef
  public var reasonCode: String
  public var windowRole: String?
  public var windowTitle: String?
  public var id: WindowRef { reference }

  public init(
    reference: WindowRef, reasonCode: String, windowRole: String? = nil, windowTitle: String? = nil
  ) {
    self.reference = reference
    self.reasonCode = reasonCode
    self.windowRole = windowRole
    self.windowTitle = windowTitle
  }
}

public struct WindowPlan: Codable, Hashable, Sendable, Identifiable {
  public var id: UUID
  public var layoutID: String
  public var displayID: String
  public var displayUsableFrame: Rect2D?
  public var topologyVersion: UInt64
  public var entries: [WindowPlanEntry]
  public var unassignedWindows: [UnassignedWindowNotice]
  public var workspaceSnapshot: WorkspaceDefinition?
  public var layoutSnapshot: LayoutDefinition?
  /// True only for plans whose saved topology guard was uniquely validated without user override.
  public var automaticReflowEligible: Bool

  private enum CodingKeys: String, CodingKey {
    case id, layoutID, displayID, displayUsableFrame, topologyVersion, entries
    case unassignedWindows, workspaceSnapshot, layoutSnapshot, automaticReflowEligible
  }

  public init(
    id: UUID = UUID(), layoutID: String, displayID: String, topologyVersion: UInt64,
    entries: [WindowPlanEntry], displayUsableFrame: Rect2D? = nil,
    unassignedWindows: [UnassignedWindowNotice] = [],
    workspaceSnapshot: WorkspaceDefinition? = nil, layoutSnapshot: LayoutDefinition? = nil,
    automaticReflowEligible: Bool = false
  ) {
    self.id = id
    self.layoutID = layoutID
    self.displayID = displayID
    self.displayUsableFrame = displayUsableFrame
    self.topologyVersion = topologyVersion
    self.entries = entries
    self.unassignedWindows = unassignedWindows
    self.workspaceSnapshot = workspaceSnapshot
    self.layoutSnapshot = layoutSnapshot
    self.automaticReflowEligible = automaticReflowEligible
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    layoutID = try values.decode(String.self, forKey: .layoutID)
    displayID = try values.decode(String.self, forKey: .displayID)
    displayUsableFrame = try values.decodeIfPresent(Rect2D.self, forKey: .displayUsableFrame)
    topologyVersion = try values.decode(UInt64.self, forKey: .topologyVersion)
    entries = try values.decode([WindowPlanEntry].self, forKey: .entries)
    unassignedWindows =
      try values.decodeIfPresent(
        [UnassignedWindowNotice].self, forKey: .unassignedWindows) ?? []
    workspaceSnapshot = try values.decodeIfPresent(
      WorkspaceDefinition.self, forKey: .workspaceSnapshot)
    layoutSnapshot = try values.decodeIfPresent(LayoutDefinition.self, forKey: .layoutSnapshot)
    automaticReflowEligible =
      try values.decodeIfPresent(Bool.self, forKey: .automaticReflowEligible) ?? false
  }
}

public struct UndoEntry: Codable, Hashable, Sendable {
  public var reference: WindowRef
  public var before: Rect2D
  public var expectedAfter: Rect2D?
  /// Destination persisted before an undo write so interrupted AX writes can be recovered safely.
  public var undoTargetFrame: Rect2D?
  public var verification: UndoVerification
  public var displayID: String?
  public var displayUsableFrame: Rect2D?
  public var windowRole: String?
  public var windowTitle: String?

  public init(
    reference: WindowRef, before: Rect2D, expectedAfter: Rect2D?,
    verification: UndoVerification = .pending, displayID: String? = nil,
    displayUsableFrame: Rect2D? = nil, windowRole: String? = nil, windowTitle: String? = nil,
    undoTargetFrame: Rect2D? = nil
  ) {
    self.reference = reference
    self.before = before
    self.expectedAfter = expectedAfter
    self.undoTargetFrame = undoTargetFrame
    self.verification = verification
    self.displayID = displayID
    self.displayUsableFrame = displayUsableFrame
    self.windowRole = windowRole
    self.windowTitle = windowTitle
  }
}

public enum UndoVerification: String, Codable, Hashable, Sendable {
  case planned
  case pending
  case confirmed
  case unknown
}

public enum WindowSnapAction: String, Codable, CaseIterable, Hashable, Sendable {
  case leftHalf
  case rightHalf
  case topLeft
  case topRight
  case bottomLeft
  case bottomRight
  case leftThird
  case centerThird
  case rightThird
  case topThird
  case middleThird
  case bottomThird
  case center
  case fillAvailable

  public func target(in bounds: Rect2D) throws -> Rect2D {
    guard bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0 else {
      throw LayoutError.invalidBounds
    }
    let halfWidth = bounds.width / 2
    let halfHeight = bounds.height / 2
    let thirdWidth = bounds.width / 3
    let thirdHeight = bounds.height / 3
    switch self {
    case .leftHalf:
      return Rect2D(x: bounds.minX, y: bounds.minY, width: halfWidth, height: bounds.height)
    case .rightHalf:
      return Rect2D(
        x: bounds.minX + halfWidth, y: bounds.minY, width: halfWidth, height: bounds.height)
    case .topLeft:
      return Rect2D(x: bounds.minX, y: bounds.minY, width: halfWidth, height: halfHeight)
    case .topRight:
      return Rect2D(
        x: bounds.minX + halfWidth, y: bounds.minY, width: halfWidth, height: halfHeight)
    case .bottomLeft:
      return Rect2D(
        x: bounds.minX, y: bounds.minY + halfHeight, width: halfWidth, height: halfHeight)
    case .bottomRight:
      return Rect2D(
        x: bounds.minX + halfWidth, y: bounds.minY + halfHeight, width: halfWidth,
        height: halfHeight)
    case .leftThird:
      return Rect2D(x: bounds.minX, y: bounds.minY, width: thirdWidth, height: bounds.height)
    case .centerThird:
      return Rect2D(
        x: bounds.minX + thirdWidth, y: bounds.minY, width: thirdWidth, height: bounds.height)
    case .rightThird:
      return Rect2D(
        x: bounds.minX + 2 * thirdWidth, y: bounds.minY, width: bounds.width - 2 * thirdWidth,
        height: bounds.height)
    case .topThird:
      return Rect2D(x: bounds.minX, y: bounds.minY, width: bounds.width, height: thirdHeight)
    case .middleThird:
      return Rect2D(
        x: bounds.minX, y: bounds.minY + thirdHeight, width: bounds.width,
        height: thirdHeight)
    case .bottomThird:
      return Rect2D(
        x: bounds.minX, y: bounds.minY + 2 * thirdHeight, width: bounds.width,
        height: bounds.height - 2 * thirdHeight)
    case .center:
      let width = bounds.width * 0.6
      let height = bounds.height * 0.7
      return Rect2D(
        x: bounds.minX + (bounds.width - width) / 2, y: bounds.minY + (bounds.height - height) / 2,
        width: width, height: height)
    case .fillAvailable: return bounds
    }
  }
}

public struct UndoRecord: Codable, Hashable, Sendable, Identifiable {
  public var id: UUID
  public var operationID: UUID
  public var entries: [UndoEntry]

  public init(id: UUID = UUID(), operationID: UUID, entries: [UndoEntry]) {
    self.id = id
    self.operationID = operationID
    self.entries = entries
  }
}

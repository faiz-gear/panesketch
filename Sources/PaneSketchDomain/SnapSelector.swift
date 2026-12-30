import Foundation

public struct PointerModifierFlags: OptionSet, Hashable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let shift = Self(rawValue: 1 << 0)
  public static let control = Self(rawValue: 1 << 1)
  public static let option = Self(rawValue: 1 << 2)
  public static let command = Self(rawValue: 1 << 3)
}

public enum SnapDragModifier: String, CaseIterable, Codable, Hashable, Sendable {
  case controlShift
  case controlOption
  case commandShift
  case commandOption
  case commandControl

  public var requiredFlags: PointerModifierFlags {
    switch self {
    case .controlShift: [.control, .shift]
    case .controlOption: [.control, .option]
    case .commandShift: [.command, .shift]
    case .commandOption: [.command, .option]
    case .commandControl: [.command, .control]
    }
  }

  public func matches(_ flags: PointerModifierFlags) -> Bool {
    flags == requiredFlags
  }
}

public enum SnapSelectorDirection: String, CaseIterable, Hashable, Sendable {
  case up
  case down
  case left
  case right
}

public enum SnapSelectorState: Equatable, Sendable {
  case idle
  case preview(
    displayID: String, bounds: Rect2D, pointer: Point2D, action: WindowSnapAction?)
}

public enum SnapSelectorError: Error, Equatable, Sendable {
  case invalidBounds
  case invalidPointer
}

public enum SnapZoneValidationError: Error, Equatable, Sendable {
  case invalidIdentifier
  case invalidName
  case invalidDisplayIdentifier
  case invalidRegion
  case duplicateIdentifier(String)
  case overlappingTriggers(String, String)
  case tooManyZones
}

/// A display-scoped gesture rule. Trigger and destination rectangles use unit coordinates relative
/// to the display's usable area, so menu-bar and Dock changes preserve the user's intent.
public struct SnapZoneDefinition: Codable, Equatable, Hashable, Identifiable, Sendable {
  public let id: String
  public var name: String
  public var displayID: String
  public var triggerRegion: Rect2D
  public var targetRegion: Rect2D

  public init(
    id: String, name: String, displayID: String, triggerRegion: Rect2D, targetRegion: Rect2D
  ) {
    self.id = id
    self.name = name
    self.displayID = displayID
    self.triggerRegion = triggerRegion
    self.targetRegion = targetRegion
  }

  public func validate() throws {
    guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= 128 else {
      throw SnapZoneValidationError.invalidIdentifier
    }
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty, trimmedName.count <= 80 else {
      throw SnapZoneValidationError.invalidName
    }
    guard !displayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      displayID.count <= 256
    else {
      throw SnapZoneValidationError.invalidDisplayIdentifier
    }
    guard Self.isNormalizedPositive(triggerRegion), Self.isNormalizedPositive(targetRegion) else {
      throw SnapZoneValidationError.invalidRegion
    }
  }

  public func matches(_ pointer: Point2D, in usableFrame: Rect2D) -> Bool {
    guard usableFrame.isFiniteAndValid, usableFrame.width > 0, usableFrame.height > 0,
      usableFrame.contains(pointer), Self.isNormalizedPositive(triggerRegion)
    else { return false }
    let x = (pointer.x - usableFrame.minX) / usableFrame.width
    let y = (pointer.y - usableFrame.minY) / usableFrame.height
    return Self.containsHalfOpen(Point2D(x: x, y: y), in: triggerRegion)
  }

  public func targetFrame(in usableFrame: Rect2D) throws -> Rect2D {
    try mappedFrame(targetRegion, in: usableFrame)
  }

  public func triggerFrame(in usableFrame: Rect2D) throws -> Rect2D {
    try mappedFrame(triggerRegion, in: usableFrame)
  }

  private func mappedFrame(_ region: Rect2D, in usableFrame: Rect2D) throws -> Rect2D {
    guard usableFrame.isFiniteAndValid, usableFrame.width > 0, usableFrame.height > 0,
      Self.isNormalizedPositive(region)
    else { throw SnapZoneValidationError.invalidRegion }
    return Rect2D(
      x: usableFrame.minX + region.minX * usableFrame.width,
      y: usableFrame.minY + region.minY * usableFrame.height,
      width: region.width * usableFrame.width,
      height: region.height * usableFrame.height)
  }

  public static func validateCollection(
    _ zones: [SnapZoneDefinition], maximumCount: Int = 64
  ) throws {
    guard zones.count <= maximumCount else { throw SnapZoneValidationError.tooManyZones }
    var identifiers: Set<String> = []
    for zone in zones {
      try zone.validate()
      guard identifiers.insert(zone.id).inserted else {
        throw SnapZoneValidationError.duplicateIdentifier(zone.id)
      }
    }
    for leftIndex in zones.indices {
      for rightIndex in zones.indices where rightIndex > leftIndex {
        let left = zones[leftIndex]
        let right = zones[rightIndex]
        guard left.displayID == right.displayID else { continue }
        if Self.hasPositiveIntersection(left.triggerRegion, right.triggerRegion) {
          throw SnapZoneValidationError.overlappingTriggers(left.id, right.id)
        }
      }
    }
  }

  private static func isNormalizedPositive(_ rect: Rect2D) -> Bool {
    rect.isFiniteAndValid && rect.minX >= 0 && rect.minY >= 0 && rect.width > 0
      && rect.height > 0 && rect.maxX <= 1 && rect.maxY <= 1
  }

  private static func containsHalfOpen(_ point: Point2D, in rect: Rect2D) -> Bool {
    let includesRightEdge = rect.maxX >= 1
    let includesBottomEdge = rect.maxY >= 1
    let insideX =
      point.x >= rect.minX && (point.x < rect.maxX || (includesRightEdge && point.x == 1))
    let insideY =
      point.y >= rect.minY && (point.y < rect.maxY || (includesBottomEdge && point.y == 1))
    return insideX && insideY
  }

  private static func hasPositiveIntersection(_ lhs: Rect2D, _ rhs: Rect2D) -> Bool {
    min(lhs.maxX, rhs.maxX) > max(lhs.minX, rhs.minX)
      && min(lhs.maxY, rhs.maxY) > max(lhs.minY, rhs.minY)
  }
}

/// A pure, cancelable reducer for the pointer-adjacent snap chooser. It never writes a window.
/// The UI can render the optional action as a preview and commit only after confirm().
public struct SnapSelectorMachine: Sendable {
  public private(set) var state: SnapSelectorState = .idle

  public init() {}

  public mutating func begin(
    displayID: String, bounds: Rect2D, pointer: Point2D
  ) throws {
    guard bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0 else {
      throw SnapSelectorError.invalidBounds
    }
    guard bounds.contains(pointer) else { throw SnapSelectorError.invalidPointer }
    let action = Self.action(at: pointer, in: bounds)
    state = .preview(displayID: displayID, bounds: bounds, pointer: pointer, action: action)
  }

  public mutating func move(pointer: Point2D) throws {
    guard case .preview(let displayID, let bounds, _, _) = state else { return }
    guard bounds.contains(pointer) else { throw SnapSelectorError.invalidPointer }
    let action = Self.action(at: pointer, in: bounds)
    state = .preview(displayID: displayID, bounds: bounds, pointer: pointer, action: action)
  }

  /// Rebinds the active selector to another connected display while a drag is in progress.
  public mutating func move(
    displayID: String, bounds: Rect2D, pointer: Point2D
  ) throws {
    guard bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0 else {
      throw SnapSelectorError.invalidBounds
    }
    guard bounds.contains(pointer) else { throw SnapSelectorError.invalidPointer }
    state = .preview(
      displayID: displayID, bounds: bounds, pointer: pointer,
      action: Self.action(at: pointer, in: bounds))
  }

  public mutating func choose(_ action: WindowSnapAction) {
    guard case .preview(let displayID, let bounds, let pointer, _) = state else { return }
    state = .preview(displayID: displayID, bounds: bounds, pointer: pointer, action: action)
  }

  public mutating func moveSelection(_ direction: SnapSelectorDirection) {
    guard case .preview(let displayID, let bounds, let pointer, let current) = state else { return }
    let next = Self.neighbor(of: current, direction: direction)
    state = .preview(displayID: displayID, bounds: bounds, pointer: pointer, action: next)
  }

  public mutating func confirm() -> WindowSnapAction? {
    guard case .preview(_, _, _, let action) = state else { return nil }
    state = .idle
    return action
  }

  public mutating func cancel() {
    state = .idle
  }

  private static func action(at pointer: Point2D, in bounds: Rect2D) -> WindowSnapAction? {
    let x = (pointer.x - bounds.minX) / bounds.width
    let y = (pointer.y - bounds.minY) / bounds.height
    let edge = 0.2
    if x <= edge {
      if y <= 0.5 - edge / 2 { return .topLeft }
      if y >= 0.5 + edge / 2 { return .bottomLeft }
      return .leftHalf
    }
    if x >= 1 - edge {
      if y <= 0.5 - edge / 2 { return .topRight }
      if y >= 0.5 + edge / 2 { return .bottomRight }
      return .rightHalf
    }
    if y <= edge { return .topThird }
    if y >= 1 - edge { return .bottomThird }
    return nil
  }

  private static func neighbor(
    of action: WindowSnapAction?, direction: SnapSelectorDirection
  ) -> WindowSnapAction {
    guard let action else {
      switch direction {
      case .left: return .leftHalf
      case .right: return .rightHalf
      case .up: return .topThird
      case .down: return .bottomThird
      }
    }
    switch (action, direction) {
    case (.leftHalf, .left): return .leftThird
    case (.leftHalf, .right): return .center
    case (.leftHalf, .up): return .topLeft
    case (.leftHalf, .down): return .bottomLeft
    case (.rightHalf, .left): return .center
    case (.rightHalf, .right): return .rightThird
    case (.rightHalf, .up): return .topRight
    case (.rightHalf, .down): return .bottomRight
    case (.topLeft, .left), (.topLeft, .up): return .topLeft
    case (.topLeft, .right): return .topRight
    case (.topLeft, .down): return .bottomLeft
    case (.topRight, .left): return .topLeft
    case (.topRight, .right), (.topRight, .up): return .topRight
    case (.topRight, .down): return .bottomRight
    case (.bottomLeft, .left), (.bottomLeft, .down): return .bottomLeft
    case (.bottomLeft, .right): return .bottomRight
    case (.bottomLeft, .up): return .topLeft
    case (.bottomRight, .left): return .bottomLeft
    case (.bottomRight, .right), (.bottomRight, .down): return .bottomRight
    case (.bottomRight, .up): return .topRight
    case (.leftThird, .left): return .leftThird
    case (.leftThird, .right): return .centerThird
    case (.leftThird, .up): return .topThird
    case (.leftThird, .down): return .bottomThird
    case (.centerThird, .left): return .leftThird
    case (.centerThird, .right): return .rightThird
    case (.centerThird, .up): return .topThird
    case (.centerThird, .down): return .bottomThird
    case (.rightThird, .left): return .centerThird
    case (.rightThird, .right): return .rightThird
    case (.rightThird, .up): return .topThird
    case (.rightThird, .down): return .bottomThird
    case (.topThird, .left): return .topLeft
    case (.topThird, .right): return .topRight
    case (.topThird, .up): return .topThird
    case (.topThird, .down): return .middleThird
    case (.middleThird, .left): return .leftHalf
    case (.middleThird, .right): return .rightHalf
    case (.middleThird, .up): return .topThird
    case (.middleThird, .down): return .bottomThird
    case (.bottomThird, .left): return .bottomLeft
    case (.bottomThird, .right): return .bottomRight
    case (.bottomThird, .up): return .middleThird
    case (.bottomThird, .down): return .bottomThird
    case (.center, .left): return .leftHalf
    case (.center, .right): return .rightHalf
    case (.center, .up): return .topThird
    case (.center, .down): return .bottomThird
    case (.fillAvailable, _): return .fillAvailable
    }
  }
}

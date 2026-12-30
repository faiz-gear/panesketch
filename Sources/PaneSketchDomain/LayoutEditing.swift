import Foundation

public enum LayoutEditError: Error, Equatable, Sendable {
  case regionNotFound(RegionID)
  case regionCannotBeMerged(RegionID)
  case duplicateRegion(RegionID)
  case invalidLayout(LayoutError)
  case invalidSplitPath
}

public struct LayoutSplitDescriptor: Sendable, Hashable, Identifiable {
  public var path: [Bool]
  public var axis: SplitAxis
  public var ratio: Double
  public var gap: Double
  public var frame: Rect2D

  public var dividerCoordinate: Double {
    let origin = axis == .horizontal ? frame.minX : frame.minY
    let extent = axis == .horizontal ? frame.width : frame.height
    return origin + (extent - gap) * ratio + gap / 2
  }

  public var id: String { path.map { $0 ? "1" : "0" }.joined(separator: ".") }
}

/// Pure transformations for editing a layout's stable split tree.
public enum LayoutEditing {
  /// Converts a pointer coordinate in the same space as the frame into the split's ratio.
  /// The gap is centered on the split boundary and is excluded from the ratio.
  public static func ratio(
    atCoordinate coordinate: Double, in frame: Rect2D, axis: SplitAxis, gap: Double
  ) throws -> Double {
    guard coordinate.isFinite, frame.isFiniteAndValid else {
      throw LayoutEditError.invalidLayout(.invalidBounds)
    }
    guard gap.isFinite, gap >= 0 else {
      throw LayoutEditError.invalidLayout(.invalidGap)
    }
    let origin = axis == .horizontal ? frame.minX : frame.minY
    let extent = axis == .horizontal ? frame.width : frame.height
    guard extent > gap else {
      throw LayoutEditError.invalidLayout(.invalidGap)
    }
    return (coordinate - origin - gap / 2) / (extent - gap)
  }

  public static func splitDescriptors(
    _ layout: LayoutDefinition, in bounds: Rect2D
  ) throws -> [LayoutSplitDescriptor] {
    var descriptors: [LayoutSplitDescriptor] = []
    var nodeCount = 0
    func visit(_ node: LayoutNode, frame: Rect2D, path: [Bool], depth: Int) throws {
      guard depth <= LayoutResolver.maximumDepth, nodeCount < LayoutResolver.maximumNodeCount else {
        throw LayoutError.excessiveComplexity
      }
      nodeCount += 1
      guard case .split(let axis, let ratio, let gap, let first, let second) = node else { return }
      guard ratio.isFinite, ratio > 0, ratio < 1 else {
        throw LayoutError.invalidRatio
      }
      guard gap.isFinite, gap >= 0 else { throw LayoutError.invalidGap }
      let extent = axis == .horizontal ? frame.width : frame.height
      guard extent > gap else { throw LayoutError.invalidGap }
      let usable = extent - gap
      let firstExtent = usable * ratio
      let secondExtent = usable - firstExtent
      let firstFrame: Rect2D
      let secondFrame: Rect2D
      if axis == .horizontal {
        firstFrame = Rect2D(x: frame.minX, y: frame.minY, width: firstExtent, height: frame.height)
        secondFrame = Rect2D(
          x: frame.minX + firstExtent + gap, y: frame.minY, width: secondExtent,
          height: frame.height)
      } else {
        firstFrame = Rect2D(x: frame.minX, y: frame.minY, width: frame.width, height: firstExtent)
        secondFrame = Rect2D(
          x: frame.minX, y: frame.minY + firstExtent + gap, width: frame.width,
          height: secondExtent)
      }
      descriptors.append(
        LayoutSplitDescriptor(path: path, axis: axis, ratio: ratio, gap: gap, frame: frame))
      try visit(first, frame: firstFrame, path: path + [false], depth: depth + 1)
      try visit(second, frame: secondFrame, path: path + [true], depth: depth + 1)
    }
    guard bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0 else {
      throw LayoutError.invalidBounds
    }
    try visit(layout.root, frame: bounds, path: [], depth: 0)
    return descriptors
  }

  public static func updateSplitRatio(
    _ layout: LayoutDefinition, at path: [Bool], ratio: Double,
    in bounds: Rect2D = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
  ) throws -> LayoutDefinition {
    guard ratio.isFinite, ratio > 0, ratio < 1 else {
      throw LayoutEditError.invalidLayout(.invalidRatio)
    }
    try validate(layout, in: bounds)
    func replacing(_ node: LayoutNode, depth: Int) throws -> LayoutNode {
      guard depth < path.count else {
        guard case .split(let axis, _, let gap, let first, let second) = node else {
          throw LayoutEditError.invalidSplitPath
        }
        return .split(axis: axis, ratio: ratio, gap: gap, first: first, second: second)
      }
      guard case .split(let axis, let currentRatio, let gap, let first, let second) = node else {
        throw LayoutEditError.invalidSplitPath
      }
      if path[depth] {
        return .split(
          axis: axis, ratio: currentRatio, gap: gap, first: first,
          second: try replacing(second, depth: depth + 1))
      }
      return .split(
        axis: axis, ratio: currentRatio, gap: gap,
        first: try replacing(first, depth: depth + 1), second: second)
    }
    var edited = layout
    edited.root = try replacing(layout.root, depth: 0)
    try validate(edited, in: bounds)
    return edited
  }

  public static func updateSplitGap(
    _ layout: LayoutDefinition, at path: [Bool], gap: Double,
    in bounds: Rect2D = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
  ) throws -> LayoutDefinition {
    guard gap.isFinite, gap >= 0 else {
      throw LayoutEditError.invalidLayout(.invalidGap)
    }
    try validate(layout, in: bounds)
    func replacing(_ node: LayoutNode, depth: Int) throws -> LayoutNode {
      guard case .split(let axis, let ratio, let currentGap, let first, let second) = node else {
        throw LayoutEditError.invalidSplitPath
      }
      guard depth < path.count else {
        return .split(axis: axis, ratio: ratio, gap: gap, first: first, second: second)
      }
      if path[depth] {
        return .split(
          axis: axis, ratio: ratio, gap: currentGap, first: first,
          second: try replacing(second, depth: depth + 1))
      }
      return .split(
        axis: axis, ratio: ratio, gap: currentGap,
        first: try replacing(first, depth: depth + 1), second: second)
    }
    var edited = layout
    edited.root = try replacing(layout.root, depth: 0)
    try validate(edited, in: bounds)
    return edited
  }

  public static func deepestSplitPath(
    _ layout: LayoutDefinition, containing regionID: RegionID
  ) -> [Bool]? {
    guard (try? LayoutResolver.validateStructure(layout)) != nil else { return nil }
    var visitedNodeCount = 0
    func visit(_ node: LayoutNode, path: [Bool], depth: Int) -> [Bool]? {
      guard depth <= LayoutResolver.maximumDepth,
        visitedNodeCount < LayoutResolver.maximumNodeCount
      else { return nil }
      visitedNodeCount += 1
      switch node {
      case .region(let id): return id == regionID ? path : nil
      case .split(_, _, _, let first, let second):
        if let child = visit(first, path: path + [false], depth: depth + 1) { return child }
        if let child = visit(second, path: path + [true], depth: depth + 1) { return child }
        return nil
      }
    }
    guard let leafPath = visit(layout.root, path: [], depth: 0) else { return nil }
    return leafPath.isEmpty ? nil : Array(leafPath.dropLast())
  }

  public static func ratio(at path: [Bool], in layout: LayoutDefinition) -> Double? {
    var node = layout.root
    for branch in path {
      guard case .split(_, _, _, let first, let second) = node else { return nil }
      node = branch ? second : first
    }
    guard case .split(_, let value, _, _, _) = node else { return nil }
    return value
  }

  public static func split(
    _ layout: LayoutDefinition, regionID: RegionID, newRegionID: RegionID,
    axis: SplitAxis, ratio: Double = 0.5, gap: Double = 0,
    in bounds: Rect2D = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
  ) throws -> LayoutDefinition {
    try validate(layout, in: bounds)
    guard !layout.regionIDs.contains(newRegionID) else {
      throw LayoutEditError.duplicateRegion(newRegionID)
    }
    var found = false
    func replacing(_ node: LayoutNode) -> LayoutNode {
      switch node {
      case .region(let id) where id == regionID:
        found = true
        return .split(
          axis: axis, ratio: ratio, gap: gap, first: .region(id), second: .region(newRegionID))
      case .region:
        return node
      case .split(let existingAxis, let existingRatio, let existingGap, let first, let second):
        return .split(
          axis: existingAxis, ratio: existingRatio, gap: existingGap,
          first: replacing(first), second: replacing(second))
      }
    }
    var edited = layout
    edited.root = replacing(layout.root)
    guard found else { throw LayoutEditError.regionNotFound(regionID) }
    try validate(edited, in: bounds)
    return edited
  }

  /// Removes the selected leaf and expands its sibling subtree into the freed area.
  public static func merge(
    _ layout: LayoutDefinition, removingRegionID regionID: RegionID,
    in bounds: Rect2D = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
  ) throws -> LayoutDefinition {
    try validate(layout, in: bounds)
    func replacing(_ node: LayoutNode) -> (node: LayoutNode, changed: Bool) {
      guard case .split(let axis, let ratio, let gap, let first, let second) = node else {
        return (node, false)
      }
      if case .region(let firstID) = first, firstID == regionID {
        return (second, true)
      }
      if case .region(let secondID) = second, secondID == regionID {
        return (first, true)
      }
      let firstResult = replacing(first)
      if firstResult.changed {
        return (
          .split(
            axis: axis, ratio: ratio, gap: gap, first: firstResult.node, second: second), true
        )
      }
      let secondResult = replacing(second)
      if secondResult.changed {
        return (
          .split(
            axis: axis, ratio: ratio, gap: gap, first: first, second: secondResult.node), true
        )
      }
      return (node, false)
    }
    let result = replacing(layout.root)
    guard result.changed else { throw LayoutEditError.regionCannotBeMerged(regionID) }
    var edited = layout
    edited.root = result.node
    try validate(edited, in: bounds)
    return edited
  }

  private static func validate(_ layout: LayoutDefinition, in bounds: Rect2D) throws {
    do {
      _ = try LayoutResolver.resolve(layout, in: bounds)
    } catch let error as LayoutError {
      throw LayoutEditError.invalidLayout(error)
    }
  }
}

import Foundation

public struct RegionID: Codable, Hashable, Sendable, CustomStringConvertible {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public var description: String { rawValue }
}

public enum SplitAxis: String, Codable, Sendable {
  case horizontal
  case vertical
}

public indirect enum LayoutNode: Codable, Hashable, Sendable {
  case region(RegionID)
  case split(axis: SplitAxis, ratio: Double, gap: Double, first: LayoutNode, second: LayoutNode)
}

public struct LayoutDefinition: Codable, Hashable, Sendable {
  public var id: String
  public var name: String
  public var root: LayoutNode

  public var regionIDs: [RegionID] {
    var result: [RegionID] = []
    var seen: Set<RegionID> = []
    var visitedNodeCount = 0
    func collect(_ node: LayoutNode, depth: Int) {
      guard depth <= LayoutResolver.maximumDepth,
        visitedNodeCount < LayoutResolver.maximumNodeCount
      else { return }
      visitedNodeCount += 1
      switch node {
      case .region(let id):
        if seen.insert(id).inserted { result.append(id) }
      case .split(_, _, _, let first, let second):
        collect(first, depth: depth + 1)
        collect(second, depth: depth + 1)
      }
    }
    collect(root, depth: 0)
    return result
  }

  public init(id: String, name: String, root: LayoutNode) {
    self.id = id
    self.name = name
    self.root = root
  }

  public static let developerWorkspace = LayoutDefinition(
    id: "developer-60-20-20",
    name: "Developer 60/20/20",
    root: .split(
      axis: .horizontal,
      ratio: 0.6,
      gap: 0,
      first: .region(RegionID("editor")),
      second: .split(
        axis: .vertical,
        ratio: 0.5,
        gap: 0,
        first: .region(RegionID("browser")),
        second: .region(RegionID("terminal"))
      )
    )
  )
}

public struct ResolvedRegion: Codable, Hashable, Sendable {
  public var id: RegionID
  public var frame: Rect2D
}

public enum LayoutError: Error, Equatable, Sendable {
  case invalidBounds
  case invalidRatio
  case invalidGap
  case duplicateRegion(RegionID)
  case invalidRegionIdentifier
  case minimumSizeViolation(RegionID)
  case unknownMinimumRegion(RegionID)
  case excessiveComplexity
}

public enum LayoutResolver {
  public static let maximumDepth = 32
  public static let maximumNodeCount = 256

  /// Validates a layout independently of a particular display size.
  public static func validateStructure(_ layout: LayoutDefinition) throws {
    var seen: Set<RegionID> = []
    var nodeCount = 0
    func validate(_ node: LayoutNode, depth: Int) throws {
      guard depth <= maximumDepth, nodeCount < maximumNodeCount else {
        throw LayoutError.excessiveComplexity
      }
      nodeCount += 1
      switch node {
      case .region(let id):
        guard !id.rawValue.isEmpty else { throw LayoutError.invalidRegionIdentifier }
        guard seen.insert(id).inserted else { throw LayoutError.duplicateRegion(id) }
      case .split(_, let ratio, let gap, let first, let second):
        guard ratio.isFinite, ratio > 0, ratio < 1 else { throw LayoutError.invalidRatio }
        guard gap.isFinite, gap >= 0 else { throw LayoutError.invalidGap }
        try validate(first, depth: depth + 1)
        try validate(second, depth: depth + 1)
      }
    }
    try validate(layout.root, depth: 0)
  }

  public static func resolve(
    _ layout: LayoutDefinition,
    in bounds: Rect2D,
    minimumSizes: [RegionID: Size2D] = [:]
  ) throws -> [ResolvedRegion] {
    guard bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0 else {
      throw LayoutError.invalidBounds
    }
    guard minimumSizes.values.allSatisfy({ $0.isFiniteAndNonnegative }) else {
      throw LayoutError.invalidBounds
    }

    var seen: Set<RegionID> = []
    var results: [ResolvedRegion] = []
    var nodeCount = 0
    try resolveNode(
      layout.root, in: bounds, minimumSizes: minimumSizes, seen: &seen, results: &results,
      depth: 0, nodeCount: &nodeCount)
    for regionID in minimumSizes.keys where !seen.contains(regionID) {
      throw LayoutError.unknownMinimumRegion(regionID)
    }
    return results
  }

  private static func resolveNode(
    _ node: LayoutNode,
    in bounds: Rect2D,
    minimumSizes: [RegionID: Size2D],
    seen: inout Set<RegionID>,
    results: inout [ResolvedRegion],
    depth: Int,
    nodeCount: inout Int
  ) throws {
    guard depth <= maximumDepth, nodeCount < maximumNodeCount else {
      throw LayoutError.excessiveComplexity
    }
    nodeCount += 1
    switch node {
    case .region(let id):
      guard !id.rawValue.isEmpty else { throw LayoutError.invalidRegionIdentifier }
      guard seen.insert(id).inserted else { throw LayoutError.duplicateRegion(id) }
      if let minimum = minimumSizes[id],
        bounds.width < minimum.width || bounds.height < minimum.height
      {
        throw LayoutError.minimumSizeViolation(id)
      }
      results.append(ResolvedRegion(id: id, frame: bounds))
    case .split(let axis, let ratio, let gap, let first, let second):
      guard ratio.isFinite, ratio > 0, ratio < 1 else { throw LayoutError.invalidRatio }
      guard gap.isFinite, gap >= 0 else { throw LayoutError.invalidGap }
      let extent = axis == .horizontal ? bounds.width : bounds.height
      guard extent > gap else { throw LayoutError.invalidGap }

      let usable = extent - gap
      // The second child receives the exact remainder, so floating-point rounding cannot create a seam.
      let firstExtent = usable * ratio
      let secondExtent = usable - firstExtent
      let firstFrame: Rect2D
      let secondFrame: Rect2D
      if axis == .horizontal {
        firstFrame = Rect2D(
          x: bounds.minX, y: bounds.minY, width: firstExtent, height: bounds.height)
        secondFrame = Rect2D(
          x: bounds.minX + firstExtent + gap, y: bounds.minY, width: secondExtent,
          height: bounds.height)
      } else {
        firstFrame = Rect2D(
          x: bounds.minX, y: bounds.minY, width: bounds.width, height: firstExtent)
        secondFrame = Rect2D(
          x: bounds.minX, y: bounds.minY + firstExtent + gap, width: bounds.width,
          height: secondExtent)
      }
      try resolveNode(
        first, in: firstFrame, minimumSizes: minimumSizes, seen: &seen, results: &results,
        depth: depth + 1, nodeCount: &nodeCount)
      try resolveNode(
        second, in: secondFrame, minimumSizes: minimumSizes, seen: &seen, results: &results,
        depth: depth + 1, nodeCount: &nodeCount)
    }
  }
}

public enum LayoutPresets {
  public static let halfAndHalf = LayoutDefinition(
    id: "halves",
    name: "Halves",
    root: .split(
      axis: .horizontal, ratio: 0.5, gap: 0, first: .region(RegionID("left")),
      second: .region(RegionID("right")))
  )

  public static let thirds = LayoutDefinition(
    id: "thirds",
    name: "Thirds",
    root: .split(
      axis: .horizontal,
      ratio: 1.0 / 3.0,
      gap: 0,
      first: .region(RegionID("left")),
      second: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(RegionID("center")),
        second: .region(RegionID("right")))
    )
  )
}

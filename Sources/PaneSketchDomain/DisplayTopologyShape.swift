import Foundation

/// A conservative, privacy-preserving description of a display arrangement.
///
/// The shape contains geometry, usable-area insets, and backing scale. It deliberately omits
/// display names and window or process information. Matching a shape is only a topology guard. It
/// does not establish that two opaque display identifiers refer to the same physical monitor.
public struct DisplayTopologyShape: Codable, Hashable, Sendable {
  public struct Descriptor: Codable, Hashable, Sendable {
    public let displayID: String
    public let relativeFrame: Rect2D
    public let usableInsets: Insets2D
    public let scale: Double

    public init(
      displayID: String, relativeFrame: Rect2D, usableInsets: Insets2D, scale: Double
    ) {
      self.displayID = displayID
      self.relativeFrame = relativeFrame
      self.usableInsets = usableInsets
      self.scale = scale
    }
  }

  public let descriptors: [Descriptor]

  private enum CodingKeys: String, CodingKey { case descriptors }

  public init(topology: DisplayTopology, tolerance: Double = Self.defaultTolerance) throws {
    descriptors = try Self.makeDescriptors(topology: topology, tolerance: tolerance)
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let descriptors = try values.decode([Descriptor].self, forKey: .descriptors)
    guard Self.hasValidInvariants(descriptors) else {
      throw DecodingError.dataCorruptedError(
        forKey: .descriptors, in: values, debugDescription: "Invalid saved display topology shape")
    }
    self.descriptors = descriptors
  }

  /// The small geometry tolerance used by the default matcher. Values are expressed in the
  /// accessibility coordinate space, which is measured in points.
  public static let defaultTolerance = 0.5

  /// Matches this saved shape against a current topology.
  ///
  /// A unique result means every saved descriptor has exactly one current descriptor with the same
  /// geometry, usable insets, and scale. An ambiguous result is returned whenever a descriptor
  /// could map to more than one current display. Unknown covers invalid, incomplete, or changed
  /// topology.
  public func match(
    current topology: DisplayTopology, tolerance: Double = Self.defaultTolerance
  ) -> DisplayTopologyShapeMatch {
    guard tolerance.isFinite, tolerance >= 0 else { return .unknown(.invalidTolerance) }
    guard Self.hasValidInvariants(descriptors) else { return .unknown(.invalidTopology) }
    let current: [Descriptor]
    do {
      current = try Self.makeDescriptors(topology: topology, tolerance: tolerance)
    } catch DisplayTopologyShapeError.missingFullFrame {
      return .unknown(.missingFullFrame)
    } catch DisplayTopologyShapeError.emptyTopology {
      return .unknown(.emptyTopology)
    } catch DisplayTopologyShapeError.invalidTolerance {
      return .unknown(.invalidTolerance)
    } catch {
      return .unknown(.invalidTopology)
    }
    guard descriptors.count == current.count else { return .unknown(.displayCountChanged) }
    guard !descriptors.isEmpty else { return .unknown(.emptyTopology) }
    guard !Self.hasDuplicatePanelShape(descriptors), !Self.hasDuplicatePanelShape(current) else {
      return .ambiguous
    }

    var usedCurrent = Set<Int>()
    var mappings: [DisplayTopologyShapeMatch.Mapping] = []
    mappings.reserveCapacity(descriptors.count)

    for saved in descriptors {
      let candidates = current.indices.filter { index in
        !usedCurrent.contains(index) && saved.matches(current[index], tolerance: tolerance)
      }
      guard !candidates.isEmpty else { return .unknown(.shapeChanged) }
      guard candidates.count == 1, let index = candidates.first else {
        return .ambiguous
      }
      usedCurrent.insert(index)
      mappings.append(
        .init(savedDisplayID: saved.displayID, currentDisplayID: current[index].displayID))
    }

    guard usedCurrent.count == current.count else { return .ambiguous }
    return .uniqueMatch(mappings)
  }

  private static func makeDescriptors(
    topology: DisplayTopology, tolerance: Double
  ) throws -> [Descriptor] {
    guard tolerance.isFinite, tolerance >= 0 else {
      throw DisplayTopologyShapeError.invalidTolerance
    }
    guard !topology.displays.isEmpty else { throw DisplayTopologyShapeError.emptyTopology }

    var ids = Set<String>()
    var records: [UnnormalizedDescriptor] = []
    records.reserveCapacity(topology.displays.count)

    for display in topology.displays {
      guard !display.id.isEmpty, ids.insert(display.id).inserted else {
        throw DisplayTopologyShapeError.invalidTopology
      }
      guard display.scale.isFinite, display.scale > 0 else {
        throw DisplayTopologyShapeError.invalidTopology
      }
      guard display.usableFrame.isFiniteAndValid else {
        throw DisplayTopologyShapeError.invalidTopology
      }
      guard let fullFrame = display.fullFrame, fullFrame.isFiniteAndValid else {
        throw DisplayTopologyShapeError.missingFullFrame
      }
      guard
        fullFrame.contains(
          Point2D(x: display.usableFrame.minX, y: display.usableFrame.minY), tolerance: tolerance
        ),
        fullFrame.contains(
          Point2D(x: display.usableFrame.maxX, y: display.usableFrame.maxY), tolerance: tolerance
        )
      else {
        throw DisplayTopologyShapeError.invalidTopology
      }

      let insets = Insets2D(
        top: max(0, display.usableFrame.minY - fullFrame.minY),
        right: max(0, fullFrame.maxX - display.usableFrame.maxX),
        bottom: max(0, fullFrame.maxY - display.usableFrame.maxY),
        left: max(0, display.usableFrame.minX - fullFrame.minX))
      guard
        [insets.top, insets.right, insets.bottom, insets.left].allSatisfy({
          $0.isFinite && $0 >= -tolerance
        })
      else {
        throw DisplayTopologyShapeError.invalidTopology
      }
      records.append(
        UnnormalizedDescriptor(
          displayID: display.id, fullFrame: fullFrame, usableInsets: insets, scale: display.scale))
    }

    let minimumX = records.map(\.fullFrame.minX).min() ?? 0
    let minimumY = records.map(\.fullFrame.minY).min() ?? 0
    return records.map {
      Descriptor(
        displayID: $0.displayID,
        relativeFrame: Rect2D(
          x: $0.fullFrame.minX - minimumX, y: $0.fullFrame.minY - minimumY,
          width: $0.fullFrame.width, height: $0.fullFrame.height),
        usableInsets: $0.usableInsets,
        scale: $0.scale)
    }.sorted(by: Self.descriptorOrdering)
  }

  private static func hasValidInvariants(_ descriptors: [Descriptor]) -> Bool {
    guard !descriptors.isEmpty else { return false }
    var ids: Set<String> = []
    for descriptor in descriptors {
      guard !descriptor.displayID.isEmpty, ids.insert(descriptor.displayID).inserted,
        descriptor.relativeFrame.isFiniteAndValid, descriptor.relativeFrame.width > 0,
        descriptor.relativeFrame.height > 0, descriptor.relativeFrame.minX >= 0,
        descriptor.relativeFrame.minY >= 0, descriptor.scale.isFinite, descriptor.scale > 0,
        descriptor.usableInsets.top.isFinite, descriptor.usableInsets.right.isFinite,
        descriptor.usableInsets.bottom.isFinite, descriptor.usableInsets.left.isFinite,
        descriptor.usableInsets.top >= 0, descriptor.usableInsets.right >= 0,
        descriptor.usableInsets.bottom >= 0, descriptor.usableInsets.left >= 0
      else { return false }
    }
    return descriptors.contains(where: { $0.relativeFrame.minX == 0 })
      && descriptors.contains(where: { $0.relativeFrame.minY == 0 })
  }

  private static func hasDuplicatePanelShape(_ descriptors: [Descriptor]) -> Bool {
    var seen = Set<PanelShape>()
    return descriptors.contains { !seen.insert(PanelShape($0)).inserted }
  }

  private struct PanelShape: Hashable {
    let width: Double
    let height: Double
    let top: Double
    let right: Double
    let bottom: Double
    let left: Double
    let scale: Double

    init(_ descriptor: Descriptor) {
      width = descriptor.relativeFrame.width
      height = descriptor.relativeFrame.height
      top = descriptor.usableInsets.top
      right = descriptor.usableInsets.right
      bottom = descriptor.usableInsets.bottom
      left = descriptor.usableInsets.left
      scale = descriptor.scale
    }
  }

  private struct UnnormalizedDescriptor {
    let displayID: String
    let fullFrame: Rect2D
    let usableInsets: Insets2D
    let scale: Double
  }

  private static func descriptorOrdering(_ lhs: Descriptor, _ rhs: Descriptor) -> Bool {
    let left = [
      lhs.relativeFrame.minX, lhs.relativeFrame.minY, lhs.relativeFrame.width,
      lhs.relativeFrame.height, lhs.scale,
    ]
    let right = [
      rhs.relativeFrame.minX, rhs.relativeFrame.minY, rhs.relativeFrame.width,
      rhs.relativeFrame.height, rhs.scale,
    ]
    for (a, b) in zip(left, right) where a != b { return a < b }
    let leftInsets = [
      lhs.usableInsets.top, lhs.usableInsets.right, lhs.usableInsets.bottom,
      lhs.usableInsets.left,
    ]
    let rightInsets = [
      rhs.usableInsets.top, rhs.usableInsets.right, rhs.usableInsets.bottom,
      rhs.usableInsets.left,
    ]
    for (a, b) in zip(leftInsets, rightInsets) where a != b { return a < b }
    return lhs.displayID < rhs.displayID
  }
}

public enum DisplayTopologyShapeMatch: Equatable, Sendable {
  public struct Mapping: Codable, Hashable, Sendable {
    public let savedDisplayID: String
    public let currentDisplayID: String

    public init(savedDisplayID: String, currentDisplayID: String) {
      self.savedDisplayID = savedDisplayID
      self.currentDisplayID = currentDisplayID
    }
  }

  public enum UnknownReason: String, Codable, Equatable, Sendable {
    case invalidTolerance
    case invalidTopology
    case missingFullFrame
    case emptyTopology
    case displayCountChanged
    case shapeChanged
  }

  case uniqueMatch([Mapping])
  case ambiguous
  case unknown(UnknownReason)
}

private enum DisplayTopologyShapeError: Error {
  case invalidTolerance
  case invalidTopology
  case missingFullFrame
  case emptyTopology
}

private extension DisplayTopologyShape.Descriptor {
  func matches(_ other: Self, tolerance: Double) -> Bool {
    relativeFrame.approximatelyEquals(other.relativeFrame, tolerance: tolerance)
      && abs(usableInsets.top - other.usableInsets.top) <= tolerance
      && abs(usableInsets.right - other.usableInsets.right) <= tolerance
      && abs(usableInsets.bottom - other.usableInsets.bottom) <= tolerance
      && abs(usableInsets.left - other.usableInsets.left) <= tolerance
      && abs(scale - other.scale) <= max(0.001, tolerance / 100)
  }
}

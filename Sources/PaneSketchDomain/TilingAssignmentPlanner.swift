import Foundation

public struct TilingAssignment: Equatable, Sendable {
  public var regionID: RegionID
  public var windowReference: WindowRef

  public init(regionID: RegionID, windowReference: WindowRef) {
    self.regionID = regionID
    self.windowReference = windowReference
  }
}

/// Fills only unbound layout regions with eligible, unmatched windows. Existing bindings take
/// precedence, and spatial proximity keeps an explicit preview stable when a window is already
/// near its destination. This planner is pure. It never writes windows or changes persisted rules.
public enum TilingAssignmentPlanner {
  private struct Center {
    var x: Double
    var y: Double
  }

  public static func assign(
    regions: [ResolvedRegion], windows: [WindowSnapshot],
    reservedRegions: Set<RegionID>, reservedWindows: Set<WindowRef>
  ) -> [TilingAssignment] {
    let availableRegions = regions.enumerated().filter { _, region in
      !reservedRegions.contains(region.id) && region.frame.isFiniteAndValid
        && region.frame.width > 0 && region.frame.height > 0
    }
    guard !availableRegions.isEmpty else { return [] }

    // Treat every repeated reference as ambiguous before applying eligibility filters. Filtering
    // first could let a movable snapshot win when another snapshot for the same native window
    // reports it hidden, full-screen, or otherwise unsafe to mutate.
    let groupedWindows = Dictionary(grouping: windows, by: \.reference)
    let availableWindows = groupedWindows.values.compactMap { candidates in
      guard candidates.count == 1, let window = candidates.first,
        window.isStandardWindow && window.isVisible && window.isMovable && window.isResizable
          && !window.isFullScreen && !reservedWindows.contains(window.reference)
          && window.frame.isFiniteAndValid && window.frame.width > 0 && window.frame.height > 0
      else { return nil }
      return window
    }.sorted(by: windowReferenceIsLess)
    guard !availableWindows.isEmpty else { return [] }

    let regionCenters = availableRegions.map { _, region in
      Center(
        x: region.frame.minX + region.frame.width / 2,
        y: region.frame.minY + region.frame.height / 2)
    }
    let windowCenters = availableWindows.map { window in
      Center(
        x: window.frame.minX + window.frame.width / 2,
        y: window.frame.minY + window.frame.height / 2)
    }
    let scale = max(
      1,
      (regionCenters + windowCenters).flatMap { [abs($0.x), abs($0.y)] }.max() ?? 1)
    let normalizedRegions = regionCenters.map { Center(x: $0.x / scale, y: $0.y / scale) }
    let normalizedWindows = windowCenters.map { Center(x: $0.x / scale, y: $0.y / scale) }

    var pairs: [(regionIndex: Int, windowIndex: Int)] = []
    if availableRegions.count <= availableWindows.count {
      let costs = normalizedRegions.map { region in
        normalizedWindows.map { window in
          hypot(region.x - window.x, region.y - window.y)
        }
      }
      guard let matchedColumns = minimumCostColumn(for: costs) else { return [] }
      pairs = matchedColumns.enumerated().map {
        (regionIndex: $0.offset, windowIndex: $0.element)
      }
    } else {
      let costs = normalizedWindows.map { window in
        normalizedRegions.map { region in
          hypot(region.x - window.x, region.y - window.y)
        }
      }
      guard let matchedColumns = minimumCostColumn(for: costs) else { return [] }
      pairs = matchedColumns.enumerated().map {
        (regionIndex: $0.element, windowIndex: $0.offset)
      }
    }

    return pairs.map { pair in
      TilingAssignment(
        regionID: availableRegions[pair.regionIndex].element.id,
        windowReference: availableWindows[pair.windowIndex].reference)
    }.sorted { lhs, rhs in
      let leftIndex = regions.firstIndex(where: { $0.id == lhs.regionID }) ?? Int.max
      let rightIndex = regions.firstIndex(where: { $0.id == rhs.regionID }) ?? Int.max
      return leftIndex < rightIndex
    }
  }

  private static func windowReferenceIsLess(_ lhs: WindowSnapshot, _ rhs: WindowSnapshot) -> Bool {
    if lhs.reference.bundleIdentifier != rhs.reference.bundleIdentifier {
      return lhs.reference.bundleIdentifier < rhs.reference.bundleIdentifier
    }
    if lhs.reference.processSession != rhs.reference.processSession {
      return lhs.reference.processSession < rhs.reference.processSession
    }
    return lhs.reference.windowToken < rhs.reference.windowToken
  }

  /// Hungarian algorithm for a rectangular matrix with no more rows than columns. Input order
  /// and lowest-column tie breaks make equal-cost results deterministic.
  private static func minimumCostColumn(for costs: [[Double]]) -> [Int]? {
    guard let firstRow = costs.first, costs.count <= firstRow.count else { return nil }
    let rowCount = costs.count
    let columnCount = firstRow.count
    guard rowCount > 0, columnCount > 0, costs.allSatisfy({ $0.count == columnCount }) else {
      return nil
    }

    var rowPotential = Array(repeating: 0.0, count: rowCount + 1)
    var columnPotential = Array(repeating: 0.0, count: columnCount + 1)
    var matchedRowByColumn = Array(repeating: 0, count: columnCount + 1)
    var predecessorColumn = Array(repeating: 0, count: columnCount + 1)

    for row in 1...rowCount {
      matchedRowByColumn[0] = row
      var currentColumn = 0
      var minimumReducedCost = Array(
        repeating: Double.greatestFiniteMagnitude, count: columnCount + 1)
      var usedColumns = Array(repeating: false, count: columnCount + 1)

      repeat {
        usedColumns[currentColumn] = true
        let currentRow = matchedRowByColumn[currentColumn]
        var delta = Double.greatestFiniteMagnitude
        var nextColumn = 0
        for column in 1...columnCount where !usedColumns[column] {
          let reducedCost =
            costs[currentRow - 1][column - 1] - rowPotential[currentRow]
            - columnPotential[column]
          if reducedCost < minimumReducedCost[column] {
            minimumReducedCost[column] = reducedCost
            predecessorColumn[column] = currentColumn
          }
          if minimumReducedCost[column] < delta
            || (minimumReducedCost[column] == delta && column < nextColumn)
          {
            delta = minimumReducedCost[column]
            nextColumn = column
          }
        }
        guard nextColumn > 0, delta.isFinite else { return nil }

        for column in 0...columnCount {
          if usedColumns[column] {
            rowPotential[matchedRowByColumn[column]] += delta
            columnPotential[column] -= delta
          } else {
            minimumReducedCost[column] -= delta
          }
        }
        currentColumn = nextColumn
      } while matchedRowByColumn[currentColumn] != 0

      repeat {
        let previousColumn = predecessorColumn[currentColumn]
        matchedRowByColumn[currentColumn] = matchedRowByColumn[previousColumn]
        currentColumn = previousColumn
      } while currentColumn != 0
    }

    var result = Array(repeating: -1, count: rowCount)
    for column in 1...columnCount {
      let row = matchedRowByColumn[column]
      if row > 0 { result[row - 1] = column - 1 }
    }
    return result.allSatisfy { $0 >= 0 } ? result : nil
  }
}

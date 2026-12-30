import Foundation

public struct Point2D: Codable, Hashable, Sendable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

public struct Size2D: Codable, Hashable, Sendable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }

  public var isFiniteAndNonnegative: Bool {
    width.isFinite && height.isFinite && width >= 0 && height >= 0
  }
}

public struct Rect2D: Codable, Hashable, Sendable {
  public var origin: Point2D
  public var size: Size2D

  public init(x: Double, y: Double, width: Double, height: Double) {
    origin = Point2D(x: x, y: y)
    size = Size2D(width: width, height: height)
  }

  public var minX: Double { origin.x }
  public var minY: Double { origin.y }
  public var maxX: Double { origin.x + size.width }
  public var maxY: Double { origin.y + size.height }
  public var width: Double { size.width }
  public var height: Double { size.height }
  public var isFiniteAndValid: Bool {
    origin.x.isFinite && origin.y.isFinite && size.isFiniteAndNonnegative && maxX.isFinite
      && maxY.isFinite
  }

  public func contains(_ point: Point2D, tolerance: Double = 0) -> Bool {
    point.x >= minX - tolerance && point.x <= maxX + tolerance
      && point.y >= minY - tolerance && point.y <= maxY + tolerance
  }

  public func approximatelyEquals(_ other: Rect2D, tolerance: Double = 0.000_001) -> Bool {
    abs(minX - other.minX) <= tolerance
      && abs(minY - other.minY) <= tolerance
      && abs(width - other.width) <= tolerance
      && abs(height - other.height) <= tolerance
  }
}

public struct Insets2D: Codable, Hashable, Sendable {
  public var top: Double
  public var right: Double
  public var bottom: Double
  public var left: Double

  public init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
    self.top = top
    self.right = right
    self.bottom = bottom
    self.left = left
  }
}

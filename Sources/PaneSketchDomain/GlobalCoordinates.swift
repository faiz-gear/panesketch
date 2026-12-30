import Foundation

/// Converts AppKit bottom-left global rectangles to the top-left global space used by AX.
public struct AppKitToAccessibilityTransform: Codable, Hashable, Sendable {
  public var primaryCocoaTopY: Double

  public init(primaryCocoaTopY: Double) {
    self.primaryCocoaTopY = primaryCocoaTopY
  }

  public func toAccessibilityCoordinates(_ cocoaFrame: Rect2D) throws -> Rect2D {
    guard cocoaFrame.isFiniteAndValid, primaryCocoaTopY.isFinite else {
      throw LayoutError.invalidBounds
    }
    return Rect2D(
      x: cocoaFrame.minX, y: primaryCocoaTopY - cocoaFrame.maxY, width: cocoaFrame.width,
      height: cocoaFrame.height)
  }

  public func toAppKitCoordinates(_ accessibilityFrame: Rect2D) throws -> Rect2D {
    guard accessibilityFrame.isFiniteAndValid, primaryCocoaTopY.isFinite else {
      throw LayoutError.invalidBounds
    }
    return Rect2D(
      x: accessibilityFrame.minX, y: primaryCocoaTopY - accessibilityFrame.maxY,
      width: accessibilityFrame.width, height: accessibilityFrame.height)
  }
}

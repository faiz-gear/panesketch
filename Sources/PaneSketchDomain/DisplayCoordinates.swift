import Foundation

/// Converts between AppKit's bottom-left global screen coordinates and PaneSketch's
/// display-relative top-left logical coordinates. Safe-area selection is made upstream.
public struct DisplayCoordinateTransform: Codable, Hashable, Sendable {
  public var cocoaScreenFrame: Rect2D
  public var paneTopLeftOrigin: Point2D

  public init(cocoaScreenFrame: Rect2D, paneTopLeftOrigin: Point2D) {
    self.cocoaScreenFrame = cocoaScreenFrame
    self.paneTopLeftOrigin = paneTopLeftOrigin
  }

  public func toPaneCoordinates(_ cocoaFrame: Rect2D) throws -> Rect2D {
    guard cocoaScreenFrame.isFiniteAndValid, cocoaFrame.isFiniteAndValid,
      cocoaScreenFrame.width > 0, cocoaScreenFrame.height > 0
    else {
      throw LayoutError.invalidBounds
    }
    let localX = cocoaFrame.minX - cocoaScreenFrame.minX
    let localTopY = cocoaScreenFrame.maxY - cocoaFrame.maxY
    return Rect2D(
      x: paneTopLeftOrigin.x + localX,
      y: paneTopLeftOrigin.y + localTopY,
      width: cocoaFrame.width,
      height: cocoaFrame.height
    )
  }

  public func toCocoaCoordinates(_ paneFrame: Rect2D) throws -> Rect2D {
    guard cocoaScreenFrame.isFiniteAndValid, paneFrame.isFiniteAndValid, cocoaScreenFrame.width > 0,
      cocoaScreenFrame.height > 0
    else {
      throw LayoutError.invalidBounds
    }
    let localX = paneFrame.minX - paneTopLeftOrigin.x
    let localTopY = paneFrame.minY - paneTopLeftOrigin.y
    let cocoaY = cocoaScreenFrame.maxY - (localTopY + paneFrame.height)
    return Rect2D(
      x: cocoaScreenFrame.minX + localX,
      y: cocoaY,
      width: paneFrame.width,
      height: paneFrame.height
    )
  }
}

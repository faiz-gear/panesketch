import AppKit
import Foundation

let outputPath = CommandLine.arguments.dropFirst().first ?? ".build/PaneSketchIcon.png"
let size = 1_024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
NSGraphicsContext.current?.imageInterpolation = .high

let bounds = NSRect(x: 0, y: 0, width: size, height: size)
NSColor(calibratedRed: 0.10, green: 0.16, blue: 0.22, alpha: 1).setFill()
NSBezierPath(roundedRect: bounds.insetBy(dx: 24, dy: 24), xRadius: 202, yRadius: 202).fill()

let canvas = NSRect(x: 178, y: 178, width: 668, height: 668)
let outer = NSBezierPath(roundedRect: canvas, xRadius: 76, yRadius: 76)
NSColor(calibratedRed: 0.92, green: 0.90, blue: 0.84, alpha: 1).setFill()
outer.fill()

let inset: CGFloat = 27
let gap: CGFloat = 17
let leftWidth = (canvas.width - 2 * inset - gap) * 0.60
let rightX = canvas.minX + inset + leftWidth + gap
let rightWidth = canvas.maxX - inset - rightX
let innerBottom = canvas.minY + inset
let topHeight = (canvas.height - 2 * inset - gap) * 0.5
let lowerHeight = canvas.height - 2 * inset - gap - topHeight

let paneRects = [
  NSRect(x: canvas.minX + inset, y: innerBottom, width: leftWidth, height: canvas.height - 2 * inset),
  NSRect(x: rightX, y: innerBottom + lowerHeight + gap, width: rightWidth, height: topHeight),
  NSRect(x: rightX, y: innerBottom, width: rightWidth, height: lowerHeight),
]
let colors = [
  NSColor(calibratedRed: 0.24, green: 0.49, blue: 0.57, alpha: 1),
  NSColor(calibratedRed: 0.80, green: 0.49, blue: 0.27, alpha: 1),
  NSColor(calibratedRed: 0.36, green: 0.48, blue: 0.35, alpha: 1),
]
for (rect, color) in zip(paneRects, colors) {
  color.setFill()
  NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24).fill()
}

image.unlockFocus()
guard let tiff = image.tiffRepresentation, let source = NSBitmapImageRep(data: tiff),
  let png = source.representation(using: .png, properties: [:])
else {
  throw CocoaError(.fileWriteUnknown)
}
try FileManager.default.createDirectory(
  at: URL(fileURLWithPath: outputPath).deletingLastPathComponent(),
  withIntermediateDirectories: true)
try png.write(to: URL(fileURLWithPath: outputPath), options: .atomic)

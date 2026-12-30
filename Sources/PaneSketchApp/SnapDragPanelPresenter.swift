import AppKit
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchPresentation
import SwiftUI

@MainActor
final class SnapDragPanelPresenter {
  private let model: LayoutEditorModel
  private var observationTask: Task<Void, Never>?
  private var panel: NSPanel?
  private var hostingView: NSHostingView<SnapDragOverlayView>?

  init(model: LayoutEditorModel) {
    self.model = model
  }

  deinit { observationTask?.cancel() }

  func start() {
    guard observationTask == nil else { return }
    observationTask = Task { @MainActor [weak self, model] in
      for await preview in model.$snapDragPreview.values {
        guard let self, !Task.isCancelled else { return }
        self.update(preview)
      }
    }
  }

  private func update(_ preview: SnapDragPreview?) {
    guard let preview else {
      panel?.orderOut(nil)
      return
    }
    let root = SnapDragOverlayView(
      preview: preview,
      keyboardControlsEnabled: model.isSnapDragKeyboardControlEnabled)
    if let hostingView {
      hostingView.rootView = root
    } else {
      let view = NSHostingView(rootView: root)
      let value = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 252, height: 220),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      value.isFloatingPanel = true
      value.level = .floating
      value.hasShadow = false
      value.isOpaque = false
      value.backgroundColor = .clear
      value.hidesOnDeactivate = false
      value.worksWhenModal = true
      value.ignoresMouseEvents = true
      value.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
      value.isReleasedWhenClosed = false
      value.contentView = view
      hostingView = view
      panel = value
    }
    guard let panel else { return }
    panel.setFrameOrigin(Self.origin(for: preview.appKitPointer, size: panel.frame.size))
    panel.orderFrontRegardless()
  }

  private static func origin(for pointer: Point2D, size: NSSize) -> NSPoint {
    let pointerX = CGFloat(pointer.x)
    let pointerY = CGFloat(pointer.y)
    let pointerPoint = NSPoint(x: pointerX, y: pointerY)
    let screen = NSScreen.screens.first(where: { $0.frame.contains(pointerPoint) }) ?? NSScreen.main
    let bounds = screen?.frame ?? NSRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)
    let margin: CGFloat = 14
    var x = pointerX + 20
    var y = pointerY + 20
    if x + size.width > bounds.maxX - margin { x = pointerX - size.width - 20 }
    if y + size.height > bounds.maxY - margin { y = pointerY - size.height - 20 }
    x = min(max(x, bounds.minX + margin), bounds.maxX - size.width - margin)
    y = min(max(y, bounds.minY + margin), bounds.maxY - size.height - margin)
    return NSPoint(x: x, y: y)
  }
}

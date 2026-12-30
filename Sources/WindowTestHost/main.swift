import AppKit

@MainActor
final class TestHostDelegate: NSObject, NSApplicationDelegate {
  private var windows: [NSWindow] = []

  func applicationDidFinishLaunching(_ notification: Notification) {
    for (index, title) in ["PaneSketch Test A", "PaneSketch Test A", "PaneSketch Test Unrelated"]
      .enumerated()
    {
      let window = NSWindow(
        contentRect: NSRect(x: 120 + index * 70, y: 180 + index * 45, width: 560, height: 380),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false
      )
      window.title = title
      window.identifier = NSUserInterfaceItemIdentifier("panesketch-e2e-window-\(index + 1)")
      window.minSize = NSSize(width: 240, height: 160)
      window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
      window.makeKeyAndOrderFront(nil)
      windows.append(window)
    }
  }
}

let app = NSApplication.shared
let delegate = TestHostDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

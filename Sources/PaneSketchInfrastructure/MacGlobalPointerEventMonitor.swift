import AppKit
import ApplicationServices
import CoreGraphics
import PaneSketchApplication
import PaneSketchDomain

struct PointerMonitorEpochGate: Sendable {
  private(set) var current: UInt64 = 0

  mutating func advance() -> UInt64 {
    current &+= 1
    return current
  }

  func accepts(_ sampledEpoch: UInt64) -> Bool { sampledEpoch == current }
}

@MainActor
public final class MacGlobalPointerEventMonitor: GlobalPointerEventPort {
  private enum RawKind: Sendable {
    case leftMouseDown
    case leftMouseDragged
    case leftMouseUp
    case flagsChanged
    case escape
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case confirm
  }

  private struct RawEvent: Sendable {
    var kind: RawKind
    var appKitPosition: Point2D
    var processIdentifier: Int32?
    var modifiers: PointerModifierFlags
    var systemUptime: TimeInterval
    var monitorEpoch: UInt64
  }

  private var monitor: Any?
  private var stream: AsyncStream<GlobalPointerEvent>?
  private var continuation: AsyncStream<GlobalPointerEvent>.Continuation?
  private var streamGeneration: UInt64 = 0
  private var monitorEpoch = PointerMonitorEpochGate()
  private var keyboardObservationEnabled = false

  public init() {}

  public var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization {
    CGPreflightListenEventAccess() ? .granted : .requiresUserAction
  }

  public var eventStreamGeneration: UInt64 { streamGeneration }

  public func currentEventStreamGeneration() async -> UInt64 { streamGeneration }

  public func requestKeyboardObservationAuthorization()
    -> GlobalKeyboardObservationAuthorization
  {
    CGRequestListenEventAccess() ? .granted : .requiresUserAction
  }

  public func setKeyboardObservationEnabled(_ enabled: Bool) {
    keyboardObservationEnabled = enabled
  }

  public func openKeyboardObservationSettings() {
    guard
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    else { return }
    NSWorkspace.shared.open(url)
  }

  public func startObserving() -> AsyncStream<GlobalPointerEvent> {
    if let stream { return stream }
    streamGeneration &+= 1
    let pair = AsyncStream.makeStream(
      of: GlobalPointerEvent.self, bufferingPolicy: .bufferingNewest(32))
    stream = pair.stream
    continuation = pair.continuation
    guard AXIsProcessTrusted() else {
      pair.continuation.finish()
      return pair.stream
    }

    var eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    if keyboardObservationEnabled, keyboardObservationAuthorization == .granted {
      eventMask.formUnion([.keyDown, .flagsChanged])
    }
    let expectedMonitorEpoch = monitorEpoch.advance()
    monitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
      MainActor.assumeIsolated {
        guard let rawEvent = Self.snapshot(event, monitorEpoch: expectedMonitorEpoch) else {
          return
        }
        self?.publish(rawEvent)
      }
    }
    return pair.stream
  }

  public func stopObserving() {
    streamGeneration &+= 1
    _ = monitorEpoch.advance()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    continuation?.finish()
    continuation = nil
    stream = nil
  }

  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    continuation?.finish()
  }

  private func publish(_ rawEvent: RawEvent) {
    guard monitorEpoch.accepts(rawEvent.monitorEpoch), let continuation,
      let primaryScreen = NSScreen.screens.first(where: { screen in
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
          .uint32Value == CGMainDisplayID()
      }) ?? NSScreen.main
    else { return }
    let position = Point2D(
      x: rawEvent.appKitPosition.x,
      y: primaryScreen.frame.maxY - rawEvent.appKitPosition.y)
    let kind: GlobalPointerEventKind
    switch rawEvent.kind {
    case .leftMouseDown: kind = .leftMouseDown
    case .leftMouseDragged: kind = .leftMouseDragged
    case .leftMouseUp: kind = .leftMouseUp
    case .flagsChanged: kind = .flagsChanged
    case .escape: kind = .escape
    case .arrowUp: kind = .arrowUp
    case .arrowDown: kind = .arrowDown
    case .arrowLeft: kind = .arrowLeft
    case .arrowRight: kind = .arrowRight
    case .confirm: kind = .confirm
    }
    let event = GlobalPointerEvent(
      kind: kind, accessibilityPosition: position,
      appKitPosition: rawEvent.appKitPosition,
      processIdentifier: rawEvent.processIdentifier,
      modifiers: rawEvent.modifiers, streamGeneration: streamGeneration,
      systemUptime: rawEvent.systemUptime)
    _ = GlobalPointerEventDelivery.yield(
      event, generation: &streamGeneration, to: continuation)
  }

  private static func snapshot(_ event: NSEvent, monitorEpoch: UInt64) -> RawEvent? {
    let kind: RawKind
    switch event.type {
    case .leftMouseDown: kind = .leftMouseDown
    case .leftMouseDragged: kind = .leftMouseDragged
    case .leftMouseUp: kind = .leftMouseUp
    case .flagsChanged: kind = .flagsChanged
    case .keyDown:
      switch event.keyCode {
      case 53: kind = .escape
      case 126: kind = .arrowUp
      case 125: kind = .arrowDown
      case 123: kind = .arrowLeft
      case 124: kind = .arrowRight
      case 36, 76: kind = .confirm
      default: return nil
      }
    default: return nil
    }
    let appKitPosition = NSEvent.mouseLocation
    let eventModifiers = event.modifierFlags
    var modifiers: PointerModifierFlags = []
    if eventModifiers.contains(.shift) { modifiers.insert(.shift) }
    if eventModifiers.contains(.control) { modifiers.insert(.control) }
    if eventModifiers.contains(.option) { modifiers.insert(.option) }
    if eventModifiers.contains(.command) { modifiers.insert(.command) }
    return RawEvent(
      kind: kind,
      appKitPosition: Point2D(x: appKitPosition.x, y: appKitPosition.y),
      processIdentifier: NSWorkspace.shared.frontmostApplication?.processIdentifier,
      modifiers: modifiers, systemUptime: event.timestamp, monitorEpoch: monitorEpoch)
  }
}

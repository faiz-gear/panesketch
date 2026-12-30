import Foundation
import PaneSketchDomain

public struct SnapDragPreview: Equatable, Sendable {
  public var window: WindowSnapshot
  public var displayID: String
  public var displayBounds: Rect2D
  public var displays: [DisplaySnapshot]
  public var pointer: Point2D
  public var appKitPointer: Point2D
  public var action: WindowSnapAction?
  public var customZoneName: String?
  public var customTriggerFrame: Rect2D?
  public var customTargetFrame: Rect2D?
  public var topologyVersion: UInt64

  public init(
    window: WindowSnapshot, displayID: String, displayBounds: Rect2D,
    displays: [DisplaySnapshot], pointer: Point2D, appKitPointer: Point2D,
    action: WindowSnapAction?, customZoneName: String? = nil, customTriggerFrame: Rect2D? = nil,
    customTargetFrame: Rect2D? = nil, topologyVersion: UInt64
  ) {
    self.window = window
    self.displayID = displayID
    self.displayBounds = displayBounds
    self.displays = displays
    self.pointer = pointer
    self.appKitPointer = appKitPointer
    self.action = action
    self.customZoneName = customZoneName
    self.customTriggerFrame = customTriggerFrame
    self.customTargetFrame = customTargetFrame
    self.topologyVersion = topologyVersion
  }
}

public struct SnapDragCommitRequest: Equatable, Sendable {
  public var window: WindowSnapshot
  public var displayID: String
  public var action: WindowSnapAction?
  public var customTargetFrame: Rect2D?
  public var customZoneName: String?
  public var topologyVersion: UInt64

  public init(
    window: WindowSnapshot, displayID: String, action: WindowSnapAction?,
    customTargetFrame: Rect2D? = nil, customZoneName: String? = nil, topologyVersion: UInt64
  ) {
    self.window = window
    self.displayID = displayID
    self.action = action
    self.customTargetFrame = customTargetFrame
    self.customZoneName = customZoneName
    self.topologyVersion = topologyVersion
  }
}

public enum SnapDragSessionUpdate: Equatable, Sendable {
  case idle
  case preview(SnapDragPreview)
  case commit(SnapDragCommitRequest)
  case cancelled
}

/// Tracks a passive modifier-drag selection. It never changes a window frame.
public actor SnapDragSessionCoordinator {
  private struct Session {
    var window: WindowSnapshot
    var processIdentifier: Int32
    var modifier: SnapDragModifier
    var streamGeneration: UInt64
    var topology: DisplayTopology
    var customSnapZones: [SnapZoneDefinition]
    var selector = SnapSelectorMachine()
    var selectedCustomZone: SnapZoneDefinition?
    var hasDragged = false
    var appKitPointer: Point2D
  }

  private struct BeginIntent {
    var operationGeneration: UInt64
    var streamGeneration: UInt64
    var modifier: SnapDragModifier
  }

  private struct PendingDrag {
    var mouseDown: GlobalPointerEvent
    var modifierWasMatchedAtMouseDown: Bool
    var hasDragged = false
    var firstDragUptime: TimeInterval?
    var sourceHitTest: Task<SourceHitTest, Never>?
  }

  private struct SourceHitTest: Sendable {
    var result: WindowHitTestResult?
    var completedAt: TimeInterval
  }

  private let windows: any WindowAccessPort
  private let displays: any DisplayTopologyPort
  private let pointerEvents: (any GlobalPointerEventPort)?
  private let clock: any MonotonicClockPort
  private var customSnapZones: [SnapZoneDefinition] = []
  private var session: Session?
  private var beginIntent: BeginIntent?
  private var pendingDrag: PendingDrag?
  private var sessionGeneration: UInt64 = 0
  private var inFlightFinish: (operationGeneration: UInt64, streamGeneration: UInt64)?
  private var pendingBeginOperations = 0
  private var pendingSourceCaptureOperations = 0

  public init(
    clock: any MonotonicClockPort,
    windows: any WindowAccessPort, displays: any DisplayTopologyPort,
    pointerEvents: (any GlobalPointerEventPort)? = nil
  ) {
    self.clock = clock
    self.windows = windows
    self.displays = displays
    self.pointerEvents = pointerEvents
  }

  public func setCustomSnapZones(_ zones: [SnapZoneDefinition]) throws {
    try SnapZoneDefinition.validateCollection(zones)
    customSnapZones = zones
  }

  public func cancel() {
    sessionGeneration &+= 1
    session = nil
    beginIntent = nil
    discardPendingDrag()
    inFlightFinish = nil
  }

  public func cancel(streamGeneration: UInt64) {
    let sessionMatches = session?.streamGeneration == streamGeneration
    let finishMatches =
      inFlightFinish?.streamGeneration == streamGeneration
      && inFlightFinish?.operationGeneration == sessionGeneration
    let beginMatches =
      beginIntent?.streamGeneration == streamGeneration
      && beginIntent?.operationGeneration == sessionGeneration
    let pendingMatches = pendingDrag?.mouseDown.streamGeneration == streamGeneration
    guard sessionMatches || finishMatches || beginMatches || pendingMatches else { return }
    sessionGeneration &+= 1
    if sessionMatches { session = nil }
    if finishMatches { inFlightFinish = nil }
    if beginMatches { beginIntent = nil }
    if pendingMatches { discardPendingDrag() }
  }

  func waitForBeginOperationsToFinish(timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingBeginOperations > 0 || pendingSourceCaptureOperations > 0 {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func waitForBeginOperationToStart(timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingBeginOperations == 0 {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  public func consume(
    _ event: GlobalPointerEvent, modifier: SnapDragModifier
  ) async -> SnapDragSessionUpdate {
    let generationBeforeStreamCheck = sessionGeneration
    let streamIsCurrent = await isCurrentStreamGeneration(event)
    guard generationBeforeStreamCheck == sessionGeneration else { return .cancelled }
    guard streamIsCurrent else {
      if pendingDrag?.mouseDown.streamGeneration == event.streamGeneration { discardPendingDrag() }
      return .cancelled
    }
    switch event.kind {
    case .leftMouseDown:
      sessionGeneration &+= 1
      session = nil
      beginIntent = nil
      inFlightFinish = nil
      discardPendingDrag()
      pendingDrag = makePendingDrag(event, modifier: modifier)
      return .idle
    case .leftMouseDragged:
      return await handleDrag(event, modifier: modifier)
    case .leftMouseUp:
      if let pending = pendingDrag,
        pending.mouseDown.streamGeneration == event.streamGeneration
      {
        discardPendingDrag()
        return pending.hasDragged || pending.modifierWasMatchedAtMouseDown ? .cancelled : .idle
      }
      return await finish(event)
    case .flagsChanged:
      let sessionMatches =
        session?.streamGeneration == event.streamGeneration
        && session?.modifier.matches(event.modifiers) == false
      let finishMatches =
        inFlightFinish?.streamGeneration == event.streamGeneration
        && inFlightFinish?.operationGeneration == sessionGeneration
      let beginMatches =
        beginIntent?.streamGeneration == event.streamGeneration
        && beginIntent?.modifier.matches(event.modifiers) == false
      if sessionMatches || finishMatches || beginMatches {
        sessionGeneration &+= 1
        if sessionMatches { session = nil }
        if finishMatches { inFlightFinish = nil }
        if beginMatches { beginIntent = nil }
        return .cancelled
      }
      if let pending = pendingDrag,
        pending.mouseDown.streamGeneration == event.streamGeneration,
        pending.modifierWasMatchedAtMouseDown,
        !modifier.matches(event.modifiers), !pending.hasDragged
      {
        discardPendingDrag()
        return .cancelled
      }
      guard let pending = pendingDrag, pending.hasDragged,
        pending.mouseDown.streamGeneration == event.streamGeneration,
        pending.mouseDown.processIdentifier == event.processIdentifier,
        modifier.matches(event.modifiers)
      else { return .idle }
      pendingDrag = nil
      return await begin(pending, event: event, modifier: modifier)
    case .escape:
      sessionGeneration &+= 1
      session = nil
      beginIntent = nil
      discardPendingDrag()
      return .cancelled
    case .arrowUp:
      return await moveSelection(.up, event: event)
    case .arrowDown:
      return await moveSelection(.down, event: event)
    case .arrowLeft:
      return await moveSelection(.left, event: event)
    case .arrowRight:
      return await moveSelection(.right, event: event)
    case .confirm:
      return await finish(event)
    }
  }

  private func makePendingDrag(
    _ event: GlobalPointerEvent, modifier: SnapDragModifier
  ) -> PendingDrag? {
    guard let processIdentifier = event.processIdentifier else { return nil }
    let sourceHitTest: Task<SourceHitTest, Never>?
    if pendingSourceCaptureOperations == 0 {
      pendingSourceCaptureOperations += 1
      let windows = self.windows
      let clock = self.clock
      sourceHitTest = Task { [weak self] in
        let result: WindowHitTestResult?
        if Task.isCancelled {
          result = nil
        } else {
          result = try? await windows.hitTestWindow(
            at: event.accessibilityPosition, in: processIdentifier, timeout: .milliseconds(300))
        }
        let capture = SourceHitTest(
          result: Task.isCancelled ? nil : result,
          completedAt: clock.now)
        await self?.sourceCaptureCompleted()
        return capture
      }
    } else {
      sourceHitTest = nil
    }
    return PendingDrag(
      mouseDown: event, modifierWasMatchedAtMouseDown: modifier.matches(event.modifiers),
      firstDragUptime: nil, sourceHitTest: sourceHitTest)
  }

  private func discardPendingDrag() {
    pendingDrag?.sourceHitTest?.cancel()
    pendingDrag = nil
  }

  private func sourceCaptureCompleted() {
    pendingSourceCaptureOperations = max(0, pendingSourceCaptureOperations - 1)
  }

  private func begin(
    _ pending: PendingDrag, event: GlobalPointerEvent, modifier: SnapDragModifier
  ) async -> SnapDragSessionUpdate {
    sessionGeneration &+= 1
    let generation = sessionGeneration
    session = nil
    beginIntent = nil
    guard modifier.matches(event.modifiers),
      let processIdentifier = event.processIdentifier,
      pending.mouseDown.processIdentifier == processIdentifier,
      pending.mouseDown.streamGeneration == event.streamGeneration,
      let firstDragUptime = pending.firstDragUptime,
      pending.mouseDown.systemUptime <= firstDragUptime,
      firstDragUptime <= event.systemUptime
    else { return .idle }

    guard let sourceHitTest = pending.sourceHitTest else { return .cancelled }

    beginIntent = BeginIntent(
      operationGeneration: generation, streamGeneration: event.streamGeneration, modifier: modifier)
    pendingBeginOperations += 1
    defer {
      if beginIntent?.operationGeneration == generation { beginIntent = nil }
      pendingBeginOperations -= 1
    }
    do {
      let source = await sourceHitTest.value
      // A hit test that completed after the first native drag cannot prove which window was
      // under the original pointer. Fail closed instead of resolving the stale coordinate again.
      guard source.completedAt <= firstDragUptime else { return .cancelled }
      guard let hit = source.result,
        hit.region == .titlebar,
        hit.window.processIdentifier == processIdentifier, hit.window.isStandardWindow,
        hit.window.isVisible, !hit.window.isFullScreen,
        hit.window.isMovable, hit.window.isResizable
      else { return .idle }
      let captureStreamIsCurrent = await isCurrentStreamGeneration(event)
      guard captureStreamIsCurrent, generation == sessionGeneration else { return .cancelled }

      let topology = try await displays.currentTopology(timeout: .milliseconds(300))
      guard !topology.displays.isEmpty else { return .idle }
      let customSnapZones = self.customSnapZones
      guard
        let currentWindow = try await windows.readWindow(
          hit.window.reference, timeout: .milliseconds(300)),
        currentWindow.reference == hit.window.reference,
        currentWindow.processIdentifier == processIdentifier,
        currentWindow.isStandardWindow, currentWindow.isVisible, !currentWindow.isFullScreen,
        currentWindow.isMovable, currentWindow.isResizable
      else { return .idle }
      let streamIsCurrent = await isCurrentStreamGeneration(event)
      guard streamIsCurrent, generation == sessionGeneration else { return .cancelled }

      session = Session(
        window: currentWindow, processIdentifier: processIdentifier, modifier: modifier,
        streamGeneration: event.streamGeneration, topology: topology,
        customSnapZones: customSnapZones, appKitPointer: event.appKitPosition)
      return await move(event)
    } catch {
      if generation == sessionGeneration { session = nil }
      return .idle
    }
  }

  private func handleDrag(
    _ event: GlobalPointerEvent, modifier: SnapDragModifier
  ) async -> SnapDragSessionUpdate {
    if session != nil { return await move(event) }
    guard var pending = pendingDrag else { return .idle }
    guard pending.mouseDown.processIdentifier == event.processIdentifier,
      pending.mouseDown.streamGeneration == event.streamGeneration
    else {
      discardPendingDrag()
      return .cancelled
    }
    guard !pending.modifierWasMatchedAtMouseDown || modifier.matches(event.modifiers) else {
      discardPendingDrag()
      return .cancelled
    }
    if !pending.hasDragged { pending.firstDragUptime = event.systemUptime }
    pending.hasDragged = true
    if modifier.matches(event.modifiers) {
      pendingDrag = nil
      return await begin(pending, event: event, modifier: modifier)
    }
    pendingDrag = pending
    return .idle
  }

  private func move(_ event: GlobalPointerEvent) async -> SnapDragSessionUpdate {
    guard var active = session else { return .idle }
    guard Self.isCurrent(event, session: active) else {
      session = nil
      return .cancelled
    }
    guard let display = Self.display(containing: event.accessibilityPosition, in: active.topology),
      display.usableFrame.isFiniteAndValid, display.usableFrame.width > 0,
      display.usableFrame.height > 0
    else {
      session = nil
      return .cancelled
    }
    let pointer = Self.clamp(event.accessibilityPosition, to: display.usableFrame)
    do {
      if active.hasDragged {
        try active.selector.move(
          displayID: display.id, bounds: display.usableFrame, pointer: pointer)
      } else {
        try active.selector.begin(
          displayID: display.id, bounds: display.usableFrame, pointer: pointer)
        active.hasDragged = true
      }
    } catch {
      session = nil
      return .cancelled
    }
    active.appKitPointer = event.appKitPosition
    active.selectedCustomZone = active.customSnapZones.first { zone in
      zone.displayID == display.id && zone.matches(pointer, in: display.usableFrame)
    }
    session = active
    return .preview(Self.preview(for: active))
  }

  private func moveSelection(
    _ direction: SnapSelectorDirection, event: GlobalPointerEvent
  ) async -> SnapDragSessionUpdate {
    guard var active = session, active.hasDragged else { return .idle }
    guard Self.isCurrent(event, session: active) else {
      session = nil
      return .cancelled
    }
    active.selector.moveSelection(direction)
    active.selectedCustomZone = nil
    active.appKitPointer = event.appKitPosition
    session = active
    return .preview(Self.preview(for: active))
  }

  private func finish(_ event: GlobalPointerEvent) async -> SnapDragSessionUpdate {
    guard var active = session else {
      guard beginIntent?.streamGeneration == event.streamGeneration else { return .idle }
      sessionGeneration &+= 1
      beginIntent = nil
      return .cancelled
    }
    let generation = sessionGeneration
    guard Self.isCurrent(event, session: active), active.hasDragged else {
      session = nil
      return .cancelled
    }
    session = nil
    inFlightFinish = (generation, active.streamGeneration)
    defer {
      if inFlightFinish?.operationGeneration == generation { inFlightFinish = nil }
    }
    do {
      let currentTopology = try await displays.currentTopology(timeout: .milliseconds(300))
      let streamIsCurrent = await isCurrentStreamGeneration(event)
      guard streamIsCurrent, generation == sessionGeneration else {
        return .cancelled
      }
      guard currentTopology == active.topology else {
        return .cancelled
      }
    } catch {
      return .cancelled
    }
    do {
      guard
        let currentWindow = try await windows.readWindow(
          active.window.reference, timeout: .milliseconds(300)),
        currentWindow.reference == active.window.reference,
        currentWindow.processIdentifier == active.processIdentifier,
        currentWindow.isStandardWindow, currentWindow.isVisible, !currentWindow.isFullScreen,
        currentWindow.isMovable, currentWindow.isResizable
      else {
        return .cancelled
      }
      let streamIsCurrent = await isCurrentStreamGeneration(event)
      guard streamIsCurrent, generation == sessionGeneration else { return .cancelled }
      active.window = currentWindow
    } catch {
      return .cancelled
    }
    do {
      let finalTopology = try await displays.currentTopology(timeout: .milliseconds(300))
      let streamIsCurrent = await isCurrentStreamGeneration(event)
      guard streamIsCurrent, generation == sessionGeneration, finalTopology == active.topology
      else {
        return .cancelled
      }
    } catch {
      return .cancelled
    }
    let streamIsCurrent = await isCurrentStreamGeneration(event)
    guard streamIsCurrent, generation == sessionGeneration,
      case .preview(let displayID, let bounds, _, _) = active.selector.state
    else {
      return .cancelled
    }
    let action = active.selector.confirm()
    let customTargetFrame = active.selectedCustomZone.flatMap { zone in
      try? zone.targetFrame(in: bounds)
    }
    guard action != nil || customTargetFrame != nil else { return .cancelled }
    let request = SnapDragCommitRequest(
      window: active.window, displayID: displayID, action: action,
      customTargetFrame: customTargetFrame, customZoneName: active.selectedCustomZone?.name,
      topologyVersion: active.topology.version)
    session = nil
    return .commit(request)
  }

  private static func preview(for session: Session) -> SnapDragPreview {
    guard case .preview(let displayID, let bounds, let pointer, let action) = session.selector.state
    else {
      return SnapDragPreview(
        window: session.window, displayID: "",
        displayBounds: Rect2D(x: 0, y: 0, width: 0, height: 0),
        displays: session.topology.displays, pointer: Point2D(x: 0, y: 0),
        appKitPointer: session.appKitPointer,
        action: nil, topologyVersion: session.topology.version)
    }
    let zone = session.selectedCustomZone
    let customTriggerFrame = zone.flatMap { try? $0.triggerFrame(in: bounds) }
    let customTargetFrame = zone.flatMap { try? $0.targetFrame(in: bounds) }
    return SnapDragPreview(
      window: session.window, displayID: displayID, displayBounds: bounds,
      displays: session.topology.displays, pointer: pointer, appKitPointer: session.appKitPointer,
      action: zone == nil ? action : nil, customZoneName: zone?.name,
      customTriggerFrame: customTriggerFrame,
      customTargetFrame: customTargetFrame, topologyVersion: session.topology.version)
  }

  private static func isCurrent(_ event: GlobalPointerEvent, session: Session) -> Bool {
    event.processIdentifier == session.processIdentifier
      && event.streamGeneration == session.streamGeneration
      && session.modifier.matches(event.modifiers)
  }

  private func isCurrentStreamGeneration(_ event: GlobalPointerEvent) async -> Bool {
    guard let pointerEvents else { return true }
    let currentGeneration = await pointerEvents.currentEventStreamGeneration()
    return event.streamGeneration == currentGeneration
  }

  private static func display(
    containing point: Point2D, in topology: DisplayTopology
  ) -> DisplaySnapshot? {
    let matches = topology.displays.filter { ($0.fullFrame ?? $0.usableFrame).contains(point) }
    guard !matches.isEmpty else { return nil }
    let interiorMatches = matches.filter { display in
      let frame = display.fullFrame ?? display.usableFrame
      let inset = 0.01
      return point.x > frame.minX + inset && point.x < frame.maxX - inset
        && point.y > frame.minY + inset && point.y < frame.maxY - inset
    }
    if interiorMatches.count == 1 { return interiorMatches.first }
    if interiorMatches.count > 1 { return nil }
    return matches.sorted { $0.id < $1.id }.first
  }

  private static func clamp(_ point: Point2D, to bounds: Rect2D) -> Point2D {
    Point2D(
      x: min(max(point.x, bounds.minX), bounds.maxX),
      y: min(max(point.y, bounds.minY), bounds.maxY))
  }

}

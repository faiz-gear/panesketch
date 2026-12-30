@testable import PaneSketchApplication
import PaneSketchDomain
import XCTest

struct FixedMonotonicClock: MonotonicClockPort {
  var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

private actor SnapDragWindowAccess: WindowAccessPort {
  var candidates: [WindowSnapshot]
  private(set) var writeCount = 0
  private(set) var listCount = 0
  private var suspendHitTest = false
  private var pendingHitTest: CheckedContinuation<WindowHitTestResult?, Never>?
  private var pendingHitTestRequest: (position: Point2D, processIdentifier: Int32)?
  private(set) var lastHitTestRequest: (position: Point2D, processIdentifier: Int32)?
  private var hitTestRegion: WindowHitTestRegion = .titlebar
  private var hitTestRegionOverrides: [(frame: Rect2D, region: WindowHitTestRegion)] = []

  init(candidates: [WindowSnapshot]) { self.candidates = candidates }

  func replaceCandidates(_ values: [WindowSnapshot]) { candidates = values }
  func setHitTestRegion(_ region: WindowHitTestRegion) { hitTestRegion = region }
  func setHitTestRegion(_ region: WindowHitTestRegion, in frame: Rect2D) {
    hitTestRegionOverrides.append((frame, region))
  }
  func suspendNextHitTest() { suspendHitTest = true }

  func waitForHitTest(timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingHitTest == nil {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func releaseHitTest() {
    guard let continuation = pendingHitTest else { return }
    pendingHitTest = nil
    let request = pendingHitTestRequest
    pendingHitTestRequest = nil
    guard let request else {
      continuation.resume(returning: nil)
      return
    }
    let matches = candidates.filter {
      $0.processIdentifier == request.processIdentifier && $0.isStandardWindow && $0.isVisible
        && $0.frame.contains(request.position)
    }
    guard matches.count == 1, let window = matches.first else {
      continuation.resume(returning: nil)
      return
    }
    let region =
      hitTestRegionOverrides.first { $0.frame.contains(request.position) }?.region
      ?? hitTestRegion
    continuation.resume(returning: WindowHitTestResult(window: window, region: region))
  }

  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] {
    listCount += 1
    return candidates
  }

  func readWindow(_ reference: PaneSketchDomain.WindowRef, timeout: Duration) async throws
    -> WindowSnapshot?
  {
    candidates.first { $0.reference == reference }
  }

  func hitTestWindow(
    at position: Point2D, in processIdentifier: Int32, timeout: Duration
  ) async throws -> WindowHitTestResult? {
    listCount += 1
    lastHitTestRequest = (position, processIdentifier)
    if suspendHitTest {
      suspendHitTest = false
      return await withCheckedContinuation { continuation in
        pendingHitTest = continuation
        pendingHitTestRequest = (position, processIdentifier)
      }
    }
    let matches = candidates.filter {
      $0.processIdentifier == processIdentifier && $0.isStandardWindow && $0.isVisible
        && $0.frame.contains(position)
    }
    guard matches.count == 1, let window = matches.first else { return nil }
    let region =
      hitTestRegionOverrides.first { $0.frame.contains(position) }?.region
      ?? hitTestRegion
    return WindowHitTestResult(window: window, region: region)
  }

  func writeFrame(
    _ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws {
    writeCount += 1
  }
}

private actor SnapDragDisplayAccess: DisplayTopologyPort {
  private var value: DisplayTopology
  private var suspendNextTopologyRead = false
  private var pendingTopologyRead: CheckedContinuation<DisplayTopology, Never>?
  init(_ value: DisplayTopology) { self.value = value }
  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    if suspendNextTopologyRead {
      suspendNextTopologyRead = false
      return await withCheckedContinuation { continuation in
        pendingTopologyRead = continuation
      }
    }
    return value
  }
  func suspendNextRead() { suspendNextTopologyRead = true }
  func waitForSuspendedRead(timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingTopologyRead == nil {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }
  func releaseSuspendedRead() {
    guard let continuation = pendingTopologyRead else { return }
    pendingTopologyRead = nil
    continuation.resume(returning: value)
  }
  func replace(_ topology: DisplayTopology) { value = topology }
}

@MainActor
private final class SnapDragPointerEvents: GlobalPointerEventPort {
  var eventStreamGeneration: UInt64
  var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization = .granted
  private(set) var keyboardObservationEnabled = false
  private var generationReadCount = 0
  private var suspendedGenerationReadNumber: Int?
  private var pendingGenerationRead: CheckedContinuation<UInt64, Never>?
  private var generationReadStartedFlag = false

  init(generation: UInt64 = 0) { eventStreamGeneration = generation }

  func startObserving() -> AsyncStream<GlobalPointerEvent> {
    AsyncStream { $0.finish() }
  }

  func stopObserving() {}
  func requestKeyboardObservationAuthorization() -> GlobalKeyboardObservationAuthorization {
    keyboardObservationAuthorization
  }

  func setKeyboardObservationEnabled(_ enabled: Bool) {
    keyboardObservationEnabled = enabled
  }

  func suspendGenerationRead(number: Int) {
    generationReadCount = 0
    suspendedGenerationReadNumber = number
    generationReadStartedFlag = false
  }

  func waitForSuspendedGenerationRead(timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingGenerationRead == nil && !generationReadStartedFlag {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return pendingGenerationRead != nil || generationReadStartedFlag
  }

  func releaseSuspendedGenerationRead() {
    guard let continuation = pendingGenerationRead else { return }
    pendingGenerationRead = nil
    continuation.resume(returning: eventStreamGeneration)
  }

  func currentEventStreamGeneration() async -> UInt64 {
    generationReadCount += 1
    guard generationReadCount == suspendedGenerationReadNumber else {
      return eventStreamGeneration
    }
    suspendedGenerationReadNumber = nil
    return await withCheckedContinuation { continuation in
      pendingGenerationRead = continuation
      generationReadStartedFlag = true
    }
  }
}

final class SnapDragSessionTests: XCTestCase {
  private let display = DisplaySnapshot(
    id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 900, height: 600),
    fullFrame: Rect2D(x: 0, y: 0, width: 900, height: 600), scale: 2)

  private func snapshot(
    token: String = "editor", kind: WindowKind = .standard, visible: Bool = true,
    resizable: Bool = true, movable: Bool = true, fullScreen: Bool = false
  ) -> WindowSnapshot {
    WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "example.editor", processSession: "session", windowToken: token),
      frame: Rect2D(x: 100, y: 100, width: 500, height: 400), role: "AXWindow",
      kind: kind, title: "Editor", isResizable: resizable, isMovable: movable,
      isVisible: visible, isFullScreen: fullScreen, processIdentifier: 42)
  }

  private func event(
    _ kind: GlobalPointerEventKind, x: Double = 160, y: Double = 110,
    pid: Int32? = 42, modifiers: PointerModifierFlags = [.control, .shift],
    streamGeneration: UInt64 = 0, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> GlobalPointerEvent {
    GlobalPointerEvent(
      kind: kind, accessibilityPosition: Point2D(x: x, y: y),
      appKitPosition: Point2D(x: x, y: 600 - y), processIdentifier: pid, modifiers: modifiers,
      streamGeneration: streamGeneration, systemUptime: uptime)
  }

  private func beginSession(
    _ session: SnapDragSessionCoordinator,
    with event: GlobalPointerEvent? = nil,
    modifier: SnapDragModifier = .controlShift
  ) async -> SnapDragSessionUpdate {
    let result = await session.consume(
      event ?? self.event(.leftMouseDown), modifier: modifier)
    let completed = await waitForBeginOperations(session)
    XCTAssertTrue(completed, "A window hit-test begin operation must finish promptly")
    return result
  }

  private func waitForHitTest(_ windows: SnapDragWindowAccess) async {
    let started = await windows.waitForHitTest()
    XCTAssertTrue(started, "The Accessibility hit-test must start within its deadline")
  }

  private func waitForSuspendedRead(_ displays: SnapDragDisplayAccess) async {
    let started = await displays.waitForSuspendedRead()
    XCTAssertTrue(started, "The topology read must reach its controlled suspension")
  }

  private func waitForBeginOperations(_ session: SnapDragSessionCoordinator) async -> Bool {
    await session.waitForBeginOperationsToFinish()
  }

  private func waitForBeginOperationToStart(_ session: SnapDragSessionCoordinator) async -> Bool {
    await session.waitForBeginOperationToStart()
  }

  func testModifierDragPreviewsWithoutWritingAndMouseUpReturnsOneCommit() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(topology)
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    let began = await beginSession(session)
    XCTAssertEqual(began, .idle)
    let preview = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    guard case .preview(let selected) = preview else {
      return XCTFail("Expected a passive snap preview")
    }
    XCTAssertEqual(selected.action, .leftHalf)
    XCTAssertEqual(selected.displayID, "main")
    let writesBeforeRelease = await windows.writeCount
    XCTAssertEqual(writesBeforeRelease, 0)

    let completed = await session.consume(
      event(.leftMouseUp, x: 10, y: 250), modifier: .controlShift)
    guard case .commit(let request) = completed else {
      return XCTFail("Expected exactly one commit request")
    }
    XCTAssertEqual(request.action, .leftHalf)
    XCTAssertEqual(request.window.reference.windowToken, "editor")
    XCTAssertEqual(request.topologyVersion, 1)
    let writesAfterRelease = await windows.writeCount
    XCTAssertEqual(writesAfterRelease, 0)
    let afterCommit = await session.consume(event(.leftMouseUp), modifier: .controlShift)
    XCTAssertEqual(afterCommit, .idle)
  }

  func testCustomSnapZonePreviewsSeparateTargetAndCommitsOnlyAfterMouseUp() async throws {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: SnapDragDisplayAccess(topology))
    let zone = SnapZoneDefinition(
      id: "center", name: "Centered work area", displayID: "main",
      triggerRegion: Rect2D(x: 0.3, y: 0.3, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0.25, y: 0.1, width: 0.5, height: 0.8))
    try await session.setCustomSnapZones([zone])
    _ = await beginSession(session)

    let previewResult = await session.consume(
      event(.leftMouseDragged, x: 400, y: 240), modifier: .controlShift)
    guard case .preview(let preview) = previewResult else {
      return XCTFail("Expected a custom target preview")
    }
    XCTAssertNil(preview.action)
    XCTAssertEqual(preview.customZoneName, "Centered work area")
    XCTAssertEqual(preview.customTriggerFrame, Rect2D(x: 270, y: 180, width: 180, height: 120))
    XCTAssertEqual(preview.customTargetFrame, Rect2D(x: 225, y: 60, width: 450, height: 480))
    let writesDuringPreview = await windows.writeCount
    XCTAssertEqual(writesDuringPreview, 0)

    let releaseResult = await session.consume(
      event(.leftMouseUp, x: 400, y: 240), modifier: .controlShift)
    guard case .commit(let request) = releaseResult else {
      return XCTFail("Expected one custom target commit request")
    }
    XCTAssertNil(request.action)
    XCTAssertEqual(request.customZoneName, "Centered work area")
    XCTAssertEqual(request.customTargetFrame, preview.customTargetFrame)
    XCTAssertEqual(request.window.reference.windowToken, "editor")
  }

  func testArrowSelectionLeavesCustomZoneAndUsesStandardAction() async throws {
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
    try await session.setCustomSnapZones([
      SnapZoneDefinition(
        id: "center", name: "Centered", displayID: "main",
        triggerRegion: Rect2D(x: 0.3, y: 0.3, width: 0.2, height: 0.2),
        targetRegion: Rect2D(x: 0.25, y: 0.1, width: 0.5, height: 0.8))
    ])
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 400, y: 240), modifier: .controlShift)

    let keyboardResult = await session.consume(
      event(.arrowLeft, x: 400, y: 240), modifier: .controlShift)
    guard case .preview(let keyboardPreview) = keyboardResult else {
      return XCTFail("Expected a keyboard-selected standard target")
    }
    XCTAssertEqual(keyboardPreview.action, .leftHalf)
    XCTAssertNil(keyboardPreview.customZoneName)
    XCTAssertNil(keyboardPreview.customTargetFrame)
  }

  func testNoModifierOrNonTitlebarMouseDownNeverBeginsSession() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display]))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    let missingModifier = await session.consume(
      event(.leftMouseDown, modifiers: [.control]), modifier: .controlShift)
    XCTAssertEqual(missingModifier, .idle)
    let firstSourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(firstSourceCaptured)
    await windows.setHitTestRegion(.content)
    let contentMouseDown = await beginSession(session, with: event(.leftMouseDown, y: 280))
    XCTAssertEqual(contentMouseDown, .idle)
    let moveWithoutSession = await session.consume(
      event(.leftMouseDragged, x: 10, y: 300), modifier: .controlShift)
    XCTAssertEqual(moveWithoutSession, .idle)
    let windowHitTests = await windows.listCount
    XCTAssertEqual(windowHitTests, 2)
  }

  func testModifierPressedAfterOrdinaryTitlebarDragStartsSelectorAndCommitsOnRelease() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: SnapDragDisplayAccess(topology))

    let down = await session.consume(
      event(.leftMouseDown, x: 160, y: 110, modifiers: []), modifier: .controlShift)
    XCTAssertEqual(down, .idle)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    let ordinaryDrag = await session.consume(
      event(.leftMouseDragged, x: 80, y: 180, modifiers: []), modifier: .controlShift)
    XCTAssertEqual(ordinaryDrag, .idle)

    let modifierPressed = await session.consume(
      event(.flagsChanged, x: 160, y: 250), modifier: .controlShift)
    guard case .preview(let preview) = modifierPressed else {
      return XCTFail("Modifier activation must return its first preview to the event caller")
    }
    XCTAssertEqual(preview.action, .leftHalf)
    let previewWrites = await windows.writeCount
    XCTAssertEqual(previewWrites, 0)

    let released = await session.consume(
      event(.leftMouseUp, x: 10, y: 250), modifier: .controlShift)
    guard case .commit(let request) = released else {
      return XCTFail("Expected mouse-up to commit the late-modifier gesture")
    }
    XCTAssertEqual(request.window.reference.windowToken, "editor")
    XCTAssertEqual(request.action, .leftHalf)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testLateModifierKeepsWindowIdentityWhenAnotherWindowCoversOldPointerPosition() async {
    let original = snapshot(token: "drag-source")
    var covering = snapshot(token: "later-cover")
    covering.frame = Rect2D(x: 650, y: 100, width: 200, height: 180)
    let windows = SnapDragWindowAccess(candidates: [original, covering])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))

    _ = await session.consume(
      event(.leftMouseDown, x: 160, y: 110, modifiers: []), modifier: .controlShift)
    let captured = await waitForBeginOperations(session)
    XCTAssertTrue(captured)
    _ = await session.consume(
      event(.leftMouseDragged, x: 80, y: 180, modifiers: []), modifier: .controlShift)

    var movedOriginal = original
    movedOriginal.frame = Rect2D(x: 500, y: 200, width: 500, height: 400)
    var nowCovering = covering
    nowCovering.frame = original.frame
    await windows.replaceCandidates([movedOriginal, nowCovering])

    let activation = await session.consume(
      event(.flagsChanged, x: 10, y: 250), modifier: .controlShift)
    guard case .preview(let preview) = activation else {
      return XCTFail("Expected a preview using the captured source identity")
    }
    XCTAssertEqual(preview.window.reference.windowToken, "drag-source")
    let hitTests = await windows.listCount
    XCTAssertEqual(
      hitTests, 1, "Activation must not hit-test the stale mouse-down coordinate again")
    let hitTest = await windows.lastHitTestRequest
    XCTAssertEqual(hitTest?.position, Point2D(x: 160, y: 110))

    let release = await session.consume(
      event(.leftMouseUp, x: 10, y: 250), modifier: .controlShift)
    guard case .commit(let request) = release else {
      return XCTFail("Expected the original source window to remain the commit target")
    }
    XCTAssertEqual(request.window.reference.windowToken, "drag-source")
  }

  func testLateModifierFailsClosedWhenSourceCaptureCompletesAfterFirstNativeDrag() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
    let down = event(.leftMouseDown, modifiers: [], uptime: 10)
    _ = await session.consume(down, modifier: .controlShift)
    await waitForHitTest(windows)

    let nativeDrag = event(
      .leftMouseDragged, x: 80, y: 180, modifiers: [], uptime: 11)
    let dragResult = await session.consume(nativeDrag, modifier: .controlShift)
    XCTAssertEqual(dragResult, .idle)
    let activation = event(.flagsChanged, x: 10, y: 250, modifiers: [.control, .shift], uptime: 12)
    let activationTask = Task {
      await session.consume(activation, modifier: .controlShift)
    }
    let beginStarted = await waitForBeginOperationToStart(session)
    XCTAssertTrue(beginStarted)
    let release = event(.leftMouseUp, x: 10, y: 250, modifiers: [.control, .shift], uptime: 13)
    let released = await session.consume(release, modifier: .controlShift)
    XCTAssertEqual(released, .cancelled)
    await windows.releaseHitTest()
    _ = await waitForBeginOperations(session)
    let activationResult = await activationTask.value
    XCTAssertEqual(activationResult, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testRapidMouseDownsDoNotQueueOverlappingAccessibilityCaptures() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))

    _ = await session.consume(
      event(.leftMouseDown, x: 160, y: 110, modifiers: []), modifier: .controlShift)
    await waitForHitTest(windows)
    _ = await session.consume(
      event(.leftMouseDown, x: 170, y: 120, modifiers: []), modifier: .controlShift)
    let activation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    XCTAssertEqual(activation, .cancelled)
    await windows.releaseHitTest()
    let sourceFinished = await waitForBeginOperations(session)
    XCTAssertTrue(sourceFinished)
    let hitTests = await windows.listCount
    XCTAssertEqual(hitTests, 1)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testStreamCancellationClearsOnlyPendingOrdinaryDragBeforeModifierActivation() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(
        DisplayTopology(version: 1, displays: [display])))

    let down = await session.consume(
      event(.leftMouseDown, modifiers: []), modifier: .controlShift)
    XCTAssertEqual(down, .idle)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    let ordinaryDrag = await session.consume(
      event(.leftMouseDragged, x: 150, y: 180, modifiers: []), modifier: .controlShift)
    XCTAssertEqual(ordinaryDrag, .idle)

    await session.cancel(streamGeneration: 0)
    let flagsChanged = await session.consume(event(.flagsChanged), modifier: .controlShift)
    XCTAssertEqual(flagsChanged, .idle)
    let staleDrag = await session.consume(event(.leftMouseDragged), modifier: .controlShift)
    XCTAssertEqual(staleDrag, .idle)
    let release = await session.consume(event(.leftMouseUp), modifier: .controlShift)
    XCTAssertEqual(release, .idle)
    let hitTests = await windows.listCount
    XCTAssertEqual(hitTests, 1)
  }

  func testLateModifierActivationHitTestsOriginalContentMouseDownPosition() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.setHitTestRegion(
      .content, in: Rect2D(x: 100, y: 240, width: 500, height: 260))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(
        DisplayTopology(version: 1, displays: [display])))

    _ = await session.consume(
      event(.leftMouseDown, x: 160, y: 280, modifiers: []), modifier: .controlShift)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    _ = await session.consume(
      event(.leftMouseDragged, x: 160, y: 160, modifiers: []), modifier: .controlShift)
    let activation = await session.consume(
      event(.flagsChanged, x: 160, y: 110), modifier: .controlShift)
    XCTAssertEqual(activation, .idle)

    let hitTest = await windows.lastHitTestRequest
    XCTAssertEqual(hitTest?.position, Point2D(x: 160, y: 280))
    let afterActivation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 110), modifier: .controlShift)
    XCTAssertEqual(afterActivation, .idle)
    let hitTests = await windows.listCount
    XCTAssertEqual(hitTests, 1)
  }

  func testModifierClickWithoutPriorDragDoesNotStartSelector() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
    _ = await session.consume(
      event(.leftMouseDown, modifiers: []), modifier: .controlShift)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    let clickModifier = await session.consume(
      event(.flagsChanged), modifier: .controlShift)
    XCTAssertEqual(clickModifier, .idle)
    let released = await session.consume(
      event(.leftMouseUp), modifier: .controlShift)
    XCTAssertEqual(released, .idle)
    let hitTests = await windows.listCount
    XCTAssertEqual(hitTests, 1)
  }

  func testModifierPresentOnLaterDragStartsWithoutFlagsChangedEvent() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
    _ = await session.consume(
      event(.leftMouseDown, modifiers: []), modifier: .controlShift)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    _ = await session.consume(
      event(.leftMouseDragged, x: 120, y: 160, modifiers: []), modifier: .controlShift)

    let activation = await session.consume(
      event(.leftMouseDragged, x: 160, y: 250), modifier: .controlShift)
    guard case .preview = activation else {
      return XCTFail("Modifier activation must deliver the preview without another drag event")
    }
    let released = await session.consume(
      event(.leftMouseUp, x: 160, y: 250), modifier: .controlShift)
    guard case .commit(let request) = released else {
      return XCTFail("Expected mouse-up to commit after modifier activation")
    }
    XCTAssertEqual(request.action, .leftHalf)
  }

  func testMissingWrongAndChangedProcessIdentifiersAreRejected() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: SnapDragDisplayAccess(topology))
    let missingPID = await session.consume(
      event(.leftMouseDown, pid: nil), modifier: .controlShift)
    XCTAssertEqual(missingPID, .idle)
    let noPIDHitTests = await windows.listCount
    XCTAssertEqual(noPIDHitTests, 0)

    let wrongPID = await session.consume(event(.leftMouseDown, pid: 99), modifier: .controlShift)
    XCTAssertEqual(wrongPID, .idle)
    let wrongPIDDrag = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, pid: 99), modifier: .controlShift)
    XCTAssertTrue(
      wrongPIDDrag == .idle || wrongPIDDrag == .cancelled,
      "A process without a matching window must never start a snap session")
    let rejectedProcessHitTests = await windows.listCount
    XCTAssertEqual(rejectedProcessHitTests, 1)
    _ = await beginSession(session)
    let changedPIDDrag = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, pid: 99), modifier: .controlShift)
    XCTAssertEqual(changedPIDDrag, .cancelled)

    let releaseSession = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(topology))
    _ = await beginSession(releaseSession)
    _ = await releaseSession.consume(
      event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    let changedPIDRelease = await releaseSession.consume(
      event(.leftMouseUp, x: 10, y: 250, pid: 99), modifier: .controlShift)
    XCTAssertEqual(changedPIDRelease, .cancelled)
  }

  func testAmbiguousHitAndNonResizableWindowAreLeftAlone() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let duplicate = snapshot(token: "other")
    let ambiguousWindows = SnapDragWindowAccess(candidates: [snapshot(), duplicate])
    let ambiguous = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: ambiguousWindows, displays: SnapDragDisplayAccess(topology))
    let ambiguousBegin = await beginSession(ambiguous)
    XCTAssertEqual(ambiguousBegin, .idle)
    let ambiguousMove = await ambiguous.consume(
      event(.leftMouseDragged, x: 5, y: 250), modifier: .controlShift)
    XCTAssertEqual(ambiguousMove, .idle)

    let fixed = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot(resizable: false)]),
      displays: SnapDragDisplayAccess(topology))
    let fixedBegin = await beginSession(fixed)
    XCTAssertEqual(fixedBegin, .idle)
    let fixedMove = await fixed.consume(
      event(.leftMouseDragged, x: 5, y: 250), modifier: .controlShift)
    XCTAssertEqual(fixedMove, .idle)
  }

  func testEscapeModifierReleaseAndTopologyChangeCancelWithoutCommit() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(topology)
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    let escaped = await session.consume(event(.escape), modifier: .controlShift)
    XCTAssertEqual(escaped, .cancelled)
    let afterEscape = await session.consume(event(.leftMouseUp), modifier: .controlShift)
    XCTAssertEqual(afterEscape, .idle)

    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    let releasedModifier = await session.consume(
      event(.leftMouseUp, modifiers: []), modifier: .controlShift)
    XCTAssertEqual(releasedModifier, .cancelled)

    _ = await beginSession(session)
    let lostModifierDuringDrag = await session.consume(
      event(.leftMouseDragged, x: 10, y: 200, modifiers: [.control]), modifier: .controlShift)
    XCTAssertEqual(lostModifierDuringDrag, .cancelled)
    let modifierRestoredAfterCancellation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(modifierRestoredAfterCancellation, .idle)
    let releaseAfterCancellation = await session.consume(
      event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(releaseAfterCancellation, .idle)

    let flagSession = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(topology))
    _ = await beginSession(flagSession)
    _ = await flagSession.consume(
      event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    let flagsReleased = await flagSession.consume(
      event(.flagsChanged, modifiers: [.control]), modifier: .controlShift)
    XCTAssertEqual(flagsReleased, .cancelled)
    let flagSessionCannotResume = await flagSession.consume(
      event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(flagSessionCannotResume, .idle)

    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    await displays.replace(DisplayTopology(version: 2, displays: [display]))
    let changedTopology = await session.consume(
      event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(changedTopology, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testWindowClosedOrProcessSessionReplacedBeforeReleaseCancels() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: SnapDragDisplayAccess(topology))
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    await windows.replaceCandidates([])
    let closed = await session.consume(
      event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(closed, .cancelled)

    await windows.replaceCandidates([snapshot()])
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
    await windows.replaceCandidates([
      WindowSnapshot(
        reference: PaneSketchDomain.WindowRef(
          bundleIdentifier: "example.editor", processSession: "replacement-session",
          windowToken: "editor"),
        frame: Rect2D(x: 100, y: 100, width: 500, height: 400), role: "AXWindow",
        title: "Replacement", isResizable: true, processIdentifier: 42)
    ])
    let reused = await session.consume(
      event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
    XCTAssertEqual(reused, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testWindowBecomingUnsupportedBeforeReleaseCancels() async {
    let unsupportedStates = [
      snapshot(visible: false), snapshot(resizable: false), snapshot(movable: false),
      snapshot(fullScreen: true),
    ]
    for changedWindow in unsupportedStates {
      let windows = SnapDragWindowAccess(candidates: [snapshot()])
      let session = SnapDragSessionCoordinator(
        clock: FixedMonotonicClock(),
        windows: windows,
        displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
      _ = await beginSession(session)
      _ = await session.consume(event(.leftMouseDragged, x: 10, y: 200), modifier: .controlShift)
      await windows.replaceCandidates([changedWindow])
      let result = await session.consume(
        event(.leftMouseUp, x: 10, y: 200), modifier: .controlShift)
      XCTAssertEqual(result, .cancelled)
      let writes = await windows.writeCount
      XCTAssertEqual(writes, 0)
    }
  }

  func testExplicitCancellationWinsOverAnInFlightWindowHitTest() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 7) }
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    let downEvent = event(.leftMouseDown, streamGeneration: 7)
    let beginTask = Task {
      await session.consume(downEvent, modifier: .controlShift)
    }
    await waitForHitTest(windows)
    let hitTestRequest = await windows.lastHitTestRequest
    XCTAssertEqual(hitTestRequest?.processIdentifier, 42)
    XCTAssertEqual(hitTestRequest?.position, Point2D(x: 160, y: 110))
    await session.cancel()
    await windows.releaseHitTest()
    _ = await waitForBeginOperations(session)
    let beginResult = await beginTask.value
    XCTAssertEqual(beginResult, .idle)
    let afterCancellation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 200, streamGeneration: 7), modifier: .controlShift)
    XCTAssertEqual(afterCancellation, .idle)
  }

  func testModifierReleaseDuringSuspendedWindowHitTestCancelsBegin() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))
    let downEvent = event(.leftMouseDown)
    let beginTask = Task { await session.consume(downEvent, modifier: .controlShift) }
    await waitForHitTest(windows)

    let flagsReleased = await session.consume(
      event(.flagsChanged, modifiers: [.control]), modifier: .controlShift)
    XCTAssertEqual(flagsReleased, .cancelled)
    await windows.releaseHitTest()
    _ = await waitForBeginOperations(session)
    let beginResult = await beginTask.value
    XCTAssertEqual(beginResult, .idle)
    let dragAfterRelease = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    XCTAssertEqual(dragAfterRelease, .idle)
  }

  func testMouseUpDuringSuspendedWindowHitTestCancelsPendingMouseDown() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])))

    let downResult = await session.consume(event(.leftMouseDown), modifier: .controlShift)
    XCTAssertEqual(downResult, .idle)
    await waitForHitTest(windows)

    let mouseUp = await session.consume(
      event(.leftMouseUp, x: 10, y: 250), modifier: .controlShift)
    XCTAssertEqual(mouseUp, .cancelled)
    await windows.releaseHitTest()
    _ = await waitForBeginOperations(session)

    let lateDrag = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    XCTAssertEqual(lateDrag, .idle)
    let laterMouseUp = await session.consume(
      event(.leftMouseUp, x: 10, y: 250), modifier: .controlShift)
    XCTAssertEqual(laterMouseUp, .idle)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testStaleQueuedMouseUpAfterOverflowCannotCommit() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 4) }
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    _ = await beginSession(session, with: event(.leftMouseDown, streamGeneration: 4))
    _ = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 4), modifier: .controlShift)

    let pair = AsyncStream<GlobalPointerEvent>.makeStream(
      of: GlobalPointerEvent.self, bufferingPolicy: .bufferingNewest(32))
    var producerGeneration: UInt64 = 4
    for index in 0..<31 {
      _ = GlobalPointerEventDelivery.yield(
        event(.leftMouseDragged, x: 10 + Double(index), y: 250, streamGeneration: 4),
        generation: &producerGeneration, to: pair.continuation)
    }
    _ = GlobalPointerEventDelivery.yield(
      event(.leftMouseUp, x: 10, y: 250, streamGeneration: 4),
      generation: &producerGeneration, to: pair.continuation)
    let overflowed = GlobalPointerEventDelivery.yield(
      event(.leftMouseDragged, x: 850, y: 500, streamGeneration: 4),
      generation: &producerGeneration, to: pair.continuation)
    XCTAssertTrue(overflowed)
    XCTAssertEqual(producerGeneration, 5)
    await MainActor.run { pointerEvents.eventStreamGeneration = producerGeneration }

    var iterator = pair.stream.makeAsyncIterator()
    var sawQueuedMouseUp = false
    var commitCount = 0
    while let delivered = await iterator.next() {
      if delivered.kind == .leftMouseUp { sawQueuedMouseUp = true }
      let result = await session.consume(delivered, modifier: .controlShift)
      if case .commit = result { commitCount += 1 }
      if delivered.kind == .escape { break }
    }
    XCTAssertTrue(sawQueuedMouseUp)
    XCTAssertEqual(commitCount, 0)
    pair.continuation.finish()
  }

  func testOverflowDuringHitTestCannotCreateLateSession() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 12) }
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    await windows.suspendNextHitTest()
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    let downEvent = event(.leftMouseDown, streamGeneration: 12)
    let beginTask = Task { await session.consume(downEvent, modifier: .controlShift) }
    await waitForHitTest(windows)

    await MainActor.run { pointerEvents.eventStreamGeneration = 13 }
    await windows.releaseHitTest()
    _ = await waitForBeginOperations(session)
    let beginResult = await beginTask.value
    XCTAssertEqual(beginResult, .idle)
    let lateDrag = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 13), modifier: .controlShift)
    XCTAssertEqual(lateDrag, .cancelled)
  }

  func testCancellationDuringGenerationReadCannotRestoreBeginSession() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 15) }
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    let downEvent = event(.leftMouseDown, streamGeneration: 15)
    _ = await session.consume(downEvent, modifier: .controlShift)
    let sourceCaptured = await waitForBeginOperations(session)
    XCTAssertTrue(sourceCaptured)
    await pointerEvents.suspendGenerationRead(number: 2)
    let activationEvent = event(
      .leftMouseDragged, x: 160, y: 250, streamGeneration: 15)
    let beginTask = Task { await session.consume(activationEvent, modifier: .controlShift) }
    let didSuspend = await pointerEvents.waitForSuspendedGenerationRead()
    XCTAssertTrue(didSuspend)

    await session.cancel()
    await pointerEvents.releaseSuspendedGenerationRead()
    let beginResult = await beginTask.value
    XCTAssertEqual(beginResult, .cancelled)
    let dragAfterCancellation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 15), modifier: .controlShift)
    XCTAssertEqual(dragAfterCancellation, .idle)
  }

  func testCancellationDuringConsumePreflightCannotStartOldMouseDown() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 16) }
    await pointerEvents.suspendGenerationRead(number: 1)
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    let downEvent = event(.leftMouseDown, streamGeneration: 16)
    let beginTask = Task { await session.consume(downEvent, modifier: .controlShift) }
    let didSuspend = await pointerEvents.waitForSuspendedGenerationRead()
    XCTAssertTrue(didSuspend)

    await session.cancel()
    await pointerEvents.releaseSuspendedGenerationRead()
    let beginResult = await beginTask.value
    XCTAssertEqual(beginResult, .cancelled)
    let hitTestCount = await windows.listCount
    XCTAssertEqual(hitTestCount, 0)
    let dragAfterCancellation = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 16), modifier: .controlShift)
    XCTAssertEqual(dragAfterCancellation, .idle)
  }

  func testCancellationDuringFinalGenerationReadCannotReturnCommit() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 18) }
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows,
      displays: SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display])),
      pointerEvents: pointerEvents)
    _ = await beginSession(session, with: event(.leftMouseDown, streamGeneration: 18))
    _ = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 18), modifier: .controlShift)
    await pointerEvents.suspendGenerationRead(number: 5)

    let releaseEvent = event(.leftMouseUp, x: 10, y: 250, streamGeneration: 18)
    let finishTask = Task { await session.consume(releaseEvent, modifier: .controlShift) }
    let didSuspend = await pointerEvents.waitForSuspendedGenerationRead()
    XCTAssertTrue(didSuspend)
    await session.cancel()
    await pointerEvents.releaseSuspendedGenerationRead()
    let finishResult = await finishTask.value
    XCTAssertEqual(finishResult, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testOverflowDuringClaimedFinishInvalidatesPendingCommit() async {
    let pointerEvents = await MainActor.run { SnapDragPointerEvents(generation: 9) }
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display]))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: displays, pointerEvents: pointerEvents)
    _ = await beginSession(session, with: event(.leftMouseDown, streamGeneration: 9))
    _ = await session.consume(
      event(.leftMouseDragged, x: 10, y: 250, streamGeneration: 9), modifier: .controlShift)
    await displays.suspendNextRead()

    let releaseEvent = event(.leftMouseUp, x: 10, y: 250, streamGeneration: 9)
    let finishTask = Task {
      await session.consume(releaseEvent, modifier: .controlShift)
    }
    await waitForSuspendedRead(displays)
    await MainActor.run { pointerEvents.eventStreamGeneration = 10 }
    await displays.releaseSuspendedRead()
    let finishResult = await finishTask.value
    XCTAssertEqual(finishResult, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testEscapeCancelsFinishAfterSessionHasBeenClaimed() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display]))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    await displays.suspendNextRead()

    let releaseEvent = event(.leftMouseUp, x: 10, y: 250)
    let finishTask = Task { await session.consume(releaseEvent, modifier: .controlShift) }
    await waitForSuspendedRead(displays)
    let escapeResult = await session.consume(event(.escape), modifier: .controlShift)
    XCTAssertEqual(escapeResult, .cancelled)
    await displays.releaseSuspendedRead()
    let finishResult = await finishTask.value
    XCTAssertEqual(finishResult, .cancelled)
  }

  func testModifierReleaseCancelsFinishAfterSessionHasBeenClaimed() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display]))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    await displays.suspendNextRead()

    let releaseEvent = event(.leftMouseUp, x: 10, y: 250)
    let finishTask = Task { await session.consume(releaseEvent, modifier: .controlShift) }
    await waitForSuspendedRead(displays)
    let flagsReleased = await session.consume(
      event(.flagsChanged, x: 10, y: 250, modifiers: [.control]), modifier: .controlShift)
    XCTAssertEqual(flagsReleased, .cancelled)
    await displays.releaseSuspendedRead()
    let finishResult = await finishTask.value
    XCTAssertEqual(finishResult, .cancelled)
    let writes = await windows.writeCount
    XCTAssertEqual(writes, 0)
  }

  func testConcurrentSecondFinishCannotDuplicateFirstCommit() async {
    let windows = SnapDragWindowAccess(candidates: [snapshot()])
    let displays = SnapDragDisplayAccess(DisplayTopology(version: 1, displays: [display]))
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(), windows: windows, displays: displays)
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 10, y: 250), modifier: .controlShift)
    await displays.suspendNextRead()

    let releaseEvent = event(.leftMouseUp, x: 10, y: 250)
    let firstFinish = Task { await session.consume(releaseEvent, modifier: .controlShift) }
    await waitForSuspendedRead(displays)
    let secondFinish = await session.consume(event(.confirm), modifier: .controlShift)
    await displays.releaseSuspendedRead()
    let firstResult = await firstFinish.value
    let commitCount = [firstResult, secondFinish].filter {
      if case .commit = $0 { return true }
      return false
    }.count
    XCTAssertEqual(commitCount, 1)
    XCTAssertEqual(secondFinish, .idle)
  }

  func testModifierDragSupportsKeyboardDirectionAndConfirmation() async {
    let topology = DisplayTopology(version: 1, displays: [display])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(topology))
    _ = await beginSession(session)
    _ = await session.consume(event(.leftMouseDragged, x: 450, y: 300), modifier: .controlShift)
    let preview = await session.consume(event(.arrowRight), modifier: .controlShift)
    guard case .preview(let selected) = preview else { return XCTFail("Expected keyboard preview") }
    XCTAssertEqual(selected.action, .rightHalf)
    let confirmed = await session.consume(event(.confirm), modifier: .controlShift)
    guard case .commit(let request) = confirmed else { return XCTFail("Expected keyboard commit") }
    XCTAssertEqual(request.action, .rightHalf)
  }

  func testModifierDragCanSelectAcrossNegativeCoordinateDisplayAndSharedEdge() async {
    let external = DisplaySnapshot(
      id: "external", name: "External", usableFrame: Rect2D(x: -900, y: 0, width: 900, height: 600),
      fullFrame: Rect2D(x: -900, y: 0, width: 900, height: 600), scale: 1)
    let topology = DisplayTopology(version: 1, displays: [display, external])
    let session = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(topology))
    _ = await beginSession(session)
    let externalPreview = await session.consume(
      event(.leftMouseDragged, x: -890, y: 250), modifier: .controlShift)
    guard case .preview(let selected) = externalPreview else {
      return XCTFail("Expected an external display preview")
    }
    XCTAssertEqual(selected.displayID, "external")
    XCTAssertEqual(selected.action, .leftHalf)

    let boundaryPreview = await session.consume(
      event(.leftMouseDragged, x: 0, y: 250), modifier: .controlShift)
    guard case .preview(let boundary) = boundaryPreview else {
      return XCTFail("A shared display edge must remain selectable")
    }
    XCTAssertEqual(boundary.displayID, "external")
    XCTAssertEqual(boundary.action, .rightHalf)

    let overlap = DisplaySnapshot(
      id: "overlap", name: "Overlap", usableFrame: Rect2D(x: 400, y: 100, width: 300, height: 300),
      fullFrame: Rect2D(x: 400, y: 100, width: 300, height: 300), scale: 1)
    let overlappingSession = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: SnapDragWindowAccess(candidates: [snapshot()]),
      displays: SnapDragDisplayAccess(DisplayTopology(version: 2, displays: [display, overlap])))
    _ = await beginSession(overlappingSession)
    let overlappingResult = await overlappingSession.consume(
      event(.leftMouseDragged, x: 450, y: 250), modifier: .controlShift)
    XCTAssertEqual(overlappingResult, .cancelled)
  }

  func testEventOverflowDeliversCancellation() async {
    let pair = AsyncStream<GlobalPointerEvent>.makeStream(
      of: GlobalPointerEvent.self, bufferingPolicy: .bufferingNewest(1))
    var generation: UInt64 = 3
    GlobalPointerEventDelivery.yield(
      event(.leftMouseDown, streamGeneration: 3), generation: &generation, to: pair.continuation)
    let didOverflow = GlobalPointerEventDelivery.yield(
      event(.leftMouseDragged, x: 10, y: 200, streamGeneration: 3), generation: &generation,
      to: pair.continuation)
    XCTAssertTrue(didOverflow)
    XCTAssertEqual(generation, 4)
    var iterator = pair.stream.makeAsyncIterator()
    let delivered = await iterator.next()
    XCTAssertEqual(delivered?.kind, .escape)
    XCTAssertEqual(delivered?.streamGeneration, generation)
    pair.continuation.finish()
  }
}

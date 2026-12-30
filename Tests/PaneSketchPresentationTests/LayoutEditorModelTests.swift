import Foundation
@testable import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import XCTest

struct FixedMonotonicClock: MonotonicClockPort {
  var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

@testable import PaneSketchPresentation

private actor DelayedWindowAccess: WindowAccessPort {
  private var snapshots: [WindowSnapshot]
  private var failNextListRequest = false
  private var timeOutNextListRequest = false
  private var recordedWrites: [(PaneSketchDomain.WindowRef, Rect2D)] = []
  private var shouldSuspendNextList = false
  private var listsBeforeSuspension = 0
  private var listRequestCount = 0
  private var pendingList: CheckedContinuation<[WindowSnapshot], Error>?

  init(snapshot: WindowSnapshot) { snapshots = [snapshot] }
  init(snapshots: [WindowSnapshot] = []) { self.snapshots = snapshots }

  func suspendNextList(after successfulLists: Int = 0) {
    shouldSuspendNextList = true
    listsBeforeSuspension = successfulLists
  }

  func failNextList() { failNextListRequest = true }

  func timeoutNextList() { timeOutNextListRequest = true }

  func replaceSnapshot(_ snapshot: WindowSnapshot) {
    guard let index = snapshots.firstIndex(where: { $0.reference == snapshot.reference }) else {
      return
    }
    snapshots[index] = snapshot
  }

  func addSnapshot(_ snapshot: WindowSnapshot) {
    guard !snapshots.contains(where: { $0.reference == snapshot.reference }) else { return }
    snapshots.append(snapshot)
  }

  func removeSnapshot(reference: PaneSketchDomain.WindowRef) {
    snapshots.removeAll { $0.reference == reference }
  }

  func writes() -> [(PaneSketchDomain.WindowRef, Rect2D)] { recordedWrites }

  func waitForWriteCount(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while recordedWrites.count < count {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func listRequests() -> Int { listRequestCount }

  func waitForListRequests(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while listRequestCount < count {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] {
    listRequestCount += 1
    if failNextListRequest {
      failNextListRequest = false
      throw ModelTestFailure.injected
    }
    if timeOutNextListRequest {
      timeOutNextListRequest = false
      throw WindowAccessPortError.timeout
    }
    if shouldSuspendNextList, listsBeforeSuspension > 0 {
      listsBeforeSuspension -= 1
      return snapshots
    }
    guard shouldSuspendNextList else { return snapshots }
    shouldSuspendNextList = false
    return try await withCheckedThrowingContinuation { continuation in
      pendingList = continuation
    }
  }

  func waitUntilListIsBlocked(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while pendingList == nil {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func releaseList() {
    guard let continuation = pendingList else { return }
    pendingList = nil
    continuation.resume(returning: snapshots)
  }

  func readWindow(_ reference: PaneSketchDomain.WindowRef, timeout: Duration) async throws
    -> WindowSnapshot?
  {
    snapshots.first { $0.reference == reference }
  }

  func hitTestWindow(
    at position: Point2D, in processIdentifier: Int32, timeout: Duration
  ) async throws -> WindowHitTestResult? {
    let currentSnapshots = try await listWindows(timeout: timeout)
    let matches = currentSnapshots.filter {
      $0.processIdentifier == processIdentifier && $0.isStandardWindow && $0.isVisible
        && $0.frame.contains(position)
    }
    guard matches.count == 1, let window = matches.first else { return nil }
    return WindowHitTestResult(window: window, region: .titlebar)
  }

  func writeFrame(_ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration)
    async throws
  {
    guard let index = snapshots.firstIndex(where: { $0.reference == reference }) else { return }
    snapshots[index].frame = frame
    recordedWrites.append((reference, frame))
  }
}

@MainActor
private final class SoftwareUpdateSettingsStub: SoftwareUpdateSettingsPort {
  let isAvailable: Bool
  var automaticallyChecksForUpdates: Bool
  private(set) var automaticStartCount = 0
  private(set) var checkCount = 0

  init(isAvailable: Bool, automaticallyChecksForUpdates: Bool = false) {
    self.isAvailable = isAvailable
    self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
  }

  func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    automaticallyChecksForUpdates = enabled
  }

  func startAutomaticChecksIfEnabled() {
    if automaticallyChecksForUpdates { automaticStartCount += 1 }
  }

  func checkForUpdates() { checkCount += 1 }
}

private actor RevokingWindowAccess: WindowAccessPort {
  private let permission: MutableAccessibility
  private var snapshot: WindowSnapshot
  private var revokeDuringList: Bool
  private var revokeAndSucceedDuringList: Bool
  private var recordedWrites: [(PaneSketchDomain.WindowRef, Rect2D)] = []
  private var blockedWrite: CheckedContinuation<Void, Never>?
  private var shouldBlockRevokingWrite = true

  init(
    snapshot: WindowSnapshot, permission: MutableAccessibility, revokeDuringList: Bool = false,
    revokeAndSucceedDuringList: Bool = false
  ) {
    self.snapshot = snapshot
    self.permission = permission
    self.revokeDuringList = revokeDuringList
    self.revokeAndSucceedDuringList = revokeAndSucceedDuringList
  }

  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] {
    if revokeDuringList {
      revokeDuringList = false
      await permission.setState(.notGranted)
      throw ModelTestFailure.injected
    }
    if revokeAndSucceedDuringList {
      revokeAndSucceedDuringList = false
      await permission.setState(.notGranted)
      return [snapshot]
    }
    guard await permission.currentState() == .granted else { throw ModelTestFailure.injected }
    return [snapshot]
  }

  func readWindow(_ reference: PaneSketchDomain.WindowRef, timeout: Duration) async throws
    -> WindowSnapshot?
  {
    guard await permission.currentState() == .granted else { throw ModelTestFailure.injected }
    return reference == snapshot.reference ? snapshot : nil
  }

  func writeFrame(
    _ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws {
    await permission.setState(.notGranted)
    if shouldBlockRevokingWrite {
      shouldBlockRevokingWrite = false
      await withCheckedContinuation { continuation in
        blockedWrite = continuation
      }
    }
    throw ModelTestFailure.injected
  }

  func waitUntilWriteIsBlocked(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while blockedWrite == nil {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func releaseBlockedWrite() {
    guard let continuation = blockedWrite else { return }
    blockedWrite = nil
    continuation.resume()
  }

  func writes() -> [(PaneSketchDomain.WindowRef, Rect2D)] { recordedWrites }
}

private enum ModelTestFailure: Error, Sendable {
  case injected
}

private actor FixedDisplayTopology: DisplayTopologyPort {
  private var topology: DisplayTopology
  init(_ topology: DisplayTopology) { self.topology = topology }
  func currentTopology(timeout: Duration) async throws -> DisplayTopology { topology }
  func update(_ topology: DisplayTopology) { self.topology = topology }
}

private actor SequencedDisplayTopology: DisplayTopologyPort {
  private var sequence: [DisplayTopology]
  private var last: DisplayTopology

  init(_ sequence: [DisplayTopology]) {
    precondition(!sequence.isEmpty)
    self.sequence = sequence
    last = sequence[0]
  }

  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    guard !sequence.isEmpty else { return last }
    last = sequence.removeFirst()
    return last
  }
}

private actor RecoveringDisplayTopology: DisplayTopologyPort {
  private var topology: DisplayTopology
  private var remainingFailures: Int
  private var requestCount = 0

  init(topology: DisplayTopology, failures: Int) {
    self.topology = topology
    remainingFailures = failures
  }

  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    requestCount += 1
    if remainingFailures > 0 {
      remainingFailures -= 1
      throw ModelTestFailure.injected
    }
    return topology
  }

  func allowSuccessfulReads() { remainingFailures = 0 }
  func requests() -> Int { requestCount }
}

private actor DisplayRetrySleepRecorder {
  private var durations: [Duration] = []

  func record(_ duration: Duration) { durations.append(duration) }

  func waitFor(_ expected: Duration, timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !durations.contains(expected) {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }
}

private struct GrantedAccessibility: AccessibilityPermissionPort {
  func currentState() async -> AccessibilityAuthorizationState { .granted }
  func requestAccess() async -> AccessibilityAuthorizationState { .granted }
}

private actor MutableAccessibility: AccessibilityPermissionPort {
  private var state: AccessibilityAuthorizationState
  private var requestedState: AccessibilityAuthorizationState

  init(
    state: AccessibilityAuthorizationState,
    requestedState: AccessibilityAuthorizationState = .notGranted
  ) {
    self.state = state
    self.requestedState = requestedState
  }

  func currentState() async -> AccessibilityAuthorizationState { state }

  func requestAccess() async -> AccessibilityAuthorizationState {
    state = requestedState
    return state
  }

  func setState(_ value: AccessibilityAuthorizationState) { state = value }
  func setRequestedState(_ value: AccessibilityAuthorizationState) { requestedState = value }
}

@MainActor
private final class TestSnapDragPointerEvents: GlobalPointerEventPort {
  var eventStreamGeneration: UInt64 = 0
  var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization
  private(set) var keyboardObservationEnabled = false
  private(set) var authorizationRequestCount = 0
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private var continuation: AsyncStream<GlobalPointerEvent>.Continuation?

  init(authorization: GlobalKeyboardObservationAuthorization) {
    keyboardObservationAuthorization = authorization
  }

  func currentEventStreamGeneration() async -> UInt64 { eventStreamGeneration }

  func startObserving() -> AsyncStream<GlobalPointerEvent> {
    startCount += 1
    eventStreamGeneration &+= 1
    let pair = AsyncStream<GlobalPointerEvent>.makeStream()
    continuation = pair.continuation
    return pair.stream
  }

  func stopObserving() {
    stopCount += 1
    eventStreamGeneration &+= 1
    continuation?.finish()
    continuation = nil
  }

  func requestKeyboardObservationAuthorization() -> GlobalKeyboardObservationAuthorization {
    authorizationRequestCount += 1
    return keyboardObservationAuthorization
  }

  func setKeyboardObservationEnabled(_ enabled: Bool) {
    keyboardObservationEnabled = enabled
  }

  func send(_ kind: GlobalPointerEventKind, x: Double, y: Double, processIdentifier: Int32 = 42) {
    let event = GlobalPointerEvent(
      kind: kind, accessibilityPosition: Point2D(x: x, y: y),
      appKitPosition: Point2D(x: x, y: 800 - y), processIdentifier: processIdentifier,
      modifiers: [.control, .shift], streamGeneration: eventStreamGeneration,
      systemUptime: ProcessInfo.processInfo.systemUptime)
    _ = continuation?.yield(event)
  }
}

private actor SuspendedAccessibility: AccessibilityPermissionPort {
  private var currentStateCallCount = 0
  private var isFirstCallBlocked = false
  private var shouldSuspendFirstCall = true
  private var pendingState: CheckedContinuation<AccessibilityAuthorizationState, Never>?

  func currentState() async -> AccessibilityAuthorizationState {
    currentStateCallCount += 1
    guard shouldSuspendFirstCall else { return .granted }
    shouldSuspendFirstCall = false
    return await withCheckedContinuation { continuation in
      pendingState = continuation
      isFirstCallBlocked = true
    }
  }

  func requestAccess() async -> AccessibilityAuthorizationState { .granted }
  func currentStateCalls() -> Int { currentStateCallCount }

  func waitUntilFirstCallIsBlocked(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !isFirstCallBlocked {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func releaseFirstCall() {
    let continuation = pendingState
    pendingState = nil
    continuation?.resume(returning: .granted)
  }
}

@MainActor
private final class TestDisplayTopologyChanges: DisplayTopologyChangePort {
  private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

  var subscriberCount: Int { continuations.count }

  func waitForSubscriber(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while subscriberCount == 0 {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func waitForNoSubscribers(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while subscriberCount > 0 {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func topologyChanges() -> AsyncStream<Void> {
    let identifier = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    continuations[identifier] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in self?.continuations.removeValue(forKey: identifier) }
    }
    return stream
  }

  func publishChange() {
    for continuation in continuations.values { continuation.yield(()) }
  }
}

@MainActor
private final class TestWindowChangeNotifications: WindowChangeNotificationPort {
  private var continuations: [UUID: AsyncStream<WindowChangeSignal>.Continuation] = [:]
  private(set) var refreshRequests: [String] = []
  private(set) var scopedBundleSets: [Set<String>] = []
  private(set) var allRunningApplicationRefreshCount = 0
  private(set) var applicationObserverStopCount = 0

  var subscriberCount: Int { continuations.count }

  func windowChanges() -> AsyncStream<WindowChangeSignal> {
    let identifier = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: WindowChangeSignal.self)
    continuations[identifier] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in self?.continuations.removeValue(forKey: identifier) }
    }
    return stream
  }

  func refreshObservers(forBundleIdentifier bundleIdentifier: String) {
    refreshRequests.append(bundleIdentifier)
  }

  func refreshObservers(forBundleIdentifiers bundleIdentifiers: Set<String>) {
    scopedBundleSets.append(bundleIdentifiers)
    for bundleIdentifier in bundleIdentifiers.sorted() {
      refreshObservers(forBundleIdentifier: bundleIdentifier)
    }
  }

  func refreshObserversForAllRunningApplications() {
    allRunningApplicationRefreshCount += 1
  }

  func stopObservingApplications() { applicationObserverStopCount += 1 }

  func stopObserving() {
    stopObservingApplications()
    let activeContinuations = Array(continuations.values)
    continuations.removeAll()
    for continuation in activeContinuations { continuation.finish() }
  }

  func refreshRequestCount(for bundleIdentifier: String) -> Int {
    refreshRequests.filter { $0 == bundleIdentifier }.count
  }

  func waitForRefreshRequest(
    for bundleIdentifier: String, count: Int, timeout: Duration = .seconds(5)
  ) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while refreshRequestCount(for: bundleIdentifier) < count {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func publish(_ kind: WindowChangeKind, bundleIdentifier: String = "example.editor") {
    let signal = WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: kind)
    for continuation in continuations.values { continuation.yield(signal) }
  }
}

private actor SuspendedLayoutTransferFile: LayoutTransferFilePort {
  private let data: Data
  private var pendingRead: CheckedContinuation<Data, Error>?
  private var readStarted = false

  init(data: Data) { self.data = data }

  func readRegularFile(at url: URL, maximumBytes: Int) async throws -> Data {
    guard data.count <= maximumBytes else { throw LayoutTransferFileReadError.tooLarge }
    return try await withCheckedThrowingContinuation { continuation in
      pendingRead = continuation
      readStarted = true
    }
  }

  func waitUntilReadStarts(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !readStarted {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func releaseRead() {
    let continuation = pendingRead
    pendingRead = nil
    continuation?.resume(returning: data)
  }
}

private struct CancelledLayoutTransferFile: LayoutTransferFilePort {
  func readRegularFile(at url: URL, maximumBytes: Int) async throws -> Data {
    throw CancellationError()
  }
}

@MainActor
final class LayoutEditorModelTests: XCTestCase {
  private func mainDisplayTopologyShape() throws -> DisplayTopologyShape {
    let frame = Rect2D(x: 0, y: 0, width: 1_200, height: 800)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: frame, fullFrame: frame, scale: 2)
    return try DisplayTopologyShape(
      topology: DisplayTopology(version: 1, displays: [display]))
  }

  private func makeModel(
    windows: any WindowAccessPort, displays: any DisplayTopologyPort,
    store: FileConfigurationStore, permission: any AccessibilityPermissionPort,
    softwareUpdates: (any SoftwareUpdateSettingsPort)? = nil,
    layoutTransferFiles: (any LayoutTransferFilePort)? = SafeLayoutTransferFileReader(),
    displayChanges: (any DisplayTopologyChangePort)? = nil,
    displayChangeDebounce: Duration = .milliseconds(250),
    displayTopologySampleInterval: Duration = .milliseconds(100),
    displayTopologyStableSampleCount: Int = 3,
    displayTopologyMaximumSamples: Int = 20,
    displayChangeSleep: @escaping @MainActor @Sendable (Duration) async -> Bool = { duration in
      do {
        try await Task.sleep(for: duration)
        return true
      } catch {
        return false
      }
    },
    windowChanges: (any WindowChangeNotificationPort)? = nil,
    windowChangeDebounce: Duration = .milliseconds(20),
    pointerEvents: (any GlobalPointerEventPort)? = nil,
    snapDragSessionCoordinator: SnapDragSessionCoordinator? = nil
  ) -> LayoutEditorModel {
    LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: permission, softwareUpdates: softwareUpdates,
      layoutTransferFiles: layoutTransferFiles,
      displayChanges: displayChanges,
      displayChangeDebounce: displayChangeDebounce,
      displayTopologySampleInterval: displayTopologySampleInterval,
      displayTopologyStableSampleCount: displayTopologyStableSampleCount,
      displayTopologyMaximumSamples: displayTopologyMaximumSamples,
      displayChangeSleep: displayChangeSleep,
      windowChanges: windowChanges,
      windowChangeDebounce: windowChangeDebounce,
      pointerEvents: pointerEvents,
      snapDragSessionCoordinator: snapDragSessionCoordinator
        ?? SnapDragSessionCoordinator(
          clock: FixedMonotonicClock(),
          windows: windows, displays: displays, pointerEvents: pointerEvents))
  }

  func testSoftwareUpdateControlsUseOnlyAnAvailablePort() async {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchUpdateSettings-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let displayFrame = Rect2D(x: 0, y: 0, width: 1_200, height: 800)
    let topology = FixedDisplayTopology(
      DisplayTopology(
        version: 1,
        displays: [DisplaySnapshot(id: "main", name: "Main", usableFrame: displayFrame, scale: 2)]))
    let available = SoftwareUpdateSettingsStub(isAvailable: true)
    let model = makeModel(
      windows: DelayedWindowAccess(), displays: topology, store: store,
      permission: GrantedAccessibility(), softwareUpdates: available)

    XCTAssertTrue(model.softwareUpdateAvailable)
    XCTAssertFalse(model.automaticallyChecksForUpdates)
    model.setAutomaticUpdateChecks(true)
    XCTAssertTrue(model.automaticallyChecksForUpdates)
    model.checkForUpdates()
    XCTAssertEqual(available.checkCount, 1)

    let unavailable = SoftwareUpdateSettingsStub(isAvailable: false)
    let disabledModel = makeModel(
      windows: DelayedWindowAccess(), displays: topology, store: store,
      permission: GrantedAccessibility(), softwareUpdates: unavailable)
    disabledModel.setAutomaticUpdateChecks(true)
    disabledModel.checkForUpdates()
    XCTAssertFalse(disabledModel.softwareUpdateAvailable)
    XCTAssertFalse(disabledModel.automaticallyChecksForUpdates)
    XCTAssertEqual(unavailable.checkCount, 0)
  }

  func testStartupStartsPersistedAutomaticUpdatesOnceAndLeavesDisabledUpdatesStopped() async {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchUpdateStartup-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: []))
    let enabledUpdates = SoftwareUpdateSettingsStub(
      isAvailable: true, automaticallyChecksForUpdates: true)
    let enabledModel = makeModel(
      windows: DelayedWindowAccess(), displays: displays, store: store,
      permission: GrantedAccessibility(), softwareUpdates: enabledUpdates)

    await enabledModel.startup()
    await enabledModel.startup()

    XCTAssertTrue(enabledModel.automaticallyChecksForUpdates)
    XCTAssertEqual(enabledUpdates.automaticStartCount, 1)

    let disabledUpdates = SoftwareUpdateSettingsStub(isAvailable: true)
    let disabledModel = makeModel(
      windows: DelayedWindowAccess(), displays: displays, store: store,
      permission: GrantedAccessibility(), softwareUpdates: disabledUpdates)
    await disabledModel.startup()
    XCTAssertFalse(disabledModel.automaticallyChecksForUpdates)
    XCTAssertEqual(disabledUpdates.automaticStartCount, 0)
  }

  func testLayoutOperationsContinueWhenSoftwareUpdatesAreUnavailable() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchOfflineLayout-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [])),
      store: store, permission: MutableAccessibility(state: .notGranted))

    await model.startup()
    XCTAssertFalse(model.softwareUpdateAvailable)
    model.setAutomaticUpdateChecks(true)
    XCTAssertFalse(model.automaticallyChecksForUpdates)

    await model.saveLayout()

    XCTAssertEqual(model.statusKey, "status.layoutSaved")
    let savedLayouts = try await store.allLayouts()
    XCTAssertTrue(savedLayouts.contains(where: { $0.id == model.layout.id }))
  }

  private func waitForStatus(
    _ model: LayoutEditorModel, matching expected: Set<String>, timeout: Duration = .seconds(5)
  ) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !expected.contains(model.statusKey) {
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for status. Expected \(expected), found \(model.statusKey)")
        return
      }
      do { try await Task.sleep(for: .milliseconds(1)) } catch {
        XCTFail("Status wait was cancelled")
        return
      }
    }
  }

  private func waitForListRequests(_ windows: DelayedWindowAccess, _ count: Int) async {
    let received = await windows.waitForListRequests(count)
    XCTAssertTrue(received, "Window enumeration did not reach request count \(count)")
  }

  private func waitForTopology(_ model: LayoutEditorModel, version: UInt64) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.topology?.version != version {
      guard ContinuousClock.now < deadline else {
        XCTFail("Display topology did not reach version \(version)")
        return
      }
      do { try await Task.sleep(for: .milliseconds(1)) } catch {
        XCTFail("Display topology wait was cancelled")
        return
      }
    }
  }

  private func waitForTopologyRequests(
    _ displays: RecoveringDisplayTopology, _ count: Int, timeout: Duration = .seconds(2)
  ) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await displays.requests() < count {
      guard ContinuousClock.now < deadline else {
        XCTFail("Display topology did not reach request count \(count)")
        return
      }
      do { try await Task.sleep(for: .milliseconds(1)) } catch {
        XCTFail("Topology request wait was cancelled")
        return
      }
    }
  }

  private func waitUntilListIsBlocked(_ windows: DelayedWindowAccess) async {
    let blocked = await windows.waitUntilListIsBlocked()
    XCTAssertTrue(blocked, "Window enumeration did not reach its controlled suspension")
  }

  private func waitUntilWriteIsBlocked(_ windows: RevokingWindowAccess) async {
    let blocked = await windows.waitUntilWriteIsBlocked()
    XCTAssertTrue(blocked, "Window write did not reach its controlled suspension")
  }

  func testKeyboardObservationStaysOffUntilExplicitEnableAndCanBeDisabled() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchKeyboardOptIn-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "keyboard-opt-in", windowToken: "one"),
      frame: Rect2D(x: 100, y: 100, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let permission = MutableAccessibility(state: .granted)
    let pointerEvents = TestSnapDragPointerEvents(authorization: .granted)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission,
      pointerEvents: pointerEvents)

    await model.startup()
    XCTAssertEqual(pointerEvents.startCount, 1)
    XCTAssertFalse(pointerEvents.keyboardObservationEnabled)
    XCTAssertFalse(model.isSnapDragKeyboardControlEnabled)
    XCTAssertEqual(pointerEvents.authorizationRequestCount, 0)

    model.enableSnapDragKeyboardControls()
    XCTAssertTrue(pointerEvents.keyboardObservationEnabled)
    XCTAssertTrue(model.isSnapDragKeyboardControlEnabled)
    XCTAssertEqual(pointerEvents.authorizationRequestCount, 1)
    XCTAssertEqual(pointerEvents.startCount, 2)
    XCTAssertEqual(pointerEvents.stopCount, 1)

    model.disableSnapDragKeyboardControls()
    XCTAssertFalse(pointerEvents.keyboardObservationEnabled)
    XCTAssertFalse(model.isSnapDragKeyboardControlEnabled)
    XCTAssertEqual(pointerEvents.startCount, 3)
    XCTAssertEqual(pointerEvents.stopCount, 2)
  }

  func testPointerSnapZoneFlowsThroughSingleWindowCommitAndUndo() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapZoneFlow-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let initialFrame = Rect2D(x: 100, y: 100, width: 500, height: 400)
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "snap-zone-flow", windowToken: "one"),
      frame: initialFrame, role: "standard", title: "Editor", isResizable: true,
      processIdentifier: 42)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let pointerEvents = TestSnapDragPointerEvents(authorization: .granted)
    let snapDragSession = SnapDragSessionCoordinator(
      clock: FixedMonotonicClock(),
      windows: windows, displays: displays, pointerEvents: pointerEvents)
    let zone = SnapZoneDefinition(
      id: "center", name: "Centered work area", displayID: "main",
      triggerRegion: Rect2D(x: 0.3, y: 0.3, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0.25, y: 0.1, width: 0.5, height: 0.8))
    try await store.saveSnapZones([zone])
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      pointerEvents: pointerEvents, snapDragSessionCoordinator: snapDragSession)
    await model.startup()
    XCTAssertEqual(model.snapZones, [zone])

    pointerEvents.send(.leftMouseDown, x: 160, y: 110)
    await waitForListRequests(windows, 2)
    _ = await snapDragSession.waitForBeginOperationsToFinish()
    pointerEvents.send(.leftMouseDragged, x: 480, y: 320)
    let previewDeadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.snapDragPreview?.customZoneName != zone.name {
      guard ContinuousClock.now < previewDeadline else {
        return XCTFail("Timed out waiting for custom snap preview")
      }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertEqual(
      model.snapDragPreview?.customTargetFrame,
      Rect2D(x: 300, y: 80, width: 600, height: 640))

    pointerEvents.send(.leftMouseUp, x: 480, y: 320)
    let didWriteCustomTarget = await windows.waitForWriteCount(1)
    XCTAssertTrue(didWriteCustomTarget)
    guard didWriteCustomTarget else { return }
    let snapped = try await windows.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(snapped?.frame, Rect2D(x: 300, y: 80, width: 600, height: 640))
    XCTAssertNil(model.snapDragPreview)
    await waitForStatus(model, matching: ["status.applyFinished"])
    XCTAssertTrue(model.canUndoWindowOperation)

    await model.undo()
    let didUndo = await windows.waitForWriteCount(2)
    XCTAssertTrue(didUndo)
    guard didUndo else { return }
    let restored = try await windows.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, initialFrame)
  }

  func testInvalidCustomSnapZoneShowsSpecificValidationStatusWithoutPersistence() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchInvalidSnapZone-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(snapshots: []),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [])),
      store: store, permission: MutableAccessibility(state: .granted))
    let invalidZone = SnapZoneDefinition(
      id: "invalid", name: "Invalid zone", displayID: "main",
      triggerRegion: Rect2D(x: 0.8, y: 0.8, width: 0.4, height: 0.4),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 0.5))

    await model.saveCustomSnapZones([invalidZone])

    XCTAssertEqual(model.statusKey, "status.snapZonesInvalidRegion")
    let savedZones = try await store.snapZones()
    XCTAssertTrue(savedZones.isEmpty)

    let validZone = SnapZoneDefinition(
      id: "valid", name: "Valid zone", displayID: "main",
      triggerRegion: Rect2D(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
    await model.saveCustomSnapZones([validZone])
    XCTAssertEqual(model.statusKey, "status.snapZonesSaved")
    model.customSnapZonesDraftDidChange()
    XCTAssertEqual(model.statusKey, "status.ready")
  }

  func testDeniedKeyboardPermissionKeepsGlobalKeyMonitoringDisabled() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchKeyboardDenied-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "keyboard-denied", windowToken: "one"),
      frame: Rect2D(x: 100, y: 100, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let permission = MutableAccessibility(state: .granted)
    let pointerEvents = TestSnapDragPointerEvents(authorization: .requiresUserAction)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission,
      pointerEvents: pointerEvents)

    await model.startup()
    model.enableSnapDragKeyboardControls()
    XCTAssertEqual(pointerEvents.authorizationRequestCount, 1)
    XCTAssertFalse(pointerEvents.keyboardObservationEnabled)
    XCTAssertFalse(model.isSnapDragKeyboardControlEnabled)
    XCTAssertEqual(pointerEvents.startCount, 1)
    XCTAssertEqual(model.statusKey, "status.snapKeyboardPermissionRequired")
  }

  func testAutomaticWorkspaceReflowsOnCreationButPreservesManualMovesAndPause() async throws {
    let regionID = RegionID("editor")
    let terminalRegionID = RegionID("terminal")
    let layout = LayoutDefinition(
      id: "two-regions", name: "Two Regions",
      root: .split(
        axis: .horizontal, ratio: 0.6, gap: 0, first: .region(regionID),
        second: .region(terminalRegionID)))
    let rule = WindowMatchRule(bundleIdentifier: "example.editor")
    let workspace = WorkspaceDefinition(
      id: "automatic-workspace", name: "Automatic Workspace", layoutID: layout.id,
      displayID: "main", displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [WindowBinding(regionID: regionID, rule: rule)],
      mode: .tiling, automaticReflowEnabled: true)
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "automatic-reflow", windowToken: "one"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let terminal = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.terminal", processSession: "automatic-reflow", windowToken: "two"
      ),
      frame: Rect2D(x: 80, y: 90, width: 600, height: 500), role: "standard",
      title: "Terminal", isResizable: true)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchAutomaticReflow-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let permission = MutableAccessibility(state: .granted)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission,
      windowChanges: changes)

    await model.startup()
    XCTAssertEqual(changes.subscriberCount, 0)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowCreated),
      through: changes)
    XCTAssertTrue(changes.refreshRequests.isEmpty)
    var currentWrites = await windows.writes()
    XCTAssertTrue(currentWrites.isEmpty)

    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    XCTAssertEqual(model.automaticReflowSessionState, .waitingForApply)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowCreated),
      through: changes)
    XCTAssertTrue(changes.refreshRequests.isEmpty)
    currentWrites = await windows.writes()
    XCTAssertTrue(currentWrites.isEmpty)

    await windows.addSnapshot(terminal)
    let previewID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: previewID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    XCTAssertEqual(changes.subscriberCount, 1)
    XCTAssertEqual(changes.allRunningApplicationRefreshCount, 1)
    let refreshRequestsBeforeObserverFailure = changes.refreshRequests.count
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .observerUnavailable),
      through: changes)
    XCTAssertEqual(model.statusKey, "status.observerUnavailable")
    XCTAssertEqual(changes.refreshRequests.count, refreshRequestsBeforeObserverFailure)
    currentWrites = await windows.writes()
    XCTAssertEqual(currentWrites.count, 1)
    XCTAssertTrue(currentWrites.contains(where: { $0.0 == window.reference }))
    let manualFrame = Rect2D(x: 780, y: 80, width: 400, height: 400)
    await windows.replaceSnapshot(
      WindowSnapshot(
        reference: window.reference, frame: manualFrame, role: "standard",
        title: "Editor", isResizable: true))
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowMoved),
      through: changes)
    await waitForStatus(model, matching: ["status.windowsRefreshed"])
    XCTAssertEqual(
      model.windows.first(where: { $0.reference == window.reference })?.frame, manualFrame)

    let observerStopsBeforePause = changes.applicationObserverStopCount
    model.togglePaused()
    XCTAssertEqual(model.automaticReflowSessionState, .paused)
    XCTAssertEqual(changes.subscriberCount, 0)
    XCTAssertEqual(changes.applicationObserverStopCount, observerStopsBeforePause + 1)
    let terminalRefreshesWhilePaused = changes.refreshRequestCount(for: "example.terminal")
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.terminal", kind: .windowCreated),
      through: changes)
    XCTAssertEqual(
      changes.refreshRequestCount(for: "example.terminal"), terminalRefreshesWhilePaused)
    currentWrites = await windows.writes()
    XCTAssertEqual(currentWrites.count, 1)

    let allApplicationRefreshesBeforeResume = changes.allRunningApplicationRefreshCount
    model.togglePaused()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    XCTAssertEqual(changes.subscriberCount, 1)
    XCTAssertEqual(
      changes.allRunningApplicationRefreshCount, allApplicationRefreshesBeforeResume + 1)
    let listRequestsBeforeReflow = await windows.listRequests()
    let terminalRefreshesBeforeReflow = changes.refreshRequestCount(for: "example.terminal")
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.terminal", kind: .windowCreated),
      through: changes)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.terminal", kind: .windowCreated),
      through: changes)
    XCTAssertEqual(
      changes.refreshRequestCount(for: "example.terminal"), terminalRefreshesBeforeReflow + 2)
    await waitForListRequests(windows, listRequestsBeforeReflow + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])
    let writes = await windows.writes()
    XCTAssertEqual(writes.count, 2)
    XCTAssertTrue(writes.contains(where: { $0.0 == window.reference }))
    XCTAssertTrue(writes.contains(where: { $0.0 == terminal.reference }))
    XCTAssertEqual(writes.filter { $0.0 == window.reference }.count, 1)
    XCTAssertEqual(writes.filter { $0.0 == terminal.reference }.count, 1)
    XCTAssertTrue(
      writes.contains(
        where: { $0.0 == window.reference && $0.1 == Rect2D(x: 0, y: 0, width: 720, height: 800) }))
    XCTAssertTrue(
      writes.contains(
        where: { $0.0 == terminal.reference && $0.1 == Rect2D(x: 0, y: 0, width: 720, height: 800) }
      ))
    XCTAssertTrue(changes.refreshRequests.contains("example.terminal"))

    let editorAfterReflow = try await windows.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(editorAfterReflow?.frame, manualFrame)

    let listRequestsBeforeClose = await windows.listRequests()
    let terminalRefreshesBeforeClose = changes.refreshRequestCount(for: "example.terminal")
    await windows.removeSnapshot(reference: terminal.reference)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.terminal", kind: .windowClosed),
      through: changes)
    XCTAssertEqual(
      changes.refreshRequestCount(for: "example.terminal"), terminalRefreshesBeforeClose + 1)
    await waitForListRequests(windows, listRequestsBeforeClose + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])
    let writesAfterClose = await windows.writes()
    XCTAssertEqual(writesAfterClose.count, 2)

    let listRequestsBeforeTermination = await windows.listRequests()
    await windows.removeSnapshot(reference: window.reference)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .applicationTerminated),
      through: changes)
    await waitForListRequests(windows, listRequestsBeforeTermination + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])
    let writesAfterTermination = await windows.writes()
    XCTAssertEqual(writesAfterTermination.count, 2)

    let allApplicationRefreshesBeforeOverflow = changes.allRunningApplicationRefreshCount
    let listRequestsBeforeOverflow = await windows.listRequests()
    model.processWindowChange(
      WindowChangeSignal(scope: .allApplications, kind: .windowSetChanged), through: changes)
    XCTAssertEqual(
      changes.allRunningApplicationRefreshCount, allApplicationRefreshesBeforeOverflow + 1)
    await waitForListRequests(windows, listRequestsBeforeOverflow + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])

    await permission.setState(.notGranted)
    let refreshAfterRevocation = await model.refreshWindows()
    XCTAssertFalse(refreshAfterRevocation)
    XCTAssertEqual(model.authorization, .notGranted)
    XCTAssertEqual(changes.subscriberCount, 0)

    let observerStopsBeforeDisarm = changes.applicationObserverStopCount
    model.selectLayout(layout)
    XCTAssertEqual(changes.subscriberCount, 0)
    XCTAssertEqual(changes.applicationObserverStopCount, observerStopsBeforeDisarm + 1)
    let terminalRefreshesAfterDisarm = changes.refreshRequestCount(for: "example.terminal")
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.terminal", kind: .windowCreated),
      through: changes)
    XCTAssertEqual(
      changes.refreshRequestCount(for: "example.terminal"), terminalRefreshesAfterDisarm)
  }

  func testApplyingWorkspaceMapsSavedDisplayIDThroughPersistedTopologyShape() async throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Saved",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let currentTopology = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "current-main", name: "Current",
          usableFrame: Rect2D(x: 500, y: 124, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 500, y: 100, width: 1_920, height: 1_080), scale: 2)
      ])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "topology-layout", name: "Editor", root: .region(region))
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "topology-remap",
      windowToken: "editor")
    let workspace = WorkspaceDefinition(
      id: "topology-workspace", name: "Topology", layoutID: layout.id,
      displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology),
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: reference))
      ])
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 40, y: 50, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let displays = FixedDisplayTopology(currentTopology)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchTopologyApply-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)

    XCTAssertTrue(prepared)
    XCTAssertEqual(model.previewPlan?.displayID, "current-main")
    XCTAssertEqual(model.previewPlan?.workspaceSnapshot?.displayID, "saved-main")
    XCTAssertEqual(
      model.previewPlan?.workspaceSnapshot?.displayTopologyShape, workspace.displayTopologyShape)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testApplyingWorkspaceWithAmbiguousSavedTopologyAsksForDisplayChoice() async throws {
    let topology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "left", name: "Left",
          usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
        DisplaySnapshot(
          id: "right", name: "Right",
          usableFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080), scale: 2),
      ])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "topology-layout", name: "Editor", root: .region(region))
    let workspace = WorkspaceDefinition(
      id: "ambiguous-topology-workspace", name: "Topology", layoutID: layout.id,
      displayID: "left", displayTopologyShape: try DisplayTopologyShape(topology: topology),
      bindings: [], mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess()
    let displays = FixedDisplayTopology(topology)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchTopologyAmbiguous-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)

    XCTAssertFalse(prepared)
    XCTAssertEqual(model.statusKey, "status.workspaceTopologyAmbiguous")
    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.pendingWorkspaceRecovery?.id, workspace.id)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)

    model.selectDisplay("right")
    let recovered = await model.previewPendingWorkspaceOnSelectedDisplay()
    XCTAssertTrue(recovered)
    XCTAssertEqual(model.previewPlan?.displayID, "right")
    XCTAssertEqual(model.previewPlan?.workspaceSnapshot?.displayID, "left")
    XCTAssertFalse(model.previewPlan?.automaticReflowEligible ?? true)
    XCTAssertFalse(model.automaticReflowEnabled)
    XCTAssertNil(model.pendingWorkspaceRecovery)
    XCTAssertEqual(model.statusKey, "status.previewReady")
    let recoveryPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: recoveryPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .off)
    XCTAssertFalse(model.automaticReflowEnabled)
    let recoveryWrites = await windows.writes()
    XCTAssertTrue(recoveryWrites.isEmpty)
  }

  func testLegacyWorkspaceWithSavedAutoReflowDoesNotEnableAutomaticReflow() async throws {
    let regionID = RegionID("editor")
    let layout = LayoutDefinition(
      id: "legacy-auto-layout", name: "Legacy Auto", root: .region(regionID))
    let workspace = WorkspaceDefinition(
      id: "legacy-auto-workspace", name: "Legacy Auto", layoutID: layout.id,
      displayID: "main", bindings: [], mode: .tiling, automaticReflowEnabled: true)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let windows = DelayedWindowAccess()
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLegacyAuto-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    XCTAssertFalse(model.automaticReflowEnabled)
    XCTAssertFalse(model.previewPlan?.automaticReflowEligible ?? true)
    XCTAssertEqual(model.automaticReflowSessionState, .off)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testChangedWorkspaceTopologyCanBePreviewedAfterExplicitDisplayChoice() async throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Saved Main",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let currentTopology = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "current-main", name: "Current Main",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_660, height: 916),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_680, height: 940), scale: 2)
      ])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "changed-topology", name: "Changed", root: .region(region))
    let workspace = WorkspaceDefinition(
      id: "changed-topology-workspace", name: "Changed", layoutID: layout.id,
      displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology),
      bindings: [], mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess()
    let displays = FixedDisplayTopology(currentTopology)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchChangedTopology-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let appliedWithSavedTopology = await model.applyWorkspace(workspace)
    XCTAssertFalse(appliedWithSavedTopology)
    XCTAssertEqual(model.statusKey, "status.workspaceTopologyChanged")
    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.pendingWorkspaceRecovery?.id, workspace.id)

    model.selectDisplay("current-main")
    let recovered = await model.previewPendingWorkspaceOnSelectedDisplay()
    XCTAssertTrue(recovered)
    XCTAssertEqual(model.previewPlan?.displayID, "current-main")
    XCTAssertFalse(model.automaticReflowEnabled)
    XCTAssertFalse(model.previewPlan?.automaticReflowEligible ?? true)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testWorkspaceRecoveryWithoutDisplaysExplainsWhyPreviewIsUnavailable() async throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Saved Main",
          usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
      ])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "no-display", name: "No Display", root: .region(region))
    let workspace = WorkspaceDefinition(
      id: "no-display-workspace", name: "No Display", layoutID: layout.id,
      displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology),
      bindings: [])
    let windows = DelayedWindowAccess()
    let displays = FixedDisplayTopology(DisplayTopology(version: 2, displays: []))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchNoDisplay-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertFalse(prepared)
    XCTAssertEqual(model.statusKey, "status.workspaceNoDisplays")
    XCTAssertNil(model.previewPlan)
    XCTAssertNil(model.selectedDisplay)
    let recovered = await model.previewPendingWorkspaceOnSelectedDisplay()
    XCTAssertFalse(recovered)
    XCTAssertEqual(model.statusKey, "status.workspaceNoDisplays")
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testActiveWorkspaceKeepsExplicitRecoveryAfterAllDisplaysDisconnectAndReconnect()
    async throws
  {
    let frame = Rect2D(x: 0, y: 0, width: 1_200, height: 800)
    let originalDisplay = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: frame, fullFrame: frame, scale: 2)
    let originalTopology = DisplayTopology(version: 1, displays: [originalDisplay])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "reconnect-layout", name: "Editor", root: .region(region))
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "reconnect-session",
      windowToken: "reconnect-window")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 40, y: 50, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let workspace = WorkspaceDefinition(
      id: "reconnect-workspace", name: "Editor", layoutID: layout.id, displayID: "main",
      displayTopologyShape: try DisplayTopologyShape(topology: originalTopology),
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: reference))
      ],
      mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let displays = FixedDisplayTopology(originalTopology)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchReconnect-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.startup()
    let initialWorkspacePrepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(initialWorkspacePrepared)
    let applyPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: applyPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)

    await displays.update(DisplayTopology(version: 2, displays: []))
    let refreshedWithoutDisplays = await model.refreshWindows()
    XCTAssertTrue(refreshedWithoutDisplays)
    XCTAssertEqual(model.statusKey, "status.workspaceNoDisplays")
    XCTAssertEqual(model.pendingWorkspaceRecovery?.id, workspace.id)
    XCTAssertNil(model.selectedDisplay)
    XCTAssertFalse(model.automaticReflowEnabled)

    let repeatedEmptyTopologyRefresh = await model.refreshWindows()
    XCTAssertTrue(repeatedEmptyTopologyRefresh)
    XCTAssertEqual(model.statusKey, "status.workspaceNoDisplays")
    XCTAssertEqual(model.pendingWorkspaceRecovery?.id, workspace.id)
    XCTAssertNil(model.selectedDisplay)

    await displays.update(DisplayTopology(version: 3, displays: [originalDisplay]))
    let refreshedAfterReconnect = await model.refreshWindows()
    XCTAssertTrue(refreshedAfterReconnect)
    XCTAssertEqual(model.pendingWorkspaceRecovery?.id, workspace.id)
    XCTAssertEqual(model.selectedDisplay?.id, "main")
    XCTAssertFalse(model.automaticReflowEnabled)

    let recovered = await model.previewPendingWorkspaceOnSelectedDisplay()
    XCTAssertTrue(recovered)
    XCTAssertNil(model.pendingWorkspaceRecovery)
    XCTAssertEqual(model.previewPlan?.displayID, "main")
    XCTAssertFalse(model.previewPlan?.automaticReflowEligible ?? true)
    XCTAssertFalse(model.automaticReflowEnabled)
    let recoveryPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: recoveryPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .off)
  }

  func testActiveAutomaticWorkspaceDoesNotReflowAfterSavedTopologyChanges() async throws {
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "auto-topology-guard", name: "Editor", root: .region(region))
    let initialFrame = Rect2D(x: 0, y: 0, width: 1_200, height: 800)
    let initialDisplay = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: initialFrame, fullFrame: initialFrame, scale: 2)
    let initialTopology = DisplayTopology(version: 1, displays: [initialDisplay])
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "auto-topology-guard",
      windowToken: "editor")
    let workspace = WorkspaceDefinition(
      id: "auto-topology-guard", name: "Editor", layoutID: layout.id, displayID: "main",
      displayTopologyShape: try DisplayTopologyShape(topology: initialTopology),
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: reference))
      ],
      mode: .tiling, automaticReflowEnabled: true)
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 20, y: 30, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let displays = FixedDisplayTopology(initialTopology)
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchAutoTopologyGuard-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    let planID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: planID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    let writesBeforeTopologyChange = await windows.writes()
    XCTAssertEqual(writesBeforeTopologyChange.count, 1)
    let observerStopsBeforeTopologyChange = changes.applicationObserverStopCount

    let changedFrame = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
    await displays.update(
      DisplayTopology(
        version: 2,
        displays: [
          DisplaySnapshot(
            id: "main", name: "Main", usableFrame: changedFrame,
            fullFrame: changedFrame, scale: 2)
        ]))
    let refreshed = await model.refreshWindows()
    XCTAssertTrue(refreshed)
    XCTAssertEqual(model.automaticReflowSessionState, .off)
    XCTAssertFalse(model.automaticReflowEnabled)
    XCTAssertGreaterThan(
      changes.applicationObserverStopCount, observerStopsBeforeTopologyChange)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowCreated),
      through: changes)
    let writesAfterTopologyChange = await windows.writes()
    XCTAssertEqual(writesAfterTopologyChange.count, 1)
  }

  func testTilingWithoutSavedOptInDoesNotReflowAutomatically() async throws {
    let regionID = RegionID("editor")
    let layout = LayoutDefinition(
      id: "single-region", name: "Single Region", root: .region(regionID))
    let workspace = WorkspaceDefinition(
      id: "manual-workspace", name: "Manual Workspace", layoutID: layout.id,
      displayID: "main",
      bindings: [
        WindowBinding(regionID: regionID, rule: WindowMatchRule(bundleIdentifier: "example.editor"))
      ], mode: .tiling, automaticReflowEnabled: false)
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "manual-workspace", windowToken: "one"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchManualWorkspace-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)
    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    XCTAssertEqual(model.automaticReflowSessionState, .off)
    XCTAssertTrue(changes.refreshRequests.isEmpty)
    XCTAssertEqual(changes.allRunningApplicationRefreshCount, 0)

    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowCreated),
      through: changes)
    XCTAssertTrue(changes.refreshRequests.isEmpty)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testAutomaticReflowKeepsAppliedWindowInItsRegionWhenAnotherWindowJoins() async throws {
    let editorRegion = RegionID("editor")
    let terminalRegion = RegionID("terminal")
    let layout = LayoutDefinition(
      id: "two-regions-no-overlap", name: "Two Regions",
      root: .split(
        axis: .horizontal, ratio: 0.6, gap: 0, first: .region(editorRegion),
        second: .region(terminalRegion)))
    let workspace = WorkspaceDefinition(
      id: "automatic-no-overlap", name: "Automatic Workspace", layoutID: layout.id,
      displayID: "main", displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [
        WindowBinding(
          regionID: editorRegion, rule: WindowMatchRule(bundleIdentifier: "example.editor"))
      ], mode: .tiling, automaticReflowEnabled: true)
    let editor = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "no-overlap", windowToken: "editor"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let terminal = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.terminal", processSession: "no-overlap", windowToken: "terminal"),
      frame: Rect2D(x: 80, y: 90, width: 500, height: 400), role: "standard",
      title: "Terminal", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: editor)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchAutomaticNoOverlap-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)
    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    await windows.addSnapshot(terminal)

    let previewID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: previewID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    let writesAfterReview = await windows.writes()
    XCTAssertEqual(writesAfterReview.count, 1)
    XCTAssertEqual(writesAfterReview.first?.0, editor.reference)

    let terminalRefreshCount = changes.refreshRequestCount(for: "example.terminal")
    let listRequestsBeforeJoin = await windows.listRequests()
    changes.publish(.windowCreated, bundleIdentifier: "example.terminal")
    let didReceiveTerminalRefresh = await changes.waitForRefreshRequest(
      for: "example.terminal", count: terminalRefreshCount + 1)
    XCTAssertTrue(didReceiveTerminalRefresh)
    await waitForListRequests(windows, listRequestsBeforeJoin + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])

    let writes = await windows.writes()
    XCTAssertEqual(writes.count, 2)
    let editorFinal = try await windows.readWindow(editor.reference, timeout: .seconds(1))
    let terminalFinal = try await windows.readWindow(terminal.reference, timeout: .seconds(1))
    XCTAssertEqual(editorFinal?.frame, Rect2D(x: 0, y: 0, width: 720, height: 800))
    XCTAssertEqual(terminalFinal?.frame, Rect2D(x: 720, y: 0, width: 480, height: 800))
  }

  func testAutomaticReflowDoesNotOverwriteMoveBetweenRefreshAndPlanEnumeration() async throws {
    let regionID = RegionID("editor")
    let layout = LayoutDefinition(
      id: "automatic-move-race", name: "Editor", root: .region(regionID))
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "automatic-move-race",
      windowToken: "editor")
    let initialFrame = Rect2D(x: 20, y: 30, width: 500, height: 400)
    let manuallyMovedFrame = Rect2D(x: 640, y: 70, width: 500, height: 400)
    let window = WindowSnapshot(
      reference: reference, frame: initialFrame, role: "standard", title: "Editor",
      isResizable: true)
    let workspace = WorkspaceDefinition(
      id: "automatic-move-race", name: "Editor", layoutID: layout.id, displayID: "main",
      displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [
        WindowBinding(regionID: regionID, rule: WindowMatchRule(explicitReference: reference))
      ], mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchAutomaticMoveRace-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes, windowChangeDebounce: .zero)

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    let initialPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: initialPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    let initialWrites = await windows.writes()
    XCTAssertEqual(initialWrites.count, 1)

    // The refresh is allowed to complete with the old frame. The command-service enumeration
    // pauses immediately afterward, so the move occurs before its plan snapshot is captured.
    await windows.suspendNextList(after: 1)
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: reference.bundleIdentifier, kind: .windowCreated),
      through: changes)
    await waitUntilListIsBlocked(windows)
    await windows.replaceSnapshot(
      WindowSnapshot(
        reference: reference, frame: manuallyMovedFrame, role: "standard", title: "Editor",
        isResizable: true))
    await windows.releaseList()
    await waitForStatus(model, matching: ["status.autoReflowFinished"])

    let finalWrites = await windows.writes()
    let finalWindow = try await windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertEqual(finalWrites.count, initialWrites.count)
    XCTAssertEqual(finalWindow?.frame, manuallyMovedFrame)
    XCTAssertEqual(model.automaticReflowSessionState, .active)
  }

  func testSingleWindowSnapStaysManualDuringAutomaticWorkspaceReflow() async throws {
    let editorRegion = RegionID("editor")
    let terminalRegion = RegionID("terminal")
    let layout = LayoutDefinition(
      id: "snap-manual-override", name: "Two Regions",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(editorRegion),
        second: .region(terminalRegion)))
    let editor = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "snap-override",
        windowToken: "editor"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let terminal = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.terminal", processSession: "snap-override",
        windowToken: "terminal"),
      frame: Rect2D(x: 700, y: 70, width: 400, height: 300), role: "standard",
      title: "Terminal", isResizable: true)
    let workspace = WorkspaceDefinition(
      id: "snap-override", name: "Snap Override", layoutID: layout.id,
      displayID: "main", displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [
        WindowBinding(
          regionID: editorRegion, rule: WindowMatchRule(explicitReference: editor.reference))
      ], mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess(snapshot: editor)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapOverride-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    let initialPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: initialPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)

    await model.snapWindow(.rightHalf, reference: editor.reference, displayID: display.id)
    let manuallySnapped = try await windows.readWindow(editor.reference, timeout: .seconds(1))
    XCTAssertEqual(manuallySnapped?.frame, Rect2D(x: 600, y: 0, width: 600, height: 800))
    let terminalRefreshCount = changes.refreshRequestCount(for: terminal.reference.bundleIdentifier)
    let listRequestsBeforeTerminal = await windows.listRequests()
    await windows.addSnapshot(terminal)
    changes.publish(.windowCreated, bundleIdentifier: terminal.reference.bundleIdentifier)
    let didReceiveTerminalRefresh = await changes.waitForRefreshRequest(
      for: terminal.reference.bundleIdentifier, count: terminalRefreshCount + 1)
    XCTAssertTrue(didReceiveTerminalRefresh)
    await waitForListRequests(windows, listRequestsBeforeTerminal + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])

    let writes = await windows.writes()
    XCTAssertEqual(writes.count, 3)
    let editorFinal = try await windows.readWindow(editor.reference, timeout: .seconds(1))
    let terminalFinal = try await windows.readWindow(terminal.reference, timeout: .seconds(1))
    XCTAssertEqual(editorFinal?.frame, Rect2D(x: 600, y: 0, width: 600, height: 800))
    XCTAssertEqual(terminalFinal?.frame, Rect2D(x: 0, y: 0, width: 600, height: 800))
  }

  func testAutomaticHybridReflowLeavesUnboundWindowAtItsUserFrame() async throws {
    let editorRegion = RegionID("hybrid-editor")
    let spareRegion = RegionID("hybrid-spare")
    let layout = LayoutDefinition(
      id: "automatic-hybrid", name: "Hybrid",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(editorRegion),
        second: .region(spareRegion)))
    let editor = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "automatic-hybrid",
        windowToken: "editor"),
      frame: Rect2D(x: 760, y: 70, width: 360, height: 360), role: "standard",
      title: "Editor", isResizable: true)
    let terminal = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.terminal", processSession: "automatic-hybrid",
        windowToken: "terminal"),
      frame: Rect2D(x: 790, y: 120, width: 350, height: 320), role: "standard",
      title: "Terminal", isResizable: true)
    let workspace = WorkspaceDefinition(
      id: "automatic-hybrid", name: "Hybrid", layoutID: layout.id, displayID: "main",
      displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [
        WindowBinding(
          regionID: editorRegion, rule: WindowMatchRule(explicitReference: editor.reference))
      ], mode: .hybrid, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess(snapshot: editor)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchAutomaticHybrid-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    await windows.addSnapshot(terminal)
    let previewID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: previewID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    XCTAssertEqual(changes.refreshRequests, [editor.reference.bundleIdentifier])
    let editorWrites = await windows.writes()
    XCTAssertEqual(editorWrites.count, 1)
    XCTAssertEqual(editorWrites.first?.0, editor.reference)

    let allRefreshesBeforeOverflow = changes.allRunningApplicationRefreshCount
    let listRequestsBeforeOverflow = await windows.listRequests()
    model.processWindowChange(
      WindowChangeSignal(scope: .allApplications, kind: .windowSetChanged), through: changes)
    XCTAssertEqual(changes.allRunningApplicationRefreshCount, allRefreshesBeforeOverflow)
    XCTAssertEqual(changes.scopedBundleSets.last, Set([editor.reference.bundleIdentifier]))
    XCTAssertEqual(changes.refreshRequests.last, editor.reference.bundleIdentifier)
    await waitForListRequests(windows, listRequestsBeforeOverflow + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])
    let writesAfterOverflow = await windows.writes()
    XCTAssertEqual(writesAfterOverflow.count, 1)

    let unrelatedRefreshCount = changes.refreshRequests.count
    model.processWindowChange(
      WindowChangeSignal(bundleIdentifier: "example.unrelated", kind: .applicationLaunched),
      through: changes)
    XCTAssertEqual(changes.refreshRequests.count, unrelatedRefreshCount)
    let readsBeforeUnrelatedReconciliation = await windows.listRequests()
    model.processWindowChange(
      WindowChangeSignal(
        bundleIdentifier: "example.unrelated", kind: .windowSetChanged), through: changes)
    let readsAfterUnrelatedReconciliation = await windows.listRequests()
    XCTAssertEqual(readsAfterUnrelatedReconciliation, readsBeforeUnrelatedReconciliation)
    XCTAssertEqual(changes.refreshRequests.count, unrelatedRefreshCount)

    let listRequestsBeforeWindowJoin = await windows.listRequests()
    model.processWindowChange(
      WindowChangeSignal(
        bundleIdentifier: editor.reference.bundleIdentifier, kind: .windowCreated),
      through: changes)
    await waitForListRequests(windows, listRequestsBeforeWindowJoin + 2)
    await waitForStatus(model, matching: ["status.autoReflowFinished"])

    let writes = await windows.writes()
    XCTAssertEqual(writes.count, 1)
    let terminalFinal = try await windows.readWindow(terminal.reference, timeout: .seconds(1))
    XCTAssertEqual(terminalFinal?.frame, terminal.frame)
  }

  func testRenamingActiveWorkspaceStopsItsInvalidatedWindowObservers() async throws {
    let regionID = RegionID("renamed-editor")
    let layout = LayoutDefinition(
      id: "rename-active-workspace", name: "Editor", root: .region(regionID))
    let editor = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "rename-active-workspace",
        windowToken: "editor"),
      frame: Rect2D(x: 40, y: 50, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let workspace = WorkspaceDefinition(
      id: "rename-active-workspace", name: "Editor", layoutID: layout.id,
      displayID: "main", displayTopologyShape: try mainDisplayTopologyShape(),
      bindings: [
        WindowBinding(
          regionID: regionID, rule: WindowMatchRule(explicitReference: editor.reference))
      ], mode: .tiling, automaticReflowEnabled: true)
    let windows = DelayedWindowAccess(snapshot: editor)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestWindowChangeNotifications()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchRenameActiveWorkspace-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      windowChanges: changes)

    await model.startup()
    let prepared = await model.applyWorkspace(workspace)
    XCTAssertTrue(prepared)
    let previewID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: previewID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    XCTAssertEqual(changes.subscriberCount, 1)

    let previousStopCount = changes.applicationObserverStopCount
    await model.saveWorkspace(named: "Renamed editor")

    XCTAssertEqual(model.automaticReflowSessionState, .waitingForApply)
    XCTAssertEqual(changes.subscriberCount, 0)
    XCTAssertEqual(changes.applicationObserverStopCount, previousStopCount + 1)
    let refreshCount = changes.refreshRequests.count
    changes.publish(.windowCreated, bundleIdentifier: editor.reference.bundleIdentifier)
    XCTAssertEqual(changes.refreshRequests.count, refreshCount)
  }

  func testLayoutTransferActionsExportAndImportValidatedCopies() async throws {
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "layout-transfer", windowToken: "one"),
      frame: Rect2D(x: 10, y: 20, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLayoutTransfer-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    let sourceID = model.layout.id
    model.updateRatio(0.7)
    let unsavedRoot = model.layout.root

    let exportedData = await model.exportLayoutData()
    let data = try XCTUnwrap(exportedData)
    XCTAssertEqual(model.statusKey, "status.layoutReadyToExport")
    model.completeLayoutExport()
    XCTAssertEqual(model.statusKey, "status.layoutExported")

    let imported = await model.importLayoutData(data)
    XCTAssertTrue(imported)
    XCTAssertNotEqual(model.layout.id, sourceID)
    let importedID = model.layout.id
    XCTAssertTrue(model.layouts.contains(where: { $0.id == importedID }))
    XCTAssertEqual(model.layout.root, unsavedRoot)
    XCTAssertEqual(model.statusKey, "status.layoutImported")

    let invalidImport = await model.importLayoutData(Data("not JSON".utf8))
    XCTAssertFalse(invalidImport)
    XCTAssertEqual(model.statusKey, "status.layoutImportMalformed")
    XCTAssertEqual(model.layout.id, importedID)
  }

  func testLayoutTransferFileImportRejectsNonRegularAndOversizedInputs() async throws {
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "layout-transfer-file",
        windowToken: "one"),
      frame: Rect2D(x: 10, y: 20, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchLayoutTransferFile-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    let maybeExportedData = await model.exportLayoutData()
    let exportedData = try XCTUnwrap(maybeExportedData)
    let validURL = directory.appendingPathComponent("layout.json")
    try exportedData.write(to: validURL)

    await LayoutTransferFileImport.importLayout(from: validURL, into: model)
    XCTAssertEqual(model.statusKey, "status.layoutImported")
    let importedID = model.layout.id
    XCTAssertNotEqual(importedID, LayoutDefinition.developerWorkspace.id)

    let oversizedURL = directory.appendingPathComponent("oversized.json")
    try Data(repeating: 0x20, count: 1_048_577)
      .write(to: oversizedURL)
    await LayoutTransferFileImport.importLayout(from: oversizedURL, into: model)
    XCTAssertEqual(model.statusKey, "status.layoutImportTooLarge")
    XCTAssertEqual(model.layout.id, importedID)

    let symlinkURL = directory.appendingPathComponent("linked.json")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validURL)
    await LayoutTransferFileImport.importLayout(from: symlinkURL, into: model)
    XCTAssertEqual(model.statusKey, "status.layoutImportFileError")
    XCTAssertEqual(model.layout.id, importedID)

    let directoryURL = directory.appendingPathComponent("not-a-file", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
    await LayoutTransferFileImport.importLayout(from: directoryURL, into: model)
    XCTAssertEqual(model.statusKey, "status.layoutImportFileError")
    XCTAssertEqual(model.layout.id, importedID)
  }

  func testCancelledLayoutTransferDoesNotReplaceCurrentLayout() async throws {
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchLayoutImportCancelled-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [display])),
      store: store, permission: GrantedAccessibility(),
      layoutTransferFiles: CancelledLayoutTransferFile())
    await model.load()
    model.selectLayout(LayoutPresets.halfAndHalf)
    let originalLayout = model.layout

    let imported = await model.importLayoutFile(at: URL(fileURLWithPath: "/virtual/layout.json"))

    XCTAssertFalse(imported)
    XCTAssertEqual(model.layout, originalLayout)
    XCTAssertEqual(model.statusKey, "status.layoutImportCancelled")
    XCTAssertFalse(model.isBusy)
  }

  func testLayoutFileImportReservesOperationBeforeAwaitingFileRead() async throws {
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "layout-import-busy",
        windowToken: "one"),
      frame: Rect2D(x: 10, y: 20, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLayoutImportBusy-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let catalog = LayoutWorkspaceUseCases(store: store)
    _ = try await catalog.loadCatalog()
    let layoutData = try await catalog.exportLayout(id: LayoutDefinition.developerWorkspace.id)
    let fileReader = SuspendedLayoutTransferFile(data: layoutData)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      layoutTransferFiles: fileReader)
    await model.load()

    let importTask = Task {
      await model.importLayoutFile(at: URL(fileURLWithPath: "/virtual/layout.json"))
    }
    let didStartRead = await fileReader.waitUntilReadStarts()
    XCTAssertTrue(didStartRead)
    XCTAssertTrue(model.isBusy)
    let refreshResult = await model.refreshWindows()
    XCTAssertFalse(refreshResult)
    await fileReader.releaseRead()

    let importResult = await importTask.value
    XCTAssertTrue(importResult)
    XCTAssertEqual(model.statusKey, "status.layoutImported")
    XCTAssertFalse(model.isBusy)
  }

  func testExampleLayoutSelectionIsBlockedWhileLayoutImportIsBusy() async throws {
    let windows = DelayedWindowAccess()
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchExampleLayoutBusy-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let catalog = LayoutWorkspaceUseCases(store: store)
    _ = try await catalog.loadCatalog()
    let layoutData = try await catalog.exportLayout(id: LayoutDefinition.developerWorkspace.id)
    let fileReader = SuspendedLayoutTransferFile(data: layoutData)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      layoutTransferFiles: fileReader)
    await model.load()
    model.selectLayout(LayoutPresets.halfAndHalf)
    let originalLayoutID = model.layout.id

    let importTask = Task {
      await model.importLayoutFile(at: URL(fileURLWithPath: "/virtual/layout.json"))
    }
    let didStartRead = await fileReader.waitUntilReadStarts()
    XCTAssertTrue(didStartRead)
    XCTAssertTrue(model.isBusy)

    model.selectExampleLayout()
    XCTAssertEqual(model.layout.id, originalLayoutID)

    await fileReader.releaseRead()
    let imported = await importTask.value
    XCTAssertTrue(imported)
  }

  func testExampleLayoutDetachesDraftFromSelectedWorkspaceBeforeSaving() async throws {
    let reference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "example-detach",
      windowToken: "editor")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 20, y: 30, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchExampleDetach-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let layout = LayoutPresets.halfAndHalf
    let savedWorkspace = WorkspaceDefinition(
      id: "saved-editor-work", name: "Saved editor work", layoutID: layout.id,
      displayID: display.id,
      bindings: [
        WindowBinding(
          regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: reference))
      ])
    try await store.saveLayout(layout)
    try await store.saveWorkspace(savedWorkspace)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.load()
    let workspacePrepared = await model.applyWorkspace(savedWorkspace)
    XCTAssertTrue(workspacePrepared)
    XCTAssertEqual(model.selectedWorkspaceID, savedWorkspace.id)
    XCTAssertEqual(model.currentBindings.count, 1)

    model.selectExampleLayout()

    XCTAssertNil(model.selectedWorkspaceID)
    XCTAssertTrue(model.currentBindings.isEmpty)
    XCTAssertEqual(model.layout.id, LayoutDefinition.developerWorkspace.id)
    await model.saveWorkspace(named: "Developer sample draft")

    let persisted = try await store.allWorkspaces()
    XCTAssertEqual(persisted.first(where: { $0.id == savedWorkspace.id }), savedWorkspace)
    XCTAssertEqual(persisted.count, 2)
    XCTAssertNotEqual(model.selectedWorkspaceID, savedWorkspace.id)
  }

  func testKeyboardControlChangesAreIgnoredWhileLayoutImportIsBusy() async throws {
    let windows = DelayedWindowAccess()
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchKeyboardBusy-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let catalog = LayoutWorkspaceUseCases(store: store)
    _ = try await catalog.loadCatalog()
    let layoutData = try await catalog.exportLayout(id: LayoutDefinition.developerWorkspace.id)
    let fileReader = SuspendedLayoutTransferFile(data: layoutData)
    let pointerEvents = TestSnapDragPointerEvents(authorization: .granted)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      layoutTransferFiles: fileReader, pointerEvents: pointerEvents)
    await model.load()
    model.enableSnapDragKeyboardControls()
    XCTAssertTrue(model.isSnapDragKeyboardControlEnabled)
    let startsBeforeBusy = pointerEvents.startCount
    let stopsBeforeBusy = pointerEvents.stopCount
    let requestsBeforeBusy = pointerEvents.authorizationRequestCount

    let importTask = Task {
      await model.importLayoutFile(at: URL(fileURLWithPath: "/virtual/layout.json"))
    }
    let didStartRead = await fileReader.waitUntilReadStarts()
    XCTAssertTrue(didStartRead)
    XCTAssertTrue(model.isBusy)

    model.disableSnapDragKeyboardControls()
    model.enableSnapDragKeyboardControls()

    XCTAssertTrue(model.isSnapDragKeyboardControlEnabled)
    XCTAssertTrue(pointerEvents.keyboardObservationEnabled)
    XCTAssertEqual(pointerEvents.startCount, startsBeforeBusy)
    XCTAssertEqual(pointerEvents.stopCount, stopsBeforeBusy)
    XCTAssertEqual(pointerEvents.authorizationRequestCount, requestsBeforeBusy)
    await fileReader.releaseRead()
    let importResult = await importTask.value
    XCTAssertTrue(importResult)
  }

  func testGenericSplitMergeAndLayoutHistoryWorkForDeveloperPreset() async {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "edit-tree-test",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchTreeEditTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    XCTAssertTrue(model.showsDeveloperRatioControls)
    model.splitSelectedRegion(axis: .vertical)
    XCTAssertEqual(model.layout.regionIDs.count, 4)
    XCTAssertEqual(model.selectedRegionID, RegionID("area-1"))
    XCTAssertFalse(model.showsDeveloperRatioControls)
    XCTAssertTrue(model.canMergeSelectedRegion)

    model.mergeSelectedRegion()
    XCTAssertEqual(model.layout.regionIDs, LayoutDefinition.developerWorkspace.regionIDs)
    XCTAssertTrue(model.showsDeveloperRatioControls)
    model.undoLayoutEdit()
    XCTAssertEqual(model.layout.regionIDs.count, 4)
    model.redoLayoutEdit()
    XCTAssertEqual(model.layout.regionIDs, LayoutDefinition.developerWorkspace.regionIDs)
    XCTAssertTrue(model.canUndoLayoutEdit)
    XCTAssertFalse(model.canRedoLayoutEdit)
  }

  func testSplitGapEditorSupportsUndoAndRedo() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSplitGap-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [])),
      store: store, permission: GrantedAccessibility())
    await model.load()
    XCTAssertEqual(model.selectedSplitGap, 0)

    model.setLayoutEditInteraction(true)
    model.updateSplitGap(at: [], value: 18)
    model.setLayoutEditInteraction(false)
    XCTAssertEqual(model.selectedSplitGap, 18)
    XCTAssertTrue(model.canUndoLayoutEdit)

    model.undoLayoutEdit()
    XCTAssertEqual(model.selectedSplitGap, 0)
    model.redoLayoutEdit()
    XCTAssertEqual(model.selectedSplitGap, 18)
  }

  func testSplitGapEditorClampsAgainstNestedParentExtentAndRemainsSavable() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchNestedSplitGap-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let narrowLayout = LayoutDefinition(
      id: "nested-gap", name: "Nested gap",
      root: .split(
        axis: .horizontal, ratio: 0.98, gap: 0,
        first: .region(RegionID("wide")),
        second: .split(
          axis: .horizontal, ratio: 0.5, gap: 0,
          first: .region(RegionID("narrow-left")),
          second: .region(RegionID("narrow-right")))))
    let model = makeModel(
      windows: DelayedWindowAccess(),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [])),
      store: store, permission: GrantedAccessibility())
    await model.load()
    model.selectLayout(narrowLayout)
    model.selectedRegionID = RegionID("narrow-left")

    model.updateSplitGap(at: [true], value: 80)

    XCTAssertEqual(model.selectedSplitGap ?? -1, 27.8, accuracy: 0.000_001)
    XCTAssertNoThrow(
      try LayoutResolver.resolve(
        model.layout, in: Rect2D(x: 0, y: 0, width: 1_440, height: 900)))
    try await store.saveLayout(model.layout)
  }

  func testSplitGapEditorUsesWideDisplayBoundsForDeepNest() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchWideNestedSplitGap-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let bounds = Rect2D(x: -1_920, y: 0, width: 3_840, height: 2_160)
    let display = DisplaySnapshot(
      id: "wide", name: "Wide display", usableFrame: bounds, fullFrame: bounds, scale: 2)
    let model = makeModel(
      windows: DelayedWindowAccess(),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [display])),
      store: store, permission: GrantedAccessibility())
    let layout = LayoutDefinition(
      id: "wide-display-nested-gap", name: "Wide display nested gap",
      root: .split(
        axis: .horizontal, ratio: 0.05, gap: 0,
        first: .split(
          axis: .horizontal, ratio: 0.5, gap: 0,
          first: .region(RegionID("nested-left")),
          second: .region(RegionID("nested-right"))),
        second: .region(RegionID("wide-right"))))
    await model.startup()
    model.selectLayout(layout)
    model.selectedRegionID = RegionID("nested-left")

    model.updateSplitGap(at: [false], value: 80)

    XCTAssertEqual(model.selectedSplitGap ?? -1, 80, accuracy: 0.000_001)
    XCTAssertNoThrow(try LayoutResolver.resolve(model.layout, in: bounds))
    try await store.saveLayout(model.layout)
  }

  func testDuplicateCurrentLayoutUsesNewIdentityAndKeepsBindings() async throws {
    let reference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "duplicate-layout",
      windowToken: "editor")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 20, y: 30, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchDuplicateLayout-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(snapshot: window),
      displays: FixedDisplayTopology(DisplayTopology(version: 1, displays: [])),
      store: store, permission: GrantedAccessibility())
    await model.load()
    model.bind(window, to: RegionID("editor"))
    let original = model.layout

    let duplicated = await model.duplicateCurrentLayout(named: "Developer sample copy")

    XCTAssertTrue(duplicated)
    XCTAssertNotEqual(model.layout.id, original.id)
    XCTAssertEqual(model.layout.root, original.root)
    XCTAssertEqual(model.currentBindings.count, 1)
    let saved = try await store.allLayouts()
    XCTAssertTrue(saved.contains(where: { $0.id == original.id }))
    XCTAssertTrue(saved.contains(where: { $0.id == model.layout.id }))
  }

  func testApplyAfterSingleWindowSnapReplacesUndoContinuation() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "undo-sequence",
      windowToken: "window-1")
    let initialSnapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 110, y: 90, width: 520, height: 430),
      role: "standard", title: "Editor\u{202E}\n", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: initialSnapshot)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchUndoSequence-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    XCTAssertFalse(model.canUndoWindowOperation)
    await model.refreshWindows()
    model.bind(initialSnapshot, to: model.selectedRegionID)
    XCTAssertEqual(model.statusDetail, "Editor\\u{202E}\\u{000A}")
    await model.snapSelectedWindow(.leftHalf)
    XCTAssertTrue(model.canUndoWindowOperation)
    let snapRecovery = try XCTUnwrap(model.undoRecoveryRecord)
    await model.snapSelectedWindow(.leftHalf)
    XCTAssertEqual(model.undoRecoveryRecord?.id, snapRecovery.id)

    model.selectLayout(LayoutPresets.thirds)
    model.bind(initialSnapshot, to: RegionID("left"))
    await model.preparePreview()
    let previewID = try XCTUnwrap(model.previewPlan?.id)
    let writesBeforeUnacknowledgedApply = await windows.writes()
    await model.applyPreview()
    XCTAssertEqual(model.statusKey, "status.previewReviewRequired")
    let writesAfterUnacknowledgedApply = await windows.writes()
    XCTAssertEqual(writesAfterUnacknowledgedApply.count, writesBeforeUnacknowledgedApply.count)
    XCTAssertNotNil(model.previewPlan)
    model.setPreviewReviewAcknowledged(true, for: previewID)
    XCTAssertTrue(model.isPreviewReviewAcknowledged)
    await model.applyPreview()
    XCTAssertFalse(model.isPreviewReviewAcknowledged)

    let layoutRecovery = try XCTUnwrap(model.undoRecoveryRecord)
    XCTAssertNotEqual(layoutRecovery.id, snapRecovery.id)
    XCTAssertEqual(layoutRecovery.operationID, model.commitResult?.operationID)
    XCTAssertNotNil(model.commitResult)
    model.updateSplitRatio(at: [], value: 0.6)
    XCTAssertNil(model.commitResult)
    XCTAssertNotNil(model.undoRecoveryRecord)
    await model.undo()

    XCTAssertEqual(model.statusKey, "status.undoFinished")
    XCTAssertNil(model.undoRecoveryRecord)
    XCTAssertFalse(model.canUndoWindowOperation)
    let restored = try await windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertEqual(
      restored?.frame, Rect2D(x: 0, y: 0, width: 600, height: 800))
  }

  func testSnapWithCapturedTargetDoesNotFollowLaterCanvasSelection() async throws {
    let first = WindowSnapshot(
      reference: PaneSketchDomain.WindowRef(
        bundleIdentifier: "example.editor", processSession: "snap-capture",
        windowToken: "window-first"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "First", isResizable: true)
    let second = WindowSnapshot(
      reference: PaneSketchDomain.WindowRef(
        bundleIdentifier: "example.editor", processSession: "snap-capture",
        windowToken: "window-second"),
      frame: Rect2D(x: 620, y: 30, width: 500, height: 400), role: "standard",
      title: "Second", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: [first, second])
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 4, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapCapture-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.load()
    await model.refreshWindows()
    model.bind(first, to: RegionID("editor"))
    model.bind(second, to: RegionID("editor"))
    XCTAssertEqual(model.selectedWindowReference, second.reference)

    await model.snapWindow(
      .rightHalf, reference: first.reference, displayID: display.id,
      expectedTopologyVersion: 4)

    let writes = await windows.writes()
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes.first?.0, first.reference)
    XCTAssertEqual(writes.first?.1, Rect2D(x: 600, y: 0, width: 600, height: 800))
    let secondAfter = try await windows.readWindow(second.reference, timeout: .seconds(1))
    XCTAssertEqual(secondAfter?.frame, second.frame)
  }

  func testSingleWindowSnapReportsWhenTargetBecomesUnadjustableBeforeConfirmation() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "snap-skipped",
      windowToken: "window-1")
    let initial = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: initial)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapSkipped-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.load()
    await model.refreshWindows()
    model.bind(initial, to: model.selectedRegionID)
    var changed = initial
    changed.isResizable = false
    await windows.replaceSnapshot(changed)

    await model.snapWindow(
      .leftHalf, reference: reference, displayID: display.id, expectedTopologyVersion: 1)

    XCTAssertEqual(model.statusKey, "status.snapSkipped")
    XCTAssertEqual(model.statusDetail, "window-not-adjustable")
    XCTAssertEqual(
      model.commitResult?.items,
      [.skipped(RegionID("window"), reason: "window-not-adjustable")])
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testSingleWindowSnapRefreshesPermissionAfterRevocationDuringCommit() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "snap-revoked",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let permission = MutableAccessibility(state: .granted)
    let windows = RevokingWindowAccess(snapshot: snapshot, permission: permission)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapRevoked-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    await model.load()
    await model.refreshWindows()
    model.bind(snapshot, to: model.selectedRegionID)
    let snapOperation = Task {
      await model.snapWindow(
        .leftHalf, reference: reference, displayID: display.id, expectedTopologyVersion: 1)
    }
    await waitUntilWriteIsBlocked(windows)
    await model.refreshPermission()
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    await windows.releaseBlockedWrite()
    await snapOperation.value

    XCTAssertEqual(model.authorization, AccessibilityAuthorizationState.notGranted)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testWindowRefreshReportsPermissionRevocationDuringAccessibilityEnumeration() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "refresh-revoked",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let permission = MutableAccessibility(state: .granted)
    let windows = RevokingWindowAccess(
      snapshot: snapshot, permission: permission, revokeDuringList: true)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRefreshRevoked-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    await model.load()
    let refreshed = await model.refreshWindows()

    XCTAssertFalse(refreshed)
    XCTAssertEqual(model.authorization, AccessibilityAuthorizationState.notGranted)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
  }

  func testPauseAndResumeClearWindowCountStatusDetail() async {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "pause-test",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchPauseTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.refreshWindows()
    XCTAssertEqual(model.statusDetail, "1")
    model.togglePaused()
    XCTAssertTrue(model.isPaused)
    XCTAssertEqual(model.statusKey, "status.paused")
    XCTAssertEqual(model.statusDetail, "")
    model.togglePaused()
    XCTAssertFalse(model.isPaused)
    XCTAssertEqual(model.statusDetail, "")
  }

  func testLayoutChangeWhilePreviewIsWaitingCannotRepublishStalePlan() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "test-session",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 50, y: 40, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: snapshot)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(
      DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchModelTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let commands = WindowCommandService(
      windows: windows, displays: displays, configuration: store,
      mutationLock: UnlockedWindowMutationPort())
    let model = LayoutEditorModel(
      commands: commands, windowAccess: windows, displays: displays,
      catalog: LayoutWorkspaceUseCases(store: store), permission: GrantedAccessibility())

    await model.load()
    await model.refreshWindows()
    await windows.suspendNextList(after: 1)
    let previewTask = Task.detached { await model.preparePreview() }
    await waitUntilListIsBlocked(windows)

    model.selectLayout(LayoutPresets.halfAndHalf)
    await windows.releaseList()
    await previewTask.value

    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.layout.id, LayoutPresets.halfAndHalf.id)
  }

  func testTwoNamedWorkspacesForSameLayoutRemainSeparate() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "test-session",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchWorkspaceTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    await model.refreshWindows()
    model.workspaceName = "Morning"
    await model.saveWorkspace()
    model.startNewWorkspace(named: "Workspace 2")
    model.workspaceName = "Morning"
    await model.saveWorkspace()

    let workspaces = try await store.allWorkspaces()
    XCTAssertEqual(Set(workspaces.map(\.name)), ["Morning"])
    XCTAssertEqual(Set(workspaces.map(\.id)).count, 2)

    let literalDefaultName = WorkspaceDefinition(
      id: "literal-default-name", name: LayoutEditorModel.defaultWorkspaceName,
      layoutID: model.layout.id, displayID: display.id, bindings: [])
    try await store.saveWorkspace(literalDefaultName)
    await model.applyWorkspace(literalDefaultName)
    XCTAssertFalse(model.isUsingDefaultWorkspaceName)
    XCTAssertEqual(model.workspaceName, LayoutEditorModel.defaultWorkspaceName)
    await model.saveWorkspace(named: model.workspaceName)
    let savedAgain = try await store.allWorkspaces().first { $0.id == literalDefaultName.id }
    XCTAssertEqual(savedAgain?.name, LayoutEditorModel.defaultWorkspaceName)

  }

  func testResolvedWorkspaceWindowChoicePersistsSafeTitleRule() async throws {
    let first = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "first", windowToken: "first-window"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Project Alpha", isResizable: true)
    let second = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "second", windowToken: "second-window"),
      frame: Rect2D(x: 540, y: 30, width: 500, height: 400), role: "standard",
      title: "Project Beta", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: [first, second])
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchWorkspaceWindowRule-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let layout = LayoutPresets.halfAndHalf
    let workspace = WorkspaceDefinition(
      id: "editor-work", name: "Editor Work", layoutID: layout.id, displayID: display.id,
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(bundleIdentifier: "example.editor", role: "standard"))
      ])
    try await store.saveLayout(layout)
    try await store.saveWorkspace(workspace)
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    await model.applyWorkspace(workspace)
    model.selectedRegionID = RegionID("left")
    XCTAssertNil(model.selectedWindowReference)
    XCTAssertEqual(
      model.currentBindings.first?.rule.bundleIdentifier, "example.editor")
    let unresolved = try XCTUnwrap(
      model.previewPlan?.entries.first { $0.regionID == RegionID("left") })
    XCTAssertEqual(unresolved.status, .needsSelection)
    XCTAssertEqual(unresolved.candidates.count, 2)

    XCTAssertTrue(
      model.reassignBinding(from: RegionID("left"), to: RegionID("right")))
    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.currentBindings.map(\.regionID), [RegionID("right")])
    XCTAssertEqual(
      model.currentBindings.first?.rule.bundleIdentifier, "example.editor")

    await model.chooseCandidate(second.reference, for: RegionID("right"))
    let resolved = try XCTUnwrap(
      model.previewPlan?.entries.first { $0.regionID == RegionID("right") })
    XCTAssertEqual(resolved.status, .pending)
    await model.saveWorkspace()

    let persistedWorkspaces = try await store.allWorkspaces()
    let persistedBinding = try XCTUnwrap(
      persistedWorkspaces.first { $0.id == workspace.id }?.bindings.first)
    XCTAssertEqual(persistedBinding.regionID, RegionID("right"))
    let persisted = persistedBinding.rule
    XCTAssertNil(persisted.explicitReference)
    XCTAssertEqual(persisted.titleEquals, "Project Beta")
  }

  func testWorkspaceModeAndExclusionsPersistRestoreAndInvalidateAReadyPreview() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "mode-test", windowToken: "window")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 20, y: 30, width: 500, height: 400),
      role: "standard", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2
    )
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchWorkspaceMode-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    await model.refreshWindows()
    model.bind(window, to: RegionID("editor"))
    await model.preparePreview()
    XCTAssertNotNil(model.previewPlan)

    model.toggleWorkspaceExclusion(for: window)
    XCTAssertTrue(model.isExcludedFromWorkspace(window))
    XCTAssertNil(model.previewPlan)
    await model.preparePreview()
    XCTAssertEqual(model.previewPlan?.entries.first?.reasonCode, "workspace-excluded")
    model.toggleWorkspaceExclusion(for: window)
    XCTAssertFalse(model.isExcludedFromWorkspace(window))
    XCTAssertNil(model.previewPlan)
    model.toggleWorkspaceExclusion(for: window)
    await model.preparePreview()
    XCTAssertNotNil(model.previewPlan)

    model.workspaceMode = .hybrid
    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.statusKey, "status.modeChanged")
    await model.saveWorkspace(named: "Hybrid")
    let workspaces = try await store.allWorkspaces()
    let saved = try XCTUnwrap(workspaces.first)
    XCTAssertEqual(saved.mode, .hybrid)
    XCTAssertEqual(saved.exclusionRules.count, 1)

    let restoredModel = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await restoredModel.load()
    await restoredModel.applyWorkspace(saved)
    XCTAssertEqual(restoredModel.workspaceMode, .hybrid)
    XCTAssertEqual(restoredModel.exclusionRules, saved.exclusionRules)
    XCTAssertEqual(restoredModel.previewPlan?.entries.first?.status, .skipped)
    XCTAssertEqual(restoredModel.previewPlan?.entries.first?.reasonCode, "workspace-excluded")
  }

  func testWorkspaceExclusionCandidatesMergeWindowsWithTheSameMatchingRule() async throws {
    let first = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "exclusion-test",
        windowToken: "first"),
      frame: Rect2D(x: 20, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let second = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "exclusion-test",
        windowToken: "second"),
      frame: Rect2D(x: 540, y: 30, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: [second, first])
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchExclusionRules-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    await model.refreshWindows()

    let candidates = model.workspaceExclusionCandidates
    XCTAssertEqual(candidates.count, 1)
    let rule = try XCTUnwrap(candidates.first)
    model.toggleWorkspaceExclusion(rule)
    XCTAssertTrue(model.isExcludedFromWorkspace(first))
    XCTAssertTrue(model.isExcludedFromWorkspace(second))
    model.removeWorkspaceExclusion(rule)
    XCTAssertFalse(model.isExcludedFromWorkspace(first))
    XCTAssertFalse(model.isExcludedFromWorkspace(second))
  }

  func testChangingMainRatioPreservesSecondaryRatioWhenSaved() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "ratio-test",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 0, y: 0, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRatioTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    model.updateSecondaryRatio(0.62)
    model.updateRatio(0.68)
    await model.saveLayout()

    let layouts = try await store.allLayouts()
    let saved = try XCTUnwrap(layouts.first { $0.id == LayoutDefinition.developerWorkspace.id })
    guard case .split(_, _, _, _, let right) = saved.root,
      case .split(_, let secondaryRatio, _, _, _) = right
    else {
      XCTFail("Expected the developer layout to retain its nested split")
      return
    }
    XCTAssertEqual(secondaryRatio, 0.62, accuracy: 0.000_001)
  }

  func testReadyPreviewIsExplicitlyInvalidatedWhenLayoutChanges() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "preview-state",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchPreviewState-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await model.load()
    await model.refreshWindows()
    await model.preparePreview()
    XCTAssertNotNil(model.previewPlan)
    let originalPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: originalPlanID)
    XCTAssertTrue(model.isPreviewReviewAcknowledged)
    model.selectLayout(LayoutPresets.halfAndHalf)
    XCTAssertNil(model.previewPlan)
    XCTAssertFalse(model.isPreviewReviewAcknowledged)
    model.setPreviewReviewAcknowledged(true, for: originalPlanID)
    XCTAssertFalse(model.isPreviewReviewAcknowledged)
    XCTAssertEqual(model.statusKey, "status.previewInvalidated")
  }

  func testSavedDeveloperRatiosReloadIntoTheLayoutUsedForPreview() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "ratio-reload",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 0, y: 0, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRatioReload-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("config.json")
    let store = FileConfigurationStore(fileURL: url)
    let firstModel = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: GrantedAccessibility())

    await firstModel.load()
    firstModel.updateSecondaryRatio(0.63)
    firstModel.updateRatio(0.67)
    await firstModel.saveLayout()

    let reloadedStore = FileConfigurationStore(fileURL: url)
    let reloadedModel = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: reloadedStore,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays,
      catalog: LayoutWorkspaceUseCases(store: reloadedStore), permission: GrantedAccessibility())
    await reloadedModel.load()
    XCTAssertEqual(reloadedModel.mainRatio, 0.67, accuracy: 0.000_001)
    XCTAssertEqual(reloadedModel.secondaryRatio, 0.63, accuracy: 0.000_001)
    XCTAssertEqual(reloadedModel.developerSplitGaps.main, 0)
    XCTAssertEqual(reloadedModel.developerSplitGaps.secondary, 0)

    let expected = try LayoutResolver.resolve(reloadedModel.layout, in: display.usableFrame)
    await reloadedModel.refreshWindows()
    await reloadedModel.preparePreview()
    XCTAssertEqual(reloadedModel.previewPlan?.entries.map(\.targetFrame), expected.map(\.frame))
  }

  func testPermissionRequestRefreshAndRevocationUpdateWindowSnapshotsSafely() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "permission-model",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 40, y: 50, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: snapshot)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let permission = MutableAccessibility(state: .notGranted, requestedState: .granted)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchPermissionModel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    await model.load()
    XCTAssertEqual(model.authorization, .notGranted)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    await model.requestPermission()
    XCTAssertEqual(model.authorization, .granted)
    XCTAssertEqual(model.windows.map(\.reference), [reference])
    XCTAssertEqual(model.selectedDisplay?.id, "main")

    model.bind(snapshot, to: model.selectedRegionID)
    await model.preparePreview()
    XCTAssertNotNil(model.previewPlan)
    await permission.setState(.notGranted)
    await model.refreshPermission()
    XCTAssertEqual(model.authorization, .notGranted)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
    XCTAssertNil(model.previewPlan)
    await model.snapSelectedWindow(.leftHalf)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)

    await permission.setState(.granted)
    await model.refreshPermission()
    XCTAssertEqual(model.authorization, .granted)
    XCTAssertEqual(model.windows.map(\.reference), [reference])
  }

  func testFailedWindowRefreshClearsStaleSnapshotsAndTopology() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "refresh-failure",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRefreshFailure-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    let initialRefresh = await model.refreshWindows()
    XCTAssertTrue(initialRefresh)
    XCTAssertEqual(model.windows.count, 1)
    await windows.failNextList()
    let failedRefresh = await model.refreshWindows()
    XCTAssertFalse(failedRefresh)
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
    XCTAssertEqual(model.statusKey, "status.windowDiscoveryError")
    XCTAssertEqual(model.statusDetail, "operation-failed")
  }

  func testWindowRefreshReportsAnExplicitTimeoutReason() async throws {
    let window = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "refresh-timeout",
        windowToken: "window-1"),
      frame: Rect2D(x: 10, y: 20, width: 400, height: 300), role: "standard",
      isResizable: true)
    let windows = DelayedWindowAccess(snapshot: window)
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRefreshTimeout-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    await windows.timeoutNextList()

    let didRefresh = await model.refreshWindows()
    XCTAssertFalse(didRefresh)
    XCTAssertEqual(model.statusKey, "status.windowDiscoveryError")
    XCTAssertEqual(model.statusDetail, "timeout")
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
  }

  func testWindowRefreshHidesEverySnapshotWithADuplicateReference() async throws {
    let repeated = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "duplicate-refresh",
      windowToken: "same-window")
    let duplicatedSnapshots = [
      WindowSnapshot(
        reference: repeated, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", title: "Visible", isResizable: true),
      WindowSnapshot(
        reference: repeated, frame: Rect2D(x: 700, y: 80, width: 300, height: 220),
        role: "standard", title: "Conflicting", isResizable: true, isVisible: false),
    ]
    let safe = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.terminal", processSession: "safe-refresh", windowToken: "one"),
      frame: Rect2D(x: 600, y: 20, width: 500, height: 400), role: "standard",
      title: "Terminal", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: duplicatedSnapshots + [safe])
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchDuplicateRefresh-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    let didRefresh = await model.refreshWindows()
    XCTAssertTrue(didRefresh)

    XCTAssertEqual(model.windows.map(\.reference), [safe.reference])
    XCTAssertEqual(model.ambiguousWindowReferenceCount, 1)
  }

  func testPermissionPreflightRevocationClearsPreviousAmbiguousWindowCount() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "permission-ambiguity",
      windowToken: "duplicate")
    let duplicate = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: [duplicate, duplicate])
    let display = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800),
      scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchRevokedAmbiguity-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let permission = MutableAccessibility(state: .granted)
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    let initialRefresh = await model.refreshWindows()
    XCTAssertTrue(initialRefresh)
    XCTAssertEqual(model.ambiguousWindowReferenceCount, 1)

    await permission.setState(.notGranted)
    let revokedRefresh = await model.refreshWindows()
    XCTAssertFalse(revokedRefresh)
    XCTAssertEqual(model.authorization, .notGranted)
    XCTAssertEqual(model.ambiguousWindowReferenceCount, 0)
  }

  func testWindowRefreshReservesBusyStateBeforePermissionAwaitAndRunsSingleFlight() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "refresh-single-flight",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", title: "Editor", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchRefreshSingleFlight-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    await windows.suspendNextList()

    let firstRefresh = Task { await model.refreshWindows() }
    await waitUntilListIsBlocked(windows)
    XCTAssertTrue(model.isBusy)
    let secondRefresh = await model.refreshWindows()
    let requestCount = await windows.listRequests()
    XCTAssertFalse(secondRefresh)
    XCTAssertEqual(requestCount, 1)
    await windows.releaseList()

    let firstResult = await firstRefresh.value
    XCTAssertTrue(firstResult)
    XCTAssertFalse(model.isBusy)
    XCTAssertEqual(model.windows.map(\.reference), [reference])
  }

  func testWindowRefreshReservesBusyStateWhileFirstPermissionQueryIsSuspended() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "permission-single-flight",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let permission = SuspendedAccessibility()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchPermissionSingleFlight-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    let firstRefresh = Task { await model.refreshWindows() }
    let didBlockPermission = await permission.waitUntilFirstCallIsBlocked()
    XCTAssertTrue(didBlockPermission)
    XCTAssertTrue(model.isBusy)

    let secondRefresh = await model.refreshWindows()
    let permissionCalls = await permission.currentStateCalls()
    let windowCalls = await windows.listRequests()
    XCTAssertFalse(secondRefresh)
    XCTAssertEqual(permissionCalls, 1)
    XCTAssertEqual(windowCalls, 0)

    await permission.releaseFirstCall()
    let firstResult = await firstRefresh.value
    let windowCallsAfterRelease = await windows.listRequests()
    XCTAssertTrue(firstResult)
    XCTAssertEqual(windowCallsAfterRelease, 1)
    XCTAssertFalse(model.isBusy)
  }

  func testSelectedDisplayFallsBackWhenItsDisplayIsDisconnected() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchDisplayDisconnect-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let main = DisplaySnapshot(
      id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_000, height: 700),
      scale: 2)
    let external = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: -1_000, y: 0, width: 1_000, height: 700), scale: 1)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [main, external]))
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: DelayedWindowAccess(snapshots: []), displays: displays, store: store,
      permission: MutableAccessibility(state: .granted))
    await model.startup()
    model.selectDisplay(external.id)
    XCTAssertEqual(model.selectedDisplay?.id, external.id)

    await displays.update(DisplayTopology(version: 2, displays: [main]))
    let didRefresh = await model.refreshWindows()

    XCTAssertTrue(didRefresh)
    XCTAssertEqual(model.selectedDisplay?.id, main.id)
  }

  func testDisplayChangesDebounceIntoOneWindowRefreshAndCancelSubscription() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "display-debounce",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestDisplayTopologyChanges()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchDisplayDebounce-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .zero)
    let initialRefresh = await model.refreshWindows()
    XCTAssertTrue(initialRefresh)
    let observer = Task { await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)

    for _ in 0..<20 { changes.publishChange() }
    await waitForListRequests(windows, 2)
    let requestCount = await windows.listRequests()
    XCTAssertEqual(requestCount, 2)

    observer.cancel()
    let didCancelSubscription = await changes.waitForNoSubscribers()
    XCTAssertTrue(didCancelSubscription)
    XCTAssertEqual(changes.subscriberCount, 0)
  }

  func testDisplayRefreshWaitsForSteppedTopologyToRemainStable() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "stepped-display",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let initial = DisplayTopology(version: 1, displays: [display])
    let firstIntermediate = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_190, height: 800),
          scale: 2)
      ])
    let secondIntermediate = DisplayTopology(
      version: 3,
      displays: [
        DisplaySnapshot(
          id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_180, height: 800),
          scale: 2)
      ])
    let stable = DisplayTopology(
      version: 4,
      displays: [
        DisplaySnapshot(
          id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_160, height: 800),
          scale: 2)
      ])
    let displays = SequencedDisplayTopology([
      initial, firstIntermediate, secondIntermediate, stable, stable, stable, stable,
    ])
    let changes = TestDisplayTopologyChanges()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSteppedDisplay-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .zero)
    let didInitialRefresh = await model.refreshWindows()
    XCTAssertTrue(didInitialRefresh)

    let observer = Task { @MainActor in await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)
    changes.publishChange()
    await waitForListRequests(windows, 2)
    await waitForTopology(model, version: stable.version)

    XCTAssertEqual(model.topology?.version, stable.version)
    XCTAssertEqual(model.topology?.displays.first?.usableFrame.width, 1_160)
    let requests = await windows.listRequests()
    XCTAssertEqual(requests, 2)
    observer.cancel()
    let didCancelSubscription = await changes.waitForNoSubscribers()
    XCTAssertTrue(didCancelSubscription)
  }

  func testDisplayRefreshRetriesWhenTopologyStabilizesAfterSamplingLimit() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "late-stable-display",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    func topology(_ version: UInt64, width: Double) -> DisplayTopology {
      let frame = Rect2D(x: 0, y: 0, width: width, height: 800)
      return DisplayTopology(
        version: version,
        displays: [
          DisplaySnapshot(
            id: "main", name: "Main", usableFrame: frame, fullFrame: frame, scale: 2)
        ])
    }
    let initial = topology(1, width: 1_200)
    let stillChangingA = topology(2, width: 1_190)
    let stillChangingB = topology(3, width: 1_180)
    let stillChangingC = topology(4, width: 1_170)
    let settled = topology(5, width: 1_160)
    let displays = SequencedDisplayTopology([
      initial, stillChangingA, stillChangingB, stillChangingC, settled, settled, settled,
    ])
    let changes = TestDisplayTopologyChanges()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchLateStableDisplay-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .milliseconds(1),
      displayTopologySampleInterval: .milliseconds(1),
      displayTopologyStableSampleCount: 3, displayTopologyMaximumSamples: 3)
    let didInitialRefresh = await model.refreshWindows()
    XCTAssertTrue(didInitialRefresh)

    let observer = Task { @MainActor in await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)
    changes.publishChange()
    await waitForListRequests(windows, 2)
    await waitForTopology(model, version: settled.version)

    XCTAssertEqual(model.topology, settled)
    let requestCount = await windows.listRequests()
    XCTAssertEqual(requestCount, 2)
    observer.cancel()
    let didCancelSubscription = await changes.waitForNoSubscribers()
    XCTAssertTrue(didCancelSubscription)
  }

  func testDisplayRefreshRetriesFinalWindowEnumerationFailureAfterTopologySettles() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "settled-refresh-retry",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    func topology(_ version: UInt64, width: Double) -> DisplayTopology {
      let frame = Rect2D(x: 0, y: 0, width: width, height: 800)
      return DisplayTopology(
        version: version,
        displays: [
          DisplaySnapshot(
            id: "main", name: "Main", usableFrame: frame, fullFrame: frame, scale: 2)
        ])
    }
    let initial = topology(1, width: 1_200)
    let settled = topology(2, width: 1_160)
    let displays = SequencedDisplayTopology([initial, settled, settled, settled, settled])
    let changes = TestDisplayTopologyChanges()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchSettledRefreshRetry-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .milliseconds(1),
      displayTopologySampleInterval: .milliseconds(1),
      displayTopologyStableSampleCount: 3, displayTopologyMaximumSamples: 3)
    let initialRefresh = await model.refreshWindows()
    XCTAssertTrue(initialRefresh)
    XCTAssertEqual(model.topology, initial)

    let observer = Task { @MainActor in await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)
    await windows.failNextList()
    changes.publishChange()

    await waitForListRequests(windows, 2)
    await waitForStatus(model, matching: ["status.windowDiscoveryError"])
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)

    // A single injected enumeration failure must recover without another topology notification.
    await waitForListRequests(windows, 3)
    await waitForTopology(model, version: settled.version)
    XCTAssertEqual(model.windows.map(\.reference), [reference])

    observer.cancel()
    let didCancelSubscription = await changes.waitForNoSubscribers()
    XCTAssertTrue(didCancelSubscription)
  }

  func testDisplayChangeRefreshGuardRejectsStaleCancelledOrBusyWork() {
    XCTAssertTrue(
      LayoutEditorModel.shouldApplyDisplayChangeRefresh(
        generation: 4, currentGeneration: 4, isCancelled: false, isBusy: false))
    XCTAssertFalse(
      LayoutEditorModel.shouldApplyDisplayChangeRefresh(
        generation: 3, currentGeneration: 4, isCancelled: false, isBusy: false))
    XCTAssertFalse(
      LayoutEditorModel.shouldApplyDisplayChangeRefresh(
        generation: 4, currentGeneration: 4, isCancelled: true, isBusy: false))
    XCTAssertFalse(
      LayoutEditorModel.shouldApplyDisplayChangeRefresh(
        generation: 4, currentGeneration: 4, isCancelled: false, isBusy: true))
  }

  func testDisplayTopologyRetryDelayIsExponentialAndCapped() {
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: -1), .milliseconds(500))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 0), .milliseconds(500))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 1), .seconds(1))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 2), .seconds(2))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 3), .seconds(4))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 4), .seconds(8))
    XCTAssertEqual(LayoutEditorModel.displayChangeRetryDelay(forAttempt: 20), .seconds(8))
  }

  func testNewDisplayNotificationCancelsBackoffAndImmediatelyRetriesFailClosed() async throws {
    let windows = DelayedWindowAccess()
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let topology = DisplayTopology(version: 3, displays: [display])
    let displays = RecoveringDisplayTopology(topology: topology, failures: 2)
    let changes = TestDisplayTopologyChanges()
    let sleepRecorder = DisplayRetrySleepRecorder()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchDisplayRetryBackoff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .milliseconds(1),
      displayTopologySampleInterval: .milliseconds(1),
      displayTopologyStableSampleCount: 2, displayTopologyMaximumSamples: 2,
      displayChangeSleep: { duration in
        await sleepRecorder.record(duration)
        do {
          try await Task.sleep(for: duration)
          return true
        } catch {
          return false
        }
      })

    let observer = Task { @MainActor in await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)
    changes.publishChange()
    await waitForTopologyRequests(displays, 2)
    let retryDelayWasScheduled = await sleepRecorder.waitFor(.milliseconds(500))
    XCTAssertTrue(retryDelayWasScheduled)
    XCTAssertEqual(model.statusKey, "status.displaysStillChanging")
    XCTAssertNil(model.topology)
    let windowRequestsWhileTopologyIsUnavailable = await windows.listRequests()
    XCTAssertEqual(windowRequestsWhileTopologyIsUnavailable, 0)

    await displays.allowSuccessfulReads()
    changes.publishChange()
    await waitForListRequests(windows, 1)
    await waitForTopology(model, version: topology.version)

    XCTAssertEqual(model.topology, topology)
    observer.cancel()
    let didCancelSubscription = await changes.waitForNoSubscribers()
    XCTAssertTrue(didCancelSubscription)
  }

  func testDisplayChangeDuringRefreshIsRequeuedAfterBusyOperation() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "display-pending", windowToken: "window-1"
    )
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 500, height: 400),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let changes = TestDisplayTopologyChanges()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchDisplayPending-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility(),
      displayChanges: changes, displayChangeDebounce: .zero)
    let initialRefresh = await model.refreshWindows()
    XCTAssertTrue(initialRefresh)
    let observer = Task { await model.observeDisplayChanges() }
    let didSubscribe = await changes.waitForSubscriber()
    XCTAssertTrue(didSubscribe)
    await windows.suspendNextList()
    let blockedRefresh = Task { await model.refreshWindows() }
    await waitUntilListIsBlocked(windows)
    changes.publishChange()
    for _ in 0..<20 { await Task.yield() }
    await windows.releaseList()

    let firstResult = await blockedRefresh.value
    XCTAssertTrue(firstResult)
    await waitForListRequests(windows, 3)
    let requestCount = await windows.listRequests()
    XCTAssertEqual(requestCount, 3)
    observer.cancel()
  }

  func testSuccessfulWindowEnumerationStillClearsSnapshotsWhenPermissionIsRevoked() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "successful-revocation",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 500, height: 400),
      role: "standard", title: "Editor", isResizable: true)
    let permission = MutableAccessibility(state: .granted)
    let windows = RevokingWindowAccess(
      snapshot: snapshot, permission: permission, revokeAndSucceedDuringList: true)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchSuccessfulRevocation-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    let refreshed = await model.refreshWindows()

    XCTAssertFalse(refreshed)
    XCTAssertEqual(model.authorization, .notGranted)
    XCTAssertEqual(model.statusKey, "status.permissionRequired")
    XCTAssertTrue(model.windows.isEmpty)
    XCTAssertNil(model.topology)
  }

  func testLayoutInteractionHistoryAndWindowBindingReassignments() async throws {
    let first = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.editor", processSession: "layout-interaction",
        windowToken: "first"),
      frame: Rect2D(x: 0, y: 0, width: 500, height: 400), role: "standard",
      title: "Editor", isResizable: true)
    let second = WindowSnapshot(
      reference: .init(
        bundleIdentifier: "example.browser", processSession: "layout-interaction",
        windowToken: "second"),
      frame: Rect2D(x: 500, y: 0, width: 500, height: 400), role: "standard",
      title: "Browser", isResizable: true)
    let windows = DelayedWindowAccess(snapshots: [first, second])
    let mainDisplay = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let externalDisplay = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: -1_200, y: 100, width: 1_200, height: 800), scale: 1.5)
    let displays = FixedDisplayTopology(
      DisplayTopology(version: 1, displays: [mainDisplay, externalDisplay]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchInteraction-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    model.setLayoutEditInteraction(true)
    model.updateRatio(0.5)
    model.updateRatio(0.7)
    model.setLayoutEditInteraction(false)
    XCTAssertEqual(model.mainRatio, 0.7, accuracy: 0.000_001)
    XCTAssertTrue(model.canUndoLayoutEdit)
    model.undoLayoutEdit()
    XCTAssertEqual(model.mainRatio, 0.6, accuracy: 0.000_001)
    XCTAssertEqual(LayoutEditing.ratio(at: [], in: model.layout), 0.6)
    XCTAssertFalse(model.canUndoLayoutEdit)
    XCTAssertTrue(model.canRedoLayoutEdit)
    model.redoLayoutEdit()
    XCTAssertEqual(model.mainRatio, 0.7, accuracy: 0.000_001)
    XCTAssertEqual(LayoutEditing.ratio(at: [], in: model.layout), 0.7)

    await model.refreshWindows()
    model.bind(first, to: RegionID("terminal"))
    model.bind(second, to: RegionID("browser"))
    XCTAssertEqual(
      model.currentBindings.map(\.regionID), [RegionID("browser"), RegionID("terminal")])
    model.selectedRegionID = RegionID("terminal")
    XCTAssertEqual(model.selectedWindowReference, first.reference)
    XCTAssertTrue(
      model.reassignBinding(from: RegionID("terminal"), to: RegionID("browser")))
    XCTAssertEqual(
      model.currentBindings.first { $0.regionID == RegionID("terminal") }?.rule.explicitReference,
      second.reference)
    XCTAssertEqual(
      model.currentBindings.first { $0.regionID == RegionID("browser") }?.rule.explicitReference,
      first.reference)
    XCTAssertEqual(model.selectedWindowReference, second.reference)
    XCTAssertTrue(
      model.reassignBinding(from: RegionID("terminal"), to: RegionID("editor")))
    XCTAssertFalse(model.currentBindings.contains { $0.regionID == RegionID("terminal") })
    XCTAssertEqual(
      model.currentBindings.first { $0.regionID == RegionID("editor") }?.rule.explicitReference,
      second.reference)
    XCTAssertNil(model.selectedWindowReference)
    XCTAssertFalse(
      model.reassignBinding(from: RegionID("terminal"), to: RegionID("browser")))
    XCTAssertTrue(
      model.reassignBinding(from: RegionID("editor"), to: RegionID("terminal")))
    XCTAssertEqual(model.selectedWindowReference, second.reference)
    model.selectDisplay("unknown")
    XCTAssertEqual(model.selectedDisplayID, "main")
    model.selectDisplay("external")
    XCTAssertEqual(model.selectedDisplayID, "external")
    model.unbind(RegionID("terminal"))
    XCTAssertNil(model.selectedWindowReference)
    XCTAssertEqual(model.currentBindings.map(\.regionID), [RegionID("browser")])
  }

  func testExternalURLPreviewRejectsMalformedAndMissingTargets() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "url-preview",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchURLPreview-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    let unsupported = try XCTUnwrap(URL(string: "panesketch://apply/layout/halves"))
    let rejected = await model.handleExternalURL(unsupported)
    XCTAssertFalse(rejected)
    XCTAssertEqual(model.statusKey, "status.externalCommandRejected")
    let missing = try XCTUnwrap(URL(string: "panesketch://preview/layout/unknown"))
    let missingResult = await model.handleExternalURL(missing)
    XCTAssertFalse(missingResult)
    XCTAssertEqual(model.statusKey, "status.externalTargetMissing")
    let valid = try XCTUnwrap(URL(string: "panesketch://preview/layout/halves"))
    let validResult = await model.handleExternalURL(valid)
    XCTAssertTrue(validResult)
    XCTAssertEqual(model.layout.id, LayoutPresets.halfAndHalf.id)
    XCTAssertNotNil(model.previewPlan)
  }

  func testExternalURLReceivedWhileModelIsBusyIsRejectedWithoutWritingWindows() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "busy-url-preview",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 10, y: 20, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchBusyURL-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())
    await model.load()
    await model.refreshWindows()

    await windows.suspendNextList()
    let refresh = Task { @MainActor in await model.refreshWindows() }
    await waitUntilListIsBlocked(windows)
    let request = try XCTUnwrap(URL(string: "panesketch://preview/layout/halves"))
    let accepted = await model.handleExternalURL(request)

    XCTAssertFalse(accepted)
    XCTAssertEqual(model.statusKey, "status.externalCommandBusy")
    XCTAssertNil(model.previewPlan)
    await windows.releaseList()
    let refreshSucceeded = await refresh.value
    let recordedWrites = await windows.writes()
    XCTAssertTrue(refreshSucceeded)
    XCTAssertTrue(recordedWrites.isEmpty)
  }

  func testExternalWorkspaceURLCannotLeaveAnUnrelatedPreviewActive() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "stale-workspace-url",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 20, y: 30, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchStaleWorkspaceURL-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    try await store.saveWorkspace(
      WorkspaceDefinition(
        id: "dangling-workspace", name: "Deleted layout", layoutID: "deleted-layout",
        displayID: display.id, bindings: []))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    let layoutURL = try XCTUnwrap(URL(string: "panesketch://preview/layout/halves"))
    let layoutHandled = await model.handleExternalURL(layoutURL)
    XCTAssertTrue(layoutHandled)
    XCTAssertEqual(model.previewPlan?.layoutID, LayoutPresets.halfAndHalf.id)

    let workspaceURL = try XCTUnwrap(
      URL(string: "panesketch://preview/workspace/dangling-workspace"))
    let workspaceHandled = await model.handleExternalURL(workspaceURL)
    XCTAssertFalse(workspaceHandled)
    XCTAssertNil(model.previewPlan)
    XCTAssertEqual(model.statusKey, "status.workspaceLayoutMissing")
    let writes = await windows.writes()
    XCTAssertTrue(writes.isEmpty)
  }

  func testStartupAndExternalURLShareOneColdStartLoad() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "startup-url",
      windowToken: "window-1")
    let windows = DelayedWindowAccess(
      snapshot: WindowSnapshot(
        reference: reference, frame: Rect2D(x: 30, y: 40, width: 400, height: 300),
        role: "standard", isResizable: true))
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchStartupURL-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let permission = SuspendedAccessibility()
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: permission)

    let startup = Task { await model.startup() }
    let didBlockPermission = await permission.waitUntilFirstCallIsBlocked()
    XCTAssertTrue(didBlockPermission)
    let layoutURL = try XCTUnwrap(URL(string: "panesketch://preview/layout/halves"))
    let externalRequest = Task {
      await model.handleExternalURL(layoutURL)
    }
    await Task.yield()
    let permissionCallsWhileStartupIsSuspended = await permission.currentStateCalls()
    XCTAssertEqual(permissionCallsWhileStartupIsSuspended, 1)
    await permission.releaseFirstCall()

    await startup.value
    let accepted = await externalRequest.value
    XCTAssertTrue(accepted)
    XCTAssertEqual(model.layout.id, LayoutPresets.halfAndHalf.id)
    XCTAssertEqual(model.previewPlan?.layoutID, LayoutPresets.halfAndHalf.id)
  }

  func testWorkspaceAndCandidateGuardsReportSafeErrorsWithoutWrites() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "guard-test",
      windowToken: "window-1")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 20, width: 400, height: 300),
      role: "standard", title: "Editor", isResizable: true)
    let windows = DelayedWindowAccess(snapshot: snapshot)
    let display = DisplaySnapshot(
      id: "main", name: "Main",
      usableFrame: Rect2D(x: 0, y: 0, width: 1_200, height: 800), scale: 2)
    let displays = FixedDisplayTopology(DisplayTopology(version: 1, displays: [display]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchGuardTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = makeModel(
      windows: windows, displays: displays, store: store, permission: GrantedAccessibility())

    await model.saveWorkspace(named: "No display yet")
    XCTAssertEqual(model.statusKey, "status.displayUnavailable")
    await model.load()
    await model.refreshWindows()
    model.workspaceName = String(repeating: "x", count: 129)
    await model.saveWorkspace()
    XCTAssertEqual(model.statusKey, "status.workspaceNameInvalid")
    await model.chooseCandidate(
      .init(bundleIdentifier: "missing", processSession: "none", windowToken: "none"),
      for: model.selectedRegionID)
    XCTAssertEqual(model.statusKey, "status.windowNeedsSelection")

    await model.applyWorkspace(
      WorkspaceDefinition(
        id: "missing-layout", name: "Missing", layoutID: "absent", displayID: display.id,
        bindings: []))
    XCTAssertEqual(model.statusKey, "status.workspaceLayoutMissing")
    await model.applyWorkspace(
      WorkspaceDefinition(
        id: "missing-display", name: "Missing display",
        layoutID: LayoutDefinition.developerWorkspace.id, displayID: "absent", bindings: []))
    XCTAssertEqual(model.statusKey, "status.workspaceDisplayMissing")
  }
}

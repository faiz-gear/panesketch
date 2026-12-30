import AppKit
import ApplicationServices
import PaneSketchApplication
import XCTest
@testable import PaneSketchInfrastructure

@MainActor
private final class FakeRunningApplicationCatalog: RunningApplicationCatalogPort {
  var applications: [ApplicationProcessSnapshot]
  var requestedScopes: [Set<String>] = []
  var requestedAllApplications = 0
  var enumerationCount = 0
  var missingProcessLookups = 0
  var emptyEnumerationResponses = 0

  init(applications: [ApplicationProcessSnapshot]) {
    self.applications = applications
  }

  func runningApplications(
    refreshAll: Bool, bundleIdentifiers: Set<String>
  ) -> [ApplicationProcessSnapshot] {
    enumerationCount += 1
    if refreshAll {
      requestedAllApplications += 1
      return applications
    }
    requestedScopes.append(bundleIdentifiers)
    if emptyEnumerationResponses > 0 {
      emptyEnumerationResponses -= 1
      return []
    }
    return applications.filter {
      guard let bundleIdentifier = $0.bundleIdentifier else { return false }
      return bundleIdentifiers.contains(bundleIdentifier)
    }
  }

  func runningApplication(processIdentifier: Int32) -> ApplicationProcessSnapshot? {
    if missingProcessLookups > 0 {
      missingProcessLookups -= 1
      return nil
    }
    return applications.first { $0.processIdentifier == processIdentifier }
  }
}

@MainActor
private final class FakeProcessWindowObserver: ProcessWindowObserverPort {
  let registrationToken: ObserverRegistrationLedger.Token
  let validityGate: ObserverValidityGate
  var closeCount = 0
  var refreshCount = 0
  var wasValidAfterRefresh: Bool?
  var shouldSuspendRefresh = false
  var refreshDidSuspend = false
  var shouldFailRefresh = false
  private var resumeRefresh: (() -> Void)?

  init(
    registrationToken: ObserverRegistrationLedger.Token, validityGate: ObserverValidityGate
  ) {
    self.registrationToken = registrationToken
    self.validityGate = validityGate
  }

  func refreshWindows(whileValid: @escaping @MainActor () -> Bool) async -> Bool {
    refreshCount += 1
    if shouldSuspendRefresh {
      await withCheckedContinuation { continuation in
        resumeRefresh = { continuation.resume() }
        refreshDidSuspend = true
      }
    }
    wasValidAfterRefresh = validityGate.isValid && whileValid()
    return wasValidAfterRefresh == true && !shouldFailRefresh
  }

  func releaseSuspendedRefresh() {
    resumeRefresh?()
    resumeRefresh = nil
  }

  func close() {
    closeCount += 1
    validityGate.invalidate()
  }
}

@MainActor
private final class FakeProcessWindowObserverFactory: ProcessWindowObserverFactoryPort {
  private(set) var observers: [FakeProcessWindowObserver] = []
  var failuresRemaining = 0
  var failuresByProcessIdentifier: [Int32: Int] = [:]
  var windowRefreshFailuresRemaining = 0
  private(set) var creationAttempts = 0
  var suspendNextCreation = false
  private(set) var creationDidSuspend = false
  var suspendFirstRefreshForBundleIdentifier: String?
  private var hasSuspendedFirstObserver = false
  private var resumeCreation: (() -> Void)?

  func makeObserver(
    for application: ApplicationProcessSnapshot,
    registrationToken: ObserverRegistrationLedger.Token,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) async -> (any ProcessWindowObserverPort)? {
    creationAttempts += 1
    if suspendNextCreation {
      suspendNextCreation = false
      await withCheckedContinuation { continuation in
        resumeCreation = { continuation.resume() }
        creationDidSuspend = true
      }
    }
    if let processFailures = failuresByProcessIdentifier[application.processIdentifier],
      processFailures > 0
    {
      failuresByProcessIdentifier[application.processIdentifier] = processFailures - 1
      return nil
    }
    if failuresRemaining > 0 {
      failuresRemaining -= 1
      return nil
    }
    let observer = FakeProcessWindowObserver(
      registrationToken: registrationToken, validityGate: validityGate)
    if windowRefreshFailuresRemaining > 0 {
      windowRefreshFailuresRemaining -= 1
      observer.shouldFailRefresh = true
    }
    if !hasSuspendedFirstObserver,
      application.bundleIdentifier == suspendFirstRefreshForBundleIdentifier
    {
      observer.shouldSuspendRefresh = true
      hasSuspendedFirstObserver = true
    }
    observers.append(observer)
    return observer
  }

  func releaseSuspendedCreation() {
    resumeCreation?()
    resumeCreation = nil
  }
}

private actor SuspendedAccessibilityObserverRuntime: MacAccessibilityObserverRuntimePort {
  private var registrationContinuation: CheckedContinuation<Bool, Never>?
  private var didStartRegistration = false
  private var callbackPermissionAtRegistration: Bool?
  private var shouldSuspendClose = false
  private var closeContinuation: CheckedContinuation<Void, Never>?
  private var didStartClose = false
  private(set) var closedRegistrationIDs: [UUID] = []

  init(shouldSuspendClose: Bool = false) { self.shouldSuspendClose = shouldSuspendClose }

  func register(
    id: UUID, processIdentifier: Int32, bundleIdentifier: String,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) async -> Bool {
    didStartRegistration = true
    callbackPermissionAtRegistration = validityGate.permitsCallbacks
    return await withCheckedContinuation { registrationContinuation = $0 }
  }

  func refreshWindows(for id: UUID, validityGate: ObserverValidityGate) async -> Bool { true }

  func close(id: UUID) async {
    didStartClose = true
    if shouldSuspendClose {
      await withCheckedContinuation { closeContinuation = $0 }
    }
    closedRegistrationIDs.append(id)
  }

  func registrationHasStarted() -> Bool { didStartRegistration }

  func callbackPermissionWhenRegistrationStarted() -> Bool? { callbackPermissionAtRegistration }

  func closeHasStarted() -> Bool { didStartClose }

  func releaseRegistration(succeeded: Bool) {
    registrationContinuation?.resume(returning: succeeded)
    registrationContinuation = nil
  }

  func releaseClose() {
    closeContinuation?.resume()
    closeContinuation = nil
  }
}

@MainActor
private final class FakeAccessibilityTrustState {
  var isTrusted = true
}

@MainActor
private final class FakeWindowChangeSignalRecorder {
  private(set) var signals: [WindowChangeSignal] = []

  func consume(_ stream: AsyncStream<WindowChangeSignal>) async {
    for await signal in stream { signals.append(signal) }
  }
}

@MainActor
private final class SuspendedObserverRetrySleeper {
  private var continuations: [UUID: CheckedContinuation<Void, Error>] = [:]
  private(set) var didSuspend = false
  private(set) var sleepDurations: [Duration] = []

  func sleep(for duration: Duration) async throws {
    sleepDurations.append(duration)
    didSuspend = true
    let sleepID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          continuations[sleepID] = continuation
        }
      }
    } onCancel: {
      Task { @MainActor in self.resumeSleep(sleepID, throwing: CancellationError()) }
    }
  }

  func resumeAllSuspendedSleeps() {
    let waiting = Array(continuations.values)
    continuations.removeAll()
    for continuation in waiting { continuation.resume() }
  }

  var suspendedSleepCount: Int { continuations.count }

  private func resumeSleep(_ sleepID: UUID, throwing error: any Error) {
    guard let continuation = continuations.removeValue(forKey: sleepID) else { return }
    continuation.resume(throwing: error)
  }
}

@MainActor
private final class FakeRetryClock {
  private(set) var instant = ContinuousClock.now
  private var sleepers:
    [UUID: (deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Error>)] =
      [:]
  private(set) var sleepDurations: [Duration] = []

  func now() -> ContinuousClock.Instant { instant }

  var suspendedSleepCount: Int { sleepers.count }

  func sleep(for duration: Duration) async throws {
    sleepDurations.append(duration)
    let sleepID = UUID()
    let deadline = instant.advanced(by: duration)
    guard deadline > instant else { return }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          sleepers[sleepID] = (deadline, continuation)
        }
      }
    } onCancel: {
      Task { @MainActor in self.cancelSleep(sleepID) }
    }
  }

  func advance(by duration: Duration) {
    instant = instant.advanced(by: duration)
    let readySleepIDs = sleepers.compactMap { id, sleeper in
      sleeper.deadline <= instant ? id : nil
    }
    for sleepID in readySleepIDs {
      guard let sleeper = sleepers.removeValue(forKey: sleepID) else { continue }
      sleeper.continuation.resume()
    }
  }

  private func cancelSleep(_ sleepID: UUID) {
    guard let sleeper = sleepers.removeValue(forKey: sleepID) else { return }
    sleeper.continuation.resume(throwing: CancellationError())
  }
}

@MainActor
final class MacAccessibilityWindowChangeNotifierTests: XCTestCase {
  private func waitForCondition(
    timeout: Duration = .seconds(2), _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  private func waitForAsyncCondition(
    timeout: Duration = .seconds(2), _ condition: @MainActor () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !(await condition()) {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }

  func testProductionObserverFactoryRejectsSamePIDAfterProcessLaunchDateChanges() async {
    let processIdentifier: Int32 = 74_021
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 9_000))
    let replacement = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 9_001))
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let runtime = SuspendedAccessibilityObserverRuntime()
    let factory = MacAccessibilityProcessWindowObserverFactory(
      applicationCatalog: catalog, runtime: runtime)
    let gate = ObserverValidityGate()
    let registrationToken = ObserverRegistrationLedger.Token(
      processIdentifier: processIdentifier, generation: 1,
      identity: ObserverRegistrationLedger.Identity(
        bundleIdentifier: "example.editor", launchDate: original.launchDate))
    let (_, continuation) = AsyncStream.makeStream(of: WindowChangeSignal.self)
    let creation = Task { @MainActor in
      await factory.makeObserver(
        for: original, registrationToken: registrationToken,
        continuation: continuation, validityGate: gate) == nil
    }

    let registrationStarted = await waitForAsyncCondition {
      await runtime.registrationHasStarted()
    }
    XCTAssertTrue(registrationStarted)
    catalog.applications = [replacement]
    await runtime.releaseRegistration(succeeded: true)

    let observerWasRejected = await creation.value
    let closedRegistrationIDs = await runtime.closedRegistrationIDs
    XCTAssertTrue(observerWasRejected)
    XCTAssertFalse(gate.isValid)
    XCTAssertEqual(closedRegistrationIDs.count, 1)
  }

  func testProductionObserverFactoryActivatesCallbacksOnlyAfterIdentityPostCheck() async {
    let processIdentifier: Int32 = 74_025
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 9_400))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let runtime = SuspendedAccessibilityObserverRuntime()
    let factory = MacAccessibilityProcessWindowObserverFactory(
      applicationCatalog: catalog, runtime: runtime)
    let gate = ObserverValidityGate()
    let registrationToken = ObserverRegistrationLedger.Token(
      processIdentifier: processIdentifier, generation: 1,
      identity: ObserverRegistrationLedger.Identity(
        bundleIdentifier: "example.editor", launchDate: application.launchDate))
    let (_, continuation) = AsyncStream.makeStream(of: WindowChangeSignal.self)
    let creation = Task { @MainActor () -> (Bool, Bool) in
      let observer = await factory.makeObserver(
        for: application, registrationToken: registrationToken,
        continuation: continuation, validityGate: gate)
      let callbacksWereEnabled = gate.permitsCallbacks
      if let observer = observer as? MacAccessibilityProcessWindowObserver {
        await observer.closeAndWait()
      }
      return (observer != nil, callbacksWereEnabled)
    }

    let registrationStarted = await waitForAsyncCondition {
      await runtime.registrationHasStarted()
    }
    XCTAssertTrue(registrationStarted)
    let callbackPermissionAtRegistration = await runtime.callbackPermissionWhenRegistrationStarted()
    XCTAssertEqual(callbackPermissionAtRegistration, false)
    XCTAssertFalse(gate.permitsCallbacks)

    await runtime.releaseRegistration(succeeded: true)
    let (observerWasCreated, callbacksWereEnabled) = await creation.value
    XCTAssertTrue(observerWasCreated)
    XCTAssertTrue(callbacksWereEnabled)
    XCTAssertFalse(gate.isValid)
  }

  func testUnknownLaunchDateDoesNotCreateNativeObserver() async {
    let processIdentifier: Int32 = 74_026
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: "example.editor", launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let runtime = SuspendedAccessibilityObserverRuntime()
    let factory = MacAccessibilityProcessWindowObserverFactory(
      applicationCatalog: catalog, runtime: runtime)
    let gate = ObserverValidityGate()
    let registrationToken = ObserverRegistrationLedger.Token(
      processIdentifier: processIdentifier, generation: 1,
      identity: ObserverRegistrationLedger.Identity(
        bundleIdentifier: "example.editor", launchDate: nil))
    let (_, continuation) = AsyncStream.makeStream(of: WindowChangeSignal.self)

    let observer = await factory.makeObserver(
      for: application, registrationToken: registrationToken,
      continuation: continuation, validityGate: gate)
    let registrationStarted = await runtime.registrationHasStarted()

    XCTAssertNil(observer)
    XCTAssertFalse(registrationStarted)
    XCTAssertTrue(gate.isValid)
  }

  func testObserverProvidesAwaitableAsynchronousNativeCleanup() async {
    let registrationID = UUID()
    let processIdentifier: Int32 = 74_024
    let launchDate = Date(timeIntervalSince1970: 9_300)
    let token = ObserverRegistrationLedger.Token(
      processIdentifier: processIdentifier, generation: 1,
      identity: ObserverRegistrationLedger.Identity(
        bundleIdentifier: "example.editor", launchDate: launchDate))
    let gate = ObserverValidityGate()
    let runtime = SuspendedAccessibilityObserverRuntime(shouldSuspendClose: true)
    let observer = MacAccessibilityProcessWindowObserver(
      registrationID: registrationID, registrationToken: token,
      validityGate: gate, runtime: runtime)

    observer.close()
    XCTAssertFalse(gate.isValid)
    let closeStarted = await waitForAsyncCondition { await runtime.closeHasStarted() }
    XCTAssertTrue(closeStarted)
    var closeWaitFinished = false
    let closeWait = Task { @MainActor in
      await observer.closeAndWait()
      closeWaitFinished = true
    }
    await Task.yield()
    XCTAssertFalse(closeWaitFinished)

    await runtime.releaseClose()
    await closeWait.value
    let closedIDs = await runtime.closedRegistrationIDs
    XCTAssertTrue(closeWaitFinished)
    XCTAssertEqual(closedIDs, [registrationID])
  }

  func testLiveProcessIdentityRequiresKnownMatchingLaunchDateAndBundleIdentifier() {
    let original = ApplicationProcessSnapshot(
      processIdentifier: 42, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 100), isTerminated: false)
    XCTAssertTrue(original.hasSameLiveIdentity(as: original))
    XCTAssertFalse(
      original.hasSameLiveIdentity(
        as: ApplicationProcessSnapshot(
          processIdentifier: 42, bundleIdentifier: "example.editor",
          launchDate: Date(timeIntervalSince1970: 101))))
    XCTAssertFalse(
      original.hasSameLiveIdentity(
        as: ApplicationProcessSnapshot(
          processIdentifier: 42, bundleIdentifier: "example.other",
          launchDate: original.launchDate)))
    XCTAssertFalse(
      ApplicationProcessSnapshot(
        processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: nil
      )
      .hasSameLiveIdentity(
        as: ApplicationProcessSnapshot(
          processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: nil)))
  }

  func testObserverValidityGateSuppressesCallbacksUntilActivated() {
    let gate = ObserverValidityGate()
    XCTAssertTrue(gate.isValid)
    XCTAssertFalse(gate.permitsCallbacks)
    XCTAssertTrue(gate.activateCallbacks())
    XCTAssertTrue(gate.permitsCallbacks)
    gate.invalidate()
    XCTAssertFalse(gate.isValid)
    XCTAssertFalse(gate.permitsCallbacks)
    XCTAssertFalse(gate.activateCallbacks())
  }

  func testObserverRegistrationLedgerRejectsTerminatedAndReusedProcessIdentity() {
    var ledger = ObserverRegistrationLedger()
    let originalLaunch = Date(timeIntervalSince1970: 1_000)
    let replacementLaunch = Date(timeIntervalSince1970: 2_000)
    let original = ledger.activate(
      processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: originalLaunch)
    XCTAssertTrue(ledger.isCurrent(original))

    // Process B has reused process A's PID before A's delayed termination notification runs.
    let replacement = ledger.activate(
      processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: replacementLaunch)
    XCTAssertFalse(ledger.isCurrent(original))
    XCTAssertTrue(ledger.isCurrent(replacement))

    XCTAssertNil(
      ledger.invalidate(
        processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: originalLaunch))
    XCTAssertTrue(ledger.isCurrent(replacement))

    ledger.invalidate(original)
    XCTAssertTrue(ledger.isCurrent(replacement))

    XCTAssertEqual(
      ledger.invalidate(
        processIdentifier: 42, bundleIdentifier: "example.editor", launchDate: replacementLaunch),
      replacement)
    XCTAssertFalse(ledger.isCurrent(replacement))
  }

  func testObserverRegistrationIdentityKeepsMissingLaunchDateStableForRefreshOnly() {
    let identity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: nil)
    XCTAssertTrue(
      identity.matchesForRefresh(bundleIdentifier: "example.editor", launchDate: nil))
    XCTAssertFalse(
      identity.matchesForRefresh(
        bundleIdentifier: "example.other", launchDate: nil))
    XCTAssertFalse(
      identity.matchesForRefresh(
        bundleIdentifier: "example.editor", launchDate: Date(timeIntervalSince1970: 1)))
    XCTAssertFalse(
      identity.matchesTermination(bundleIdentifier: "example.editor", launchDate: nil))
  }

  func testDelayedLaunchRefreshRebuildsForLiveCurrentProcessWhenNotificationDateIsUnknown() {
    let unknownDateIdentity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: nil)
    XCTAssertEqual(
      unknownDateIdentity.launchRefreshDecision(
        processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: nil),
      .rebuildCurrentProcess(
        processIdentifier: 42, bundleIdentifier: "example.editor", publishLaunch: false))
  }

  func testLaunchRefreshDoesNotRetireWhenCurrentProcessCannotBeConfirmed() {
    let identity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: Date(timeIntervalSince1970: 3_000))
    let missingProcessDecision = identity.launchRefreshDecision(
      processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: nil,
      currentBundleIdentifier: nil, currentLaunchDate: nil)
    XCTAssertEqual(
      missingProcessDecision,
      .refreshBundle(processIdentifier: 42, bundleIdentifier: "example.editor"))

    let wrongBundleDecision = identity.launchRefreshDecision(
      processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
      currentBundleIdentifier: "example.terminal",
      currentLaunchDate: Date(timeIntervalSince1970: 3_000))
    XCTAssertEqual(
      wrongBundleDecision,
      .refreshBundle(processIdentifier: 42, bundleIdentifier: "example.editor"))

    let terminatedProcessDecision = identity.launchRefreshDecision(
      processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: true,
      currentBundleIdentifier: "example.editor",
      currentLaunchDate: Date(timeIntervalSince1970: 3_000))
    XCTAssertEqual(
      terminatedProcessDecision,
      .refreshBundle(processIdentifier: 42, bundleIdentifier: "example.editor"))
  }

  func testForcedRefreshRequiresTheRequestedPIDWithinItsBundle() {
    let request: [String: Set<Int32>] = ["example.editor": [42]]
    let anotherProcess = Set([
      ObserverRegistrationLedger.ProcessKey(
        processIdentifier: 41, bundleIdentifier: "example.editor")
    ])
    XCTAssertTrue(
      ObserverRegistrationLedger.forcedRefreshIsMissing(
        request, availableProcesses: anotherProcess))

    let requestedProcess = Set([
      ObserverRegistrationLedger.ProcessKey(
        processIdentifier: 42, bundleIdentifier: "example.editor")
    ])
    XCTAssertFalse(
      ObserverRegistrationLedger.forcedRefreshIsMissing(
        request, availableProcesses: requestedProcess))
  }

  func testForcedRefreshQueueAndRetryPolicyStayBounded() {
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldCollapseForcedRefreshQueue(
        pendingCount: 9, alreadyPending: false, maximum: 10))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldCollapseForcedRefreshQueue(
        pendingCount: 10, alreadyPending: true, maximum: 10))
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldCollapseForcedRefreshQueue(
        pendingCount: 10, alreadyPending: false, maximum: 10))
    XCTAssertEqual(
      ObserverRegistrationLedger.forcedRefreshRetryDecision(
        currentAttempt: 0, wasFound: false, maximumAttempts: 3),
      .retry(attempt: 1))
    XCTAssertEqual(
      ObserverRegistrationLedger.forcedRefreshRetryDecision(
        currentAttempt: 2, wasFound: false, maximumAttempts: 3), .exhausted)
    XCTAssertEqual(
      ObserverRegistrationLedger.forcedRefreshRetryDecision(
        currentAttempt: 2, wasFound: true, maximumAttempts: 3), .resolved)
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldPublishForcedRefreshReconciliation(
        wasFound: true, isExhausted: false, requested: true))
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldPublishForcedRefreshReconciliation(
        wasFound: false, isExhausted: true, requested: true))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldPublishForcedRefreshReconciliation(
        wasFound: true, isExhausted: false, requested: false))
    XCTAssertEqual(
      (0...7).map(ObserverRegistrationLedger.forcedRefreshRetryDelayMilliseconds),
      [25, 25, 50, 100, 200, 400, 400, 400])
  }

  func testScopeChangePreservesOnlyActiveForcedRequestsStillInScope() {
    let preserved = ObserverRegistrationLedger.preservedForcedRefreshes(
      pending: ["example.editor": [41], "example.terminal": [51]],
      active: ["example.editor": [42], "example.browser": [61]],
      allowedBundleIdentifiers: ["example.editor", "example.browser"])
    XCTAssertEqual(
      preserved, ["example.editor": [41, 42], "example.browser": [61]])
  }

  func testCancelledOrStaleRefreshBatchCannotApplyResults() {
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldApplyRefreshBatchResults(
        batchGeneration: 7, currentGeneration: 7, isCancelled: false))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldApplyRefreshBatchResults(
        batchGeneration: 6, currentGeneration: 7, isCancelled: false))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldApplyRefreshBatchResults(
        batchGeneration: 7, currentGeneration: 7, isCancelled: true))
    XCTAssertTrue(
      ObserverRegistrationLedger.isCurrentLifecycleNotification(
        capturedStreamGeneration: 3, currentStreamGeneration: 3))
    XCTAssertFalse(
      ObserverRegistrationLedger.isCurrentLifecycleNotification(
        capturedStreamGeneration: 2, currentStreamGeneration: 3))
  }

  func testRestrictedObserverScopeRejectsUnboundBundles() {
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldObserveBundle(
        "example.editor", observesAllApplications: false,
        allowedBundleIdentifiers: ["example.editor"]))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldObserveBundle(
        "example.unrelated", observesAllApplications: false,
        allowedBundleIdentifiers: ["example.editor"]))
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldObserveBundle(
        "example.unrelated", observesAllApplications: true, allowedBundleIdentifiers: []))
  }

  func testTerminationRefreshKeepsAReusedLiveSameBundleProcess() {
    let originalLaunch = Date(timeIntervalSince1970: 3_000)
    let identity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: originalLaunch)
    XCTAssertEqual(
      identity.terminationRefreshDecision(
        processIdentifier: 42, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor",
        currentLaunchDate: Date(timeIntervalSince1970: 4_000)),
      .refreshCurrentProcess(processIdentifier: 42, bundleIdentifier: "example.editor"))
    XCTAssertEqual(
      identity.terminationRefreshDecision(
        processIdentifier: 42, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: nil),
      .refreshCurrentProcess(processIdentifier: 42, bundleIdentifier: "example.editor"))
    XCTAssertEqual(
      identity.terminationRefreshDecision(
        processIdentifier: 42, currentIsTerminated: nil, currentBundleIdentifier: nil,
        currentLaunchDate: nil),
      .retireTerminatedProcess(processIdentifier: 42, bundleIdentifier: "example.editor"))
    XCTAssertEqual(
      identity.terminationRefreshDecision(
        processIdentifier: 42, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: originalLaunch),
      .retireTerminatedProcess(processIdentifier: 42, bundleIdentifier: "example.editor"))
    let unknownDateIdentity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: nil)
    XCTAssertEqual(
      unknownDateIdentity.terminationRefreshDecision(
        processIdentifier: 42, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: nil),
      .refreshCurrentProcess(processIdentifier: 42, bundleIdentifier: "example.editor"))
  }

  func testOnlyConfirmedLaunchIdentityPublishesLaunchSignal() {
    let launch = Date(timeIntervalSince1970: 3_000)
    let identity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: launch)
    XCTAssertEqual(
      identity.launchRefreshDecision(
        processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: launch),
      .rebuildCurrentProcess(
        processIdentifier: 42, bundleIdentifier: "example.editor", publishLaunch: true))

    XCTAssertEqual(
      identity.launchRefreshDecision(
        processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor",
        currentLaunchDate: Date(timeIntervalSince1970: 4_000)),
      .rebuildCurrentProcess(
        processIdentifier: 42, bundleIdentifier: "example.editor", publishLaunch: false))
    let staleDateDecision = identity.launchRefreshDecision(
      processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
      currentBundleIdentifier: "example.editor",
      currentLaunchDate: Date(timeIntervalSince1970: 4_000))
    XCTAssertEqual(staleDateDecision.signalKind, .windowSetChanged)
    XCTAssertEqual(
      identity.launchRefreshDecision(
        processIdentifier: 42, notificationIsTerminated: true, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: launch),
      .rebuildCurrentProcess(
        processIdentifier: 42, bundleIdentifier: "example.editor", publishLaunch: false))
    XCTAssertEqual(
      identity.launchRefreshDecision(
        processIdentifier: 42, notificationIsTerminated: false, currentIsTerminated: false,
        currentBundleIdentifier: "example.editor", currentLaunchDate: nil
      ).signalKind,
      .windowSetChanged)
  }

  func testTerminationCannotRemoveObserverWithUnknownOrDifferentLaunchIdentity() {
    let originalDate = Date(timeIntervalSince1970: 3_000)
    let replacementDate = Date(timeIntervalSince1970: 4_000)
    let termination = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: originalDate)
    XCTAssertTrue(
      termination.matchesTermination(
        bundleIdentifier: "example.editor", launchDate: originalDate))
    XCTAssertFalse(
      termination.matchesTermination(
        bundleIdentifier: "example.editor", launchDate: replacementDate))
    XCTAssertFalse(
      termination.matchesTermination(bundleIdentifier: "example.editor", launchDate: nil))
    let unknownTermination = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: nil)
    XCTAssertFalse(
      unknownTermination.matchesTermination(
        bundleIdentifier: "example.editor", launchDate: nil))
  }

  func testLifecycleIdentityMismatchIsRecognizedOnlyWhenFieldsAreKnown() {
    let original = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: Date(timeIntervalSince1970: 10))
    let replacement = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: Date(timeIntervalSince1970: 11))
    let unknown = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: nil)
    XCTAssertTrue(ObserverRegistrationLedger.hasKnownIdentityMismatch(original, replacement))
    XCTAssertFalse(ObserverRegistrationLedger.hasKnownIdentityMismatch(original, unknown))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldRetireObservedProcessForTermination(
        observedIdentity: original, terminationIdentity: unknown,
        currentIdentity: nil, currentIsTerminated: nil))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldRetireObservedProcessForTermination(
        observedIdentity: unknown, terminationIdentity: unknown,
        currentIdentity: nil, currentIsTerminated: nil))
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldRetireObservedProcessForTermination(
        observedIdentity: replacement, terminationIdentity: original,
        currentIdentity: nil, currentIsTerminated: nil) == false)
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldRetireObservedProcessForTermination(
        observedIdentity: original, terminationIdentity: original,
        currentIdentity: nil, currentIsTerminated: nil))
  }

  func testOutOfScopePIDReuseRetiresOnlyMismatchedRegistration() {
    let original = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.editor", launchDate: Date(timeIntervalSince1970: 3_000))
    let replacement = ObserverRegistrationLedger.Identity(
      bundleIdentifier: "example.unrelated", launchDate: Date(timeIntervalSince1970: 4_000))
    XCTAssertTrue(
      ObserverRegistrationLedger.shouldRetireObservedProcessForLaunch(
        observedIdentity: original, notificationIdentity: replacement,
        notificationIsTerminated: false, currentIdentity: replacement, currentIsTerminated: false))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldObserveBundle(
        replacement.bundleIdentifier, observesAllApplications: false,
        allowedBundleIdentifiers: [original.bundleIdentifier]))
    XCTAssertFalse(
      ObserverRegistrationLedger.shouldRetireObservedProcessForLaunch(
        observedIdentity: original, notificationIdentity: replacement,
        notificationIsTerminated: false, currentIdentity: original, currentIsTerminated: false))
  }

  func testWindowObserverSubscribesToMoveResizeAndDestroyEvents() {
    XCTAssertEqual(
      MacAccessibilityWindowChangeNotifier.windowLifecycleNotificationNames,
      [
        kAXMovedNotification as String, kAXResizedNotification as String,
        kAXUIElementDestroyedNotification as String,
      ])
  }

  func testWindowChangeBufferHasABoundedCapacity() {
    XCTAssertEqual(MacAccessibilityWindowChangeNotifier.maximumBufferedWindowChanges, 64)
  }

  func testNotificationCapturedBeforeStopAndReopenIsIgnored() {
    XCTAssertFalse(
      ObserverRegistrationLedger.isCurrentLifecycleNotification(
        capturedStreamGeneration: 8, currentStreamGeneration: 9))
  }

  func testWindowChangeOverflowRetainsGlobalReconciliationSignal() async {
    let notifier = MacAccessibilityWindowChangeNotifier()
    let stream = notifier.windowChanges()
    for _ in 0..<(MacAccessibilityWindowChangeNotifier.maximumBufferedWindowChanges + 12) {
      notifier.publish("example.editor", kind: .windowCreated)
    }
    notifier.stopObserving()

    var iterator = stream.makeAsyncIterator()
    var signals: [WindowChangeSignal] = []
    while let signal = await iterator.next() { signals.append(signal) }
    XCTAssertEqual(signals.count, MacAccessibilityWindowChangeNotifier.maximumBufferedWindowChanges)
    XCTAssertEqual(signals.last?.scope, .allApplications)
    XCTAssertEqual(signals.last?.kind, .windowSetChanged)
  }

  func testTerminationOfAnOldStreamDoesNotStopAReopenedStream() async {
    let notifier = MacAccessibilityWindowChangeNotifier()
    let oldStream = notifier.windowChanges()
    let oldNextSignal = Task { @MainActor in
      var iterator = oldStream.makeAsyncIterator()
      return await iterator.next()
    }
    notifier.stopObserving()
    let newStream = notifier.windowChanges()
    let nextSignal = Task { @MainActor in
      var iterator = newStream.makeAsyncIterator()
      return await iterator.next()
    }
    await Task.yield()
    notifier.publish("example.test", kind: .applicationLaunched)

    let signalTimeout = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      nextSignal.cancel()
    }
    let signal = await nextSignal.value
    signalTimeout.cancel()
    let terminatedSignal = await oldNextSignal.value
    XCTAssertNil(terminatedSignal)
    XCTAssertEqual(
      signal, WindowChangeSignal(bundleIdentifier: "example.test", kind: .applicationLaunched))
    notifier.stopObserving()
  }

  func testInjectedObserverRefreshIsInvalidatedAndClosedWhenScopeChanges() async {
    let firstProcess: Int32 = 74_001
    let secondProcess: Int32 = 74_002
    let firstBundle = "example.editor"
    let secondBundle = "example.browser"
    let catalog = FakeRunningApplicationCatalog(
      applications: [
        ApplicationProcessSnapshot(
          processIdentifier: firstProcess, bundleIdentifier: firstBundle, launchDate: nil),
        ApplicationProcessSnapshot(
          processIdentifier: secondProcess, bundleIdentifier: secondBundle, launchDate: nil),
      ])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendFirstRefreshForBundleIdentifier = firstBundle
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()

    notifier.refreshObservers(forBundleIdentifiers: [firstBundle])
    let firstRefreshSuspended = await waitForCondition {
      factory.observers.first?.refreshDidSuspend == true
    }
    XCTAssertTrue(firstRefreshSuspended)
    guard let firstObserver = factory.observers.first else {
      XCTFail("First scoped observer was not created")
      notifier.stopObserving()
      return
    }
    XCTAssertTrue(firstObserver.refreshDidSuspend)
    XCTAssertEqual(catalog.requestedScopes.first, [firstBundle])

    notifier.refreshObservers(forBundleIdentifiers: [secondBundle])
    let replacementCreated = await waitForCondition { factory.observers.count >= 2 }
    XCTAssertTrue(replacementCreated)
    XCTAssertEqual(factory.observers.count, 2)
    XCTAssertEqual(firstObserver.closeCount, 1)
    firstObserver.releaseSuspendedRefresh()
    let oldRefreshCompleted = await waitForCondition { firstObserver.wasValidAfterRefresh != nil }
    XCTAssertTrue(oldRefreshCompleted)
    XCTAssertEqual(firstObserver.wasValidAfterRefresh, false)
    XCTAssertEqual(
      factory.observers.last?.registrationToken.identity.bundleIdentifier, secondBundle)

    notifier.stopObservingApplications()
    notifier.stopObservingApplications()
    XCTAssertEqual(factory.observers.last?.closeCount, 1)
    notifier.stopObserving()
  }

  func testUnknownTerminationIdentityKeepsObserverAndRequestsReconciliation() async {
    let processIdentifier: Int32 = 74_003
    let bundleIdentifier = "example.editor"
    let observedLaunchDate = Date(timeIntervalSince1970: 7_300)
    let catalog = FakeRunningApplicationCatalog(
      applications: [
        ApplicationProcessSnapshot(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
          launchDate: observedLaunchDate)
      ])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let observer = factory.observers.first else {
      XCTFail("Scoped observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.applications = []
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationTermination(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: nil, isTerminated: true))
    XCTAssertEqual(observer.closeCount, 0)
    let reconciliationFinished = await waitForCondition(timeout: .seconds(5)) {
      recorder.signals.count >= 2
    }
    XCTAssertTrue(reconciliationFinished)
    XCTAssertEqual(observer.closeCount, 0)
    notifier.stopObserving()
    await recorderTask.value
    let firstSignal = recorder.signals.first
    let secondSignal = recorder.signals.dropFirst().first
    XCTAssertEqual(
      firstSignal,
      WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged))
    XCTAssertEqual(
      secondSignal,
      WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged))
    XCTAssertEqual(observer.closeCount, 1)
  }

  func testMissingPIDAndUnknownLaunchDatesKeepExistingObserver() async {
    let processIdentifier: Int32 = 74_015
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let observer = factory.observers.first else {
      XCTFail("Scoped observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.applications = []
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationTermination(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: nil, isTerminated: true))
    let reconciliationFinished = await waitForCondition(timeout: .seconds(5)) {
      recorder.signals.count >= 2
    }
    XCTAssertTrue(reconciliationFinished)
    XCTAssertEqual(observer.closeCount, 0)
    XCTAssertEqual(
      recorder.signals,
      [
        WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged),
        WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged),
      ])
    notifier.stopObserving()
    await recorderTask.value
    XCTAssertEqual(observer.closeCount, 1)
  }

  func testConfirmedTerminationRequiresMatchingLaunchDateToRetireObserver() async {
    let processIdentifier: Int32 = 74_012
    let bundleIdentifier = "example.editor"
    let launchDate = Date(timeIntervalSince1970: 8_200)
    let catalog = FakeRunningApplicationCatalog(
      applications: [
        ApplicationProcessSnapshot(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
          launchDate: launchDate)
      ])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let observer = factory.observers.first else {
      XCTFail("Scoped observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.applications = []
    notifier.handleApplicationTermination(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: launchDate, isTerminated: true))
    XCTAssertEqual(observer.closeCount, 1)
    notifier.stopObserving()
    var iterator = stream.makeAsyncIterator()
    let signal = await iterator.next()
    XCTAssertEqual(
      signal,
      WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .applicationTerminated))
  }

  func testOutOfScopePIDReuseClosesOldObserverWithoutRegisteringReplacement() async {
    let processIdentifier: Int32 = 74_004
    let originalBundle = "example.editor"
    let replacementBundle = "example.unrelated"
    let catalog = FakeRunningApplicationCatalog(
      applications: [
        ApplicationProcessSnapshot(
          processIdentifier: processIdentifier, bundleIdentifier: originalBundle, launchDate: nil)
      ])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [originalBundle])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let oldObserver = factory.observers.first else {
      XCTFail("Original scoped observer was not created")
      notifier.stopObserving()
      return
    }

    let replacement = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: replacementBundle,
      launchDate: Date(timeIntervalSince1970: 7_500))
    catalog.applications = [replacement]
    notifier.handleApplicationLaunch(replacement)
    XCTAssertEqual(oldObserver.closeCount, 1)
    XCTAssertEqual(factory.observers.count, 1)
    notifier.stopObserving()
  }

  func testUnconfirmedOutOfScopeLaunchDoesNotRetireExistingObserver() async {
    let processIdentifier: Int32 = 74_007
    let originalBundle = "example.editor"
    let replacementBundle = "example.unrelated"
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: originalBundle, launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [originalBundle])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let oldObserver = factory.observers.first else {
      XCTFail("Original scoped observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.missingProcessLookups = 1
    notifier.handleApplicationLaunch(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: replacementBundle,
        launchDate: Date(timeIntervalSince1970: 7_550)))
    XCTAssertEqual(oldObserver.closeCount, 0)
    XCTAssertEqual(factory.observers.count, 1)
    notifier.stopObserving()
    XCTAssertEqual(oldObserver.closeCount, 1)
  }

  func testKnownOldTerminationDoesNotCloseOrMislabelNewObserverWhenPIDLookupIsMissing() async {
    let processIdentifier: Int32 = 74_008
    let bundleIdentifier = "example.editor"
    let oldLaunchDate = Date(timeIntervalSince1970: 7_570)
    let currentLaunchDate = Date(timeIntervalSince1970: 7_580)
    let current = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: currentLaunchDate)
    let catalog = FakeRunningApplicationCatalog(applications: [current])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let currentObserver = factory.observers.first else {
      XCTFail("Current observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.applications = []
    notifier.handleApplicationTermination(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: oldLaunchDate, isTerminated: true))
    XCTAssertEqual(currentObserver.closeCount, 0)
    var iterator = stream.makeAsyncIterator()
    let signal = await iterator.next()
    XCTAssertEqual(
      signal, WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged))
    notifier.stopObserving()
    let additionalSignal = await iterator.next()
    XCTAssertNil(additionalSignal)
  }

  func testSameBundlePIDReuseWithUnknownTerminationDateRebuildsCurrentObserver() async {
    let processIdentifier: Int32 = 74_005
    let bundleIdentifier = "example.editor"
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard let oldObserver = factory.observers.first else {
      XCTFail("Original scoped observer was not created")
      notifier.stopObserving()
      return
    }

    let replacementDate = Date(timeIntervalSince1970: 7_600)
    catalog.applications = [
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: replacementDate)
    ]
    let signalTask = Task { @MainActor in
      var iterator = stream.makeAsyncIterator()
      return await iterator.next()
    }
    notifier.handleApplicationTermination(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: nil, isTerminated: true))
    let replacementCreated = await waitForCondition { factory.observers.count >= 2 }
    XCTAssertTrue(replacementCreated)
    let signalTimeout = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      signalTask.cancel()
    }
    let signal = await signalTask.value
    signalTimeout.cancel()

    XCTAssertEqual(factory.observers.count, 2)
    XCTAssertEqual(oldObserver.closeCount, 1)
    XCTAssertEqual(factory.observers.last?.registrationToken.identity.launchDate, replacementDate)
    XCTAssertEqual(
      signal, WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged))
    notifier.stopObserving()
  }

  func testLateEnumeratedLaunchPublishesReconciliationSignalAfterObserverRegistration() async {
    let processIdentifier: Int32 = 74_006
    let bundleIdentifier = "example.editor"
    let launchDate = Date(timeIntervalSince1970: 7_700)
    let launchedApplication = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: launchDate)
    let catalog = FakeRunningApplicationCatalog(applications: [launchedApplication])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(observerCreated)
    guard factory.observers.count == 1 else {
      XCTFail("Initial scoped observer was not created")
      notifier.stopObserving()
      return
    }

    catalog.missingProcessLookups = 1
    catalog.emptyEnumerationResponses = 2
    let signalTask = Task { @MainActor in
      var iterator = stream.makeAsyncIterator()
      return await iterator.next()
    }
    notifier.handleApplicationLaunch(launchedApplication)
    let replacementCreated = await waitForCondition { factory.observers.count >= 2 }
    XCTAssertTrue(replacementCreated)
    let signalTimeout = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      signalTask.cancel()
    }
    let signal = await signalTask.value
    signalTimeout.cancel()
    XCTAssertEqual(factory.observers.count, 2)
    XCTAssertEqual(
      factory.observers.last?.registrationToken.identity.launchDate, launchDate)
    XCTAssertEqual(
      signal, WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged))
    notifier.stopObserving()
  }

  func testForcedRefreshExhaustionKeepsUnconfirmedObserverAndPublishesReconciliation() async {
    let processIdentifier: Int32 = 74_009
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 7_900))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(initialObserverCreated)
    guard let observer = factory.observers.first else {
      XCTFail("Initial scoped observer was not created")
      notifier.stopObserving()
      return
    }
    let initialEnumerationCount = catalog.enumerationCount
    catalog.applications = []

    let recorder = FakeWindowChangeSignalRecorder()
    let reconciliationTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationLaunch(
      ApplicationProcessSnapshot(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: application.launchDate))
    let reconciliationPublished = await waitForCondition(timeout: .seconds(3)) {
      !recorder.signals.isEmpty
    }
    XCTAssertTrue(reconciliationPublished)
    XCTAssertEqual(
      catalog.enumerationCount,
      initialEnumerationCount
        + 3 * MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts)
    XCTAssertEqual(observer.closeCount, 0)
    notifier.stopObserving()
    await reconciliationTask.value
    XCTAssertEqual(
      recorder.signals,
      [WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged)])
    XCTAssertEqual(observer.closeCount, 1)
  }

  func testForcedRefreshRetriesAfterObserverFactoryFailureAndResolvesOnRegistration() async {
    let processIdentifier: Int32 = 74_013
    let bundleIdentifier = "example.editor"
    let launchDate = Date(timeIntervalSince1970: 8_300)
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: launchDate)
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(initialObserverCreated)
    guard let initialObserver = factory.observers.first else {
      XCTFail("Initial scoped observer was not created")
      notifier.stopObserving()
      return
    }

    factory.failuresRemaining = 1
    catalog.missingProcessLookups = 1
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationLaunch(application)
    let retryResolved = await waitForCondition(timeout: .seconds(3)) {
      !recorder.signals.isEmpty
    }
    XCTAssertTrue(retryResolved)
    XCTAssertEqual(factory.creationAttempts, 3)
    XCTAssertEqual(initialObserver.closeCount, 1)
    XCTAssertEqual(factory.observers.last?.registrationToken.identity.launchDate, launchDate)
    notifier.stopObserving()
    await recorderTask.value
    XCTAssertEqual(
      recorder.signals,
      [WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .windowSetChanged)])
  }

  func testForcedRefreshPendingDuringBackoffSurvivesAllowedScopeChange() async {
    let processIdentifier: Int32 = 74_028
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 9_600))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let sleeper = SuspendedObserverRetrySleeper()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await sleeper.sleep(for: duration) },
      retryNow: { clock.now() })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { factory.observers.count == 1 }
    XCTAssertTrue(initialObserverCreated)

    factory.failuresRemaining = 1
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationLaunch(application)
    let retryWasScheduled = await waitForCondition {
      sleeper.didSuspend && notifier.pendingForcedProcessCountForTesting == 1
    }
    XCTAssertTrue(retryWasScheduled)

    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let carriedRetryWasScheduled = await waitForCondition {
      sleeper.sleepDurations.count == 2 && sleeper.suspendedSleepCount == 1
    }
    XCTAssertTrue(carriedRetryWasScheduled)
    clock.advance(by: .milliseconds(25))
    sleeper.resumeAllSuspendedSleeps()
    let retryResolved = await waitForCondition(timeout: .seconds(3)) {
      factory.creationAttempts == 3
        && notifier.pendingForcedProcessCountForTesting == 0
        && factory.observers.last?.registrationToken.identity.launchDate == application.launchDate
    }
    XCTAssertTrue(retryResolved)
    XCTAssertEqual(factory.creationAttempts, 3)
    XCTAssertTrue(
      recorder.signals.contains(
        WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .applicationLaunched)))
    notifier.stopObserving()
    await recorderTask.value
  }

  func testAllowedScopeRefreshDoesNotBypassForcedRetryDeadline() async {
    let processIdentifier: Int32 = 74_038
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 9_700))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await clock.sleep(for: duration) },
      retryNow: { clock.now() })
    let stream = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { factory.observers.count == 1 }
    XCTAssertTrue(initialObserverCreated)
    guard initialObserverCreated else { notifier.stopObserving(); return }

    factory.failuresRemaining = 1
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.handleApplicationLaunch(application)
    let firstDeadlineScheduled = await waitForCondition {
      clock.sleepDurations == [.milliseconds(25)]
        && notifier.pendingForcedProcessCountForTesting == 1
    }
    XCTAssertTrue(firstDeadlineScheduled)

    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let carriedDeadlineObserved = await waitForCondition {
      clock.sleepDurations == [.milliseconds(25), .milliseconds(25)]
        && clock.suspendedSleepCount == 1
    }
    XCTAssertTrue(carriedDeadlineObserved)
    XCTAssertEqual(factory.creationAttempts, 2)

    clock.advance(by: .milliseconds(24))
    do { try await Task.sleep(for: .milliseconds(10)) } catch {}
    XCTAssertEqual(factory.creationAttempts, 2)
    XCTAssertEqual(clock.suspendedSleepCount, 1)

    clock.advance(by: .milliseconds(1))
    let retryCompleted = await waitForCondition(timeout: .seconds(3)) {
      factory.creationAttempts == 3 && notifier.pendingForcedProcessCountForTesting == 0
    }
    XCTAssertTrue(retryCompleted)
    XCTAssertEqual(factory.creationAttempts, 3)
    notifier.stopObserving()
    await recorderTask.value
  }

  func testUnknownLaunchDateMarksObserverUnavailableWithoutRepeatedRegistration() async {
    let application = ApplicationProcessSnapshot(
      processIdentifier: 74_029, bundleIdentifier: "example.editor", launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    factory.failuresRemaining =
      MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }

    notifier.refreshObservers(forBundleIdentifiers: ["example.editor"])
    let unavailableWasPublished = await waitForCondition {
      recorder.signals.contains(
        WindowChangeSignal(bundleIdentifier: "example.editor", kind: .observerUnavailable))
    }

    XCTAssertTrue(unavailableWasPublished)
    XCTAssertEqual(factory.creationAttempts, 1)
    notifier.stopObserving()
    await recorderTask.value
  }

  func testLargeRetryBatchUsesOneBackoffWaitForAllProcesses() async {
    let bundleIdentifier = "example.editor"
    let applications = (0..<256).map { index in
      ApplicationProcessSnapshot(
        processIdentifier: Int32(75_000 + index), bundleIdentifier: bundleIdentifier,
        launchDate: Date(timeIntervalSince1970: TimeInterval(10_000 + index)))
    }
    let catalog = FakeRunningApplicationCatalog(applications: applications)
    let factory = FakeProcessWindowObserverFactory()
    factory.failuresRemaining = applications.count
    let sleeper = SuspendedObserverRetrySleeper()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await sleeper.sleep(for: duration) },
      retryNow: { clock.now() })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])

    let batchReachedBackoff = await waitForCondition(timeout: .seconds(5)) {
      sleeper.didSuspend && notifier.pendingForcedProcessCountForTesting == applications.count
    }
    XCTAssertTrue(batchReachedBackoff)
    XCTAssertEqual(factory.creationAttempts, applications.count)
    XCTAssertEqual(sleeper.sleepDurations, [.milliseconds(25)])

    XCTAssertEqual(notifier.forcedProcessRetryIdentityCountForTesting, applications.count)
    notifier.stopObserving()
    XCTAssertEqual(notifier.forcedProcessRetryIdentityCountForTesting, 0)
    let cancelledSleeperWasRemoved = await waitForCondition(timeout: .seconds(2)) {
      sleeper.suspendedSleepCount == 0
    }
    XCTAssertTrue(cancelledSleeperWasRemoved)
    if !cancelledSleeperWasRemoved { sleeper.resumeAllSuspendedSleeps() }
    XCTAssertEqual(factory.creationAttempts, applications.count)
  }

  func testMixedRetryBatchWaitsOnceForLargestBackoff() async {
    let bundleIdentifier = "example.editor"
    let firstProcessIdentifier: Int32 = 75_301
    let secondProcessIdentifier: Int32 = 75_302
    let applications = [
      ApplicationProcessSnapshot(
        processIdentifier: firstProcessIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: Date(timeIntervalSince1970: 10_301)),
      ApplicationProcessSnapshot(
        processIdentifier: secondProcessIdentifier, bundleIdentifier: bundleIdentifier,
        launchDate: Date(timeIntervalSince1970: 10_302)),
    ]
    let catalog = FakeRunningApplicationCatalog(applications: applications)
    let factory = FakeProcessWindowObserverFactory()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await clock.sleep(for: duration) },
      retryNow: { clock.now() })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserversCreated = await waitForCondition { factory.observers.count == 2 }
    XCTAssertTrue(initialObserversCreated)
    guard initialObserversCreated else { notifier.stopObserving(); return }

    factory.failuresByProcessIdentifier = [firstProcessIdentifier: 2, secondProcessIdentifier: 1]
    notifier.handleApplicationLaunch(applications[0])
    let firstBatchBackoffScheduled = await waitForCondition(timeout: .seconds(5)) {
      clock.sleepDurations == [.milliseconds(25)]
        && notifier.pendingForcedProcessCountForTesting == 1
    }
    XCTAssertTrue(firstBatchBackoffScheduled)
    XCTAssertEqual(factory.creationAttempts, 3)

    notifier.handleApplicationLaunch(applications[1])
    let secondRequestQueued = await waitForCondition {
      notifier.pendingForcedProcessCountForTesting == 2
        && clock.suspendedSleepCount == 1
    }
    XCTAssertTrue(secondRequestQueued)
    clock.advance(by: .milliseconds(25))
    let mixedAttemptBackoffScheduled = await waitForCondition(timeout: .seconds(5)) {
      clock.sleepDurations == [.milliseconds(25), .milliseconds(50)]
        && clock.suspendedSleepCount == 1
        && notifier.pendingForcedProcessCountForTesting == 2
    }
    XCTAssertTrue(mixedAttemptBackoffScheduled)
    XCTAssertEqual(factory.creationAttempts, 5)

    clock.advance(by: .milliseconds(49))
    do { try await Task.sleep(for: .milliseconds(10)) } catch {}
    XCTAssertEqual(factory.creationAttempts, 5)
    XCTAssertEqual(notifier.pendingForcedProcessCountForTesting, 2)
    XCTAssertEqual(clock.suspendedSleepCount, 1)

    clock.advance(by: .milliseconds(1))
    let finalRetryCompleted = await waitForCondition(timeout: .seconds(5)) {
      factory.creationAttempts == 7 && notifier.pendingForcedProcessCountForTesting == 0
    }
    XCTAssertTrue(finalRetryCompleted)
    XCTAssertEqual(factory.creationAttempts, 7)
    notifier.stopObserving()
  }

  func testSameBundlePIDReuseStartsRetryPolicyForNewProcess() async {
    let processIdentifier: Int32 = 75_303
    let bundleIdentifier = "example.editor"
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_303))
    let replacement = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_304))
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let factory = FakeProcessWindowObserverFactory()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await clock.sleep(for: duration) },
      retryNow: { clock.now() })
    defer { notifier.stopObserving() }

    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { factory.observers.count == 1 }
    XCTAssertTrue(initialObserverCreated)
    guard initialObserverCreated else { return }

    factory.failuresByProcessIdentifier = [processIdentifier: 2]
    notifier.handleApplicationLaunch(original)
    let secondRetryDeadlineScheduled = await waitForCondition {
      factory.creationAttempts == 2
        && notifier.pendingForcedProcessCountForTesting == 1
        && clock.sleepDurations == [.milliseconds(25)]
        && clock.suspendedSleepCount == 1
    }
    XCTAssertTrue(secondRetryDeadlineScheduled)

    clock.advance(by: .milliseconds(25))
    let secondAttemptFailed = await waitForCondition {
      factory.creationAttempts == 3
        && clock.sleepDurations == [.milliseconds(25), .milliseconds(50)]
        && clock.suspendedSleepCount == 1
    }
    XCTAssertTrue(secondAttemptFailed)

    catalog.applications = [replacement]
    factory.failuresByProcessIdentifier[processIdentifier] = 1
    notifier.handleApplicationLaunch(replacement)
    let newProcessUsesFirstRetryDelay = await waitForCondition {
      factory.creationAttempts == 4
        && clock.sleepDurations == [.milliseconds(25), .milliseconds(50), .milliseconds(25)]
        && clock.suspendedSleepCount == 1
    }
    XCTAssertTrue(
      newProcessUsesFirstRetryDelay,
      "attempts=\(factory.creationAttempts), delays=\(clock.sleepDurations), sleepers=\(clock.suspendedSleepCount), pending=\(notifier.pendingForcedProcessCountForTesting)"
    )
    XCTAssertEqual(notifier.pendingForcedProcessCountForTesting, 1)

    clock.advance(by: .milliseconds(25))
    let replacementRetryCompleted = await waitForCondition {
      factory.creationAttempts == 5
        && notifier.pendingForcedProcessCountForTesting == 0
        && factory.observers.last?.registrationToken.identity.launchDate == replacement.launchDate
    }
    XCTAssertTrue(replacementRetryCompleted)
  }

  func testRetryStateDoesNotLeakAcrossPIDReuseWhenCatalogTemporarilyOmitsPID() async {
    let processIdentifier: Int32 = 75_306
    let bundleIdentifier = "example.editor"
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_306))
    let replacement = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_307))
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let factory = FakeProcessWindowObserverFactory()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await clock.sleep(for: duration) },
      retryNow: { clock.now() })
    defer { notifier.stopObserving() }

    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { factory.observers.count == 1 }
    XCTAssertTrue(initialObserverCreated)
    guard initialObserverCreated else { return }

    catalog.applications = []
    notifier.handleApplicationLaunch(original)
    for expectedSleeps in 1...2 {
      let missingPIDBackoffScheduled = await waitForCondition {
        clock.sleepDurations.count == expectedSleeps
          && clock.suspendedSleepCount == 1
          && notifier.activeAndPendingForcedProcessCountForTesting == 1
      }
      XCTAssertTrue(missingPIDBackoffScheduled)
      guard missingPIDBackoffScheduled else { return }
      clock.advance(by: .milliseconds(25))
    }

    let missingProcessRetryScheduled = await waitForCondition {
      factory.creationAttempts == 1
        && clock.sleepDurations == [.milliseconds(25), .milliseconds(25), .milliseconds(25)]
        && clock.suspendedSleepCount == 1
        && notifier.pendingForcedProcessCountForTesting == 1
    }
    XCTAssertTrue(missingProcessRetryScheduled)
    guard missingProcessRetryScheduled else { return }
    XCTAssertEqual(
      notifier.forcedProcessRetryAttemptForTesting(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier),
      1)

    catalog.applications = [replacement]
    factory.failuresByProcessIdentifier[processIdentifier] = 1
    notifier.handleApplicationLaunch(replacement)
    XCTAssertNil(
      notifier.forcedProcessRetryAttemptForTesting(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier))
    let replacementUsesFirstRetryDelay = await waitForCondition {
      factory.creationAttempts == 2
        && clock.sleepDurations
          == [.milliseconds(25), .milliseconds(25), .milliseconds(25), .milliseconds(25)]
        && clock.suspendedSleepCount == 1
        && notifier.pendingForcedProcessCountForTesting == 1
        && notifier.forcedProcessRetryAttemptForTesting(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier) == 1
    }
    XCTAssertTrue(replacementUsesFirstRetryDelay)
    guard replacementUsesFirstRetryDelay else { return }

    clock.advance(by: .milliseconds(25))
    let replacementRetryResolved = await waitForCondition {
      factory.creationAttempts == 3
        && notifier.pendingForcedProcessCountForTesting == 0
        && factory.observers.last?.registrationToken.identity.launchDate == replacement.launchDate
    }
    XCTAssertTrue(replacementRetryResolved)
    notifier.stopObservingApplications()
    XCTAssertEqual(notifier.forcedProcessRetryIdentityCountForTesting, 0)
  }

  func testRetryStateResetsWhenBatchEnumerationDiscoversReusedPIDWithoutLaunchEvent() async {
    let processIdentifier: Int32 = 75_307
    let bundleIdentifier = "example.editor"
    let original = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_308))
    let replacement = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 10_309))
    let catalog = FakeRunningApplicationCatalog(applications: [original])
    let factory = FakeProcessWindowObserverFactory()
    let clock = FakeRetryClock()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { true },
      retrySleep: { duration in try await clock.sleep(for: duration) },
      retryNow: { clock.now() })
    defer { notifier.stopObserving() }

    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { factory.observers.count == 1 }
    XCTAssertTrue(initialObserverCreated)
    guard initialObserverCreated else { return }

    factory.failuresByProcessIdentifier[processIdentifier] = 1
    notifier.handleApplicationLaunch(original)
    let originalRetryScheduled = await waitForCondition {
      factory.creationAttempts == 2
        && clock.sleepDurations == [.milliseconds(25)]
        && clock.suspendedSleepCount == 1
        && notifier.pendingForcedProcessCountForTesting == 1
    }
    XCTAssertTrue(originalRetryScheduled)
    guard originalRetryScheduled else { return }
    XCTAssertEqual(
      notifier.forcedProcessRetryAttemptForTesting(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier),
      1)

    catalog.applications = [replacement]
    factory.failuresByProcessIdentifier[processIdentifier] = 1
    clock.advance(by: .milliseconds(25))
    let replacementRetryScheduled = await waitForCondition {
      factory.creationAttempts == 3
        && clock.sleepDurations == [.milliseconds(25), .milliseconds(25)]
        && clock.suspendedSleepCount == 1
        && notifier.forcedProcessRetryAttemptForTesting(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier) == 1
    }
    XCTAssertTrue(replacementRetryScheduled)
    guard replacementRetryScheduled else { return }

    clock.advance(by: .milliseconds(25))
    let replacementRetryResolved = await waitForCondition {
      factory.creationAttempts == 4
        && notifier.pendingForcedProcessCountForTesting == 0
        && factory.observers.last?.registrationToken.identity.launchDate == replacement.launchDate
    }
    XCTAssertTrue(replacementRetryResolved)
  }

  func testBundleRefreshQueuedDuringActiveObserverRefreshIsProcessed() async {
    let firstApplication = ApplicationProcessSnapshot(
      processIdentifier: 75_304, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 10_304))
    let secondApplication = ApplicationProcessSnapshot(
      processIdentifier: 75_305, bundleIdentifier: "example.terminal",
      launchDate: Date(timeIntervalSince1970: 10_305))
    let catalog = FakeRunningApplicationCatalog(applications: [firstApplication])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendFirstRefreshForBundleIdentifier = "example.editor"
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    defer {
      notifier.stopObserving()
      for observer in factory.observers { observer.releaseSuspendedRefresh() }
    }

    _ = notifier.windowChanges()
    notifier.refreshObserversForAllRunningApplications()
    let firstRefreshSuspended = await waitForCondition {
      factory.observers.first?.refreshDidSuspend == true
    }
    XCTAssertTrue(firstRefreshSuspended)
    guard firstRefreshSuspended else { return }

    catalog.applications = [firstApplication, secondApplication]
    notifier.refreshObservers(forBundleIdentifier: "example.terminal")
    XCTAssertEqual(notifier.pendingBundleRefreshCountForTesting, 1)
    factory.observers.first?.releaseSuspendedRefresh()

    let secondObserverCreated = await waitForCondition {
      factory.observers.contains {
        $0.registrationToken.processIdentifier == secondApplication.processIdentifier
          && $0.registrationToken.identity.bundleIdentifier == "example.terminal"
      }
    }
    XCTAssertTrue(secondObserverCreated)
    XCTAssertEqual(factory.creationAttempts, 2)
  }

  func testIncompleteWindowObservationRetriesAndResolvesAfterRefreshSucceeds() async {
    let processIdentifier: Int32 = 74_022
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 9_100))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    factory.windowRefreshFailuresRemaining = 1
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()

    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let retried = await waitForCondition(timeout: .seconds(3)) {
      factory.creationAttempts == 2 && (factory.observers.last?.refreshCount ?? 0) > 0
    }

    XCTAssertTrue(retried)
    XCTAssertEqual(factory.creationAttempts, 2)
    XCTAssertEqual(factory.observers.first?.closeCount, 1)
    XCTAssertEqual(factory.observers.last?.wasValidAfterRefresh, true)
    notifier.stopObserving()
  }

  func testIncompleteWindowObservationPublishesReconciliationAfterBoundedRetries() async {
    let processIdentifier: Int32 = 74_023
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 9_200))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    factory.windowRefreshFailuresRemaining =
      MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }

    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let exhausted = await waitForCondition(timeout: .seconds(5)) {
      recorder.signals.contains(
        WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .observerUnavailable))
    }

    XCTAssertTrue(exhausted)
    XCTAssertEqual(
      factory.creationAttempts,
      MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts)
    notifier.stopObserving()
    await recorderTask.value
    XCTAssertEqual(
      recorder.signals,
      [WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .observerUnavailable)])
  }

  func testForcedRefreshExhaustionAfterRepeatedObserverFactoryFailuresPublishesReconciliation()
    async
  {
    let processIdentifier: Int32 = 74_014
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 8_400))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    let stream = notifier.windowChanges()
    factory.failuresRemaining =
      MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts
    let recorder = FakeWindowChangeSignalRecorder()
    let recorderTask = Task { @MainActor in await recorder.consume(stream) }
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let exhausted = await waitForCondition(timeout: .seconds(5)) {
      factory.creationAttempts
        >= MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts
        && recorder.signals.contains(
          WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .observerUnavailable))
    }
    XCTAssertTrue(exhausted)
    XCTAssertEqual(
      factory.creationAttempts,
      MacAccessibilityWindowChangeNotifier.maximumForcedProcessRefreshAttempts)
    XCTAssertEqual(factory.failuresRemaining, 0)
    XCTAssertTrue(factory.observers.isEmpty)
    notifier.stopObserving()
    await recorderTask.value
    XCTAssertEqual(
      recorder.signals.last,
      WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: .observerUnavailable))
  }

  func testPendingBundleRefreshQueueCollapsesToOneFullRefreshAndRemainsBounded() async {
    let application = ApplicationProcessSnapshot(
      processIdentifier: 74_027, bundleIdentifier: "example.editor",
      launchDate: Date(timeIntervalSince1970: 9_500))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendNextCreation = true
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()
    notifier.refreshObserversForAllRunningApplications()

    let creationSuspended = await waitForCondition { factory.creationDidSuspend }
    XCTAssertTrue(creationSuspended)
    for index in 0..<(MacAccessibilityWindowChangeNotifier.maximumPendingBundleRefreshes + 40) {
      notifier.refreshObservers(forBundleIdentifier: "example.application.\(index)")
    }

    XCTAssertTrue(notifier.hasFullRefreshPendingForTesting)
    XCTAssertEqual(notifier.pendingBundleRefreshCountForTesting, 0)
    XCTAssertLessThanOrEqual(
      notifier.pendingBundleRefreshCountForTesting,
      MacAccessibilityWindowChangeNotifier.maximumPendingBundleRefreshes)

    notifier.stopObserving()
    factory.releaseSuspendedCreation()
    let lateObserverWasClosed = await waitForCondition {
      factory.observers.first?.closeCount == 1
    }
    XCTAssertTrue(lateObserverWasClosed)
  }

  func testTrustRevocationClosesObserversAndRestorationAllowsRebuild() async {
    let processIdentifier: Int32 = 74_010
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: nil)
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    let trustState = FakeAccessibilityTrustState()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { trustState.isTrusted })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialObserverCreated = await waitForCondition { !factory.observers.isEmpty }
    XCTAssertTrue(initialObserverCreated)
    guard let firstObserver = factory.observers.first else {
      XCTFail("Initial observer was not created")
      notifier.stopObserving()
      return
    }

    trustState.isTrusted = false
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    XCTAssertEqual(firstObserver.closeCount, 1)
    trustState.isTrusted = true
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let observerRebuilt = await waitForCondition { factory.observers.count >= 2 }
    XCTAssertTrue(observerRebuilt)
    XCTAssertEqual(factory.observers.count, 2)
    notifier.stopObserving()
  }

  func testTrustRevocationDuringObserverCreationClosesLateRegistration() async {
    let processIdentifier: Int32 = 74_016
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 8_500))
    let catalog = FakeRunningApplicationCatalog(applications: [application])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendNextCreation = true
    let trustState = FakeAccessibilityTrustState()
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory,
      accessibilityTrustCheck: { trustState.isTrusted })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let creationSuspended = await waitForCondition { factory.creationDidSuspend }
    XCTAssertTrue(creationSuspended)

    trustState.isTrusted = false
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    factory.releaseSuspendedCreation()
    let lateObserverClosed = await waitForCondition { factory.observers.first?.closeCount == 1 }
    XCTAssertTrue(lateObserverClosed)
    XCTAssertEqual(factory.observers.count, 1)
    XCTAssertEqual(factory.observers.first?.validityGate.isValid, false)
    notifier.stopObserving()
  }

  func testActiveForcedRefreshSurvivesScopeChangeWhenBundleRemainsAllowed() async {
    let processIdentifier: Int32 = 74_011
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 8_100))
    let catalog = FakeRunningApplicationCatalog(applications: [])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendFirstRefreshForBundleIdentifier = bundleIdentifier
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialBatchFinished = await waitForCondition { catalog.enumerationCount >= 3 }
    XCTAssertTrue(initialBatchFinished)

    catalog.applications = [application]
    notifier.handleApplicationLaunch(application)
    let activeObserverSuspended = await waitForCondition {
      factory.observers.first?.refreshDidSuspend == true
    }
    XCTAssertTrue(activeObserverSuspended)
    guard let oldObserver = factory.observers.first else {
      XCTFail("Forced refresh did not register its first observer")
      notifier.stopObserving()
      return
    }

    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier, "example.browser"])
    let requestReplayed = await waitForCondition { factory.observers.count >= 2 }
    XCTAssertTrue(requestReplayed)
    XCTAssertEqual(factory.observers.count, 2)
    XCTAssertEqual(oldObserver.closeCount, 1)
    XCTAssertEqual(
      factory.observers.last?.registrationToken.identity.bundleIdentifier, bundleIdentifier)
    XCTAssertGreaterThan(factory.observers.last?.refreshCount ?? 0, 0)
    oldObserver.releaseSuspendedRefresh()
    notifier.stopObserving()
  }

  func testActiveForcedRefreshIsDroppedWhenBundleLeavesScope() async {
    let processIdentifier: Int32 = 74_012
    let bundleIdentifier = "example.editor"
    let application = ApplicationProcessSnapshot(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(timeIntervalSince1970: 8_200))
    let catalog = FakeRunningApplicationCatalog(applications: [])
    let factory = FakeProcessWindowObserverFactory()
    factory.suspendFirstRefreshForBundleIdentifier = bundleIdentifier
    let notifier = MacAccessibilityWindowChangeNotifier(
      applicationCatalog: catalog, observerFactory: factory, accessibilityTrustCheck: { true })
    _ = notifier.windowChanges()
    notifier.refreshObservers(forBundleIdentifiers: [bundleIdentifier])
    let initialBatchFinished = await waitForCondition { catalog.enumerationCount >= 3 }
    XCTAssertTrue(initialBatchFinished)

    catalog.applications = [application]
    notifier.handleApplicationLaunch(application)
    let activeObserverSuspended = await waitForCondition {
      factory.observers.first?.refreshDidSuspend == true
    }
    XCTAssertTrue(activeObserverSuspended)
    guard let oldObserver = factory.observers.first else {
      XCTFail("Forced refresh did not register its first observer")
      notifier.stopObserving()
      return
    }

    notifier.refreshObservers(forBundleIdentifiers: ["example.browser"])
    let newScopeWasQueried = await waitForCondition {
      catalog.requestedScopes.filter { $0 == ["example.browser"] }.count >= 3
    }
    XCTAssertTrue(newScopeWasQueried)
    oldObserver.releaseSuspendedRefresh()
    let oldRefreshCompleted = await waitForCondition { oldObserver.wasValidAfterRefresh != nil }
    XCTAssertTrue(oldRefreshCompleted)
    XCTAssertEqual(oldObserver.closeCount, 1)
    XCTAssertEqual(factory.observers.count, 1)
    notifier.stopObserving()
  }
}

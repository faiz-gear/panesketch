import AppKit
import ApplicationServices
import Foundation
import PaneSketchApplication

private func yieldWindowChangeSignal(
  _ signal: WindowChangeSignal, to continuation: AsyncStream<WindowChangeSignal>.Continuation
) {
  guard case .dropped = continuation.yield(signal) else { return }
  _ = continuation.yield(
    WindowChangeSignal(scope: .allApplications, kind: .windowSetChanged))
}

struct ObserverRegistrationLedger {
  struct ProcessKey: Hashable, Sendable {
    var processIdentifier: Int32
    var bundleIdentifier: String
  }

  enum LaunchRefreshDecision: Equatable, Sendable {
    case refreshBundle(processIdentifier: Int32, bundleIdentifier: String)
    case rebuildCurrentProcess(
      processIdentifier: Int32, bundleIdentifier: String, publishLaunch: Bool)

    var signalKind: WindowChangeKind? {
      switch self {
      case .refreshBundle: nil
      case .rebuildCurrentProcess(_, _, let publishLaunch):
        publishLaunch ? .applicationLaunched : .windowSetChanged
      }
    }
  }

  enum TerminationRefreshDecision: Equatable, Sendable {
    case refreshCurrentProcess(processIdentifier: Int32, bundleIdentifier: String)
    case retireTerminatedProcess(processIdentifier: Int32, bundleIdentifier: String)
  }

  enum ForcedRefreshRetryDecision: Equatable, Sendable {
    case resolved
    case retry(attempt: Int)
    case exhausted
  }

  static func forcedRefreshIsMissing(
    _ requests: [String: Set<Int32>], availableProcesses: Set<ProcessKey>
  ) -> Bool {
    requests.contains { bundleIdentifier, processIdentifiers in
      processIdentifiers.contains { processIdentifier in
        !availableProcesses.contains(
          ProcessKey(processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier))
      }
    }
  }

  static func preservedForcedRefreshes(
    pending: [String: Set<Int32>], active: [String: Set<Int32>],
    allowedBundleIdentifiers: Set<String>
  ) -> [String: Set<Int32>] {
    var preserved = pending.filter { allowedBundleIdentifiers.contains($0.key) }
    for (bundleIdentifier, processIdentifiers) in active
    where allowedBundleIdentifiers.contains(bundleIdentifier) {
      preserved[bundleIdentifier, default: []].formUnion(processIdentifiers)
    }
    return preserved
  }

  static func shouldApplyRefreshBatchResults(
    batchGeneration: UInt64, currentGeneration: UInt64, isCancelled: Bool
  ) -> Bool {
    batchGeneration == currentGeneration && !isCancelled
  }

  static func isCurrentLifecycleNotification(
    capturedStreamGeneration: UInt64, currentStreamGeneration: UInt64
  ) -> Bool {
    capturedStreamGeneration == currentStreamGeneration
  }

  static func shouldRetireObservedProcessForLaunch(
    observedIdentity: Identity, notificationIdentity: Identity,
    notificationIsTerminated: Bool, currentIdentity: Identity?, currentIsTerminated: Bool?
  ) -> Bool {
    if let currentIdentity, currentIsTerminated == false {
      return !observedIdentity.matchesForRefresh(
        bundleIdentifier: currentIdentity.bundleIdentifier,
        launchDate: currentIdentity.launchDate)
    }
    guard notificationIsTerminated else { return false }
    if observedIdentity.bundleIdentifier != notificationIdentity.bundleIdentifier {
      return true
    }
    return observedIdentity.matchesTermination(
      bundleIdentifier: notificationIdentity.bundleIdentifier,
      launchDate: notificationIdentity.launchDate)
  }

  static func shouldRetireObservedProcessForTermination(
    observedIdentity: Identity, terminationIdentity: Identity,
    currentIdentity: Identity?, currentIsTerminated: Bool?
  ) -> Bool {
    guard observedIdentity.bundleIdentifier == terminationIdentity.bundleIdentifier else {
      return false
    }
    if let observedDate = observedIdentity.launchDate,
      let terminatedDate = terminationIdentity.launchDate,
      observedDate != terminatedDate
    {
      return false
    }
    if let currentIdentity, currentIsTerminated == false {
      guard currentIdentity.bundleIdentifier != observedIdentity.bundleIdentifier else {
        return observedIdentity.matchesTermination(
          bundleIdentifier: terminationIdentity.bundleIdentifier,
          launchDate: terminationIdentity.launchDate)
      }
      return true
    }
    // When the process catalog is temporarily missing the PID, only a termination with the
    // same confidence level as the observed registration can retire it.
    return observedIdentity.matchesTermination(
      bundleIdentifier: terminationIdentity.bundleIdentifier,
      launchDate: terminationIdentity.launchDate)
  }

  static func hasKnownIdentityMismatch(_ first: Identity, _ second: Identity) -> Bool {
    first.bundleIdentifier != second.bundleIdentifier
      || (first.launchDate != nil && second.launchDate != nil
        && first.launchDate != second.launchDate)
  }

  static func confirmsTermination(
    observedIdentity: Identity?, terminationIdentity: Identity
  ) -> Bool {
    guard let observedIdentity else { return false }
    return observedIdentity.matchesTermination(
      bundleIdentifier: terminationIdentity.bundleIdentifier,
      launchDate: terminationIdentity.launchDate)
  }

  static func shouldCollapseForcedRefreshQueue(
    pendingCount: Int, alreadyPending: Bool, maximum: Int
  ) -> Bool {
    !alreadyPending && pendingCount >= maximum
  }

  static func shouldPublishForcedRefreshReconciliation(
    wasFound: Bool, isExhausted: Bool, requested: Bool
  ) -> Bool {
    requested && (wasFound || isExhausted)
  }

  static func shouldObserveBundle(
    _ bundleIdentifier: String, observesAllApplications: Bool, allowedBundleIdentifiers: Set<String>
  ) -> Bool {
    observesAllApplications || allowedBundleIdentifiers.contains(bundleIdentifier)
  }

  static func forcedRefreshRetryDecision(
    currentAttempt: Int, wasFound: Bool, maximumAttempts: Int
  ) -> ForcedRefreshRetryDecision {
    guard !wasFound else { return .resolved }
    let nextAttempt = currentAttempt + 1
    return nextAttempt < maximumAttempts ? .retry(attempt: nextAttempt) : .exhausted
  }

  static func forcedRefreshRetryDelayMilliseconds(forAttempt attempt: Int) -> Int {
    let exponent = min(max(attempt - 1, 0), 4)
    return 25 * (1 << exponent)
  }

  struct Identity: Equatable, Sendable {
    var bundleIdentifier: String
    var launchDate: Date?

    func matchesForRefresh(bundleIdentifier: String, launchDate: Date?) -> Bool {
      self.bundleIdentifier == bundleIdentifier && self.launchDate == launchDate
    }

    func matchesTermination(bundleIdentifier: String, launchDate: Date?) -> Bool {
      guard let launchDate, let selfLaunchDate = self.launchDate else { return false }
      return self.bundleIdentifier == bundleIdentifier && selfLaunchDate == launchDate
    }

    func launchRefreshDecision(
      processIdentifier: Int32, notificationIsTerminated: Bool, currentIsTerminated: Bool?,
      currentBundleIdentifier: String?, currentLaunchDate: Date?
    ) -> LaunchRefreshDecision {
      guard currentIsTerminated == false, currentBundleIdentifier == bundleIdentifier else {
        return .refreshBundle(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
      }
      let publishLaunch =
        !notificationIsTerminated && launchDate != nil
        && launchDate == currentLaunchDate
      return .rebuildCurrentProcess(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        publishLaunch: publishLaunch)
    }

    func terminationRefreshDecision(
      processIdentifier: Int32, currentIsTerminated: Bool?, currentBundleIdentifier: String?,
      currentLaunchDate: Date?
    ) -> TerminationRefreshDecision {
      guard currentIsTerminated == false, currentBundleIdentifier == bundleIdentifier else {
        return .retireTerminatedProcess(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
      }
      if let launchDate, let currentLaunchDate, launchDate == currentLaunchDate {
        return .retireTerminatedProcess(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
      }
      return .refreshCurrentProcess(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
    }
  }

  struct Token: Equatable, Sendable {
    var processIdentifier: Int32
    var generation: UInt64
    var identity: Identity
  }

  private var generations: [Int32: UInt64] = [:]
  private var activeTokens: [Int32: Token] = [:]

  mutating func activate(
    processIdentifier: Int32, bundleIdentifier: String, launchDate: Date?
  ) -> Token {
    let generation = generations[processIdentifier, default: 0] &+ 1
    generations[processIdentifier] = generation
    let token = Token(
      processIdentifier: processIdentifier, generation: generation,
      identity: Identity(bundleIdentifier: bundleIdentifier, launchDate: launchDate))
    activeTokens[processIdentifier] = token
    return token
  }

  mutating func invalidate(_ token: Token) {
    guard isCurrent(token) else { return }
    generations[token.processIdentifier] = token.generation &+ 1
    activeTokens.removeValue(forKey: token.processIdentifier)
  }

  mutating func invalidate(
    processIdentifier: Int32, bundleIdentifier: String, launchDate: Date?
  ) -> Token? {
    guard let token = activeTokens[processIdentifier],
      token.identity.matchesTermination(bundleIdentifier: bundleIdentifier, launchDate: launchDate)
    else { return nil }
    invalidate(token)
    return token
  }

  func isCurrent(_ token: Token) -> Bool {
    generations[token.processIdentifier] == token.generation
      && activeTokens[token.processIdentifier] == token
  }

  func currentToken(for processIdentifier: Int32) -> Token? {
    activeTokens[processIdentifier]
  }
}

/// Publishes only semantic AX change kinds. Window titles, references and frames never leave the
/// Accessibility adapter through this notification stream.
@MainActor
public final class MacAccessibilityWindowChangeNotifier: WindowChangeNotificationPort {
  static let maximumBufferedWindowChanges = 64
  static let maximumPendingBundleRefreshes = 256
  static let maximumPendingForcedProcessRefreshes = 256
  static let maximumForcedProcessRefreshAttempts = 8

  private enum ObserverRegistrationAttempt {
    case registered
    case retryableFailure
    case identityUnconfirmed
    case cancelled
  }

  private struct ObservedApplication {
    var observer: any ProcessWindowObserverPort
    var validityGate: ObserverValidityGate
    var bundleIdentifier: String
    var launchDate: Date?
    var registrationToken: ObserverRegistrationLedger.Token
  }

  private var stream: AsyncStream<WindowChangeSignal>?
  private var continuation: AsyncStream<WindowChangeSignal>.Continuation?
  private var observedApplications: [pid_t: ObservedApplication] = [:]
  private var pendingObserverGates: [UUID: ObserverValidityGate] = [:]
  private var workspaceObservers: [NSObjectProtocol] = []
  private var observerRefreshTask: Task<Void, Never>?
  private var pendingBundleIdentifiers: Set<String> = []
  private var pendingForcedProcessRefreshes: [String: Set<pid_t>] = [:]
  private var activeForcedProcessRefreshes: [String: Set<pid_t>] = [:]
  private var pendingForcedProcessReconciliations: [String: Set<pid_t>] = [:]
  private var activeForcedProcessReconciliations: [String: Set<pid_t>] = [:]
  private var forcedProcessRefreshAttempts: [String: [pid_t: Int]] = [:]
  private var forcedProcessRetryNotBefore: [String: [pid_t: ContinuousClock.Instant]] = [:]
  private var forcedProcessRetryIdentities: [String: [pid_t: ObserverRegistrationLedger.Identity]] =
    [:]
  private var activeForcedProcessRefreshCount = 0
  private var forceRebuildAllObserversPending = false
  private var observesAllRunningApplications = false
  private var allowedBundleIdentifiers: Set<String> = []
  private var refreshAllApplicationsPending = false
  private var observerGeneration: UInt64 = 0
  private var streamGeneration: UInt64 = 0
  private var observerRegistrationLedger = ObserverRegistrationLedger()
  private let applicationCatalog: any RunningApplicationCatalogPort
  private let observerFactory: any ProcessWindowObserverFactoryPort
  private let accessibilityTrustCheck: @MainActor () -> Bool
  private let retrySleep: @MainActor (Duration) async throws -> Void
  private let retryNow: @MainActor () -> ContinuousClock.Instant

  var pendingBundleRefreshCountForTesting: Int { pendingBundleIdentifiers.count }

  var pendingForcedProcessCountForTesting: Int {
    pendingForcedProcessRefreshes.values.reduce(0) { $0 + $1.count }
  }

  var activeAndPendingForcedProcessCountForTesting: Int {
    activeForcedProcessRefreshCount + pendingForcedProcessCountForTesting
  }

  var forcedProcessRetryIdentityCountForTesting: Int {
    forcedProcessRetryIdentities.values.reduce(0) { $0 + $1.count }
  }

  func forcedProcessRetryAttemptForTesting(
    processIdentifier: pid_t, bundleIdentifier: String
  ) -> Int? {
    forcedProcessRefreshAttempts[bundleIdentifier]?[processIdentifier]
  }

  var hasFullRefreshPendingForTesting: Bool { refreshAllApplicationsPending }

  public convenience init() {
    let applicationCatalog = WorkspaceRunningApplicationCatalog()
    self.init(
      applicationCatalog: applicationCatalog,
      observerFactory: MacAccessibilityProcessWindowObserverFactory(
        applicationCatalog: applicationCatalog))
  }

  init(
    applicationCatalog: any RunningApplicationCatalogPort,
    observerFactory: any ProcessWindowObserverFactoryPort,
    accessibilityTrustCheck: @escaping @MainActor () -> Bool = AXIsProcessTrusted,
    retrySleep: @escaping @MainActor (Duration) async throws -> Void = { duration in
      try await Task.sleep(for: duration)
    },
    retryNow: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.applicationCatalog = applicationCatalog
    self.observerFactory = observerFactory
    self.accessibilityTrustCheck = accessibilityTrustCheck
    self.retrySleep = retrySleep
    self.retryNow = retryNow
  }

  isolated deinit {
    for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    for application in observedApplications.values { application.observer.close() }
    for gate in pendingObserverGates.values { gate.invalidate() }
    continuation?.finish()
  }

  public func windowChanges() -> AsyncStream<WindowChangeSignal> {
    if let stream { return stream }
    streamGeneration &+= 1
    let generation = streamGeneration
    let (newStream, newContinuation) = AsyncStream.makeStream(
      of: WindowChangeSignal.self,
      bufferingPolicy: .bufferingNewest(Self.maximumBufferedWindowChanges))
    stream = newStream
    continuation = newContinuation
    newContinuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.stopObserving(ifStreamGeneration: generation)
      }
    }
    observeWorkspaceLifecycle()
    return newStream
  }

  /// Ends the stream and immediately invalidates every observer gate. Workspace registrations are
  /// removed before return. AX source and callback-context cleanup is queued asynchronously on the
  /// observer runtime. Calling this repeatedly is safe.
  public func stopObserving() {
    streamGeneration &+= 1
    let activeContinuation = continuation
    continuation = nil
    stream = nil
    activeContinuation?.finish()
    stopObservingApplications()
    let center = NSWorkspace.shared.notificationCenter
    for token in workspaceObservers { center.removeObserver(token) }
    workspaceObservers.removeAll()
  }

  private func stopObserving(ifStreamGeneration generation: UInt64) {
    guard generation == streamGeneration else { return }
    stopObserving()
  }

  public func refreshObservers(forBundleIdentifier bundleIdentifier: String) {
    guard isBundleInObserverScope(bundleIdentifier) else { return }
    guard continuation != nil, accessibilityTrustCheck() else {
      stopObservingApplications()
      return
    }
    enqueueBundleRefresh(bundleIdentifier)
    startObserverRefreshIfNeeded()
  }

  private func enqueueBundleRefresh(_ bundleIdentifier: String) {
    guard !refreshAllApplicationsPending else { return }
    guard !pendingBundleIdentifiers.contains(bundleIdentifier) else { return }
    guard pendingBundleIdentifiers.count < Self.maximumPendingBundleRefreshes else {
      pendingBundleIdentifiers.removeAll()
      refreshAllApplicationsPending = true
      forceRebuildAllObserversPending = true
      return
    }
    pendingBundleIdentifiers.insert(bundleIdentifier)
  }

  public func refreshObservers(forBundleIdentifiers bundleIdentifiers: Set<String>) {
    guard continuation != nil, accessibilityTrustCheck() else {
      stopObservingApplications()
      return
    }
    observerGeneration &+= 1
    observerRefreshTask?.cancel()
    observerRefreshTask = nil
    invalidatePendingObserverRegistrations()
    observesAllRunningApplications = false
    allowedBundleIdentifiers = bundleIdentifiers
    refreshAllApplicationsPending = false
    forceRebuildAllObserversPending = false
    if bundleIdentifiers.count > Self.maximumPendingBundleRefreshes {
      pendingBundleIdentifiers.removeAll()
      refreshAllApplicationsPending = true
      forceRebuildAllObserversPending = true
    } else {
      pendingBundleIdentifiers = bundleIdentifiers
    }
    pendingForcedProcessRefreshes = ObserverRegistrationLedger.preservedForcedRefreshes(
      pending: pendingForcedProcessRefreshes, active: activeForcedProcessRefreshes,
      allowedBundleIdentifiers: bundleIdentifiers)
    activeForcedProcessRefreshes.removeAll()
    pendingForcedProcessReconciliations = ObserverRegistrationLedger.preservedForcedRefreshes(
      pending: pendingForcedProcessReconciliations, active: activeForcedProcessReconciliations,
      allowedBundleIdentifiers: bundleIdentifiers)
    activeForcedProcessReconciliations.removeAll()
    activeForcedProcessRefreshCount = 0
    forcedProcessRefreshAttempts = forcedProcessRefreshAttempts.filter {
      bundleIdentifiers.contains($0.key)
    }
    forcedProcessRetryNotBefore = forcedProcessRetryNotBefore.filter {
      bundleIdentifiers.contains($0.key)
    }
    forcedProcessRetryIdentities = forcedProcessRetryIdentities.filter {
      bundleIdentifiers.contains($0.key)
    }
    let outOfScopeProcessIdentifiers = observedApplications.compactMap { processIdentifier, app in
      bundleIdentifiers.contains(app.bundleIdentifier) ? nil : processIdentifier
    }
    for processIdentifier in outOfScopeProcessIdentifiers { removeObserver(for: processIdentifier) }
    if !bundleIdentifiers.isEmpty { startObserverRefreshIfNeeded() }
  }

  public func refreshObserversForAllRunningApplications() {
    guard continuation != nil, accessibilityTrustCheck() else {
      stopObservingApplications()
      return
    }
    observesAllRunningApplications = true
    allowedBundleIdentifiers.removeAll()
    refreshAllApplicationsPending = true
    pendingBundleIdentifiers.removeAll()
    startObserverRefreshIfNeeded()
  }

  private func startObserverRefreshIfNeeded() {
    guard observerRefreshTask == nil else { return }
    let generation = observerGeneration
    observerRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.processObserverRefreshRequests(generation: generation)
      guard generation == self.observerGeneration else { return }
      self.observerRefreshTask = nil
      if self.refreshAllApplicationsPending || !self.pendingBundleIdentifiers.isEmpty
        || !self.pendingForcedProcessRefreshes.isEmpty
      {
        self.startObserverRefreshIfNeeded()
      }
    }
  }

  private func processObserverRefreshRequests(generation: UInt64) async {
    while generation == observerGeneration, !Task.isCancelled {
      let forceRebuildAllObservers = forceRebuildAllObserversPending
      let refreshAll = refreshAllApplicationsPending
      let bundleIdentifiers = pendingBundleIdentifiers
      let forcedProcessRefreshes = pendingForcedProcessRefreshes
      let forcedProcessReconciliations =
        pendingForcedProcessReconciliations
        .filter { bundleIdentifier, processIdentifiers in
          guard let forcedProcessIdentifiers = forcedProcessRefreshes[bundleIdentifier] else {
            return false
          }
          return !processIdentifiers.isDisjoint(with: forcedProcessIdentifiers)
        }
      activeForcedProcessRefreshCount = forcedProcessRefreshes.values.reduce(0) { $0 + $1.count }
      activeForcedProcessRefreshes = forcedProcessRefreshes
      activeForcedProcessReconciliations = forcedProcessReconciliations
      refreshAllApplicationsPending = false
      forceRebuildAllObserversPending = false
      pendingBundleIdentifiers.removeAll()
      pendingForcedProcessRefreshes.removeAll()
      pendingForcedProcessReconciliations.removeAll()
      guard refreshAll || !bundleIdentifiers.isEmpty || !forcedProcessRefreshes.isEmpty else {
        return
      }
      let remainingRetryDelay = retryDelayRemaining(for: forcedProcessRefreshes)
      if remainingRetryDelay > .zero {
        do { try await retrySleep(remainingRetryDelay) } catch { return }
        guard generation == observerGeneration, !Task.isCancelled else { return }
      }

      var applications = applicationsForRefresh(
        refreshAll: refreshAll, bundleIdentifiers: bundleIdentifiers)
      for _ in 0..<2
      where
        requestedBundleIsMissing(bundleIdentifiers, from: applications)
        || forcedProcessIsMissing(forcedProcessRefreshes, from: applications)
      {
        do { try await retrySleep(.milliseconds(25)) } catch { return }
        guard generation == observerGeneration, !Task.isCancelled else { return }
        applications = applicationsForRefresh(
          refreshAll: refreshAll, bundleIdentifiers: bundleIdentifiers)
      }
      var incompleteWindowObservations: [String: Set<pid_t>] = [:]
      var retryableRegistrationFailures: [String: Set<pid_t>] = [:]
      var unconfirmedProcessIdentities: [String: Set<pid_t>] = [:]
      for application in applications {
        guard generation == observerGeneration, !Task.isCancelled else { return }
        guard !application.isTerminated else { continue }
        guard let bundleIdentifier = application.bundleIdentifier else { continue }
        guard isBundleInObserverScope(bundleIdentifier) else { continue }
        let processIdentifier = application.processIdentifier
        if forceRebuildAllObservers
          || forcedProcessRefreshes[bundleIdentifier]?.contains(processIdentifier) == true
        {
          removeObserver(for: processIdentifier)
        } else if let existing = observedApplications[processIdentifier],
          !existing.registrationToken.identity.matchesForRefresh(
            bundleIdentifier: bundleIdentifier, launchDate: application.launchDate)
        {
          removeObserver(for: processIdentifier)
        }
        if observedApplications[processIdentifier] == nil {
          switch await register(
            application, bundleIdentifier: bundleIdentifier, generation: generation)
          {
          case .registered, .cancelled:
            break
          case .retryableFailure:
            retryableRegistrationFailures[bundleIdentifier, default: []].insert(processIdentifier)
          case .identityUnconfirmed:
            unconfirmedProcessIdentities[bundleIdentifier, default: []].insert(processIdentifier)
          }
        }
        guard generation == observerGeneration, !Task.isCancelled else { return }
        if observedApplications[processIdentifier] != nil {
          let windowsAreObserved = await refreshWindowObservers(
            for: processIdentifier, generation: generation)
          if !windowsAreObserved {
            incompleteWindowObservations[bundleIdentifier, default: []].insert(processIdentifier)
          }
        }
        await Task.yield()
      }
      guard
        ObserverRegistrationLedger.shouldApplyRefreshBatchResults(
          batchGeneration: generation, currentGeneration: observerGeneration,
          isCancelled: Task.isCancelled)
      else { return }
      activeForcedProcessRefreshCount = 0
      activeForcedProcessRefreshes.removeAll()
      var refreshesToEvaluate = forcedProcessRefreshes
      for (bundleIdentifier, processIdentifiers) in incompleteWindowObservations {
        refreshesToEvaluate[bundleIdentifier, default: []].formUnion(processIdentifiers)
      }
      for (bundleIdentifier, processIdentifiers) in retryableRegistrationFailures {
        refreshesToEvaluate[bundleIdentifier, default: []].formUnion(processIdentifiers)
      }
      var exhaustedBundleIdentifiers = Set<String>()
      var observerUnavailableBundleIdentifiers = Set<String>()
      var reconciledBundleIdentifiers = Set<String>()
      retryBatch: for (bundleIdentifier, processIdentifiers) in refreshesToEvaluate {
        guard isBundleInObserverScope(bundleIdentifier) else { continue }
        for processIdentifier in processIdentifiers {
          guard
            ObserverRegistrationLedger.shouldApplyRefreshBatchResults(
              batchGeneration: generation, currentGeneration: observerGeneration,
              isCancelled: Task.isCancelled)
          else { return }
          let enumeratedApplication = applications.first {
            $0.processIdentifier == processIdentifier && $0.bundleIdentifier == bundleIdentifier
          }
          let observerIsRegistered =
            enumeratedApplication.map { application in
              observedApplications[processIdentifier]?.registrationToken.identity.matchesForRefresh(
                bundleIdentifier: bundleIdentifier,
                launchDate: application.launchDate) == true
            } ?? false
          let windowObservationIsComplete =
            incompleteWindowObservations[bundleIdentifier]?.contains(processIdentifier) != true
          let wasFound =
            enumeratedApplication != nil && observerIsRegistered && windowObservationIsComplete
          if let enumeratedApplication {
            resetForcedProcessRetryIfIdentityChanged(
              processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
              identity: ObserverRegistrationLedger.Identity(
                bundleIdentifier: bundleIdentifier, launchDate: enumeratedApplication.launchDate),
              wakePendingRefresh: false)
          }
          let currentAttempt = forcedProcessRefreshAttempts[bundleIdentifier, default: [:]][
            processIdentifier, default: 0]
          let requiresReconciliation =
            activeForcedProcessReconciliations[bundleIdentifier]?.contains(processIdentifier)
            == true
          switch ObserverRegistrationLedger.forcedRefreshRetryDecision(
            currentAttempt: currentAttempt, wasFound: wasFound,
            maximumAttempts: Self.maximumForcedProcessRefreshAttempts)
          {
          case .resolved:
            forcedProcessRefreshAttempts[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            forcedProcessRetryNotBefore[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            forcedProcessRetryIdentities[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            activeForcedProcessReconciliations[bundleIdentifier]?.remove(processIdentifier)
            if ObserverRegistrationLedger.shouldPublishForcedRefreshReconciliation(
              wasFound: wasFound, isExhausted: false, requested: requiresReconciliation)
            {
              reconciledBundleIdentifiers.insert(bundleIdentifier)
            }
          case .exhausted:
            forcedProcessRefreshAttempts[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            forcedProcessRetryNotBefore[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            forcedProcessRetryIdentities[bundleIdentifier]?.removeValue(forKey: processIdentifier)
            if enumeratedApplication == nil {
              exhaustedBundleIdentifiers.insert(bundleIdentifier)
            } else {
              observerUnavailableBundleIdentifiers.insert(bundleIdentifier)
            }
            activeForcedProcessReconciliations[bundleIdentifier]?.remove(processIdentifier)
          case .retry(let nextAttempt):
            let delay = Duration.milliseconds(
              ObserverRegistrationLedger.forcedRefreshRetryDelayMilliseconds(
                forAttempt: nextAttempt))
            forcedProcessRefreshAttempts[bundleIdentifier, default: [:]][processIdentifier] =
              nextAttempt
            forcedProcessRetryNotBefore[bundleIdentifier, default: [:]][processIdentifier] =
              retryNow().advanced(by: delay)
            if let enumeratedApplication {
              forcedProcessRetryIdentities[bundleIdentifier, default: [:]][processIdentifier] =
                ObserverRegistrationLedger.Identity(
                  bundleIdentifier: bundleIdentifier, launchDate: enumeratedApplication.launchDate)
            }
            let pendingCount = pendingForcedProcessRefreshes.values.reduce(0) { $0 + $1.count }
            if ObserverRegistrationLedger.shouldCollapseForcedRefreshQueue(
              pendingCount: pendingCount,
              alreadyPending: pendingForcedProcessRefreshes[bundleIdentifier]?.contains(
                processIdentifier) == true,
              maximum: Self.maximumPendingForcedProcessRefreshes)
            {
              collapseForcedRefreshQueueToCurrentScope()
              break retryBatch
            }
            enqueueBundleRefresh(bundleIdentifier)
            pendingForcedProcessRefreshes[bundleIdentifier, default: []].insert(processIdentifier)
            if requiresReconciliation {
              pendingForcedProcessReconciliations[bundleIdentifier, default: []].insert(
                processIdentifier)
              activeForcedProcessReconciliations[bundleIdentifier]?.remove(processIdentifier)
            }
          }
        }
      }
      let pendingRetryDelay = retryDelayRemaining(for: pendingForcedProcessRefreshes)
      if pendingRetryDelay > .zero {
        do { try await retrySleep(pendingRetryDelay) } catch {
          return
        }
        guard generation == observerGeneration, !Task.isCancelled else { return }
      }
      for bundleIdentifier in exhaustedBundleIdentifiers
      where isBundleInObserverScope(bundleIdentifier) {
        publish(bundleIdentifier, kind: .windowSetChanged)
      }
      observerUnavailableBundleIdentifiers.formUnion(unconfirmedProcessIdentities.keys)
      for bundleIdentifier in observerUnavailableBundleIdentifiers
      where isBundleInObserverScope(bundleIdentifier) {
        publish(bundleIdentifier, kind: .observerUnavailable)
      }
      for bundleIdentifier in reconciledBundleIdentifiers.subtracting(exhaustedBundleIdentifiers)
      where isBundleInObserverScope(bundleIdentifier) {
        publish(bundleIdentifier, kind: .windowSetChanged)
      }
      activeForcedProcessReconciliations.removeAll()
    }
  }

  private func applicationsForRefresh(
    refreshAll: Bool, bundleIdentifiers: Set<String>
  ) -> [ApplicationProcessSnapshot] {
    applicationCatalog.runningApplications(
      refreshAll: refreshAll, bundleIdentifiers: bundleIdentifiers
    )
    .filter { application in
      application.processIdentifier != ProcessInfo.processInfo.processIdentifier
        && application.isRegularApplication
        && !application.isTerminated
        && application.bundleIdentifier != nil
    }
  }

  private func requestedBundleIsMissing(
    _ bundleIdentifiers: Set<String>, from applications: [ApplicationProcessSnapshot]
  ) -> Bool {
    bundleIdentifiers.contains { bundleIdentifier in
      !applications.contains { $0.bundleIdentifier == bundleIdentifier }
    }
  }

  private func forcedProcessIsMissing(
    _ processIdentifiersByBundle: [String: Set<pid_t>],
    from applications: [ApplicationProcessSnapshot]
  ) -> Bool {
    let availableProcesses = Set(
      applications.compactMap { application -> ObserverRegistrationLedger.ProcessKey? in
        guard let bundleIdentifier = application.bundleIdentifier else { return nil }
        return ObserverRegistrationLedger.ProcessKey(
          processIdentifier: application.processIdentifier, bundleIdentifier: bundleIdentifier)
      })
    return ObserverRegistrationLedger.forcedRefreshIsMissing(
      processIdentifiersByBundle, availableProcesses: availableProcesses)
  }

  private func retryDelayRemaining(
    for processIdentifiersByBundle: [String: Set<pid_t>]
  ) -> Duration {
    let latestDeadline = processIdentifiersByBundle.reduce(into: ContinuousClock.Instant?.none) {
      latest, entry in
      for processIdentifier in entry.value {
        guard let deadline = forcedProcessRetryNotBefore[entry.key]?[processIdentifier] else {
          continue
        }
        latest = latest.map { max($0, deadline) } ?? deadline
      }
    }
    let now = retryNow()
    guard let latestDeadline, latestDeadline > now else { return .zero }
    return now.duration(to: latestDeadline)
  }

  private func refreshObserversForLaunchedProcess(
    processIdentifier: pid_t, bundleIdentifier: String,
    expectedIdentity: ObserverRegistrationLedger.Identity? = nil,
    requestReconciliation: Bool = true
  ) {
    guard isBundleInObserverScope(bundleIdentifier) else { return }
    guard continuation != nil, accessibilityTrustCheck() else {
      stopObservingApplications()
      return
    }
    if let expectedIdentity, expectedIdentity.bundleIdentifier == bundleIdentifier {
      resetForcedProcessRetryIfIdentityChanged(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        identity: expectedIdentity, wakePendingRefresh: true)
    }
    let isAlreadyPending =
      pendingForcedProcessRefreshes[bundleIdentifier]?.contains(processIdentifier) == true
    let totalPending =
      activeForcedProcessRefreshCount
      + pendingForcedProcessRefreshes.values.reduce(0) { $0 + $1.count }
    if ObserverRegistrationLedger.shouldCollapseForcedRefreshQueue(
      pendingCount: totalPending, alreadyPending: isAlreadyPending,
      maximum: Self.maximumPendingForcedProcessRefreshes)
    {
      collapseForcedRefreshQueueToCurrentScope()
      startObserverRefreshIfNeeded()
      return
    }
    enqueueBundleRefresh(bundleIdentifier)
    pendingForcedProcessRefreshes[bundleIdentifier, default: []].insert(processIdentifier)
    if requestReconciliation {
      pendingForcedProcessReconciliations[bundleIdentifier, default: []].insert(processIdentifier)
    }
    startObserverRefreshIfNeeded()
  }

  private func collapseForcedRefreshQueueToCurrentScope() {
    pendingForcedProcessRefreshes.removeAll()
    pendingForcedProcessReconciliations.removeAll()
    forcedProcessRefreshAttempts.removeAll()
    forcedProcessRetryNotBefore.removeAll()
    forcedProcessRetryIdentities.removeAll()
    forceRebuildAllObserversPending = true
    if observesAllRunningApplications
      || allowedBundleIdentifiers.count > Self.maximumPendingBundleRefreshes
    {
      refreshAllApplicationsPending = true
      pendingBundleIdentifiers.removeAll()
    } else {
      refreshAllApplicationsPending = false
      pendingBundleIdentifiers = allowedBundleIdentifiers
    }
    publish(scope: .allApplications, kind: .windowSetChanged)
  }

  private func isBundleInObserverScope(_ bundleIdentifier: String) -> Bool {
    ObserverRegistrationLedger.shouldObserveBundle(
      bundleIdentifier, observesAllApplications: observesAllRunningApplications,
      allowedBundleIdentifiers: allowedBundleIdentifiers)
  }

  private func observeWorkspaceLifecycle() {
    let center = NSWorkspace.shared.notificationCenter
    let registrationStreamGeneration = streamGeneration
    workspaceObservers.append(
      center.addObserver(
        forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
      ) { [weak self] notification in
        guard
          let application =
            notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        MainActor.assumeIsolated {
          guard let self,
            ObserverRegistrationLedger.isCurrentLifecycleNotification(
              capturedStreamGeneration: registrationStreamGeneration,
              currentStreamGeneration: self.streamGeneration)
          else { return }
          self.handleApplicationLaunch(ApplicationProcessSnapshot(application))
        }
      })
    workspaceObservers.append(
      center.addObserver(
        forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
      ) { [weak self] notification in
        guard
          let application =
            notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        MainActor.assumeIsolated {
          guard let self else { return }
          let snapshot = ApplicationProcessSnapshot(application)
          Task { @MainActor [weak self] in
            guard let self,
              ObserverRegistrationLedger.isCurrentLifecycleNotification(
                capturedStreamGeneration: registrationStreamGeneration,
                currentStreamGeneration: self.streamGeneration)
            else { return }
            self.handleApplicationTermination(snapshot)
          }
        }
      })
  }

  func handleApplicationLaunch(_ application: ApplicationProcessSnapshot) {
    guard let bundleIdentifier = application.bundleIdentifier else { return }
    let processIdentifier = application.processIdentifier
    let current = applicationCatalog.runningApplication(processIdentifier: processIdentifier)
    let notifiedIdentity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: bundleIdentifier, launchDate: application.launchDate)
    if let observed = observedApplications[processIdentifier] {
      let currentIdentity: ObserverRegistrationLedger.Identity?
      if let current, let currentBundleIdentifier = current.bundleIdentifier {
        currentIdentity = ObserverRegistrationLedger.Identity(
          bundleIdentifier: currentBundleIdentifier, launchDate: current.launchDate)
      } else {
        currentIdentity = nil
      }
      if ObserverRegistrationLedger.shouldRetireObservedProcessForLaunch(
        observedIdentity: observed.registrationToken.identity,
        notificationIdentity: notifiedIdentity,
        notificationIsTerminated: application.isTerminated,
        currentIdentity: currentIdentity, currentIsTerminated: current?.isTerminated)
      {
        removeObserver(for: processIdentifier)
      }
    }
    guard isBundleInObserverScope(bundleIdentifier) else { return }
    let decision = notifiedIdentity.launchRefreshDecision(
      processIdentifier: processIdentifier,
      notificationIsTerminated: application.isTerminated,
      currentIsTerminated: current?.isTerminated,
      currentBundleIdentifier: current?.bundleIdentifier,
      currentLaunchDate: current?.launchDate)
    let expectedIdentity: ObserverRegistrationLedger.Identity?
    if let current, !current.isTerminated, current.bundleIdentifier == bundleIdentifier {
      expectedIdentity = ObserverRegistrationLedger.Identity(
        bundleIdentifier: bundleIdentifier, launchDate: current.launchDate)
    } else if !application.isTerminated {
      expectedIdentity = notifiedIdentity
    } else {
      expectedIdentity = nil
    }
    switch decision {
    case .refreshBundle(let processIdentifier, let bundleIdentifier):
      refreshObserversForLaunchedProcess(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        expectedIdentity: expectedIdentity)
    case .rebuildCurrentProcess(let processIdentifier, let bundleIdentifier, _):
      refreshObserversForLaunchedProcess(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        expectedIdentity: expectedIdentity,
        requestReconciliation: false)
      if let signalKind = decision.signalKind {
        publish(bundleIdentifier, kind: signalKind)
      }
    }
  }

  private func resetForcedProcessRetryIfIdentityChanged(
    processIdentifier: pid_t, bundleIdentifier: String,
    identity: ObserverRegistrationLedger.Identity, wakePendingRefresh: Bool
  ) {
    let previousIdentity = forcedProcessRetryIdentities[bundleIdentifier]?[processIdentifier]
    let hasRetryState =
      forcedProcessRefreshAttempts[bundleIdentifier]?[processIdentifier] != nil
      || forcedProcessRetryNotBefore[bundleIdentifier]?[processIdentifier] != nil
    let identityChanged: Bool
    if let previousIdentity {
      identityChanged =
        ObserverRegistrationLedger.hasKnownIdentityMismatch(previousIdentity, identity)
        || (previousIdentity.launchDate == nil && identity.launchDate != nil)
    } else {
      identityChanged = hasRetryState
    }

    if !identityChanged {
      if previousIdentity == nil
        || previousIdentity?.launchDate == nil && identity.launchDate != nil
      {
        forcedProcessRetryIdentities[bundleIdentifier, default: [:]][processIdentifier] = identity
      }
      return
    }

    forcedProcessRefreshAttempts[bundleIdentifier]?.removeValue(forKey: processIdentifier)
    forcedProcessRetryNotBefore[bundleIdentifier]?.removeValue(forKey: processIdentifier)
    forcedProcessRetryIdentities[bundleIdentifier, default: [:]][processIdentifier] = identity
    if wakePendingRefresh { observerRefreshTask?.cancel() }
  }

  func handleApplicationTermination(_ application: ApplicationProcessSnapshot) {
    guard let bundleIdentifier = application.bundleIdentifier,
      isBundleInObserverScope(bundleIdentifier)
    else { return }
    let processIdentifier = application.processIdentifier
    let current = applicationCatalog.runningApplication(processIdentifier: processIdentifier)
    let identity = ObserverRegistrationLedger.Identity(
      bundleIdentifier: bundleIdentifier, launchDate: application.launchDate)
    switch identity.terminationRefreshDecision(
      processIdentifier: processIdentifier,
      currentIsTerminated: current?.isTerminated,
      currentBundleIdentifier: current?.bundleIdentifier,
      currentLaunchDate: current?.launchDate)
    {
    case .refreshCurrentProcess(let processIdentifier, let bundleIdentifier):
      refreshObserversForLaunchedProcess(
        processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
        expectedIdentity: current.flatMap { current in
          guard !current.isTerminated, current.bundleIdentifier == bundleIdentifier else {
            return nil
          }
          return ObserverRegistrationLedger.Identity(
            bundleIdentifier: bundleIdentifier, launchDate: current.launchDate)
        })
    case .retireTerminatedProcess(let processIdentifier, let bundleIdentifier):
      let observed = observedApplications[processIdentifier]
      let terminationIsConfirmed = ObserverRegistrationLedger.confirmsTermination(
        observedIdentity: observed?.registrationToken.identity, terminationIdentity: identity)
      if let observed,
        ObserverRegistrationLedger.shouldRetireObservedProcessForTermination(
          observedIdentity: observed.registrationToken.identity,
          terminationIdentity: identity,
          currentIdentity: current.flatMap { current in
            guard let currentBundleIdentifier = current.bundleIdentifier else { return nil }
            return ObserverRegistrationLedger.Identity(
              bundleIdentifier: currentBundleIdentifier, launchDate: current.launchDate)
          },
          currentIsTerminated: current?.isTerminated)
      {
        removeObserver(for: processIdentifier)
      }
      refreshObservers(forBundleIdentifier: bundleIdentifier)
      publish(
        bundleIdentifier, kind: terminationIsConfirmed ? .applicationTerminated : .windowSetChanged)
      if current == nil {
        refreshObserversForLaunchedProcess(
          processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
          expectedIdentity: identity)
      }
    }
  }

  private func register(
    _ application: ApplicationProcessSnapshot, bundleIdentifier: String, generation: UInt64
  ) async -> ObserverRegistrationAttempt {
    guard let continuation else { return .cancelled }
    let registrationID = UUID()
    let validityGate = ObserverValidityGate()
    let registrationToken = observerRegistrationLedger.activate(
      processIdentifier: application.processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: application.launchDate)
    pendingObserverGates[registrationID] = validityGate
    let observer = await observerFactory.makeObserver(
      for: application, registrationToken: registrationToken, continuation: continuation,
      validityGate: validityGate)
    pendingObserverGates.removeValue(forKey: registrationID)
    guard let observer else {
      validityGate.invalidate()
      observerRegistrationLedger.invalidate(registrationToken)
      guard
        let currentApplication = applicationCatalog.runningApplication(
          processIdentifier: application.processIdentifier)
      else { return .retryableFailure }
      return application.hasSameLiveIdentity(as: currentApplication)
        ? .retryableFailure : .identityUnconfirmed
    }
    guard generation == observerGeneration, !Task.isCancelled,
      self.continuation != nil, isBundleInObserverScope(bundleIdentifier),
      observerRegistrationLedger.isCurrent(registrationToken), validityGate.isValid
    else {
      validityGate.invalidate()
      observer.close()
      observerRegistrationLedger.invalidate(registrationToken)
      return .cancelled
    }
    observedApplications[application.processIdentifier] = ObservedApplication(
      observer: observer, validityGate: validityGate, bundleIdentifier: bundleIdentifier,
      launchDate: application.launchDate, registrationToken: registrationToken,
    )
    return .registered
  }

  private func refreshWindowObservers(for processIdentifier: pid_t, generation: UInt64) async
    -> Bool
  {
    guard generation == observerGeneration,
      let application = observedApplications[processIdentifier]
    else { return false }
    let registrationToken = application.registrationToken
    return await application.observer.refreshWindows { [weak self] in
      guard let self else { return false }
      return self.currentObservedApplication(
        processIdentifier, token: registrationToken, generation: generation) != nil
    }
  }

  private func currentObservedApplication(
    _ processIdentifier: pid_t, token: ObserverRegistrationLedger.Token, generation: UInt64
  ) -> ObservedApplication? {
    guard generation == observerGeneration, !Task.isCancelled,
      observerRegistrationLedger.isCurrent(token),
      let application = observedApplications[processIdentifier],
      application.registrationToken == token
    else { return nil }
    return application
  }

  private func removeObserver(for processIdentifier: pid_t) {
    guard let application = observedApplications.removeValue(forKey: processIdentifier) else {
      return
    }
    application.validityGate.invalidate()
    observerRegistrationLedger.invalidate(application.registrationToken)
    application.observer.close()
  }

  private func invalidatePendingObserverRegistrations() {
    for gate in pendingObserverGates.values { gate.invalidate() }
    pendingObserverGates.removeAll()
  }

  public func stopObservingApplications() {
    observerGeneration &+= 1
    observerRefreshTask?.cancel()
    observerRefreshTask = nil
    invalidatePendingObserverRegistrations()
    pendingBundleIdentifiers.removeAll()
    pendingForcedProcessRefreshes.removeAll()
    pendingForcedProcessReconciliations.removeAll()
    forcedProcessRefreshAttempts.removeAll()
    forcedProcessRetryNotBefore.removeAll()
    forcedProcessRetryIdentities.removeAll()
    activeForcedProcessRefreshes.removeAll()
    activeForcedProcessReconciliations.removeAll()
    activeForcedProcessRefreshCount = 0
    refreshAllApplicationsPending = false
    forceRebuildAllObserversPending = false
    observesAllRunningApplications = false
    allowedBundleIdentifiers.removeAll()
    let processIdentifiers = Array(observedApplications.keys)
    for processIdentifier in processIdentifiers { removeObserver(for: processIdentifier) }
  }

  nonisolated static let windowLifecycleNotificationNames: [String] = [
    kAXMovedNotification as String,
    kAXResizedNotification as String,
    kAXUIElementDestroyedNotification as String,
  ]

  func publish(_ bundleIdentifier: String, kind: WindowChangeKind) {
    guard let continuation else { return }
    yieldWindowChangeSignal(
      WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: kind), to: continuation)
  }

  private func publish(scope: WindowChangeScope, kind: WindowChangeKind) {
    guard let continuation else { return }
    yieldWindowChangeSignal(WindowChangeSignal(scope: scope, kind: kind), to: continuation)
  }
}

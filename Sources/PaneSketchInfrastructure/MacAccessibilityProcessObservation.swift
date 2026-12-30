import AppKit
import ApplicationServices
import Foundation
import PaneSketchApplication

struct ApplicationProcessSnapshot: Equatable, Sendable {
  var processIdentifier: Int32
  var bundleIdentifier: String?
  var launchDate: Date?
  var isTerminated: Bool
  var isRegularApplication: Bool

  init(
    processIdentifier: Int32, bundleIdentifier: String?, launchDate: Date?,
    isTerminated: Bool = false, isRegularApplication: Bool = true
  ) {
    self.processIdentifier = processIdentifier
    self.bundleIdentifier = bundleIdentifier
    self.launchDate = launchDate
    self.isTerminated = isTerminated
    self.isRegularApplication = isRegularApplication
  }

  init(_ application: NSRunningApplication) {
    self.init(
      processIdentifier: application.processIdentifier,
      bundleIdentifier: application.bundleIdentifier, launchDate: application.launchDate,
      isTerminated: application.isTerminated,
      isRegularApplication: application.activationPolicy == .regular)
  }

  func hasSameLiveIdentity(as other: ApplicationProcessSnapshot) -> Bool {
    guard processIdentifier == other.processIdentifier,
      let bundleIdentifier, bundleIdentifier == other.bundleIdentifier,
      let launchDate, launchDate == other.launchDate,
      !isTerminated, !other.isTerminated,
      isRegularApplication, other.isRegularApplication
    else { return false }
    return true
  }
}

@MainActor
protocol RunningApplicationCatalogPort {
  func runningApplications(
    refreshAll: Bool, bundleIdentifiers: Set<String>
  ) -> [ApplicationProcessSnapshot]
  func runningApplication(processIdentifier: Int32) -> ApplicationProcessSnapshot?
}

@MainActor
protocol ProcessWindowObserverPort: AnyObject {
  var registrationToken: ObserverRegistrationLedger.Token { get }
  func refreshWindows(whileValid: @escaping @MainActor () -> Bool) async -> Bool
  /// Invalidates callbacks immediately and queues native cleanup on the observer runtime.
  func close()
}

@MainActor
protocol ProcessWindowObserverFactoryPort {
  func makeObserver(
    for application: ApplicationProcessSnapshot,
    registrationToken: ObserverRegistrationLedger.Token,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) async -> (any ProcessWindowObserverPort)?
}

@MainActor
final class WorkspaceRunningApplicationCatalog: RunningApplicationCatalogPort {
  func runningApplications(
    refreshAll: Bool, bundleIdentifiers: Set<String>
  ) -> [ApplicationProcessSnapshot] {
    let applications: [NSRunningApplication]
    if refreshAll {
      applications = NSWorkspace.shared.runningApplications
    } else {
      applications = bundleIdentifiers.sorted().flatMap {
        NSRunningApplication.runningApplications(withBundleIdentifier: $0)
      }
    }
    return applications.map(ApplicationProcessSnapshot.init)
  }

  func runningApplication(processIdentifier: Int32) -> ApplicationProcessSnapshot? {
    NSWorkspace.shared.runningApplications.first {
      $0.processIdentifier == processIdentifier
    }.map(ApplicationProcessSnapshot.init)
  }
}

@MainActor
final class MacAccessibilityProcessWindowObserverFactory: ProcessWindowObserverFactoryPort {
  private let applicationCatalog: any RunningApplicationCatalogPort
  private let runtime: any MacAccessibilityObserverRuntimePort

  init(
    applicationCatalog: any RunningApplicationCatalogPort = WorkspaceRunningApplicationCatalog(),
    runtime: any MacAccessibilityObserverRuntimePort = MacAccessibilityObserverRuntime.shared
  ) {
    self.applicationCatalog = applicationCatalog
    self.runtime = runtime
  }

  func makeObserver(
    for application: ApplicationProcessSnapshot,
    registrationToken: ObserverRegistrationLedger.Token,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) async -> (any ProcessWindowObserverPort)? {
    guard let bundleIdentifier = application.bundleIdentifier,
      let currentApplication = applicationCatalog.runningApplication(
        processIdentifier: application.processIdentifier),
      application.hasSameLiveIdentity(as: currentApplication)
    else { return nil }
    let registrationID = UUID()
    guard
      await runtime.register(
        id: registrationID, processIdentifier: application.processIdentifier,
        bundleIdentifier: bundleIdentifier, continuation: continuation,
        validityGate: validityGate)
    else { return nil }
    let verifiedApplication = applicationCatalog.runningApplication(
      processIdentifier: application.processIdentifier)
    guard validityGate.isValid,
      let verifiedApplication,
      application.hasSameLiveIdentity(as: verifiedApplication)
    else {
      validityGate.invalidate()
      await runtime.close(id: registrationID)
      return nil
    }
    guard validityGate.activateCallbacks() else {
      await runtime.close(id: registrationID)
      return nil
    }
    return MacAccessibilityProcessWindowObserver(
      registrationID: registrationID, registrationToken: registrationToken,
      validityGate: validityGate, runtime: runtime)
  }
}

@MainActor
final class MacAccessibilityProcessWindowObserver: ProcessWindowObserverPort {
  let registrationToken: ObserverRegistrationLedger.Token
  private let registrationID: UUID
  private let validityGate: ObserverValidityGate
  private let runtime: any MacAccessibilityObserverRuntimePort
  private var isClosed = false
  private var cleanupTask: Task<Void, Never>?

  init(
    registrationID: UUID, registrationToken: ObserverRegistrationLedger.Token,
    validityGate: ObserverValidityGate, runtime: any MacAccessibilityObserverRuntimePort
  ) {
    self.registrationID = registrationID
    self.registrationToken = registrationToken
    self.validityGate = validityGate
    self.runtime = runtime
  }

  func refreshWindows(whileValid: @escaping @MainActor () -> Bool) async -> Bool {
    guard !isClosed, validityGate.isValid, whileValid() else { return false }
    return await runtime.refreshWindows(for: registrationID, validityGate: validityGate)
  }

  func close() {
    guard cleanupTask == nil else { return }
    isClosed = true
    validityGate.invalidate()
    let runtime = self.runtime
    let registrationID = self.registrationID
    cleanupTask = Task { await runtime.close(id: registrationID) }
  }

  func closeAndWait() async {
    close()
    await cleanupTask?.value
  }
}

protocol MacAccessibilityObserverRuntimePort: Sendable {
  func register(
    id: UUID, processIdentifier: Int32, bundleIdentifier: String,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) async -> Bool
  func refreshWindows(for id: UUID, validityGate: ObserverValidityGate) async -> Bool
  func close(id: UUID) async
}

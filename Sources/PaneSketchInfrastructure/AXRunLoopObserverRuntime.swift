import ApplicationServices
import CoreFoundation
import Foundation
import os
import PaneSketchApplication

/// Synchronously invalidated on the main actor and checked between remote AX calls on the
/// dedicated observer run loop. It carries no native Accessibility references.
final class ObserverValidityGate: Sendable {
  private struct State {
    var isValid = true
    var callbacksAreEnabled = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var isValid: Bool { state.withLock { $0.isValid } }

  var permitsCallbacks: Bool {
    state.withLock { $0.isValid && $0.callbacksAreEnabled }
  }

  func activateCallbacks() -> Bool {
    state.withLock { state in
      guard state.isValid else { return false }
      state.callbacksAreEnabled = true
      return true
    }
  }

  func invalidate() {
    state.withLock { state in
      state.isValid = false
      state.callbacksAreEnabled = false
    }
  }
}

private final class AXRunLoopExecutorBootstrap: Sendable {
  let runLoopAddress = OSAllocatedUnfairLock<UInt?>(initialState: nil)
  let isReady = DispatchSemaphore(value: 0)
}

actor ObserverWindowRefreshCoordinator {
  private struct Waiter {
    var continuation: CheckedContinuation<Bool, Never>
    var cancellation: RefreshWaiterCancellation
  }

  private struct InFlightRefresh {
    var token: UUID
    var task: Task<Void, Never>
    var waiters: [UUID: Waiter]
    var operationHasStarted: Bool
    var trailingRefreshRequested: Bool
  }

  private var refreshes: [UUID: InFlightRefresh] = [:]

  func run(
    for registrationID: UUID, operation: @escaping @Sendable () async -> Bool
  ) async -> Bool {
    let waiterID = UUID()
    let cancellation = RefreshWaiterCancellation()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        register(
          registrationID: registrationID, waiterID: waiterID,
          continuation: continuation, cancellation: cancellation, operation: operation)
      }
    } onCancel: {
      cancellation.cancel()
      Task { await self.cancelWaiter(registrationID: registrationID, waiterID: waiterID) }
    }
  }

  private func register(
    registrationID: UUID, waiterID: UUID,
    continuation: CheckedContinuation<Bool, Never>,
    cancellation: RefreshWaiterCancellation,
    operation: @escaping @Sendable () async -> Bool
  ) {
    guard !cancellation.isCancelled else {
      continuation.resume(returning: false)
      return
    }
    if var inFlight = refreshes[registrationID] {
      inFlight.waiters[waiterID] = Waiter(
        continuation: continuation, cancellation: cancellation)
      if inFlight.operationHasStarted { inFlight.trailingRefreshRequested = true }
      refreshes[registrationID] = inFlight
      return
    }

    let token = UUID()
    let task = Task { [weak self] in
      guard let self else { return }
      await self.performRefreshLoop(
        registrationID: registrationID, token: token, operation: operation)
    }
    refreshes[registrationID] = InFlightRefresh(
      token: token,
      task: task,
      waiters: [waiterID: Waiter(continuation: continuation, cancellation: cancellation)],
      operationHasStarted: false,
      trailingRefreshRequested: false)
  }

  private func performRefreshLoop(
    registrationID: UUID, token: UUID, operation: @escaping @Sendable () async -> Bool
  ) async {
    while true {
      guard var inFlight = refreshes[registrationID], inFlight.token == token else { return }
      inFlight.operationHasStarted = true
      refreshes[registrationID] = inFlight
      let result = await operation()
      guard var completed = refreshes[registrationID], completed.token == token else { return }
      if completed.trailingRefreshRequested {
        completed.trailingRefreshRequested = false
        completed.operationHasStarted = false
        refreshes[registrationID] = completed
        continue
      }
      refreshes.removeValue(forKey: registrationID)
      for waiter in completed.waiters.values {
        waiter.continuation.resume(
          returning: waiter.cancellation.claimCompletion() ? result : false)
      }
    }
  }

  private func cancelWaiter(registrationID: UUID, waiterID: UUID) {
    guard var inFlight = refreshes[registrationID],
      let waiter = inFlight.waiters.removeValue(forKey: waiterID)
    else { return }
    if inFlight.waiters.isEmpty { inFlight.trailingRefreshRequested = false }
    refreshes[registrationID] = inFlight
    waiter.continuation.resume(returning: false)
  }

  func cancel(registrationID: UUID) {
    guard let inFlight = refreshes.removeValue(forKey: registrationID) else { return }
    inFlight.task.cancel()
    for waiter in inFlight.waiters.values {
      waiter.cancellation.cancel()
      waiter.continuation.resume(returning: false)
    }
  }

  func waiterCount(for registrationID: UUID) -> Int {
    refreshes[registrationID]?.waiters.count ?? 0
  }
}

final class RefreshWaiterCancellation: Sendable {
  private enum State: Equatable {
    case pending
    case cancelled
    case completed
  }

  private let state = OSAllocatedUnfairLock(initialState: State.pending)

  var isCancelled: Bool { state.withLock { $0 == .cancelled } }

  func cancel() {
    state.withLock { state in
      if state == .pending { state = .cancelled }
    }
  }

  func claimCompletion() -> Bool {
    state.withLock { state in
      guard state == .pending else { return false }
      state = .completed
      return true
    }
  }
}

/// A single, process-lifetime serial executor whose jobs and AXObserver callbacks run on one
/// private CFRunLoop thread. Only an integer address for that thread-owned run loop is shared.
final class AXRunLoopSerialExecutor: SerialExecutor {
  static let shared = AXRunLoopSerialExecutor()

  private let bootstrap: AXRunLoopExecutorBootstrap

  private init() {
    let bootstrap = AXRunLoopExecutorBootstrap()
    self.bootstrap = bootstrap
    let thread = Thread {
      guard let runLoop = CFRunLoopGetCurrent() else {
        bootstrap.isReady.signal()
        return
      }
      guard
        let keepAliveTimer = CFRunLoopTimerCreate(
          kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 86_400, 86_400, 0, 0,
          { _, _ in }, nil)
      else {
        bootstrap.isReady.signal()
        return
      }
      CFRunLoopAddTimer(runLoop, keepAliveTimer, .defaultMode)
      let address = UInt(bitPattern: Unmanaged.passUnretained(runLoop).toOpaque())
      bootstrap.runLoopAddress.withLock { $0 = address }
      Thread.current.name = "PaneSketch Accessibility RunLoop"
      bootstrap.isReady.signal()
      CFRunLoopRun()
    }
    thread.name = "PaneSketch Accessibility RunLoop"
    thread.start()
    bootstrap.isReady.wait()
    guard bootstrap.runLoopAddress.withLock({ $0 }) != nil else {
      preconditionFailure("The Accessibility run loop could not be initialized")
    }
  }

  nonisolated func enqueue(_ job: consuming ExecutorJob) {
    let unownedJob = UnownedJob(job)
    let executor = asUnownedSerialExecutor()
    guard let address = bootstrap.runLoopAddress.withLock({ $0 }),
      let pointer = UnsafeRawPointer(bitPattern: address)
    else { preconditionFailure("The Accessibility run loop stopped after initialization") }
    let runLoop = Unmanaged<CFRunLoop>.fromOpaque(pointer).takeUnretainedValue()
    let mode = CFRunLoopMode.defaultMode.rawValue
    CFRunLoopPerformBlock(runLoop, mode) {
      unownedJob.runSynchronously(on: executor)
    }
    CFRunLoopWakeUp(runLoop)
  }

  func asUnownedSerialExecutor() -> UnownedSerialExecutor {
    UnownedSerialExecutor(ordinary: self)
  }
}

private final class WindowChangeCallbackContext: Sendable {
  let bundleIdentifier: String
  let continuation: AsyncStream<WindowChangeSignal>.Continuation
  let validityGate: ObserverValidityGate

  init(
    bundleIdentifier: String, continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) {
    self.bundleIdentifier = bundleIdentifier
    self.continuation = continuation
    self.validityGate = validityGate
  }
}

private func yieldWindowChangeSignal(
  _ signal: WindowChangeSignal, to continuation: AsyncStream<WindowChangeSignal>.Continuation
) {
  guard case .dropped = continuation.yield(signal) else { return }
  _ = continuation.yield(
    WindowChangeSignal(scope: .allApplications, kind: .windowSetChanged))
}

private func accessibilityWindowChangeCallback(
  _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
  _ contextPointer: UnsafeMutableRawPointer?
) {
  guard let contextPointer else { return }
  let context = Unmanaged<WindowChangeCallbackContext>.fromOpaque(contextPointer)
    .takeUnretainedValue()
  _ = forwardAccessibilityWindowChange(
    notification: notification as String, bundleIdentifier: context.bundleIdentifier,
    validityGate: context.validityGate, continuation: context.continuation)
}

@discardableResult
func forwardAccessibilityWindowChange(
  notification: String, bundleIdentifier: String, validityGate: ObserverValidityGate,
  continuation: AsyncStream<WindowChangeSignal>.Continuation
) -> Bool {
  guard validityGate.permitsCallbacks else { return false }
  let kind: WindowChangeKind
  switch notification {
  case kAXWindowCreatedNotification: kind = .windowCreated
  case kAXMovedNotification: kind = .windowMoved
  case kAXResizedNotification: kind = .windowResized
  case kAXUIElementDestroyedNotification: kind = .windowClosed
  default: return false
  }
  yieldWindowChangeSignal(
    WindowChangeSignal(bundleIdentifier: bundleIdentifier, kind: kind), to: continuation)
  return true
}

private struct AXObserverRecord {
  var observer: AXObserver
  var applicationElement: AXUIElement
  var callbackContext: UnsafeMutableRawPointer
  var validityGate: ObserverValidityGate
  var windows: [AXUIElement]
}

/// Owns every AXObserver and AXUIElement. Its custom executor keeps those references on one
/// serial CFRunLoop and returns only value results to the UI actor.
actor MacAccessibilityObserverRuntime: MacAccessibilityObserverRuntimePort {
  static let shared = MacAccessibilityObserverRuntime()

  nonisolated let unownedExecutor: UnownedSerialExecutor

  private let executor: AXRunLoopSerialExecutor
  private let refreshCoordinator = ObserverWindowRefreshCoordinator()
  private var observers: [UUID: AXObserverRecord] = [:]

  init(executor: AXRunLoopSerialExecutor = .shared) {
    self.executor = executor
    unownedExecutor = executor.asUnownedSerialExecutor()
  }

  func register(
    id: UUID, processIdentifier: Int32, bundleIdentifier: String,
    continuation: AsyncStream<WindowChangeSignal>.Continuation,
    validityGate: ObserverValidityGate
  ) -> Bool {
    guard validityGate.isValid else { return false }
    var observer: AXObserver?
    guard
      AXObserverCreate(
        processIdentifier, accessibilityWindowChangeCallback, &observer) == .success,
      let observer
    else { return false }

    let applicationElement = AXUIElementCreateApplication(processIdentifier)
    _ = AXUIElementSetMessagingTimeout(applicationElement, 0.05)
    let context = WindowChangeCallbackContext(
      bundleIdentifier: bundleIdentifier, continuation: continuation,
      validityGate: validityGate)
    let callbackContext = Unmanaged.passRetained(context).toOpaque()
    let registrationResult = AXObserverAddNotification(
      observer, applicationElement, kAXWindowCreatedNotification as CFString, callbackContext)
    guard registrationResult == .success else {
      Unmanaged<WindowChangeCallbackContext>.fromOpaque(callbackContext).release()
      return false
    }
    guard validityGate.isValid, let runLoop = CFRunLoopGetCurrent() else {
      _ = AXObserverRemoveNotification(
        observer, applicationElement, kAXWindowCreatedNotification as CFString)
      Unmanaged<WindowChangeCallbackContext>.fromOpaque(callbackContext).release()
      return false
    }
    CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), .commonModes)
    observers[id] = AXObserverRecord(
      observer: observer, applicationElement: applicationElement,
      callbackContext: callbackContext, validityGate: validityGate, windows: [])
    return true
  }

  func refreshWindows(for id: UUID, validityGate: ObserverValidityGate) async -> Bool {
    guard validityGate.isValid, observers[id] != nil else { return false }
    return await refreshCoordinator.run(for: id) { [weak self] in
      guard let self else { return false }
      return await self.performWindowRefresh(for: id, validityGate: validityGate)
    }
  }

  private func performWindowRefresh(for id: UUID, validityGate: ObserverValidityGate) async -> Bool
  {
    guard validityGate.isValid, let application = observers[id] else { return false }
    _ = AXUIElementSetMessagingTimeout(application.applicationElement, 0.05)
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        application.applicationElement, kAXWindowsAttribute as CFString, &value) == .success,
      let currentWindows = value as? [AXUIElement]
    else { return false }

    let previouslyObservedWindows = application.windows
    for oldWindow in previouslyObservedWindows
    where !currentWindows.contains(where: { CFEqual($0, oldWindow) }) {
      guard validityGate.isValid, let current = observers[id] else { return false }
      for notification in MacAccessibilityWindowChangeNotifier.windowLifecycleNotificationNames {
        _ = AXObserverRemoveNotification(current.observer, oldWindow, notification as CFString)
      }
      await Task.yield()
    }

    var requiresRetry = false
    var successfullyObservedWindows = previouslyObservedWindows.filter { oldWindow in
      currentWindows.contains(where: { CFEqual($0, oldWindow) })
    }
    for window in currentWindows {
      guard validityGate.isValid, let current = observers[id] else { return false }
      if !previouslyObservedWindows.contains(where: { CFEqual($0, window) }) {
        _ = AXUIElementSetMessagingTimeout(window, 0.05)
        var subroleValue: CFTypeRef?
        let subroleResult = AXUIElementCopyAttributeValue(
          window, kAXSubroleAttribute as CFString, &subroleValue)
        if subroleResult == .success,
          subroleValue as? String == kAXStandardWindowSubrole as String
        {
          var registeredNotifications: [String] = []
          var windowRequiresRetry = false
          for notification in MacAccessibilityWindowChangeNotifier.windowLifecycleNotificationNames
          {
            let result = AXObserverAddNotification(
              current.observer, window, notification as CFString, current.callbackContext)
            if result == .success {
              registeredNotifications.append(notification)
            } else if result != .notificationUnsupported {
              requiresRetry = true
              windowRequiresRetry = true
            }
          }
          if windowRequiresRetry {
            // Do not mark a partially registered window as observed. Removing the successful
            // registrations makes the next refresh retry the complete notification set without
            // leaving duplicate callbacks behind.
            for notification in registeredNotifications {
              _ = AXObserverRemoveNotification(
                current.observer, window, notification as CFString)
            }
          } else if !registeredNotifications.isEmpty {
            successfullyObservedWindows.append(window)
          } else {
            requiresRetry = true
          }
        } else if subroleResult != .success, subroleResult != .noValue,
          subroleResult != .invalidUIElement
        {
          requiresRetry = true
        }
      }
      await Task.yield()
    }
    guard validityGate.isValid, var current = observers[id] else { return false }
    current.windows = successfullyObservedWindows
    observers[id] = current
    return !requiresRetry
  }

  func close(id: UUID) async {
    let application = observers.removeValue(forKey: id)
    application?.validityGate.invalidate()
    await refreshCoordinator.cancel(registrationID: id)
    guard let application else { return }
    closeNativeRegistration(application)
  }

  private func closeNativeRegistration(_ application: AXObserverRecord) {
    _ = AXObserverRemoveNotification(
      application.observer, application.applicationElement,
      kAXWindowCreatedNotification as CFString)
    for window in application.windows {
      for notification in MacAccessibilityWindowChangeNotifier.windowLifecycleNotificationNames {
        _ = AXObserverRemoveNotification(
          application.observer, window, notification as CFString)
      }
    }
    if let runLoop = CFRunLoopGetCurrent() {
      CFRunLoopRemoveSource(
        runLoop, AXObserverGetRunLoopSource(application.observer), .commonModes)
    }
    Unmanaged<WindowChangeCallbackContext>.fromOpaque(application.callbackContext).release()
  }

}

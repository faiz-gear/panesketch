import ApplicationServices
import Foundation
import PaneSketchApplication
import XCTest
@testable import PaneSketchInfrastructure

private actor AXExecutorBlockingProbe {
  nonisolated let unownedExecutor: UnownedSerialExecutor
  private let executor: AXRunLoopSerialExecutor

  init() {
    executor = .shared
    unownedExecutor = executor.asUnownedSerialExecutor()
  }

  func isMainThread() -> Bool { Thread.isMainThread }

  func threadName() -> String? { Thread.current.name }

  func blockUntilReleased(entered: DispatchSemaphore, release: DispatchSemaphore) {
    entered.signal()
    release.wait()
  }
}

private actor SuspendedRefreshOperation {
  private var continuations: [Int: CheckedContinuation<Bool, Never>] = [:]
  private var callCount = 0
  private var finalResult: Bool?
  private var resultsByCall: [Int: Bool] = [:]

  func run() async -> Bool {
    callCount += 1
    if let result = resultsByCall[callCount] { return result }
    if let finalResult { return finalResult }
    let call = callCount
    return await withCheckedContinuation { continuations[call] = $0 }
  }

  func numberOfCalls() -> Int { callCount }

  func releaseAll(returning result: Bool) {
    finalResult = result
    let waiting = continuations.values
    continuations.removeAll()
    for continuation in waiting { continuation.resume(returning: result) }
  }

  func release(call: Int, returning result: Bool) {
    resultsByCall[call] = result
    continuations.removeValue(forKey: call)?.resume(returning: result)
  }
}

private actor BoundedTaskResult<Value: Sendable> {
  private var continuation: CheckedContinuation<Value?, Never>?
  private var hasResolved = false
  private var result: Value?

  func wait() async -> Value? {
    if hasResolved { return result }
    return await withCheckedContinuation { continuation = $0 }
  }

  func resolve(_ value: Value?) {
    guard !hasResolved else { return }
    hasResolved = true
    result = value
    continuation?.resume(returning: value)
    continuation = nil
  }
}

@MainActor
final class AXRunLoopSerialExecutorTests: XCTestCase {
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

  private func boundedValue<Value: Sendable>(
    of task: Task<Value, Never>, timeout: Duration = .seconds(2)
  ) async -> Value? {
    let result = BoundedTaskResult<Value>()
    Task {
      let value = await task.value
      await result.resolve(value)
    }
    let timeoutTask = Task {
      do { try await Task.sleep(for: timeout) } catch { return }
      await result.resolve(nil)
    }
    let value = await result.wait()
    timeoutTask.cancel()
    return value
  }

  func testObserverRuntimeUsesItsDedicatedNonMainThread() async {
    let probe = AXExecutorBlockingProbe()
    let threadName = await probe.threadName()
    let isMainThread = await probe.isMainThread()
    XCTAssertEqual(threadName, "PaneSketch Accessibility RunLoop")
    XCTAssertFalse(isMainThread)
  }

  func testMainActorRemainsResponsiveWhileObserverExecutorIsBlocked() async {
    let probe = AXExecutorBlockingProbe()
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }

    let blockedOperation = Task {
      await probe.blockUntilReleased(entered: entered, release: release)
    }
    let workerEntered = await waitForCondition {
      entered.wait(timeout: .now()) == .success
    }
    XCTAssertTrue(workerEntered)

    var mainActorProgressed = false
    Task { @MainActor in mainActorProgressed = true }
    let mainActorStayedResponsive = await waitForCondition { mainActorProgressed }
    XCTAssertTrue(mainActorStayedResponsive)

    release.signal()
    await blockedOperation.value
  }

  func testConcurrentRefreshesForOneRegistrationShareOneTrailingPass() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let registrationID = UUID()
    let first = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let firstStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 1
    }
    XCTAssertTrue(firstStarted)

    let second = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let secondJoined = await waitForAsyncCondition {
      let waiterCount = await coordinator.waiterCount(for: registrationID)
      let operationCount = await operation.numberOfCalls()
      return waiterCount == 2 || operationCount == 2
    }
    XCTAssertTrue(secondJoined)
    let callCountAfterJoin = await operation.numberOfCalls()
    XCTAssertEqual(callCountAfterJoin, 1)

    await operation.release(call: 1, returning: false)
    let trailingPassStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 2
    }
    XCTAssertTrue(trailingPassStarted)
    await operation.release(call: 2, returning: true)
    let firstResult = await boundedValue(of: first)
    let secondResult = await boundedValue(of: second)
    XCTAssertEqual(firstResult, true)
    XCTAssertEqual(secondResult, true)
    let finalCallCount = await operation.numberOfCalls()
    let finalWaiterCount = await coordinator.waiterCount(for: registrationID)
    XCTAssertEqual(finalCallCount, 2)
    XCTAssertEqual(finalWaiterCount, 0)
  }

  func testConcurrentRefreshesForDistinctRegistrationsDoNotShareWork() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let firstRegistrationID = UUID()
    let secondRegistrationID = UUID()
    let first = Task {
      await coordinator.run(for: firstRegistrationID) { await operation.run() }
    }
    let second = Task {
      await coordinator.run(for: secondRegistrationID) { await operation.run() }
    }

    let bothStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 2
    }
    XCTAssertTrue(bothStarted)
    await operation.releaseAll(returning: true)
    let firstResult = await boundedValue(of: first)
    let secondResult = await boundedValue(of: second)
    let firstWaiters = await coordinator.waiterCount(for: firstRegistrationID)
    let secondWaiters = await coordinator.waiterCount(for: secondRegistrationID)
    XCTAssertEqual(firstResult, true)
    XCTAssertEqual(secondResult, true)
    XCTAssertEqual(firstWaiters, 0)
    XCTAssertEqual(secondWaiters, 0)
  }

  func testCoalescedRefreshWaitersShareFalseResult() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let registrationID = UUID()
    let first = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let firstStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 1
    }
    XCTAssertTrue(firstStarted)
    let second = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }

    let secondJoined = await waitForAsyncCondition {
      let waiterCount = await coordinator.waiterCount(for: registrationID)
      let operationCount = await operation.numberOfCalls()
      return waiterCount == 2 || operationCount == 2
    }
    XCTAssertTrue(secondJoined)
    await operation.releaseAll(returning: false)
    let firstResult = await boundedValue(of: first)
    let secondResult = await boundedValue(of: second)
    let operationCount = await operation.numberOfCalls()
    XCTAssertEqual(firstResult, false)
    XCTAssertEqual(secondResult, false)
    XCTAssertEqual(operationCount, 2)
  }

  func testCancelledRefreshWaiterLeavesSharedOperationAvailable() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let registrationID = UUID()
    let cancelledWaiter = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let operationStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 1
    }
    XCTAssertTrue(operationStarted)
    cancelledWaiter.cancel()
    let cancelledResult = await boundedValue(of: cancelledWaiter)
    XCTAssertEqual(cancelledResult, false)

    let survivingWaiter = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let survivingWaiterJoined = await waitForAsyncCondition {
      await coordinator.waiterCount(for: registrationID) == 1
    }
    XCTAssertTrue(survivingWaiterJoined)
    await operation.releaseAll(returning: true)
    let survivingResult = await boundedValue(of: survivingWaiter)
    let callCount = await operation.numberOfCalls()
    XCTAssertEqual(survivingResult, true)
    XCTAssertEqual(callCount, 2)
  }

  func testCancelledWaiterCannotClaimSuccessfulCompletion() {
    let cancellation = RefreshWaiterCancellation()
    cancellation.cancel()

    XCTAssertTrue(cancellation.isCancelled)
    XCTAssertFalse(cancellation.claimCompletion())
  }

  func testRefreshStartedAfterCompletionDoesNotReuseCompletedSnapshot() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let registrationID = UUID()
    let firstResultTask = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let firstStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 1
    }
    XCTAssertTrue(firstStarted)
    await operation.releaseAll(returning: true)
    let firstResult = await boundedValue(of: firstResultTask)

    let secondResult = await coordinator.run(for: registrationID) { await operation.run() }
    let callCount = await operation.numberOfCalls()
    XCTAssertEqual(firstResult, true)
    XCTAssertTrue(secondResult)
    XCTAssertEqual(callCount, 2)
  }

  func testClosingRegistrationResolvesWaitersAndRejectsLateOperationResult() async {
    let coordinator = ObserverWindowRefreshCoordinator()
    let operation = SuspendedRefreshOperation()
    let registrationID = UUID()
    let waiter = Task {
      await coordinator.run(for: registrationID) { await operation.run() }
    }
    let operationStarted = await waitForAsyncCondition {
      await operation.numberOfCalls() == 1
    }
    XCTAssertTrue(operationStarted)

    await coordinator.cancel(registrationID: registrationID)
    let result = await boundedValue(of: waiter)
    let waiterCount = await coordinator.waiterCount(for: registrationID)
    XCTAssertEqual(result, false)
    XCTAssertEqual(waiterCount, 0)
    await operation.releaseAll(returning: true)
    let finalCallCount = await operation.numberOfCalls()
    XCTAssertEqual(finalCallCount, 1)
  }

  func testAccessibilityCallbackPublishesOnlyAfterActivationAndBeforeInvalidation() async {
    let gate = ObserverValidityGate()
    let (stream, continuation) = AsyncStream.makeStream(
      of: WindowChangeSignal.self, bufferingPolicy: .bufferingNewest(4))
    XCTAssertFalse(
      forwardAccessibilityWindowChange(
        notification: kAXWindowCreatedNotification as String,
        bundleIdentifier: "example.editor", validityGate: gate, continuation: continuation))
    XCTAssertTrue(gate.activateCallbacks())
    XCTAssertFalse(
      forwardAccessibilityWindowChange(
        notification: "AXUnknownNotification", bundleIdentifier: "example.editor",
        validityGate: gate, continuation: continuation))
    XCTAssertTrue(
      forwardAccessibilityWindowChange(
        notification: kAXWindowCreatedNotification as String,
        bundleIdentifier: "example.editor", validityGate: gate, continuation: continuation))
    gate.invalidate()
    XCTAssertFalse(
      forwardAccessibilityWindowChange(
        notification: kAXUIElementDestroyedNotification as String,
        bundleIdentifier: "example.editor", validityGate: gate, continuation: continuation))
    continuation.finish()

    var iterator = stream.makeAsyncIterator()
    let firstSignal = await iterator.next()
    let secondSignal = await iterator.next()
    XCTAssertEqual(
      firstSignal,
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowCreated))
    XCTAssertNil(secondSignal)
  }

  func testMoveAndResizeNotificationsForwardAsGeometrySignals() async {
    let gate = ObserverValidityGate()
    XCTAssertTrue(gate.activateCallbacks())
    let (stream, continuation) = AsyncStream.makeStream(
      of: WindowChangeSignal.self, bufferingPolicy: .bufferingNewest(4))
    XCTAssertTrue(
      forwardAccessibilityWindowChange(
        notification: kAXMovedNotification as String, bundleIdentifier: "example.editor",
        validityGate: gate, continuation: continuation))
    XCTAssertTrue(
      forwardAccessibilityWindowChange(
        notification: kAXResizedNotification as String, bundleIdentifier: "example.editor",
        validityGate: gate, continuation: continuation))
    continuation.finish()

    var iterator = stream.makeAsyncIterator()
    let movedSignal = await iterator.next()
    let resizedSignal = await iterator.next()
    let exhaustedSignal = await iterator.next()
    XCTAssertEqual(
      movedSignal,
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowMoved))
    XCTAssertEqual(
      resizedSignal,
      WindowChangeSignal(bundleIdentifier: "example.editor", kind: .windowResized))
    XCTAssertNil(exhaustedSignal)
  }

  func testAccessibilityCallbackOverflowPublishesGlobalReconciliationSignal() async {
    let gate = ObserverValidityGate()
    XCTAssertTrue(gate.activateCallbacks())
    let (stream, continuation) = AsyncStream.makeStream(
      of: WindowChangeSignal.self, bufferingPolicy: .bufferingNewest(1))

    XCTAssertTrue(
      forwardAccessibilityWindowChange(
        notification: kAXWindowCreatedNotification as String,
        bundleIdentifier: "example.editor", validityGate: gate, continuation: continuation))
    XCTAssertTrue(
      forwardAccessibilityWindowChange(
        notification: kAXMovedNotification as String,
        bundleIdentifier: "example.editor", validityGate: gate, continuation: continuation))
    continuation.finish()

    var iterator = stream.makeAsyncIterator()
    let reconciliationSignal = await iterator.next()
    XCTAssertEqual(
      reconciliationSignal,
      WindowChangeSignal(scope: .allApplications, kind: .windowSetChanged))
    let nextSignal = await iterator.next()
    XCTAssertNil(nextSignal)
  }
}

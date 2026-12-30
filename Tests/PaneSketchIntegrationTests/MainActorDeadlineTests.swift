import Darwin
import Foundation
import PaneSketchApplication
import XCTest

@testable import PaneSketchInfrastructure

private actor MainActorSnapshotGate {
  private var started = false
  private var finished = false
  func markStarted() { started = true }

  func markFinished() { finished = true }

  func waitForStart(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !started && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(1))
    }
    return started
  }

  func hasFinished() -> Bool { finished }

  func waitForFinish(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !finished && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(1))
    }
    return finished
  }
}

final class MainActorDeadlineTests: XCTestCase {
  func testDisplayTopologyProviderRejectsAnExpiredDeadline() async {
    let provider = MacDisplayTopologyProvider()
    do {
      _ = try await provider.currentTopology(timeout: .zero)
      XCTFail("Expected topology timeout for an expired deadline")
    } catch {
      XCTAssertEqual(error as? WindowAccessPortError, .timeout)
    }
  }

  func testAlreadyExpiredDeadlineDoesNotInvokeSnapshotClosure() async {
    let didExecute = await MainActor.run { MainActorSnapshotExecution() }
    do {
      _ = try await MainActorDeadline.run(until: ContinuousClock.now) {
        didExecute.mark()
        return 42
      }
      XCTFail("Expected an expired deadline")
    } catch {
      XCTAssertEqual(error as? WindowAccessPortError, .timeout)
    }
    let didRun = await MainActor.run { didExecute.executed }
    XCTAssertFalse(didRun)
  }

  func testTimeoutReturnsBeforeMainActorSnapshotAndDiscardsLateResult() async {
    let gate = MainActorSnapshotGate()
    let task = Task.detached {
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(50))
      return try await MainActorDeadline.run(until: deadline) {
        Task.detached { await gate.markStarted() }
        usleep(250_000)
        Task.detached { await gate.markFinished() }
        return 42
      }
    }

    let didStart = await gate.waitForStart(timeout: .seconds(1))
    XCTAssertTrue(didStart)
    do {
      let value = try await task.value
      XCTFail("Expected a timeout, received late snapshot value \(value)")
    } catch {
      XCTAssertEqual(error as? WindowAccessPortError, .timeout)
    }
    let finishedBeforeTimeout = await gate.hasFinished()
    XCTAssertFalse(finishedBeforeTimeout, "The timeout must return while the snapshot is running")
    let didFinish = await gate.waitForFinish(timeout: .seconds(1))
    XCTAssertTrue(didFinish)
    _ = await MainActor.run {}
  }
}

@MainActor
private final class MainActorSnapshotExecution {
  private(set) var executed = false

  func mark() { executed = true }
}

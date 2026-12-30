import PaneSketchE2EHarness
import XCTest

final class IndependentAXObservationTests: XCTestCase {
  private let runID = "run-20261230-observe"
  private let fixtureID = "panesketch-e2e-fixture-primary"

  private func identity(pid: Int32, bundle: String, launchedAt: Int64) -> OwnedProcessIdentity {
    OwnedProcessIdentity(
      runID: runID, processID: pid, bundleIdentifier: bundle,
      executableDigest: String(repeating: "a", count: 64),
      launchedAtUnixMilliseconds: launchedAt)
  }

  private func expectation(
    frame: E2EFrame = E2EFrame(x: -960, y: 0, width: 960, height: 1_080),
    eventAt: Int64 = 1_000, deadline: Int64 = 2_000,
    targetPID: Int32 = 20_002, observerPID: Int32 = 20_001,
    targetRunID: String? = nil, tolerance: Double = 1
  ) -> AXObservationExpectation {
    let target = OwnedProcessIdentity(
      runID: targetRunID ?? runID, processID: targetPID,
      bundleIdentifier: "dev.panesketch.WindowTestHost",
      executableDigest: String(repeating: "b", count: 64), launchedAtUnixMilliseconds: 900)
    let observer = identity(
      pid: observerPID, bundle: "dev.panesketch.AXObserver", launchedAt: 800)
    return AXObservationExpectation(
      runID: runID, observer: observer, target: target,
      targetWindowIdentifier: fixtureID, eventAtUnixMilliseconds: eventAt,
      deadlineUnixMilliseconds: deadline, expectedFrame: frame, tolerance: tolerance)
  }

  private func observation(
    frame: E2EFrame = E2EFrame(x: -960.5, y: 0.5, width: 960, height: 1_080),
    observedAt: Int64 = 1_100, targetPID: Int32 = 20_002,
    observerPID: Int32 = 20_001, bundle: String = "dev.panesketch.WindowTestHost",
    windowID: String? = nil
  ) -> IndependentAXFrameObservation {
    IndependentAXFrameObservation(
      observerPID: observerPID, targetPID: targetPID, targetBundleIdentifier: bundle,
      targetWindowIdentifier: windowID ?? fixtureID, frame: frame,
      observedAtUnixMilliseconds: observedAt)
  }

  func testIndependentAXObservationAcceptsExpectedFrameWithinOnePoint() throws {
    XCTAssertNoThrow(
      try IndependentAXObservationValidator.validate(observation(), against: expectation()))
  }

  func testObservationRejectsSameProcessWrongPIDBundleOrFixture() {
    let sameProcess = expectation(observerPID: 20_002)
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(observation(), against: sameProcess)
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidProcessIdentity)
    }
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(targetPID: 88_888), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .wrongTargetProcess)
    }
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(bundle: "com.apple.finder"), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .wrongTargetBundle)
    }
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(windowID: "panesketch-e2e-fixture-other"), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .wrongWindowIdentity)
    }
  }

  func testObservationRejectsStaleFutureAndLateReadbacks() {
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(observedAt: 999), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidObservationTime)
    }
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(observedAt: 2_001), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidObservationTime)
    }
  }

  func testObservationRejectsInvalidOrOutOfToleranceFrames() {
    let tooFar = E2EFrame(x: -958.9, y: 0, width: 960, height: 1_080)
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(frame: tooFar), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .frameOutsideTolerance)
    }
    let nonFinite = E2EFrame(x: .nan, y: 0, width: 960, height: 1_080)
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(frame: nonFinite), against: expectation())
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidFrame)
    }
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(), against: expectation(tolerance: 1.01))
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidFrame)
    }
  }

  func testObservationRejectsIdentityFromAnotherRun() {
    XCTAssertThrowsError(
      try IndependentAXObservationValidator.validate(
        observation(), against: expectation(targetRunID: "different-run"))
    ) {
      XCTAssertEqual($0 as? AXObservationError, .invalidProcessIdentity)
    }
  }
}

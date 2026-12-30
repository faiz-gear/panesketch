import Foundation

public struct E2EFrame: Codable, Equatable, Sendable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

public struct OwnedProcessIdentity: Codable, Equatable, Sendable {
  public let runID: String
  public let processID: Int32
  public let bundleIdentifier: String
  public let executableDigest: String
  public let launchedAtUnixMilliseconds: Int64

  public init(
    runID: String, processID: Int32, bundleIdentifier: String,
    executableDigest: String, launchedAtUnixMilliseconds: Int64
  ) {
    self.runID = runID
    self.processID = processID
    self.bundleIdentifier = bundleIdentifier
    self.executableDigest = executableDigest
    self.launchedAtUnixMilliseconds = launchedAtUnixMilliseconds
  }
}

/// This value must be created by the separate Accessibility observer process.
/// Host commands and product plans deliberately have no initializer path into this type.
public struct IndependentAXFrameObservation: Codable, Equatable, Sendable {
  public let observerPID: Int32
  public let targetPID: Int32
  public let targetBundleIdentifier: String
  public let targetWindowIdentifier: String
  public let frame: E2EFrame
  public let observedAtUnixMilliseconds: Int64

  public init(
    observerPID: Int32, targetPID: Int32, targetBundleIdentifier: String,
    targetWindowIdentifier: String, frame: E2EFrame, observedAtUnixMilliseconds: Int64
  ) {
    self.observerPID = observerPID
    self.targetPID = targetPID
    self.targetBundleIdentifier = targetBundleIdentifier
    self.targetWindowIdentifier = targetWindowIdentifier
    self.frame = frame
    self.observedAtUnixMilliseconds = observedAtUnixMilliseconds
  }
}

public struct AXObservationExpectation: Equatable, Sendable {
  public let runID: String
  public let observer: OwnedProcessIdentity
  public let target: OwnedProcessIdentity
  public let targetWindowIdentifier: String
  public let eventAtUnixMilliseconds: Int64
  public let deadlineUnixMilliseconds: Int64
  public let expectedFrame: E2EFrame
  public let tolerance: Double

  public init(
    runID: String, observer: OwnedProcessIdentity, target: OwnedProcessIdentity,
    targetWindowIdentifier: String,
    eventAtUnixMilliseconds: Int64, deadlineUnixMilliseconds: Int64,
    expectedFrame: E2EFrame, tolerance: Double = 1
  ) {
    self.runID = runID
    self.observer = observer
    self.target = target
    self.targetWindowIdentifier = targetWindowIdentifier
    self.eventAtUnixMilliseconds = eventAtUnixMilliseconds
    self.deadlineUnixMilliseconds = deadlineUnixMilliseconds
    self.expectedFrame = expectedFrame
    self.tolerance = tolerance
  }
}

public enum AXObservationError: Error, Equatable, Sendable {
  case invalidProcessIdentity
  case wrongObserverProcess
  case wrongTargetProcess
  case wrongTargetBundle
  case wrongWindowIdentity
  case invalidObservationTime
  case invalidFrame
  case frameOutsideTolerance
}

public enum IndependentAXObservationValidator {
  public static func validate(
    _ observation: IndependentAXFrameObservation,
    against expectation: AXObservationExpectation
  ) throws {
    guard expectation.observer.processID > 0, expectation.target.processID > 0,
      expectation.observer.processID != expectation.target.processID,
      expectation.runID == expectation.observer.runID,
      expectation.runID == expectation.target.runID,
      expectation.eventAtUnixMilliseconds <= expectation.deadlineUnixMilliseconds,
      expectation.observer.launchedAtUnixMilliseconds <= expectation.eventAtUnixMilliseconds,
      expectation.target.launchedAtUnixMilliseconds <= expectation.eventAtUnixMilliseconds,
      isDigest(expectation.observer.executableDigest),
      isDigest(expectation.target.executableDigest)
    else { throw AXObservationError.invalidProcessIdentity }
    guard observation.observerPID == expectation.observer.processID else {
      throw AXObservationError.wrongObserverProcess
    }
    guard observation.targetPID == expectation.target.processID else {
      throw AXObservationError.wrongTargetProcess
    }
    guard observation.targetBundleIdentifier == expectation.target.bundleIdentifier else {
      throw AXObservationError.wrongTargetBundle
    }
    guard observation.targetWindowIdentifier == expectation.targetWindowIdentifier else {
      throw AXObservationError.wrongWindowIdentity
    }
    guard expectation.eventAtUnixMilliseconds <= observation.observedAtUnixMilliseconds,
      observation.observedAtUnixMilliseconds <= expectation.deadlineUnixMilliseconds
    else { throw AXObservationError.invalidObservationTime }
    guard isValidFrame(observation.frame), isValidFrame(expectation.expectedFrame),
      expectation.tolerance.isFinite, expectation.tolerance >= 0,
      expectation.tolerance <= 1
    else { throw AXObservationError.invalidFrame }
    let actual = observation.frame
    let expected = expectation.expectedFrame
    guard abs(actual.x - expected.x) <= expectation.tolerance,
      abs(actual.y - expected.y) <= expectation.tolerance,
      abs(actual.width - expected.width) <= expectation.tolerance,
      abs(actual.height - expected.height) <= expectation.tolerance
    else { throw AXObservationError.frameOutsideTolerance }
  }

  public static func isValidFrame(_ frame: E2EFrame) -> Bool {
    frame.x.isFinite && abs(frame.x) <= 1_000_000
      && frame.y.isFinite && abs(frame.y) <= 1_000_000
      && frame.width.isFinite && frame.width >= 1 && frame.width <= 32_768
      && frame.height.isFinite && frame.height >= 1 && frame.height <= 32_768
  }

  private static func isDigest(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }
}

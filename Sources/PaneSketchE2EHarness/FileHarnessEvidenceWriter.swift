import Darwin
import Foundation

public enum HarnessEvidenceFileError: Error, Equatable, Sendable {
  case invalidDirectory
  case invalidEvidence
  case identityMismatch
  case invalidPlanBinding
  case alreadyStarted
  case duplicateStep
  case tooManySteps
  case alreadyFinished
  case writeFailed
}

/// Writes only the typed, redacted run schema. Output is exclusive, no-follow and mode 0600.
public actor FileHarnessEvidenceWriter: HarnessEvidenceWriting {
  public nonisolated let attemptID: String
  private var identity: HarnessRunIdentity?
  private var executionPlanSHA256: String?
  private var expectedStepCount: Int?
  private var expectedSteps: [HarnessScenarioStep]?
  private let directoryDescriptor: Int32
  private var processPIDs: [HarnessProcessRole: Int32] = [:]
  private var recordedSteps: [HarnessStepEvidence] = []
  private var stepIndexes: Set<Int> = []
  private var started = false
  private var finished = false

  public init(
    artifactsRootURL: URL, evidenceDirectoryURL: URL
  ) throws {
    let root = artifactsRootURL
    let directory = evidenceDirectoryURL
    guard root.isFileURL, directory.isFileURL,
      directory.path.hasPrefix(root.path + "/")
    else { throw HarnessEvidenceFileError.invalidDirectory }
    let descriptor = try Self.openDirectoryWithoutFollowingPath(from: root, to: directory)
    var information = stat()
    guard Darwin.fstat(descriptor, &information) == 0,
      information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      information.st_uid == uid_t(Darwin.geteuid()),
      information.st_mode & 0o022 == 0
    else {
      _ = Darwin.close(descriptor)
      throw HarnessEvidenceFileError.invalidDirectory
    }
    self.directoryDescriptor = descriptor
    self.attemptID = UUID().uuidString.lowercased()
  }

  deinit { _ = Darwin.close(directoryDescriptor) }

  public func begin(_ program: HarnessScenarioProgram) throws {
    guard !started, !finished else { throw HarnessEvidenceFileError.alreadyStarted }
    do {
      try HarnessScenarioProgramValidator.validate(program)
    } catch {
      throw HarnessEvidenceFileError.invalidPlanBinding
    }
    guard Self.isValidToken(program.identity.runID),
      Self.validDigest(program.identity.sourceTreeSHA256),
      Self.isValidScenarioID(program.identity.scenarioID),
      (1...HarnessScenarioProgram.maximumStepCount).contains(program.steps.count),
      let planDigest = try? program.executionPlanSHA256(), Self.validDigest(planDigest)
    else { throw HarnessEvidenceFileError.invalidPlanBinding }
    identity = program.identity
    executionPlanSHA256 = planDigest
    expectedStepCount = program.steps.count
    expectedSteps = program.steps
    started = true
  }

  public func record(
    _ evidence: HarnessStepEvidence, for identity: HarnessRunIdentity
  ) throws {
    guard started, let expectedIdentity = self.identity,
      let expectedStepCount, let expectedSteps
    else { throw HarnessEvidenceFileError.invalidPlanBinding }
    guard !finished else { throw HarnessEvidenceFileError.alreadyFinished }
    guard identity == expectedIdentity else { throw HarnessEvidenceFileError.identityMismatch }
    guard !stepIndexes.contains(evidence.stepIndex) else {
      throw HarnessEvidenceFileError.duplicateStep
    }
    guard recordedSteps.count < expectedStepCount, evidence.stepIndex < expectedStepCount
    else { throw HarnessEvidenceFileError.tooManySteps }
    guard evidence.stepIndex == recordedSteps.count,
      expectedSteps.indices.contains(evidence.stepIndex), Self.valid(evidence),
      Self.matches(evidence, expectedStep: expectedSteps[evidence.stepIndex]),
      Self.matchesProcessPID(
        evidence, expectedStep: expectedSteps[evidence.stepIndex], launchedProcessPIDs: processPIDs),
      Self.matchesEventTime(
        evidence, expectedStep: expectedSteps[evidence.stepIndex],
        priorEvidence: recordedSteps)
    else {
      throw HarnessEvidenceFileError.invalidEvidence
    }
    recordedSteps.append(evidence)
    stepIndexes.insert(evidence.stepIndex)
    if case let .launch(role, _) = expectedSteps[evidence.stepIndex],
      let processPID = evidence.processPID
    {
      processPIDs[role] = processPID
    }
  }

  public func finish(_ report: HarnessRunReport) throws {
    guard started, let identity, let executionPlanSHA256, let expectedStepCount else {
      throw HarnessEvidenceFileError.invalidPlanBinding
    }
    guard !finished else { throw HarnessEvidenceFileError.alreadyFinished }
    guard report.steps.count <= HarnessScenarioProgram.maximumStepCount else {
      throw HarnessEvidenceFileError.tooManySteps
    }
    guard report.runID == identity.runID,
      report.sourceTreeSHA256 == identity.sourceTreeSHA256,
      report.executionPlanSHA256 == executionPlanSHA256,
      report.scenarioID == identity.scenarioID,
      report.evidenceClass == "SYNTHETIC_ORCHESTRATION_TEST",
      report.status == "PASS_SYNTHETIC" || report.status == "FAIL",
      (report.status != "PASS_SYNTHETIC"
        || (report.steps.count == expectedStepCount && report.reasonCode == nil
          && report.cleanupErrors.isEmpty)),
      (report.status != "FAIL" || report.reasonCode != nil || !report.cleanupErrors.isEmpty),
      report.steps == recordedSteps,
      report.steps.allSatisfy(Self.valid),
      report.cleanupErrors.allSatisfy(Self.isSafeCode),
      report.reasonCode.map(Self.isSafeCode) ?? true
    else { throw HarnessEvidenceFileError.invalidEvidence }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    let data = try encoder.encode(report)
    guard data.count <= 1_048_576 else { throw HarnessEvidenceFileError.invalidEvidence }
    let filename =
      "synthetic-e2e-\(identity.runID)-\(identity.scenarioID)-\(attemptID).json"
    let temporaryFilename = ".\(filename).\(UUID().uuidString).tmp"
    let descriptor = temporaryFilename.withCString {
      Darwin.openat(
        directoryDescriptor, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }
    guard descriptor >= 0 else { throw HarnessEvidenceFileError.writeFailed }
    var published = false
    defer {
      _ = Darwin.close(descriptor)
      if !published {
        temporaryFilename.withCString { _ = Darwin.unlinkat(directoryDescriptor, $0, 0) }
      }
    }
    var offset = 0
    while offset < data.count {
      let count = data.withUnsafeBytes { buffer -> Int in
        guard let baseAddress = buffer.baseAddress else { return -1 }
        return Darwin.write(descriptor, baseAddress.advanced(by: offset), data.count - offset)
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw HarnessEvidenceFileError.writeFailed }
      offset += count
    }
    guard Darwin.fsync(descriptor) == 0 else { throw HarnessEvidenceFileError.writeFailed }
    let publishStatus = temporaryFilename.withCString { temporary in
      filename.withCString { final in
        Darwin.renameatx_np(
          directoryDescriptor, temporary, directoryDescriptor, final, UInt32(RENAME_EXCL))
      }
    }
    guard publishStatus == 0 else { throw HarnessEvidenceFileError.writeFailed }
    published = true
    finished = true
    // The file contents are fsynced before the no-replace atomic rename. Directory fsync is best
    // effort because a failure after publication cannot be reported as an uncommitted write.
    _ = Darwin.fsync(directoryDescriptor)
  }

  private static func openDirectoryWithoutFollowingPath(from root: URL, to directory: URL) throws
    -> Int32
  {
    guard root.isFileURL, directory.isFileURL, root.path.hasPrefix("/"),
      directory.path.hasPrefix(root.path + "/"), !root.path.contains("\0"),
      !directory.path.contains("\0"), Self.isCanonicalAbsolutePath(root.path),
      Self.isCanonicalAbsolutePath(directory.path)
    else { throw HarnessEvidenceFileError.invalidDirectory }
    var current = try openAbsoluteDirectoryWithoutFollowingComponents(root.path)
    let relativePath = directory.path.dropFirst(root.path.count + 1)
    for component in relativePath.split(separator: "/") {
      let next = component.withCString {
        Darwin.openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard next >= 0 else {
        _ = Darwin.close(current)
        throw HarnessEvidenceFileError.invalidDirectory
      }
      _ = Darwin.close(current)
      current = next
    }
    return current
  }

  private static func openAbsoluteDirectoryWithoutFollowingComponents(_ path: String) throws
    -> Int32
  {
    guard isCanonicalAbsolutePath(path)
    else { throw HarnessEvidenceFileError.invalidDirectory }
    var current = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard current >= 0 else { throw HarnessEvidenceFileError.invalidDirectory }
    for component in path.dropFirst().split(separator: "/") {
      let next = component.withCString {
        Darwin.openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard next >= 0 else {
        _ = Darwin.close(current)
        throw HarnessEvidenceFileError.invalidDirectory
      }
      _ = Darwin.close(current)
      current = next
    }
    return current
  }

  private static func isCanonicalAbsolutePath(_ path: String) -> Bool {
    guard path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/"),
      !path.contains("\0"), !path.contains("//")
    else { return false }
    return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  private static func matches(
    _ evidence: HarnessStepEvidence, expectedStep: HarnessScenarioStep
  ) -> Bool {
    switch expectedStep {
    case let .launch(role, _):
      return evidence.operation == "launch" && evidence.status == "accepted"
        && evidence.processRole == role && evidence.fixtureID == nil
        && evidence.observedFrame == nil && evidence.eventAtUnixMilliseconds == nil
        && evidence.observedAtUnixMilliseconds == nil
    case let .createFixture(fixture):
      return evidence.operation == "create-fixture" && evidence.status == "accepted"
        && evidence.processRole == .windowHost && evidence.fixtureID == fixture.fixtureID
        && evidence.observedFrame == nil && evidence.eventAtUnixMilliseconds == nil
        && evidence.observedAtUnixMilliseconds == nil
    case .sendInput:
      return evidence.operation == "input" && evidence.status == "sent"
        && evidence.processRole == .product && evidence.fixtureID == nil
        && evidence.observedFrame == nil && evidence.eventAtUnixMilliseconds == nil
        && evidence.observedAtUnixMilliseconds != nil
    case let .observe(target, windowIdentifier, expectedFrame, tolerance, timeout):
      guard let actualFrame = evidence.observedFrame,
        let eventAt = evidence.eventAtUnixMilliseconds,
        let observedAt = evidence.observedAtUnixMilliseconds
      else { return false }
      let (deadline, overflow) = eventAt.addingReportingOverflow(Int64(timeout))
      guard !overflow, timeout > 0, timeout <= 30_000,
        tolerance.isFinite, tolerance >= 0, tolerance <= 1,
        IndependentAXObservationValidator.isValidFrame(expectedFrame),
        IndependentAXObservationValidator.isValidFrame(actualFrame)
      else { return false }
      let processRole: HarnessProcessRole = target == .product ? .product : .windowHost
      return evidence.operation == "observe-frame" && evidence.status == "observed"
        && evidence.processRole == processRole && evidence.fixtureID == windowIdentifier
        && eventAt <= observedAt && observedAt <= deadline
        && abs(actualFrame.x - expectedFrame.x) <= tolerance
        && abs(actualFrame.y - expectedFrame.y) <= tolerance
        && abs(actualFrame.width - expectedFrame.width) <= tolerance
        && abs(actualFrame.height - expectedFrame.height) <= tolerance
    }
  }

  private static func matchesProcessPID(
    _ evidence: HarnessStepEvidence, expectedStep: HarnessScenarioStep,
    launchedProcessPIDs: [HarnessProcessRole: Int32]
  ) -> Bool {
    guard let evidencePID = evidence.processPID else { return false }
    switch expectedStep {
    case let .launch(role, _):
      return launchedProcessPIDs[role] == nil
        && !launchedProcessPIDs.values.contains(evidencePID)
    case .createFixture:
      return launchedProcessPIDs[.windowHost] == evidencePID
    case .sendInput:
      return launchedProcessPIDs[.product] == evidencePID
    case let .observe(target, _, _, _, _):
      let role: HarnessProcessRole = target == .product ? .product : .windowHost
      return launchedProcessPIDs[role] == evidencePID
        && launchedProcessPIDs[.accessibilityObserver] != evidencePID
    }
  }

  private static func matchesEventTime(
    _ evidence: HarnessStepEvidence, expectedStep: HarnessScenarioStep,
    priorEvidence: [HarnessStepEvidence]
  ) -> Bool {
    guard case .observe = expectedStep else { return evidence.eventAtUnixMilliseconds == nil }
    guard
      let expectedEventTime = priorEvidence.last(where: { $0.operation == "input" })?
        .observedAtUnixMilliseconds
    else { return true }
    return evidence.eventAtUnixMilliseconds == expectedEventTime
  }

  private static func valid(_ evidence: HarnessStepEvidence) -> Bool {
    guard evidence.stepIndex >= 0, isSafeCode(evidence.operation), isSafeCode(evidence.status),
      evidence.reasonCode == nil, evidence.processPID.map({ $0 > 0 }) == true,
      evidence.fixtureID.map(isValidIdentifier) ?? true,
      evidence.observedFrame.map(IndependentAXObservationValidator.isValidFrame) ?? true,
      evidence.eventAtUnixMilliseconds.map({ $0 >= 0 }) ?? true,
      evidence.observedAtUnixMilliseconds.map({ $0 >= 0 }) ?? true
    else { return false }
    switch (evidence.operation, evidence.status) {
    case ("launch", "accepted"):
      return evidence.processRole != nil && evidence.fixtureID == nil
        && evidence.observedFrame == nil && evidence.observedAtUnixMilliseconds == nil
    case ("create-fixture", "accepted"):
      return evidence.processRole == .windowHost && evidence.fixtureID != nil
        && evidence.observedFrame == nil && evidence.observedAtUnixMilliseconds == nil
    case ("input", "sent"):
      return evidence.processRole == .product && evidence.fixtureID == nil
        && evidence.observedFrame == nil && evidence.observedAtUnixMilliseconds != nil
    case ("observe-frame", "observed"):
      return evidence.processRole == .product || evidence.processRole == .windowHost
        ? evidence.fixtureID != nil && evidence.observedFrame != nil
          && evidence.eventAtUnixMilliseconds != nil
          && evidence.observedAtUnixMilliseconds != nil
        : false
    default:
      return false
    }
  }

  private static func isSafeCode(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-").contains($0)
      }
  }

  private static func isValidIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet(
          charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        )
        .contains($0)
      }
  }

  private static func isValidToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet(
          charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        )
        .contains($0)
      }
  }

  private static func isValidScenarioID(_ value: String) -> Bool {
    value.range(of: "^E(0[1-9]|1[0-2])$", options: .regularExpression) != nil
  }

  private static func validDigest(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }
}

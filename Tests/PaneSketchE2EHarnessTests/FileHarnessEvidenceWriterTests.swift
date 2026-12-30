import Darwin
import Foundation
import PaneSketchE2EHarness
import XCTest

final class FileHarnessEvidenceWriterTests: XCTestCase {
  private let identity = HarnessRunIdentity(
    runID: "run-evidence-01", sourceTreeSHA256: String(repeating: "a", count: 64),
    scenarioID: "E02")
  private let validNonce = String(repeating: "b", count: 64)

  private struct WriterBinding {
    let writer: FileHarnessEvidenceWriter
    let program: HarnessScenarioProgram
    let planDigest: String
  }

  private func makeDirectories() throws -> (root: URL, run: URL) {
    let temporaryPath = FileManager.default.temporaryDirectory.path
    let canonicalTemporaryPath =
      temporaryPath.hasPrefix("/var/") ? "/private\(temporaryPath)" : temporaryPath
    let root = URL(fileURLWithPath: canonicalTemporaryPath, isDirectory: true)
      .appendingPathComponent("PaneSketchEvidence-\(UUID().uuidString)", isDirectory: true)
    let run = root.appendingPathComponent("run", isDirectory: true)
    try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
    return (root, run)
  }

  private func makeProgram(
    stepCount: Int, step: HarnessScenarioStep? = nil
  ) -> HarnessScenarioProgram {
    let roles: [HarnessProcessRole] =
      switch stepCount {
      case 1: [.product]
      case 2: [.product, .accessibilityObserver]
      default: [.product, .accessibilityObserver, .windowHost]
      }
    let requests = roles.map { role in
      HarnessLaunchRequest(
        role: role, runID: identity.runID, nonce: validNonce,
        expectedBundleIdentifier: "dev.panesketch.\(role.rawValue)",
        expectedExecutableSHA256: String(repeating: "e", count: 64), arguments: [])
    }
    let launchSteps = roles.map {
      HarnessScenarioStep.launch($0, configurationFileURL: nil)
    }
    let steps =
      launchSteps
      + Array(
        repeating: HarnessScenarioStep.sendInput(.keyPress(keyCode: 17, modifiers: 0)),
        count: max(0, stepCount - launchSteps.count))
    return HarnessScenarioProgram(
      identity: identity, authorizedProcesses: requests,
      steps: step.map { Array(repeating: $0, count: stepCount) } ?? steps,
      runNonce: validNonce)
  }

  private func makeObservationProgram(
    fixtureID: String, frame: E2EFrame, tolerance: Double, timeoutMilliseconds: Int,
    inputCount: Int = 0
  ) -> HarnessScenarioProgram {
    let requests = [HarnessProcessRole.product, .accessibilityObserver].map { role in
      HarnessLaunchRequest(
        role: role, runID: identity.runID, nonce: validNonce,
        expectedBundleIdentifier: "dev.panesketch.\(role.rawValue)",
        expectedExecutableSHA256: String(repeating: "e", count: 64), arguments: [])
    }
    var steps: [HarnessScenarioStep] = [
      .launch(.product, configurationFileURL: nil),
      .launch(.accessibilityObserver, configurationFileURL: nil),
    ]
    steps.append(
      contentsOf: Array(
        repeating: .sendInput(.keyPress(keyCode: 17, modifiers: 0)), count: inputCount))
    steps.append(
      .observe(
        target: .product, windowIdentifier: fixtureID, expectedFrame: frame,
        tolerance: tolerance, timeoutMilliseconds: timeoutMilliseconds))
    return HarnessScenarioProgram(
      identity: identity, authorizedProcesses: requests, steps: steps, runNonce: validNonce)
  }

  private func makeWriter(
    _ paths: (root: URL, run: URL), expectedStepCount: Int = 1,
    step: HarnessScenarioStep? = nil, program providedProgram: HarnessScenarioProgram? = nil
  ) async throws -> WriterBinding {
    let program = providedProgram ?? makeProgram(stepCount: expectedStepCount, step: step)
    let writer = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    try await writer.begin(program)
    return WriterBinding(
      writer: writer, program: program, planDigest: try program.executionPlanSHA256())
  }

  func testWriterUsesPrivateExclusiveFileAndOnlyStoresTypedRedactedEvidence() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixtureID = "panesketch_e2e_window_1"
    let frame = E2EFrame(x: -960, y: 0, width: 960, height: 1_080)
    let program = makeObservationProgram(
      fixtureID: fixtureID, frame: frame, tolerance: 0, timeoutMilliseconds: 1_000)
    let binding = try await makeWriter(
      paths, program: program)
    let writer = binding.writer
    let planDigest = binding.planDigest
    let productLaunch = HarnessStepEvidence(
      stepIndex: 0, operation: "launch", status: "accepted",
      processRole: .product, processPID: 20_001)
    let observerLaunch = HarnessStepEvidence(
      stepIndex: 1, operation: "launch", status: "accepted",
      processRole: .accessibilityObserver, processPID: 20_002)
    let observation = HarnessStepEvidence(
      stepIndex: 2, operation: "observe-frame", status: "observed",
      processRole: .product, processPID: 20_001,
      fixtureID: fixtureID, observedFrame: frame,
      eventAtUnixMilliseconds: 1_700_000_000_000,
      observedAtUnixMilliseconds: 1_700_000_000_001)
    let steps = [productLaunch, observerLaunch, observation]
    for step in steps { try await writer.record(step, for: identity) }
    let report = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest,
      scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: nil,
      steps: steps, cleanupErrors: [])
    try await writer.finish(report)
    let output = paths.run.appendingPathComponent(
      "synthetic-e2e-\(identity.runID)-\(identity.scenarioID)-\(writer.attemptID).json")
    let values = try FileManager.default.attributesOfItem(atPath: output.path)
    XCTAssertEqual((values[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    let data = try Data(contentsOf: output)
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertTrue(text.contains("SYNTHETIC_ORCHESTRATION_TEST"))
    XCTAssertFalse(text.contains("window title"))
    XCTAssertFalse(text.contains("bundleIdentifier"))
    XCTAssertFalse(text.contains("observedFrame\" : null"))
    let outputFiles = try FileManager.default.contentsOfDirectory(atPath: paths.run.path)
    XCTAssertEqual(outputFiles, [output.lastPathComponent])
    do {
      try await writer.finish(report)
      XCTFail("A finished writer must reject duplicate output")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .alreadyFinished)
    }
  }

  func testWriterRejectsEvidenceThatDoesNotMatchItsBoundPlanStep() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(paths)
    let writer = binding.writer
    let mismatchedEvidence = HarnessStepEvidence(
      stepIndex: 0, operation: "observe-frame", status: "observed",
      processRole: .product, processPID: 20_001,
      fixtureID: "panesketch_e2e_window_1",
      observedFrame: E2EFrame(x: 0, y: 0, width: 800, height: 600),
      observedAtUnixMilliseconds: 1_700_000_000_000)
    do {
      try await writer.record(mismatchedEvidence, for: identity)
      XCTFail("Evidence must match the operation and role at its bound plan index")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }

    let pass = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: binding.planDigest, scenarioID: identity.scenarioID,
      status: "PASS_SYNTHETIC", reasonCode: nil, steps: [], cleanupErrors: [])
    do {
      try await writer.finish(pass)
      XCTFail("A mismatched step must not permit a synthetic PASS")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.run.path), [])
  }

  func testWriterRejectsObservationOutsidePlannedFrameToleranceAndDeadline() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixtureID = "panesketch_e2e_window_1"
    let expectedFrame = E2EFrame(x: 0, y: 0, width: 800, height: 600)
    let program = makeObservationProgram(
      fixtureID: fixtureID, frame: expectedFrame, tolerance: 1, timeoutMilliseconds: 1_000)
    let launchEvidence = [
      HarnessStepEvidence(
        stepIndex: 0, operation: "launch", status: "accepted",
        processRole: .product, processPID: 20_001),
      HarnessStepEvidence(
        stepIndex: 1, operation: "launch", status: "accepted",
        processRole: .accessibilityObserver, processPID: 20_002),
    ]

    for observation in [
      HarnessStepEvidence(
        stepIndex: 2, operation: "observe-frame", status: "observed",
        processRole: .product, processPID: 20_001, fixtureID: fixtureID,
        observedFrame: E2EFrame(x: 2, y: 0, width: 800, height: 600),
        eventAtUnixMilliseconds: 1_000, observedAtUnixMilliseconds: 1_001),
      HarnessStepEvidence(
        stepIndex: 2, operation: "observe-frame", status: "observed",
        processRole: .product, processPID: 20_001, fixtureID: fixtureID,
        observedFrame: expectedFrame,
        eventAtUnixMilliseconds: 1_000, observedAtUnixMilliseconds: 2_001),
      HarnessStepEvidence(
        stepIndex: 2, operation: "observe-frame", status: "observed",
        processRole: .product, processPID: 20_003, fixtureID: fixtureID,
        observedFrame: expectedFrame,
        eventAtUnixMilliseconds: 1_000, observedAtUnixMilliseconds: 1_001),
      HarnessStepEvidence(
        stepIndex: 2, operation: "observe-frame", status: "observed",
        processRole: .product, processPID: 20_002, fixtureID: fixtureID,
        observedFrame: expectedFrame,
        eventAtUnixMilliseconds: 1_000, observedAtUnixMilliseconds: 1_001),
    ] {
      let writer = try FileHarnessEvidenceWriter(
        artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
      try await writer.begin(program)
      for evidence in launchEvidence { try await writer.record(evidence, for: identity) }
      do {
        try await writer.record(observation, for: identity)
        XCTFail("Frame and observation time must satisfy the bound plan")
      } catch let error as HarnessEvidenceFileError {
        XCTAssertEqual(error, .invalidEvidence)
      }
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.run.path), [])
  }

  func testWriterRejectsDuplicatePIDAcrossDistinctLaunchRoles() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let program = makeProgram(stepCount: 3)
    let binding = try await makeWriter(paths, expectedStepCount: 3, program: program)
    let writer = binding.writer
    let firstLaunch = HarnessStepEvidence(
      stepIndex: 0, operation: "launch", status: "accepted",
      processRole: .product, processPID: 20_001)
    let secondLaunch = HarnessStepEvidence(
      stepIndex: 1, operation: "launch", status: "accepted",
      processRole: .accessibilityObserver, processPID: 20_002)
    try await writer.record(firstLaunch, for: identity)
    try await writer.record(secondLaunch, for: identity)

    let duplicateLaunch = HarnessStepEvidence(
      stepIndex: 2, operation: "launch", status: "accepted",
      processRole: .windowHost, processPID: 20_001)
    do {
      try await writer.record(duplicateLaunch, for: identity)
      XCTFail("Different process roles must not reuse a launched process PID")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }

    let acceptedLaunch = HarnessStepEvidence(
      stepIndex: 2, operation: "launch", status: "accepted",
      processRole: .windowHost, processPID: 20_003)
    try await writer.record(acceptedLaunch, for: identity)
    try await writer.finish(
      HarnessRunReport(
        runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
        executionPlanSHA256: binding.planDigest,
        scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: nil,
        steps: [firstLaunch, secondLaunch, acceptedLaunch], cleanupErrors: []))
  }

  func testWriterRejectsSemanticallyInvalidProgramBeforeBinding() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let valid = makeObservationProgram(
      fixtureID: "panesketch_e2e_window_1",
      frame: E2EFrame(x: 0, y: 0, width: 800, height: 600),
      tolerance: 0, timeoutMilliseconds: 1_000)
    let invalid = HarnessScenarioProgram(
      identity: identity, authorizedProcesses: valid.authorizedProcesses,
      steps: [
        .observe(
          target: .product, windowIdentifier: "panesketch_e2e_window_1",
          expectedFrame: E2EFrame(x: 0, y: 0, width: 800, height: 600),
          tolerance: 0, timeoutMilliseconds: 1_000)
      ], runNonce: "nonce-one")
    let writer = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    do {
      try await writer.begin(invalid)
      XCTFail("The file writer must share the runner's executable-plan validation")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidPlanBinding)
    }
  }

  func testWriterBindsObservationEventTimeToTheMostRecentInput() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixtureID = "panesketch_e2e_window_1"
    let frame = E2EFrame(x: 0, y: 0, width: 800, height: 600)
    let program = makeObservationProgram(
      fixtureID: fixtureID, frame: frame, tolerance: 0, timeoutMilliseconds: 30_000,
      inputCount: 2)
    let priorEvidence = [
      HarnessStepEvidence(
        stepIndex: 0, operation: "launch", status: "accepted",
        processRole: .product, processPID: 20_001),
      HarnessStepEvidence(
        stepIndex: 1, operation: "launch", status: "accepted",
        processRole: .accessibilityObserver, processPID: 20_002),
      HarnessStepEvidence(
        stepIndex: 2, operation: "input", status: "sent", processRole: .product,
        processPID: 20_001, observedAtUnixMilliseconds: 1_000),
      HarnessStepEvidence(
        stepIndex: 3, operation: "input", status: "sent", processRole: .product,
        processPID: 20_001, observedAtUnixMilliseconds: 2_000),
    ]

    let rejectingWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    try await rejectingWriter.begin(program)
    for evidence in priorEvidence { try await rejectingWriter.record(evidence, for: identity) }
    let staleEventObservation = HarnessStepEvidence(
      stepIndex: 4, operation: "observe-frame", status: "observed",
      processRole: .product, processPID: 20_001, fixtureID: fixtureID,
      observedFrame: frame, eventAtUnixMilliseconds: 1_000,
      observedAtUnixMilliseconds: 2_500)
    do {
      try await rejectingWriter.record(staleEventObservation, for: identity)
      XCTFail("Observation event time must match the most recent input step")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }

    let acceptingWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    try await acceptingWriter.begin(program)
    for evidence in priorEvidence { try await acceptingWriter.record(evidence, for: identity) }
    let currentEventObservation = HarnessStepEvidence(
      stepIndex: 4, operation: "observe-frame", status: "observed",
      processRole: .product, processPID: 20_001, fixtureID: fixtureID,
      observedFrame: frame, eventAtUnixMilliseconds: 2_000,
      observedAtUnixMilliseconds: 2_500)
    let allEvidence = priorEvidence + [currentEventObservation]
    try await acceptingWriter.record(currentEventObservation, for: identity)
    try await acceptingWriter.finish(
      HarnessRunReport(
        runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
        executionPlanSHA256: try program.executionPlanSHA256(),
        scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: nil,
        steps: allEvidence, cleanupErrors: []))
  }

  func testWriterRejectsOutsideDirectorySymlinksAndNonRedactedFields() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let outside = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchOutside-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outside) }
    XCTAssertThrowsError(
      try FileHarnessEvidenceWriter(
        artifactsRootURL: paths.root, evidenceDirectoryURL: outside)
    ) {
      XCTAssertEqual($0 as? HarnessEvidenceFileError, .invalidDirectory)
    }
    let linked = paths.root.appendingPathComponent("linked", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: paths.run)
    XCTAssertThrowsError(
      try FileHarnessEvidenceWriter(
        artifactsRootURL: paths.root, evidenceDirectoryURL: linked)
    ) {
      XCTAssertEqual($0 as? HarnessEvidenceFileError, .invalidDirectory)
    }

    let binding = try await makeWriter(paths)
    let writer = binding.writer
    let unsafe = HarnessStepEvidence(
      stepIndex: 0, operation: "observe-frame", status: "observed",
      fixtureID: "User Window Title", reasonCode: nil)
    do {
      try await writer.record(unsafe, for: identity)
      XCTFail("User-provided titles must be rejected from redacted evidence")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }
  }

  func testWriterRejectsSymlinkedAncestorOfArtifactsRoot() throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let alias = paths.root.deletingLastPathComponent()
      .appendingPathComponent("PaneSketchEvidenceAlias-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createSymbolicLink(
      at: alias, withDestinationURL: paths.root.deletingLastPathComponent())
    defer { try? FileManager.default.removeItem(at: alias) }

    let linkedRoot = alias.appendingPathComponent(paths.root.lastPathComponent, isDirectory: true)
    let linkedRun = linkedRoot.appendingPathComponent(
      paths.run.lastPathComponent, isDirectory: true)
    XCTAssertThrowsError(
      try FileHarnessEvidenceWriter(
        artifactsRootURL: linkedRoot, evidenceDirectoryURL: linkedRun)
    ) {
      XCTAssertEqual($0 as? HarnessEvidenceFileError, .invalidDirectory)
    }
  }

  func testWriterRejectsIdentityMismatchDuplicateStepAndOutputCollision() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(paths)
    let writer = binding.writer
    let planDigest = binding.planDigest
    let step = HarnessStepEvidence(
      stepIndex: 0, operation: "launch", status: "accepted",
      processRole: .product, processPID: 20_001)
    let wrongIdentity = HarnessRunIdentity(
      runID: "other-run", sourceTreeSHA256: identity.sourceTreeSHA256, scenarioID: "E02")
    do {
      try await writer.record(step, for: wrongIdentity)
      XCTFail("Identity-mismatched evidence must be rejected")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .identityMismatch)
    }
    try await writer.record(step, for: identity)
    do {
      try await writer.record(step, for: identity)
      XCTFail("Duplicate step evidence must be rejected")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .duplicateStep)
    }

    let output = paths.run.appendingPathComponent(
      "synthetic-e2e-\(identity.runID)-\(identity.scenarioID)-\(writer.attemptID).json")
    let sentinel = paths.root.appendingPathComponent("sentinel.txt")
    try Data("preserve".utf8).write(to: sentinel)
    try FileManager.default.createSymbolicLink(at: output, withDestinationURL: sentinel)
    let report = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest,
      scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: nil,
      steps: [step], cleanupErrors: [])
    do {
      try await writer.finish(report)
      XCTFail("Output collisions must fail without following a symlink")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .writeFailed)
    }
    XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "preserve")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: paths.run.path),
      [output.lastPathComponent])
  }

  func testWriterEnforcesItsOwnStepLimit() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(
      paths, expectedStepCount: HarnessScenarioProgram.maximumStepCount)
    let writer = binding.writer
    for index in 0..<HarnessScenarioProgram.maximumStepCount {
      let evidence: HarnessStepEvidence
      switch index {
      case 0:
        evidence = HarnessStepEvidence(
          stepIndex: index, operation: "launch", status: "accepted",
          processRole: .product, processPID: 20_001)
      case 1:
        evidence = HarnessStepEvidence(
          stepIndex: index, operation: "launch", status: "accepted",
          processRole: .accessibilityObserver, processPID: 20_002)
      case 2:
        evidence = HarnessStepEvidence(
          stepIndex: index, operation: "launch", status: "accepted",
          processRole: .windowHost, processPID: 20_003)
      default:
        evidence = HarnessStepEvidence(
          stepIndex: index, operation: "input", status: "sent",
          processRole: .product, processPID: 20_001,
          observedAtUnixMilliseconds: 1_700_000_000_000 + Int64(index))
      }
      try await writer.record(
        evidence, for: identity)
    }
    do {
      try await writer.record(
        HarnessStepEvidence(
          stepIndex: HarnessScenarioProgram.maximumStepCount,
          operation: "launch", status: "accepted", processRole: .product, processPID: 20_001),
        for: identity)
      XCTFail("The evidence writer must enforce the plan step limit independently")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .tooManySteps)
    }
  }

  func testWriterRejectsSyntheticPassWithCleanupOrCancellationFailure() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(paths)
    let writer = binding.writer
    let planDigest = binding.planDigest
    let emptyPass = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest,
      scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: nil,
      steps: [], cleanupErrors: [])
    let emptyFailure = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest,
      scenarioID: identity.scenarioID, status: "FAIL", reasonCode: nil,
      steps: [], cleanupErrors: [])
    let cancelledPass = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest,
      scenarioID: identity.scenarioID, status: "PASS_SYNTHETIC", reasonCode: "cancelled",
      steps: [], cleanupErrors: ["temporary_state_cleanup_failed"])
    for report in [emptyPass, emptyFailure, cancelledPass] {
      do {
        try await writer.finish(report)
        XCTFail("A final report with inconsistent status, reason and cleanup data was accepted")
      } catch let error as HarnessEvidenceFileError {
        XCTAssertEqual(error, .invalidEvidence)
      }
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.run.path), [])
  }

  func testWriterBindsSyntheticPassToPlanDigestAndExpectedStepCount() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(paths, expectedStepCount: 2)
    let writer = binding.writer
    let planDigest = binding.planDigest
    let step = HarnessStepEvidence(
      stepIndex: 0, operation: "launch", status: "accepted",
      processRole: .product, processPID: 20_001)
    try await writer.record(step, for: identity)
    let incompletePass = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: planDigest, scenarioID: identity.scenarioID,
      status: "PASS_SYNTHETIC", reasonCode: nil, steps: [step], cleanupErrors: [])
    do {
      try await writer.finish(incompletePass)
      XCTFail("A PASS must contain every step bound to the writer")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }

    let wrongPlan = HarnessRunReport(
      runID: identity.runID, sourceTreeSHA256: identity.sourceTreeSHA256,
      executionPlanSHA256: String(repeating: "f", count: 64), scenarioID: identity.scenarioID,
      status: "FAIL", reasonCode: "cancelled", steps: [step], cleanupErrors: [])
    do {
      try await writer.finish(wrongPlan)
      XCTFail("A report for another execution plan must be rejected")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }
  }

  func testWriterRejectsAnEvidenceStatusThatDoesNotMatchItsOperation() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let binding = try await makeWriter(paths)
    let writer = binding.writer
    let invalid = HarnessStepEvidence(
      stepIndex: 0, operation: "launch", status: "failed",
      processRole: .product, processPID: 20_001)
    do {
      try await writer.record(invalid, for: identity)
      XCTFail("The evidence writer must reject statuses the runner does not emit")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidEvidence)
    }
  }

  func testWriterRequiresAProgramBindingBeforeAnyRecord() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let writer = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    do {
      try await writer.record(
        HarnessStepEvidence(
          stepIndex: 0, operation: "launch", status: "accepted",
          processRole: .product, processPID: 20_001),
        for: identity)
      XCTFail("Evidence cannot be recorded without the exact execution program")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .invalidPlanBinding)
    }
  }

  func testWriterCannotBeReboundToAnotherProgram() async throws {
    let paths = try makeDirectories()
    defer { try? FileManager.default.removeItem(at: paths.root) }
    let writer = try FileHarnessEvidenceWriter(
      artifactsRootURL: paths.root, evidenceDirectoryURL: paths.run)
    try await writer.begin(makeProgram(stepCount: 1))
    do {
      try await writer.begin(makeProgram(stepCount: 2))
      XCTFail("A writer cannot be rebound after the runner has chosen its execution plan")
    } catch let error as HarnessEvidenceFileError {
      XCTAssertEqual(error, .alreadyStarted)
    }
  }
}

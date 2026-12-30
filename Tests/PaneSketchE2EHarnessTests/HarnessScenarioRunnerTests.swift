import Foundation
import PaneSketchE2EHarness
import XCTest

private actor RunnerEventLog {
  private var entries: [String] = []
  private var waiters: [(String, CheckedContinuation<Void, Never>)] = []
  func append(_ value: String) {
    entries.append(value)
    let ready = waiters.filter { value.hasPrefix($0.0) }
    waiters.removeAll { value.hasPrefix($0.0) }
    for (_, continuation) in ready { continuation.resume() }
  }
  func snapshot() -> [String] { entries }
  func waitUntilContainsPrefix(_ prefix: String) async {
    if entries.contains(where: { $0.hasPrefix(prefix) }) { return }
    await withCheckedContinuation { continuation in waiters.append((prefix, continuation)) }
  }
}

private actor FakeSessionAuthorizer: HarnessSessionAuthorizing {
  let log: RunnerEventLog
  var rejectedPhase: HarnessRunnerPhase?
  let rejectOnCall: Int?
  let pauseOnCall: Int?
  private var authorizationCallCount = 0
  private var pausedContinuation: CheckedContinuation<Void, Never>?
  private var pauseWaiter: CheckedContinuation<Void, Never>?
  init(
    log: RunnerEventLog, rejectedPhase: HarnessRunnerPhase? = nil,
    rejectOnCall: Int? = nil, pauseOnCall: Int? = nil
  ) {
    self.log = log
    self.rejectedPhase = rejectedPhase
    self.rejectOnCall = rejectOnCall
    self.pauseOnCall = pauseOnCall
  }
  func authorize(
    _ identity: HarnessRunIdentity, executionPlanSHA256: String,
    phase: HarnessRunnerPhase
  ) async throws {
    authorizationCallCount += 1
    await log.append("authorize:\(phase.rawValue):\(executionPlanSHA256)")
    if authorizationCallCount == pauseOnCall {
      await withCheckedContinuation { continuation in
        pausedContinuation = continuation
        pauseWaiter?.resume()
        pauseWaiter = nil
      }
    }
    if phase == rejectedPhase || authorizationCallCount == rejectOnCall {
      throw RunnerPortError.denied
    }
  }
  func waitUntilAuthorizationPauses() async {
    if pausedContinuation != nil { return }
    await withCheckedContinuation { pauseWaiter = $0 }
  }
  func releaseAuthorization() {
    pausedContinuation?.resume()
    pausedContinuation = nil
  }
}

private actor FakeRunRegistry: HarnessRunReserving {
  private var runIDs: Set<String> = []
  private var nonces: Set<String> = []

  func reserve(
    identity: HarnessRunIdentity, runNonce: String, executionPlanSHA256: String
  ) throws {
    guard !runIDs.contains(identity.runID), !nonces.contains(runNonce) else {
      throw HarnessRunRegistryError.alreadyReserved
    }
    runIDs.insert(identity.runID)
    nonces.insert(runNonce)
  }
}

private actor FakeProcessController: HarnessProcessControlling {
  let log: RunnerEventLog
  var launchedRoles: [HarnessProcessRole] = []
  var terminated: [Int32] = []
  private var registeredHandles: [HarnessOwnedProcessHandle: Int32] = [:]
  var returnMismatchedBundle = false
  var returnForeignHandle = false
  init(
    log: RunnerEventLog, returnMismatchedBundle: Bool = false,
    returnForeignHandle: Bool = false
  ) {
    self.log = log
    self.returnMismatchedBundle = returnMismatchedBundle
    self.returnForeignHandle = returnForeignHandle
  }
  func launch(_ request: HarnessLaunchRequest) async throws -> HarnessProcessLaunchResult {
    await log.append("launch:\(request.role.rawValue)")
    launchedRoles.append(request.role)
    let processID = Int32(20_000 + launchedRoles.count)
    let handle = HarnessOwnedProcessHandle(runID: request.runID, role: request.role)
    registeredHandles[handle] = processID
    let returnedHandle =
      returnForeignHandle
      ? HarnessOwnedProcessHandle(runID: "foreign-run", role: request.role) : handle
    let identity = OwnedProcessIdentity(
      runID: request.runID, processID: processID,
      bundleIdentifier: returnMismatchedBundle ? "other.bundle" : request.expectedBundleIdentifier,
      executableDigest: request.expectedExecutableSHA256,
      launchedAtUnixMilliseconds: 900)
    return HarnessProcessLaunchResult(identity: identity, handle: returnedHandle)
  }
  func terminateOwned(_ handle: HarnessOwnedProcessHandle) async throws {
    guard let processID = registeredHandles.removeValue(forKey: handle) else {
      throw RunnerPortError.unownedHandle
    }
    terminated.append(processID)
    await log.append("terminate:\(processID)")
  }
  func launched() -> [HarnessProcessRole] { launchedRoles }
  func terminatedPIDs() -> [Int32] { terminated }
}

private actor FakeHostController: HarnessHostControlling {
  let log: RunnerEventLog
  var rejectClose = false
  let suspendClose: Bool
  private var closeStarted = false
  private var closeContinuation: CheckedContinuation<Void, Never>?
  private var closeStartWaiter: CheckedContinuation<Void, Never>?
  init(log: RunnerEventLog, rejectClose: Bool = false, suspendClose: Bool = false) {
    self.log = log
    self.rejectClose = rejectClose
    self.suspendClose = suspendClose
  }
  func send(
    _ command: HostCommandEnvelope, to host: OwnedProcessIdentity
  ) async throws -> HostReplyEnvelope {
    await log.append("host:\(command.operation.rawValue):\(command.fixtureID ?? "-")")
    if command.operation == .closeWindow, suspendClose {
      closeStarted = true
      closeStartWaiter?.resume()
      closeStartWaiter = nil
      await withCheckedContinuation { closeContinuation = $0 }
      await log.append("host:close-finished:\(command.fixtureID ?? "-")")
    }
    let status: HostReplyStatus =
      command.operation == .closeWindow
      ? (rejectClose ? .rejected : .closed) : .accepted
    return HostReplyEnvelope(
      runID: command.runID, nonce: command.nonce, commandID: command.commandID,
      status: status, hostPID: host.processID, fixtureID: command.fixtureID)
  }
  func waitUntilCloseStarts() async {
    if closeStarted { return }
    await withCheckedContinuation { closeStartWaiter = $0 }
  }
  func releaseClose() {
    closeContinuation?.resume()
    closeContinuation = nil
  }
}

private actor FakeInputSender: HarnessInputSending {
  let log: RunnerEventLog
  var inputCount = 0
  let rejectAuthorizationOnInputEvent: Int?
  init(log: RunnerEventLog, rejectAuthorizationOnInputEvent: Int? = nil) {
    self.log = log
    self.rejectAuthorizationOnInputEvent = rejectAuthorizationOnInputEvent
  }
  func send(
    _ action: HarnessInputAction, to product: OwnedProcessIdentity,
    revalidateAuthorization: @Sendable () async throws -> Void
  ) async throws -> Int64 {
    let eventCount: Int
    if case let .pointerDrag(_, _, _, _, duration) = action {
      eventCount = min(max(duration / 16, 2), 1_000)
    } else {
      eventCount = 1
    }
    for event in 1...eventCount {
      try await revalidateAuthorization()
      if event == rejectAuthorizationOnInputEvent { throw RunnerPortError.denied }
      inputCount += 1
    }
    await log.append("input:\(product.processID)")
    return 1_100
  }
  func stopOwnedListeners(runID: String) async throws { await log.append("listeners-stopped") }
  func count() -> Int { inputCount }
}

private actor FakeFrameObserver: HarnessFrameObserving {
  let log: RunnerEventLog
  var frame: E2EFrame
  let waitForCancellation: Bool
  init(
    log: RunnerEventLog,
    frame: E2EFrame = E2EFrame(x: 0, y: 0, width: 960, height: 1_080),
    waitForCancellation: Bool = false
  ) {
    self.log = log
    self.frame = frame
    self.waitForCancellation = waitForCancellation
  }
  func observe(
    target: OwnedProcessIdentity, windowIdentifier: String,
    eventAtUnixMilliseconds: Int64, deadlineUnixMilliseconds: Int64
  ) async throws -> IndependentAXFrameObservation {
    await log.append("observe:\(target.processID):\(windowIdentifier)")
    if waitForCancellation { try await Task.sleep(for: .seconds(60)) }
    return IndependentAXFrameObservation(
      observerPID: 20_001, targetPID: target.processID,
      targetBundleIdentifier: target.bundleIdentifier,
      targetWindowIdentifier: windowIdentifier, frame: frame,
      observedAtUnixMilliseconds: max(eventAtUnixMilliseconds, 1_200))
  }
  func stopOwnedObserver(runID: String) async throws { await log.append("observer-stopped") }
}

private actor FakeTemporaryStateCleaner: HarnessTemporaryStateCleaning {
  let log: RunnerEventLog
  init(log: RunnerEventLog) { self.log = log }
  func removeTemporaryState(runID: String) async throws { await log.append("temp-removed") }
}

private actor FakeEvidenceWriter: HarnessEvidenceWriting {
  let log: RunnerEventLog
  var failedOperation: String?
  let pauseOnOperation: String?
  var recorded: [HarnessStepEvidence] = []
  var finalReport: HarnessRunReport?
  private var pausedRecordContinuation: CheckedContinuation<Void, Never>?
  private var recordPauseWaiter: CheckedContinuation<Void, Never>?
  private var didBegin = false
  init(
    log: RunnerEventLog, failedOperation: String? = nil, pauseOnOperation: String? = nil
  ) {
    self.log = log
    self.failedOperation = failedOperation
    self.pauseOnOperation = pauseOnOperation
  }
  func begin(_ program: HarnessScenarioProgram) async throws {
    guard !didBegin else { throw HarnessEvidenceFileError.alreadyStarted }
    didBegin = true
  }
  func record(_ evidence: HarnessStepEvidence, for identity: HarnessRunIdentity) async throws {
    await log.append("record:\(evidence.operation)")
    if evidence.operation == failedOperation { throw RunnerPortError.evidence }
    if evidence.operation == pauseOnOperation {
      await withCheckedContinuation { continuation in
        pausedRecordContinuation = continuation
        recordPauseWaiter?.resume()
        recordPauseWaiter = nil
      }
    }
    recorded.append(evidence)
  }
  func finish(_ report: HarnessRunReport) async throws {
    await log.append("report:\(report.status)")
    finalReport = report
  }
  func records() -> [HarnessStepEvidence] { recorded }
  func report() -> HarnessRunReport? { finalReport }
  func waitUntilRecordPauses() async {
    if pausedRecordContinuation != nil { return }
    await withCheckedContinuation { recordPauseWaiter = $0 }
  }
  func releaseRecord() {
    pausedRecordContinuation?.resume()
    pausedRecordContinuation = nil
  }
}

private actor PausingFileEvidenceWriter: HarnessEvidenceWriting {
  private let writer: FileHarnessEvidenceWriter
  private let pauseOnOperation: String?
  private let pauseBeforeFinish: Bool
  private var continuation: CheckedContinuation<Void, Never>?
  private var pauseWaiter: CheckedContinuation<Void, Never>?

  init(
    writer: FileHarnessEvidenceWriter, pauseOnOperation: String? = nil,
    pauseBeforeFinish: Bool = false
  ) {
    self.writer = writer
    self.pauseOnOperation = pauseOnOperation
    self.pauseBeforeFinish = pauseBeforeFinish
  }

  func begin(_ program: HarnessScenarioProgram) async throws {
    try await writer.begin(program)
  }

  func record(_ evidence: HarnessStepEvidence, for identity: HarnessRunIdentity) async throws {
    try await writer.record(evidence, for: identity)
    if evidence.operation == pauseOnOperation { await pause() }
  }

  func finish(_ report: HarnessRunReport) async throws {
    if pauseBeforeFinish { await pause() }
    try await writer.finish(report)
  }

  func waitUntilPaused() async {
    if continuation != nil { return }
    await withCheckedContinuation { pauseWaiter = $0 }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }

  private func pause() async {
    await withCheckedContinuation { next in
      continuation = next
      pauseWaiter?.resume()
      pauseWaiter = nil
    }
  }
}

private enum RunnerPortError: Error, Sendable {
  case denied
  case evidence
  case unownedHandle
}

final class HarnessScenarioRunnerTests: XCTestCase {
  private let sourceTree = String(repeating: "c", count: 64)

  private func canonicalTemporaryDirectory() -> URL {
    let temporaryPath = FileManager.default.temporaryDirectory.path
    let canonicalPath =
      temporaryPath.hasPrefix("/var/") ? "/private\(temporaryPath)" : temporaryPath
    return URL(fileURLWithPath: canonicalPath, isDirectory: true)
  }
  private let runNonce = String(repeating: "d", count: 64)
  private let fixture = HarnessHostFixture(
    fixtureID: "fixture-primary", width: 960, height: 1_080,
    minimumWidth: 320, minimumHeight: 240)

  private func request(
    _ role: HarnessProcessRole, configurationFileURL: URL? = nil
  ) -> HarnessLaunchRequest {
    let bundle: String
    switch role {
    case .product: bundle = "dev.panesketch.PaneSketch"
    case .windowHost: bundle = "dev.panesketch.WindowTestHost"
    case .accessibilityObserver: bundle = "dev.panesketch.AXObserver"
    }
    let configurationDirectoryURL = configurationFileURL.map {
      URL(fileURLWithPath: $0.deletingLastPathComponent().path, isDirectory: true)
    }
    return HarnessLaunchRequest(
      role: role, runID: "run-test-1", nonce: runNonce,
      expectedBundleIdentifier: bundle, expectedExecutableSHA256: String(repeating: "e", count: 64),
      arguments: ["--run-id", "run-test-1"],
      configurationDirectoryURL: configurationDirectoryURL,
      configurationFileURL: configurationFileURL)
  }

  private func program() -> HarnessScenarioProgram {
    let config = URL(fileURLWithPath: "/tmp/run-test-1/panesketch-e2e-test-config.json")
    return HarnessScenarioProgram(
      identity: HarnessRunIdentity(
        runID: "run-test-1", sourceTreeSHA256: sourceTree, scenarioID: "E02"),
      authorizedProcesses: [
        request(.accessibilityObserver), request(.windowHost),
        request(.product, configurationFileURL: config),
      ],
      steps: [
        .launch(.accessibilityObserver, configurationFileURL: nil),
        .launch(.windowHost, configurationFileURL: nil),
        .launch(.product, configurationFileURL: config),
        .createFixture(fixture),
        .sendInput(.keyPress(keyCode: 17, modifiers: 1 << 20)),
        .observe(
          target: .product, windowIdentifier: "fixture-product-window",
          expectedFrame: E2EFrame(x: 0, y: 0, width: 960, height: 1_080),
          tolerance: 1, timeoutMilliseconds: 1_000),
      ], runNonce: runNonce)
  }

  private func makeRunner(
    log: RunnerEventLog, authorizer: FakeSessionAuthorizer? = nil,
    runRegistry: (any HarnessRunReserving)? = nil,
    process: FakeProcessController? = nil, host: FakeHostController? = nil,
    input: FakeInputSender? = nil, observer: FakeFrameObserver? = nil,
    evidence: (any HarnessEvidenceWriting)? = nil,
    cleanupOperationTimeout: Duration = .seconds(5)
  ) -> HarnessScenarioRunner {
    HarnessScenarioRunner(
      authorizer: authorizer ?? FakeSessionAuthorizer(log: log),
      runRegistry: runRegistry ?? FakeRunRegistry(),
      processController: process ?? FakeProcessController(log: log),
      hostController: host ?? FakeHostController(log: log),
      inputSender: input ?? FakeInputSender(log: log),
      frameObserver: observer ?? FakeFrameObserver(log: log),
      temporaryStateCleaner: FakeTemporaryStateCleaner(log: log),
      evidenceWriter: evidence ?? FakeEvidenceWriter(log: log), now: { 1_000 },
      cleanupOperationTimeout: cleanupOperationTimeout)
  }

  func testRunnerRejectsASecondRunWithTheSameIdentityBeforeExternalSideEffects() async throws {
    let root = canonicalTemporaryDirectory()
      .appendingPathComponent("PaneSketchRunnerRegistry-\(UUID().uuidString)", isDirectory: true)
    let firstEvidenceDirectory = root.appendingPathComponent("first-evidence", isDirectory: true)
    let secondEvidenceDirectory = root.appendingPathComponent("second-evidence", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(
      at: firstEvidenceDirectory, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(
      at: secondEvidenceDirectory, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = RunnerEventLog()
    let registry = try FileHarnessRunRegistry(artifactsRootURL: root)
    let process = FakeProcessController(log: log)
    let currentProgram = program()
    let firstWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: firstEvidenceDirectory)
    let first = makeRunner(
      log: log, runRegistry: registry, process: process, evidence: firstWriter)
    let firstReport = await first.run(currentProgram)
    XCTAssertEqual(firstReport.status, "PASS_SYNTHETIC")

    let secondWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: secondEvidenceDirectory)
    let second = makeRunner(
      log: log, runRegistry: registry, process: process, evidence: secondWriter)
    let secondReport = await second.run(currentProgram)
    XCTAssertEqual(secondReport.status, "FAIL")
    XCTAssertEqual(secondReport.reasonCode, "run_already_reserved")
    XCTAssertTrue(secondReport.steps.isEmpty)
    let secondEvidenceFile = secondEvidenceDirectory.appendingPathComponent(
      "synthetic-e2e-\(currentProgram.identity.runID)-\(currentProgram.identity.scenarioID)-\(secondWriter.attemptID).json"
    )
    let persistedSecond = try JSONDecoder().decode(
      HarnessRunReport.self, from: Data(contentsOf: secondEvidenceFile))
    XCTAssertEqual(persistedSecond, secondReport)
    let launchedRoles = await process.launched()
    XCTAssertEqual(
      launchedRoles, [.accessibilityObserver, .windowHost, .product],
      "A duplicate run must fail before launching a child process")
  }

  func testRejectedAuthorizationCanRetryWithFileRegistryAndSameEvidenceDirectory() async throws {
    let root = canonicalTemporaryDirectory().appendingPathComponent(
      "PaneSketchRunnerAuthorizationRetry-\(UUID().uuidString)", isDirectory: true)
    let evidenceDirectory = root.appendingPathComponent("evidence", isDirectory: true)
    try FileManager.default.createDirectory(
      at: evidenceDirectory, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    defer { try? FileManager.default.removeItem(at: root) }

    let log = RunnerEventLog()
    let registry = try FileHarnessRunRegistry(artifactsRootURL: root)
    let process = FakeProcessController(log: log)
    let authorizer = FakeSessionAuthorizer(log: log, rejectOnCall: 1)
    let currentProgram = program()
    let firstWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: evidenceDirectory)

    let rejected = await makeRunner(
      log: log, authorizer: authorizer, runRegistry: registry, process: process,
      evidence: firstWriter
    ).run(currentProgram)
    XCTAssertEqual(rejected.status, "FAIL")
    XCTAssertEqual(rejected.reasonCode, "port_operation_failed")
    let launchedAfterRejection = await process.launched()
    XCTAssertTrue(launchedAfterRejection.isEmpty)

    let secondWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: evidenceDirectory)
    let retried = await makeRunner(
      log: log, authorizer: authorizer, runRegistry: registry, process: process,
      evidence: secondWriter
    ).run(currentProgram)
    XCTAssertEqual(retried.status, "PASS_SYNTHETIC")
    let launchedAfterRetry = await process.launched()
    XCTAssertEqual(
      launchedAfterRetry, [.accessibilityObserver, .windowHost, .product],
      "A successful preflight may reserve and execute the same lease identity")

    let evidenceFiles = try FileManager.default.contentsOfDirectory(atPath: evidenceDirectory.path)
    XCTAssertEqual(evidenceFiles.count, 2)
    XCTAssertTrue(evidenceFiles.contains { $0.contains(firstWriter.attemptID) })
    XCTAssertTrue(evidenceFiles.contains { $0.contains(secondWriter.attemptID) })
    let persisted = try evidenceFiles.map { filename in
      try JSONDecoder().decode(
        HarnessRunReport.self,
        from: Data(contentsOf: evidenceDirectory.appendingPathComponent(filename)))
    }
    XCTAssertEqual(Set(persisted.map(\.status)), ["FAIL", "PASS_SYNTHETIC"])
  }

  func testExecutionPlanFingerprintRejectsUnboundedInputs() throws {
    let base = program()
    let excessiveSteps = HarnessScenarioProgram(
      identity: base.identity, authorizedProcesses: base.authorizedProcesses,
      steps: Array(
        repeating: .sendInput(.keyPress(keyCode: 17, modifiers: 0)),
        count: HarnessScenarioProgram.maximumStepCount + 1),
      runNonce: base.runNonce)
    XCTAssertThrowsError(try excessiveSteps.executionPlanSHA256()) { error in
      XCTAssertEqual(error as? HarnessProgramEncodingError, .tooManySteps)
    }

    let excessiveFixtures = HarnessScenarioProgram(
      identity: base.identity, authorizedProcesses: base.authorizedProcesses,
      steps: Array(
        repeating: .createFixture(self.fixture),
        count: HarnessScenarioProgram.maximumFixtureCount + 1),
      runNonce: base.runNonce)
    XCTAssertThrowsError(try excessiveFixtures.executionPlanSHA256()) { error in
      XCTAssertEqual(error as? HarnessProgramEncodingError, .tooManyFixtures)
    }

    let oversizedIdentifier = HarnessScenarioProgram(
      identity: base.identity, authorizedProcesses: base.authorizedProcesses,
      steps: [
        .observe(
          target: .product,
          windowIdentifier: String(
            repeating: "x", count: HarnessScenarioProgram.maximumPlanTextBytes),
          expectedFrame: E2EFrame(x: 0, y: 0, width: 960, height: 1_080), tolerance: 1,
          timeoutMilliseconds: 1_000)
      ], runNonce: base.runNonce)
    XCTAssertThrowsError(try oversizedIdentifier.executionPlanSHA256()) { error in
      XCTAssertEqual(error as? HarnessProgramEncodingError, .planTooLarge)
    }

    let product = request(.product)
    let excessiveArguments = HarnessLaunchRequest(
      role: product.role, runID: product.runID, nonce: product.nonce,
      expectedBundleIdentifier: product.expectedBundleIdentifier,
      expectedExecutableSHA256: product.expectedExecutableSHA256,
      arguments: Array(repeating: "--safe", count: HarnessScenarioProgram.maximumArgumentCount + 1),
      configurationFileURL: product.configurationFileURL)
    let oversizedArgumentList = HarnessScenarioProgram(
      identity: base.identity, authorizedProcesses: [excessiveArguments], steps: base.steps,
      runNonce: base.runNonce)
    XCTAssertThrowsError(try oversizedArgumentList.executionPlanSHA256()) { error in
      XCTAssertEqual(error as? HarnessProgramEncodingError, .tooManyArguments)
    }
  }

  func testInvalidConfigurationLocationAndDuplicateFixturesFailBeforeLaunch() async {
    let base = program()
    func configuredProgram(directory: URL?, file: URL) -> HarnessScenarioProgram {
      let productBase = request(.product)
      let product = HarnessLaunchRequest(
        role: productBase.role, runID: productBase.runID, nonce: productBase.nonce,
        expectedBundleIdentifier: productBase.expectedBundleIdentifier,
        expectedExecutableSHA256: productBase.expectedExecutableSHA256,
        arguments: productBase.arguments, configurationDirectoryURL: directory,
        configurationFileURL: file)
      return HarnessScenarioProgram(
        identity: base.identity,
        authorizedProcesses: [request(.accessibilityObserver), request(.windowHost), product],
        steps: base.steps.map { step in
          if case .launch(.product, _) = step {
            return .launch(.product, configurationFileURL: file)
          }
          return step
        }, runNonce: base.runNonce)
    }

    let runDirectory = URL(fileURLWithPath: "/tmp/run-test-1", isDirectory: true)
    let inRunConfiguration = runDirectory.appendingPathComponent("config.json")
    let invalidPrograms = [
      configuredProgram(
        directory: runDirectory, file: URL(fileURLWithPath: "/tmp/another-run/config.json")),
      configuredProgram(directory: runDirectory, file: URL(fileURLWithPath: "/tmp/outside.json")),
      configuredProgram(directory: nil, file: inRunConfiguration),
    ]
    for invalidProgram in invalidPrograms {
      let invalidLog = RunnerEventLog()
      let invalidProcess = FakeProcessController(log: invalidLog)
      let invalidReport = await makeRunner(log: invalidLog, process: invalidProcess).run(
        invalidProgram)
      let invalidLaunches = await invalidProcess.launched()
      XCTAssertEqual(invalidReport.reasonCode, "invalid_program")
      XCTAssertTrue(invalidLaunches.isEmpty)
    }

    let duplicateFixtureProgram = HarnessScenarioProgram(
      identity: base.identity, authorizedProcesses: base.authorizedProcesses,
      steps: base.steps + [.createFixture(fixture)], runNonce: base.runNonce)
    let duplicateLog = RunnerEventLog()
    let duplicateProcess = FakeProcessController(log: duplicateLog)
    let duplicateReport = await makeRunner(log: duplicateLog, process: duplicateProcess)
      .run(duplicateFixtureProgram)
    let duplicateLaunches = await duplicateProcess.launched()
    XCTAssertEqual(duplicateReport.reasonCode, "invalid_program")
    XCTAssertTrue(duplicateLaunches.isEmpty)
  }

  func testSuccessfulSyntheticRunOrdersAuthorizationMutationInputObservationAndCleanup() async {
    let log = RunnerEventLog()
    let evidence = FakeEvidenceWriter(log: log)
    let runner = makeRunner(log: log, evidence: evidence)
    let report = await runner.run(program())
    XCTAssertEqual(report.status, "PASS_SYNTHETIC")
    XCTAssertEqual(report.evidenceClass, "SYNTHETIC_ORCHESTRATION_TEST")
    XCTAssertEqual(report.steps.filter { $0.operation == "observe-frame" }.count, 1)
    let entries = await log.snapshot()
    XCTAssertLessThan(
      entries.firstIndex(where: { $0.hasPrefix("authorize:beforeInput:") }) ?? Int.max,
      entries.firstIndex(where: { $0.hasPrefix("input:") }) ?? Int.min)
    XCTAssertLessThan(
      entries.firstIndex(where: { $0.hasPrefix("authorize:beforeObservation:") }) ?? Int.max,
      entries.firstIndex(where: { $0.hasPrefix("observe:") }) ?? Int.min)
    XCTAssertTrue(entries.contains("listeners-stopped"))
    XCTAssertTrue(entries.contains("observer-stopped"))
    XCTAssertTrue(entries.contains("temp-removed"))
  }

  func testPermissionRevocationBeforeInputFailsClosedAndCleansOwnedProcesses() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let input = FakeInputSender(log: log)
    let authorizer = FakeSessionAuthorizer(log: log, rejectedPhase: .beforeInput)
    let runner = makeRunner(log: log, authorizer: authorizer, process: process, input: input)
    let report = await runner.run(program())
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "port_operation_failed")
    let inputCount = await input.count()
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(inputCount, 0)
    XCTAssertEqual(terminatedPIDs.count, 3)
  }

  func testObserverFrameMismatchFailsScenarioButStillClosesFixtureAndProcesses() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let host = FakeHostController(log: log)
    let observer = FakeFrameObserver(
      log: log, frame: E2EFrame(x: 80, y: 0, width: 880, height: 1_080))
    let runner = makeRunner(log: log, process: process, host: host, observer: observer)
    var mismatch = program()
    mismatch = HarnessScenarioProgram(
      identity: mismatch.identity, authorizedProcesses: mismatch.authorizedProcesses,
      steps: mismatch.steps, runNonce: mismatch.runNonce)
    let report = await runner.run(mismatch)
    XCTAssertEqual(report.status, "FAIL")
    let entries = await log.snapshot()
    XCTAssertTrue(entries.contains("host:closeWindow:fixture-primary"))
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(terminatedPIDs.count, 3)
  }

  func testEvidenceFailureAfterFixtureCreationCleansEveryOwnedResource() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let evidence = FakeEvidenceWriter(log: log, failedOperation: "create-fixture")
    let runner = makeRunner(log: log, process: process, evidence: evidence)
    let report = await runner.run(program())
    XCTAssertEqual(report.status, "FAIL")
    let entries = await log.snapshot()
    XCTAssertTrue(entries.contains("host:closeWindow:fixture-primary"))
    XCTAssertTrue(entries.contains("listeners-stopped"))
    XCTAssertTrue(entries.contains("observer-stopped"))
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(terminatedPIDs.count, 3)
    XCTAssertEqual(report.steps.count, 3)
    XCTAssertTrue(report.cleanupErrors.isEmpty)
  }

  func testHostFixtureCloseFailureIsReportedAndNeverPromotedToPass() async {
    let log = RunnerEventLog()
    let runner = makeRunner(log: log, host: FakeHostController(log: log, rejectClose: true))
    let report = await runner.run(program())
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.evidenceClass, "SYNTHETIC_ORCHESTRATION_TEST")
    XCTAssertEqual(report.cleanupErrors, ["fixture_close_failed"])
  }

  func testPermissionIsRevalidatedBeforeEveryPointerDragEvent() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let input = FakeInputSender(log: log)
    let authorizer = FakeSessionAuthorizer(log: log, rejectOnCall: 8)
    var dragging = program()
    var steps = dragging.steps
    steps[4] = .sendInput(
      .pointerDrag(fromX: 40, fromY: 40, toX: 400, toY: 400, durationMilliseconds: 64))
    dragging = HarnessScenarioProgram(
      identity: dragging.identity, authorizedProcesses: dragging.authorizedProcesses,
      steps: steps, runNonce: dragging.runNonce)
    let runner = makeRunner(log: log, authorizer: authorizer, process: process, input: input)
    let report = await runner.run(dragging)
    let sentEvents = await input.count()
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "port_operation_failed")
    XCTAssertEqual(sentEvents, 1)
    XCTAssertEqual(terminatedPIDs.count, 3)
  }

  func testCancellationDuringIndependentObservationStillRunsDetachedCleanup() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let observer = FakeFrameObserver(log: log, waitForCancellation: true)
    let runner = makeRunner(log: log, process: process, observer: observer)
    let currentProgram = program()
    let task = Task { await runner.run(currentProgram) }
    await log.waitUntilContainsPrefix("observe:")
    task.cancel()
    let report = await task.value
    let entries = await log.snapshot()
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "cancelled")
    XCTAssertTrue(entries.contains("host:closeWindow:fixture-primary"))
    XCTAssertTrue(entries.contains("listeners-stopped"))
    XCTAssertTrue(entries.contains("observer-stopped"))
    XCTAssertTrue(entries.contains("temp-removed"))
    XCTAssertEqual(terminatedPIDs.count, 3)
  }

  func testCancellationDuringAuthorizationPreventsTheAuthorizedSideEffect() async {
    let log = RunnerEventLog()
    let authorizer = FakeSessionAuthorizer(log: log, pauseOnCall: 1)
    let process = FakeProcessController(log: log)
    let runner = makeRunner(log: log, authorizer: authorizer, process: process)
    let currentProgram = program()
    let task = Task.detached { await runner.run(currentProgram) }
    await authorizer.waitUntilAuthorizationPauses()
    task.cancel()
    await authorizer.releaseAuthorization()
    let report = await task.value
    let launched = await process.launched()
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "cancelled")
    XCTAssertTrue(launched.isEmpty)
  }

  func testCancellationDuringFinalEvidenceWriteCannotProduceSyntheticPass() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let evidence = FakeEvidenceWriter(log: log, pauseOnOperation: "observe-frame")
    let runner = makeRunner(log: log, process: process, evidence: evidence)
    let currentProgram = program()
    let task = Task.detached { await runner.run(currentProgram) }
    await evidence.waitUntilRecordPauses()
    task.cancel()
    await evidence.releaseRecord()
    let report = await task.value
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "cancelled")
    let recordedSteps = await evidence.records()
    let persistedReport = await evidence.report()
    XCTAssertEqual(recordedSteps, report.steps)
    XCTAssertEqual(persistedReport?.steps, report.steps)
    XCTAssertEqual(persistedReport?.status, "FAIL")
    XCTAssertEqual(persistedReport, report)
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(terminatedPIDs.count, 3)
  }

  func testCancellationAfterRealFileWriterAcceptedStepPersistsConsistentFailureReport() async throws
  {
    let root = canonicalTemporaryDirectory()
      .appendingPathComponent("PaneSketchRunnerEvidence-\(UUID().uuidString)", isDirectory: true)
    let runDirectory = root.appendingPathComponent("run", isDirectory: true)
    try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let currentProgram = program()
    let fileWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: runDirectory)
    let evidence = PausingFileEvidenceWriter(writer: fileWriter, pauseOnOperation: "observe-frame")
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log)
    let runner = makeRunner(log: log, process: process, evidence: evidence)
    let task = Task.detached { await runner.run(currentProgram) }
    await evidence.waitUntilPaused()
    task.cancel()
    await evidence.release()
    let report = await task.value

    let output = runDirectory.appendingPathComponent(
      "synthetic-e2e-\(currentProgram.identity.runID)-\(currentProgram.identity.scenarioID)-\(fileWriter.attemptID).json"
    )
    let persisted = try JSONDecoder().decode(HarnessRunReport.self, from: Data(contentsOf: output))
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "cancelled")
    XCTAssertEqual(persisted, report)
  }

  func testCancellationDuringFinalFileCommitUsesFinalizationCutoff() async throws {
    let root = canonicalTemporaryDirectory()
      .appendingPathComponent("PaneSketchRunnerCommit-\(UUID().uuidString)", isDirectory: true)
    let runDirectory = root.appendingPathComponent("run", isDirectory: true)
    try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let currentProgram = program()
    let fileWriter = try FileHarnessEvidenceWriter(
      artifactsRootURL: root, evidenceDirectoryURL: runDirectory)
    let evidence = PausingFileEvidenceWriter(writer: fileWriter, pauseBeforeFinish: true)
    let log = RunnerEventLog()
    let runner = makeRunner(log: log, evidence: evidence)
    let task = Task.detached { await runner.run(currentProgram) }
    await evidence.waitUntilPaused()
    task.cancel()
    await evidence.release()
    let report = await task.value

    let output = runDirectory.appendingPathComponent(
      "synthetic-e2e-\(currentProgram.identity.runID)-\(currentProgram.identity.scenarioID)-\(fileWriter.attemptID).json"
    )
    let persisted = try JSONDecoder().decode(HarnessRunReport.self, from: Data(contentsOf: output))
    XCTAssertEqual(report.status, "PASS_SYNTHETIC")
    XCTAssertNil(report.reasonCode)
    XCTAssertEqual(persisted, report)
  }

  func testCleanupTimeoutIsRecordedAndLaterCleanupStillRuns() async {
    let log = RunnerEventLog()
    let host = FakeHostController(log: log, suspendClose: true)
    let runner = makeRunner(
      log: log, host: host, cleanupOperationTimeout: .milliseconds(20))
    let currentProgram = program()
    let task = Task.detached { await runner.run(currentProgram) }
    await host.waitUntilCloseStarts()
    let report = await task.value
    let entries = await log.snapshot()
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.cleanupErrors, ["fixture_close_timed_out"])
    XCTAssertTrue(entries.contains("listeners-stopped"))
    XCTAssertTrue(entries.contains("observer-stopped"))
    XCTAssertTrue(entries.contains("temp-removed"))
    XCTAssertFalse(entries.contains(where: { $0.hasPrefix("host:close-finished:") }))
    await host.releaseClose()
  }

  func testMismatchedLaunchIdentityIsTerminatedAndNeverUsed() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log, returnMismatchedBundle: true)
    let runner = makeRunner(log: log, process: process)
    let report = await runner.run(program())
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(
      report.reasonCode, "process_identity_mismatch")
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(terminatedPIDs.count, 1)
  }

  func testForeignControllerHandleCannotTerminateARegisteredChild() async {
    let log = RunnerEventLog()
    let process = FakeProcessController(log: log, returnForeignHandle: true)
    let runner = makeRunner(log: log, process: process)
    let report = await runner.run(program())
    let terminatedPIDs = await process.terminatedPIDs()
    XCTAssertEqual(report.status, "FAIL")
    XCTAssertEqual(report.reasonCode, "process_ownership_unverified")
    XCTAssertTrue(terminatedPIDs.isEmpty)
    XCTAssertEqual(report.cleanupErrors, ["accessibilityObserver_process_cleanup_failed"])
  }
}

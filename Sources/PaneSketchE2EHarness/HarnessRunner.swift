import CryptoKit
import Foundation

public enum HarnessProcessRole: String, Codable, Sendable {
  case product
  case windowHost
  case accessibilityObserver
}

public struct HarnessRunIdentity: Codable, Equatable, Sendable {
  public let runID: String
  public let sourceTreeSHA256: String
  public let scenarioID: String

  public init(runID: String, sourceTreeSHA256: String, scenarioID: String) {
    self.runID = runID
    self.sourceTreeSHA256 = sourceTreeSHA256
    self.scenarioID = scenarioID
  }
}

public struct HarnessLaunchRequest: Codable, Equatable, Sendable {
  public let role: HarnessProcessRole
  public let runID: String
  public let nonce: String
  public let expectedBundleIdentifier: String
  public let expectedExecutableSHA256: String
  public let arguments: [String]
  public let configurationDirectoryURL: URL?
  public let configurationFileURL: URL?

  public init(
    role: HarnessProcessRole, runID: String, nonce: String,
    expectedBundleIdentifier: String, expectedExecutableSHA256: String,
    arguments: [String], configurationDirectoryURL: URL? = nil,
    configurationFileURL: URL? = nil
  ) {
    self.role = role
    self.runID = runID
    self.nonce = nonce
    self.expectedBundleIdentifier = expectedBundleIdentifier
    self.expectedExecutableSHA256 = expectedExecutableSHA256
    self.arguments = arguments
    self.configurationDirectoryURL = configurationDirectoryURL
    self.configurationFileURL = configurationFileURL
  }
}

public struct HarnessHostFixture: Codable, Equatable, Sendable {
  public let fixtureID: String
  public let width: Int
  public let height: Int
  public let minimumWidth: Int
  public let minimumHeight: Int
  public let responseDelayMilliseconds: Int

  public init(
    fixtureID: String, width: Int, height: Int, minimumWidth: Int,
    minimumHeight: Int, responseDelayMilliseconds: Int = 0
  ) {
    self.fixtureID = fixtureID
    self.width = width
    self.height = height
    self.minimumWidth = minimumWidth
    self.minimumHeight = minimumHeight
    self.responseDelayMilliseconds = responseDelayMilliseconds
  }
}

public enum HarnessInputAction: Codable, Equatable, Sendable {
  case keyPress(keyCode: UInt16, modifiers: UInt64)
  case pointerMove(x: Double, y: Double)
  case pointerButtonDown(button: Int, x: Double, y: Double)
  case pointerButtonUp(button: Int, x: Double, y: Double)
  case pointerDrag(
    fromX: Double, fromY: Double, toX: Double, toY: Double, durationMilliseconds: Int)
}

public enum HarnessTargetRole: String, Codable, Sendable {
  case product
  case windowHost
}

public enum HarnessScenarioStep: Codable, Equatable, Sendable {
  case launch(HarnessProcessRole, configurationFileURL: URL?)
  case createFixture(HarnessHostFixture)
  case sendInput(HarnessInputAction)
  case observe(
    target: HarnessTargetRole, windowIdentifier: String, expectedFrame: E2EFrame,
    tolerance: Double, timeoutMilliseconds: Int)
}

public enum HarnessProgramEncodingError: Error, Equatable, Sendable {
  case tooManySteps
  case tooManyProcesses
  case tooManyFixtures
  case tooManyArguments
  case planTooLarge
}

public struct HarnessScenarioProgram: Codable, Equatable, Sendable {
  public static let maximumStepCount = 128
  public static let maximumProcessCount = 3
  public static let maximumFixtureCount = HostControlProtocol.maximumFixtureCount
  public static let maximumArgumentCount = 32
  public static let maximumArgumentBytes = 1_024
  public static let maximumConfigurationURLBytes = 2_048
  public static let maximumPlanTextBytes = 32_768
  public static let maximumEncodedPlanBytes = 65_536

  public let identity: HarnessRunIdentity
  public let authorizedProcesses: [HarnessLaunchRequest]
  public let steps: [HarnessScenarioStep]
  public let runNonce: String

  public init(
    identity: HarnessRunIdentity, authorizedProcesses: [HarnessLaunchRequest],
    steps: [HarnessScenarioStep], runNonce: String
  ) {
    self.identity = identity
    self.authorizedProcesses = authorizedProcesses
    self.steps = steps
    self.runNonce = runNonce
  }

  public func executionPlanSHA256() throws -> String {
    guard steps.count <= Self.maximumStepCount else {
      throw HarnessProgramEncodingError.tooManySteps
    }
    guard authorizedProcesses.count <= Self.maximumProcessCount else {
      throw HarnessProgramEncodingError.tooManyProcesses
    }
    let fixtureCount = steps.reduce(into: 0) { count, step in
      if case .createFixture = step { count += 1 }
    }
    guard fixtureCount <= Self.maximumFixtureCount else {
      throw HarnessProgramEncodingError.tooManyFixtures
    }

    var textByteCount = 0
    func include(_ value: String) -> Bool {
      let (total, overflow) = textByteCount.addingReportingOverflow(value.utf8.count)
      guard !overflow, total <= Self.maximumPlanTextBytes else { return false }
      textByteCount = total
      return true
    }
    guard include(identity.runID), include(identity.sourceTreeSHA256),
      include(identity.scenarioID), include(runNonce)
    else { throw HarnessProgramEncodingError.planTooLarge }
    for request in authorizedProcesses {
      guard request.arguments.count <= Self.maximumArgumentCount else {
        throw HarnessProgramEncodingError.tooManyArguments
      }
      guard include(request.runID), include(request.nonce),
        include(request.expectedBundleIdentifier), include(request.expectedExecutableSHA256)
      else { throw HarnessProgramEncodingError.planTooLarge }
      for argument in request.arguments {
        guard argument.utf8.count <= Self.maximumArgumentBytes, include(argument) else {
          throw HarnessProgramEncodingError.planTooLarge
        }
      }
      for configurationURL in [request.configurationDirectoryURL, request.configurationFileURL] {
        if let configurationURL,
          configurationURL.absoluteString.utf8.count > Self.maximumConfigurationURLBytes
            || !include(configurationURL.absoluteString)
        {
          throw HarnessProgramEncodingError.planTooLarge
        }
      }
    }
    for step in steps {
      switch step {
      case let .launch(_, configurationFileURL):
        if let configurationFileURL,
          configurationFileURL.absoluteString.utf8.count > Self.maximumConfigurationURLBytes
            || !include(configurationFileURL.absoluteString)
        {
          throw HarnessProgramEncodingError.planTooLarge
        }
      case let .createFixture(fixture):
        guard include(fixture.fixtureID) else {
          throw HarnessProgramEncodingError.planTooLarge
        }
      case .sendInput:
        break
      case let .observe(_, windowIdentifier, _, _, _):
        guard include(windowIdentifier) else {
          throw HarnessProgramEncodingError.planTooLarge
        }
      }
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(self)
    guard data.count <= Self.maximumEncodedPlanBytes else {
      throw HarnessProgramEncodingError.planTooLarge
    }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

public struct HarnessStepEvidence: Codable, Equatable, Sendable {
  public let stepIndex: Int
  public let operation: String
  public let status: String
  public let processRole: HarnessProcessRole?
  public let processPID: Int32?
  public let fixtureID: String?
  public let observedFrame: E2EFrame?
  public let eventAtUnixMilliseconds: Int64?
  public let observedAtUnixMilliseconds: Int64?
  public let reasonCode: String?

  public init(
    stepIndex: Int, operation: String, status: String,
    processRole: HarnessProcessRole? = nil, processPID: Int32? = nil,
    fixtureID: String? = nil, observedFrame: E2EFrame? = nil,
    eventAtUnixMilliseconds: Int64? = nil, observedAtUnixMilliseconds: Int64? = nil,
    reasonCode: String? = nil
  ) {
    self.stepIndex = stepIndex
    self.operation = operation
    self.status = status
    self.processRole = processRole
    self.processPID = processPID
    self.fixtureID = fixtureID
    self.observedFrame = observedFrame
    self.eventAtUnixMilliseconds = eventAtUnixMilliseconds
    self.observedAtUnixMilliseconds = observedAtUnixMilliseconds
    self.reasonCode = reasonCode
  }
}

public struct HarnessRunReport: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let sourceTreeSHA256: String
  public let executionPlanSHA256: String
  public let scenarioID: String
  public let evidenceClass: String
  public let status: String
  public let reasonCode: String?
  public let steps: [HarnessStepEvidence]
  public let cleanupErrors: [String]

  public init(
    runID: String, sourceTreeSHA256: String, executionPlanSHA256: String,
    scenarioID: String,
    status: String, reasonCode: String?, steps: [HarnessStepEvidence],
    cleanupErrors: [String]
  ) {
    self.schemaVersion = 1
    self.runID = runID
    self.sourceTreeSHA256 = sourceTreeSHA256
    self.executionPlanSHA256 = executionPlanSHA256
    self.scenarioID = scenarioID
    self.evidenceClass = "SYNTHETIC_ORCHESTRATION_TEST"
    self.status = status
    self.reasonCode = reasonCode
    self.steps = steps
    self.cleanupErrors = cleanupErrors
  }
}

public enum HarnessRunnerPhase: String, Sendable {
  case beforeProcessLaunch
  case beforeHostMutation
  case beforeInput
  case beforeObservation
}

public protocol HarnessSessionAuthorizing: Sendable {
  /// Implementations must re-read current OS session, permission and display state at every phase.
  /// The signed lease must bind both sourceTreeSHA256 and this execution-plan fingerprint.
  func authorize(
    _ identity: HarnessRunIdentity, executionPlanSHA256: String,
    phase: HarnessRunnerPhase
  ) async throws
}

public protocol HarnessProcessControlling: Sendable {
  /// Launch and termination must use bounded, cancellation-aware OS operations. The implementation
  /// must register a fresh opaque handle against the exact child it launched. If launch creates a
  /// child but cannot return its handle, it must confirm that child's cleanup before throwing.
  /// Identity fields are descriptive and never grant cleanup authority. When a configuration file
  /// is supplied, open it beneath the run-owned directory without following symlinks.
  func launch(_ request: HarnessLaunchRequest) async throws -> HarnessProcessLaunchResult
  /// This method must resolve only a registered handle and reject unknown or stale handles.
  func terminateOwned(_ handle: HarnessOwnedProcessHandle) async throws
}

/// A controller-issued capability kept separate from the process identity and PID.
public struct HarnessOwnedProcessHandle: Hashable, Sendable {
  public let runID: String
  public let role: HarnessProcessRole
  private let token: UUID

  public init(runID: String, role: HarnessProcessRole) {
    self.runID = runID
    self.role = role
    self.token = UUID()
  }
}

public struct HarnessProcessLaunchResult: Sendable {
  public let identity: OwnedProcessIdentity
  public let handle: HarnessOwnedProcessHandle

  public init(identity: OwnedProcessIdentity, handle: HarnessOwnedProcessHandle) {
    self.identity = identity
    self.handle = handle
  }
}

public protocol HarnessHostControlling: Sendable {
  /// Implementations must use a run-private pipe, decode replies with HostControlProtocol, and
  /// make each request cancellation-aware with a bounded underlying I/O deadline.
  func send(
    _ command: HostCommandEnvelope, to host: OwnedProcessIdentity
  ) async throws -> HostReplyEnvelope
}

public protocol HarnessInputSending: Sendable {
  /// Drivers must await this closure immediately before each generated OS input event.
  /// They must stop producing events when the task is cancelled and confirm listener shutdown.
  func send(
    _ action: HarnessInputAction, to product: OwnedProcessIdentity,
    revalidateAuthorization: @Sendable () async throws -> Void
  ) async throws -> Int64
  func stopOwnedListeners(runID: String) async throws
}

public protocol HarnessFrameObserving: Sendable {
  /// The adapter must honor deadlineUnixMilliseconds and return cancellation promptly.
  func observe(
    target: OwnedProcessIdentity, windowIdentifier: String,
    eventAtUnixMilliseconds: Int64, deadlineUnixMilliseconds: Int64
  ) async throws -> IndependentAXFrameObservation
  func stopOwnedObserver(runID: String) async throws
}

public protocol HarnessTemporaryStateCleaning: Sendable {
  /// The adapter must use bounded I/O and confirm removal before returning.
  func removeTemporaryState(runID: String) async throws
}

public protocol HarnessEvidenceWriting: Sendable {
  /// Bind evidence to the exact program the runner will execute before any external side effect.
  func begin(_ program: HarnessScenarioProgram) async throws
  /// A successful return accepts the step into the final report. A thrown call must not retain it.
  func record(_ evidence: HarnessStepEvidence, for identity: HarnessRunIdentity) async throws
  /// Resolve the complete report before returning. Do not publish a partial final report.
  func finish(_ report: HarnessRunReport) async throws
}

public enum HarnessRunnerError: Error, Equatable, Sendable {
  case invalidProgram
  case duplicateProcessRole
  case unauthorizedProcessRole
  case processIdentityMismatch
  case processOwnershipUnverified
  case missingProcessRole
  case hostReplyMismatch
  case deadlineOverflow
}

public struct HarnessScenarioRunner: Sendable {
  private let authorizer: any HarnessSessionAuthorizing
  private let runRegistry: any HarnessRunReserving
  private let processController: any HarnessProcessControlling
  private let hostController: any HarnessHostControlling
  private let inputSender: any HarnessInputSending
  private let frameObserver: any HarnessFrameObserving
  private let temporaryStateCleaner: any HarnessTemporaryStateCleaning
  private let evidenceWriter: any HarnessEvidenceWriting
  private let now: @Sendable () -> Int64
  private let cleanupOperationTimeout: Duration

  public init(
    authorizer: any HarnessSessionAuthorizing,
    runRegistry: any HarnessRunReserving,
    processController: any HarnessProcessControlling,
    hostController: any HarnessHostControlling,
    inputSender: any HarnessInputSending,
    frameObserver: any HarnessFrameObserving,
    temporaryStateCleaner: any HarnessTemporaryStateCleaning,
    evidenceWriter: any HarnessEvidenceWriting,
    now: @escaping @Sendable () -> Int64,
    cleanupOperationTimeout: Duration = .seconds(5)
  ) {
    self.authorizer = authorizer
    self.runRegistry = runRegistry
    self.processController = processController
    self.hostController = hostController
    self.inputSender = inputSender
    self.frameObserver = frameObserver
    self.temporaryStateCleaner = temporaryStateCleaner
    self.evidenceWriter = evidenceWriter
    self.now = now
    self.cleanupOperationTimeout = cleanupOperationTimeout
  }

  public func run(_ program: HarnessScenarioProgram) async -> HarnessRunReport {
    var ownedProcesses: [HarnessProcessRole: OwnedProcessIdentity] = [:]
    var ownedProcessHandles: [HarnessProcessRole: HarnessOwnedProcessHandle] = [:]
    var ownedNonces: [HarnessProcessRole: String] = [:]
    var ownedFixtures: [(id: String, host: OwnedProcessIdentity)] = []
    var evidence: [HarnessStepEvidence] = []
    var failureCode: String?
    let executionPlanSHA256 = (try? program.executionPlanSHA256()) ?? ""
    do {
      try HarnessScenarioProgramValidator.validate(program)
      guard !executionPlanSHA256.isEmpty else { throw HarnessRunnerError.invalidProgram }
      try await evidenceWriter.begin(program)
      try await authorizer.authorize(
        program.identity, executionPlanSHA256: executionPlanSHA256,
        phase: .beforeProcessLaunch)
      try Task.checkCancellation()
      try await runRegistry.reserve(
        identity: program.identity, runNonce: program.runNonce,
        executionPlanSHA256: executionPlanSHA256)
      for (index, step) in program.steps.enumerated() {
        try Task.checkCancellation()
        switch step {
        case let .launch(role, configurationFileURL):
          try await authorizer.authorize(
            program.identity, executionPlanSHA256: executionPlanSHA256,
            phase: .beforeProcessLaunch)
          try Task.checkCancellation()
          guard ownedProcesses[role] == nil else { throw HarnessRunnerError.duplicateProcessRole }
          guard let request = program.authorizedProcesses.first(where: { $0.role == role })
          else { throw HarnessRunnerError.unauthorizedProcessRole }
          let launched = try await processController.launch(request)
          let process = launched.identity
          // Retain the controller-issued capability before validating descriptive identity fields.
          ownedProcesses[role] = process
          ownedProcessHandles[role] = launched.handle
          ownedNonces[role] = request.nonce
          try Task.checkCancellation()
          guard launched.handle.runID == program.identity.runID,
            launched.handle.role == role
          else { throw HarnessRunnerError.processOwnershipUnverified }
          guard isOwnedProcess(process, matching: request, runID: program.identity.runID) else {
            throw HarnessRunnerError.processIdentityMismatch
          }
          evidence.append(
            HarnessStepEvidence(
              stepIndex: index, operation: "launch", status: "accepted",
              processRole: role, processPID: process.processID))
          guard configurationFileURL == request.configurationFileURL else {
            throw HarnessRunnerError.invalidProgram
          }
        case let .createFixture(fixture):
          try await authorizer.authorize(
            program.identity, executionPlanSHA256: executionPlanSHA256,
            phase: .beforeHostMutation)
          try Task.checkCancellation()
          guard let host = ownedProcesses[.windowHost] else {
            throw HarnessRunnerError.missingProcessRole
          }
          guard !ownedFixtures.contains(where: { $0.id == fixture.fixtureID }),
            let hostNonce = ownedNonces[.windowHost]
          else { throw HarnessRunnerError.invalidProgram }
          ownedFixtures.append((fixture.fixtureID, host))
          let command = HostCommandEnvelope(
            runID: program.identity.runID, nonce: hostNonce, operation: .createWindow,
            fixtureID: fixture.fixtureID, width: fixture.width, height: fixture.height,
            minimumWidth: fixture.minimumWidth, minimumHeight: fixture.minimumHeight,
            responseDelayMilliseconds: fixture.responseDelayMilliseconds)
          let reply = try await hostController.send(command, to: host)
          try Task.checkCancellation()
          try validateReply(reply, command: command, process: host, expectedStatus: .accepted)
          evidence.append(
            HarnessStepEvidence(
              stepIndex: index, operation: "create-fixture", status: "accepted",
              processRole: .windowHost, processPID: host.processID, fixtureID: fixture.fixtureID))
        case let .sendInput(action):
          try await authorizer.authorize(
            program.identity, executionPlanSHA256: executionPlanSHA256,
            phase: .beforeInput)
          try Task.checkCancellation()
          guard let product = ownedProcesses[.product] else {
            throw HarnessRunnerError.missingProcessRole
          }
          let currentAuthorizer = authorizer
          let currentIdentity = program.identity
          let sentAt = try await inputSender.send(action, to: product) {
            try Task.checkCancellation()
            try await currentAuthorizer.authorize(
              currentIdentity, executionPlanSHA256: executionPlanSHA256,
              phase: .beforeInput)
            try Task.checkCancellation()
          }
          try Task.checkCancellation()
          evidence.append(
            HarnessStepEvidence(
              stepIndex: index, operation: "input", status: "sent",
              processRole: .product, processPID: product.processID,
              observedAtUnixMilliseconds: sentAt))
        case let .observe(targetRole, windowIdentifier, expectedFrame, tolerance, timeout):
          try await authorizer.authorize(
            program.identity, executionPlanSHA256: executionPlanSHA256,
            phase: .beforeObservation)
          try Task.checkCancellation()
          let processRole: HarnessProcessRole = targetRole == .product ? .product : .windowHost
          guard let process = ownedProcesses[processRole] else {
            throw HarnessRunnerError.missingProcessRole
          }
          let eventAt =
            evidence.last(where: { $0.operation == "input" })?.observedAtUnixMilliseconds
            ?? now()
          let (deadline, overflow) = eventAt.addingReportingOverflow(Int64(timeout))
          guard !overflow, timeout > 0, timeout <= 30_000 else {
            throw HarnessRunnerError.deadlineOverflow
          }
          let observation = try await frameObserver.observe(
            target: process, windowIdentifier: windowIdentifier,
            eventAtUnixMilliseconds: eventAt, deadlineUnixMilliseconds: deadline)
          try Task.checkCancellation()
          let expectation = AXObservationExpectation(
            runID: program.identity.runID, observer: try observerIdentity(ownedProcesses),
            target: process, targetWindowIdentifier: windowIdentifier,
            eventAtUnixMilliseconds: eventAt, deadlineUnixMilliseconds: deadline,
            expectedFrame: expectedFrame, tolerance: tolerance)
          try IndependentAXObservationValidator.validate(observation, against: expectation)
          evidence.append(
            HarnessStepEvidence(
              stepIndex: index, operation: "observe-frame", status: "observed",
              processRole: processRole, processPID: process.processID,
              fixtureID: windowIdentifier, observedFrame: observation.frame,
              eventAtUnixMilliseconds: eventAt,
              observedAtUnixMilliseconds: observation.observedAtUnixMilliseconds))
        }
        do {
          try await evidenceWriter.record(evidence[evidence.count - 1], for: program.identity)
        } catch {
          evidence.removeLast()
          throw error
        }
        try Task.checkCancellation()
      }
    } catch is CancellationError {
      failureCode = "cancelled"
    } catch {
      failureCode = stableFailureCode(error)
    }

    let cleanupTask = Task.detached(priority: .utility) {
      await self.cleanup(
        identity: program.identity, ownedFixtures: ownedFixtures,
        ownedProcesses: ownedProcesses, ownedProcessHandles: ownedProcessHandles,
        ownedNonces: ownedNonces)
    }
    let cleanupErrors = await cleanupTask.value
    // This cancellation sample is the finalization cutoff. Cancellation after it does not rewrite
    // the report while the evidence writer is completing the final commit.
    if failureCode == nil, Task.isCancelled { failureCode = "cancelled" }
    let report = HarnessRunReport(
      runID: program.identity.runID, sourceTreeSHA256: program.identity.sourceTreeSHA256,
      executionPlanSHA256: executionPlanSHA256,
      scenarioID: program.identity.scenarioID,
      status: failureCode == nil && cleanupErrors.isEmpty ? "PASS_SYNTHETIC" : "FAIL",
      reasonCode: failureCode, steps: evidence, cleanupErrors: cleanupErrors)
    let writer = evidenceWriter
    do {
      // Final report commit is deliberately not soft-timed. A late writer must never persist a
      // PASS report after the runner has returned a timeout failure.
      try await writer.finish(report)
    } catch {
      return HarnessRunReport(
        runID: program.identity.runID, sourceTreeSHA256: program.identity.sourceTreeSHA256,
        executionPlanSHA256: executionPlanSHA256,
        scenarioID: program.identity.scenarioID, status: "FAIL",
        reasonCode: "evidence_finish_failed",
        steps: evidence,
        cleanupErrors: cleanupErrors + ["evidence_finish_failed"])
    }
    return report
  }

  private func isOwnedProcess(
    _ process: OwnedProcessIdentity, matching request: HarnessLaunchRequest, runID: String
  ) -> Bool {
    process.runID == runID && process.processID > 0
      && process.bundleIdentifier == request.expectedBundleIdentifier
      && process.executableDigest == request.expectedExecutableSHA256
  }

  private func validateReply(
    _ reply: HostReplyEnvelope, command: HostCommandEnvelope,
    process: OwnedProcessIdentity, expectedStatus: HostReplyStatus
  ) throws {
    let data = try JSONEncoder().encode(reply)
    let accepted = try HostControlProtocol.decodeReply(
      data, expectedRunID: command.runID, expectedNonce: command.nonce,
      expectedCommandID: command.commandID, expectedHostPID: process.processID,
      expectedOperation: command.operation, expectedFixtureID: command.fixtureID)
    guard accepted.status == expectedStatus else { throw HarnessRunnerError.hostReplyMismatch }
  }

  private func observerIdentity(
    _ processes: [HarnessProcessRole: OwnedProcessIdentity]
  ) throws -> OwnedProcessIdentity {
    guard let observer = processes[.accessibilityObserver] else {
      throw HarnessRunnerError.missingProcessRole
    }
    return observer
  }

  private func cleanup(
    identity: HarnessRunIdentity,
    ownedFixtures: [(id: String, host: OwnedProcessIdentity)],
    ownedProcesses: [HarnessProcessRole: OwnedProcessIdentity],
    ownedProcessHandles: [HarnessProcessRole: HarnessOwnedProcessHandle],
    ownedNonces: [HarnessProcessRole: String]
  ) async -> [String] {
    var errors: [String] = []
    for fixture in ownedFixtures.reversed() {
      guard let hostNonce = ownedNonces[.windowHost] else {
        errors.append("fixture_close_missing_host_nonce")
        continue
      }
      let command = HostCommandEnvelope(
        runID: identity.runID, nonce: hostNonce,
        operation: .closeWindow, fixtureID: fixture.id)
      if (try? HostControlProtocol.encode(command)) == nil {
        errors.append("fixture_close_invalid_command")
        continue
      }
      do {
        let reply = try await withTimeout(cleanupOperationTimeout) {
          try await hostController.send(command, to: fixture.host)
        }
        try validateReply(reply, command: command, process: fixture.host, expectedStatus: .closed)
      } catch is HarnessOperationTimedOut {
        errors.append("fixture_close_timed_out")
      } catch { errors.append("fixture_close_failed") }
    }
    do {
      try await withTimeout(cleanupOperationTimeout) {
        try await inputSender.stopOwnedListeners(runID: identity.runID)
      }
    } catch is HarnessOperationTimedOut {
      errors.append("input_listener_cleanup_timed_out")
    } catch {
      errors.append("input_listener_cleanup_failed")
    }
    do {
      try await withTimeout(cleanupOperationTimeout) {
        try await frameObserver.stopOwnedObserver(runID: identity.runID)
      }
    } catch is HarnessOperationTimedOut {
      errors.append("observer_cleanup_timed_out")
    } catch {
      errors.append("observer_cleanup_failed")
    }
    for role in [HarnessProcessRole.accessibilityObserver, .product, .windowHost] {
      guard ownedProcesses[role] != nil else { continue }
      guard let handle = ownedProcessHandles[role] else {
        errors.append("\(role.rawValue)_process_handle_missing")
        continue
      }
      do {
        try await withTimeout(cleanupOperationTimeout) {
          try await processController.terminateOwned(handle)
        }
      } catch is HarnessOperationTimedOut {
        errors.append("\(role.rawValue)_process_cleanup_timed_out")
      } catch {
        errors.append("\(role.rawValue)_process_cleanup_failed")
      }
    }
    do {
      try await withTimeout(cleanupOperationTimeout) {
        try await temporaryStateCleaner.removeTemporaryState(runID: identity.runID)
      }
    } catch is HarnessOperationTimedOut {
      errors.append("temporary_state_cleanup_timed_out")
    } catch {
      errors.append("temporary_state_cleanup_failed")
    }
    return errors
  }

  private func stableFailureCode(_ error: any Error) -> String {
    if error is CancellationError { return "cancelled" }
    if let error = error as? HarnessRunRegistryError {
      return switch error {
      case .invalidReservation: "run_reservation_invalid"
      case .alreadyReserved: "run_already_reserved"
      case .unsafeDirectory: "run_registry_unsafe"
      case .storageFailure: "run_registry_failed"
      }
    } else if let error = error as? HarnessScenarioProgramValidationError {
      return switch error {
      case .invalidProgram: "invalid_program"
      case .duplicateProcessRole: "duplicate_process_role"
      }
    } else if let error = error as? HarnessRunnerError {

      return switch error {
      case .invalidProgram: "invalid_program"
      case .duplicateProcessRole: "duplicate_process_role"
      case .unauthorizedProcessRole: "unauthorized_process_role"
      case .processIdentityMismatch: "process_identity_mismatch"
      case .processOwnershipUnverified: "process_ownership_unverified"
      case .missingProcessRole: "missing_process_role"
      case .hostReplyMismatch: "host_reply_mismatch"
      case .deadlineOverflow: "deadline_invalid"
      }
    } else if let error = error as? AXObservationError {
      return switch error {
      case .invalidProcessIdentity: "observation_process_identity_invalid"
      case .wrongObserverProcess: "observation_wrong_observer"
      case .wrongTargetProcess: "observation_wrong_target_process"
      case .wrongTargetBundle: "observation_wrong_target_bundle"
      case .wrongWindowIdentity: "observation_wrong_window"
      case .invalidObservationTime: "observation_time_invalid"
      case .invalidFrame: "observation_frame_invalid"
      case .frameOutsideTolerance: "observation_frame_mismatch"
      }
    } else if let error = error as? SessionLeaseError {
      return switch error {
      case .permissionNotPreauthorized, .permissionRevoked: "session_permission_unavailable"
      case .leaseExpired: "session_lease_expired"
      case .scenarioNotAuthorized: "scenario_not_authorized"
      case .displayInventoryChanged: "display_inventory_changed"
      case .invalidSignature: "session_lease_signature_invalid"
      default: "session_lease_invalid"
      }
    } else if let error = error as? HostProtocolError {
      return switch error {
      case .correlationMismatch: "host_reply_correlation_mismatch"
      case .wrongHostProcess: "host_reply_process_mismatch"
      case .messageTooLarge: "host_message_too_large"
      case .malformedJSON, .unexpectedFields, .invalidEnvelope: "host_message_invalid"
      }
    } else {
      return "port_operation_failed"
    }
  }
}

private struct HarnessOperationTimedOut: Error, Sendable {}

private actor HarnessTimeoutGate<Value: Sendable> {
  enum Source: Equatable {
    case operation
    case timeout
  }

  private var continuation: CheckedContinuation<Value, any Error>?
  private var winner: Source?
  private var pendingResult: Result<Value, any Error>?
  private var operationTask: Task<Void, Never>?
  private var timeoutTask: Task<Void, Never>?

  func install(_ continuation: CheckedContinuation<Value, any Error>) {
    if let pendingResult {
      self.pendingResult = nil
      continuation.resume(with: pendingResult)
    } else {
      self.continuation = continuation
    }
  }

  func install(_ task: Task<Void, Never>, for source: Source) {
    if let winner {
      if winner != source { task.cancel() }
      return
    }
    switch source {
    case .operation: operationTask = task
    case .timeout: timeoutTask = task
    }
  }

  func resolve(_ result: Result<Value, any Error>, from source: Source) {
    guard winner == nil else { return }
    winner = source
    let continuation = self.continuation
    self.continuation = nil
    if let continuation {
      continuation.resume(with: result)
    } else {
      pendingResult = result
    }
    let losingTask = source == .operation ? timeoutTask : operationTask
    losingTask?.cancel()
  }
}

/// This bounds only the runner's wait and requests cancellation of the operation task. It does not
/// prove that an adapter or its underlying I/O has stopped.
private func withTimeout<Value: Sendable>(
  _ duration: Duration, operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  guard duration > .zero else { throw HarnessOperationTimedOut() }
  return try await withCheckedThrowingContinuation { continuation in
    let gate = HarnessTimeoutGate<Value>()
    Task.detached(priority: .utility) {
      await gate.install(continuation)
      let operationTask = Task.detached(priority: .utility) {
        do {
          await gate.resolve(.success(try await operation()), from: .operation)
        } catch {
          await gate.resolve(.failure(error), from: .operation)
        }
      }
      await gate.install(operationTask, for: .operation)
      let timeoutTask = Task.detached(priority: .utility) {
        do {
          try await Task.sleep(for: duration)
        } catch {
          return
        }
        await gate.resolve(.failure(HarnessOperationTimedOut()), from: .timeout)
      }
      await gate.install(timeoutTask, for: .timeout)
    }
  }
}

import Foundation

enum HarnessScenarioProgramValidationError: Error, Equatable, Sendable {
  case invalidProgram
  case duplicateProcessRole
}

enum HarnessScenarioProgramValidator {
  static func validate(_ program: HarnessScenarioProgram) throws {
    guard !program.steps.isEmpty, !program.authorizedProcesses.isEmpty,
      program.steps.count <= HarnessScenarioProgram.maximumStepCount,
      program.authorizedProcesses.count <= HarnessScenarioProgram.maximumProcessCount,
      validToken(program.runNonce),
      validDigest(program.identity.sourceTreeSHA256),
      program.identity.scenarioID.range(of: "^E(0[1-9]|1[0-2])$", options: .regularExpression)
        != nil
    else { throw HarnessScenarioProgramValidationError.invalidProgram }
    guard Set(program.authorizedProcesses.map(\.role)).count == program.authorizedProcesses.count
    else { throw HarnessScenarioProgramValidationError.duplicateProcessRole }
    let plannedFixtureIDs = program.steps.compactMap { step -> String? in
      if case let .createFixture(fixture) = step { return fixture.fixtureID }
      return nil
    }
    guard Set(plannedFixtureIDs).count == plannedFixtureIDs.count else {
      throw HarnessScenarioProgramValidationError.invalidProgram
    }
    for request in program.authorizedProcesses {
      guard request.runID == program.identity.runID,
        request.nonce == program.runNonce,
        validConfigurationURLs(
          directory: request.configurationDirectoryURL, file: request.configurationFileURL,
          runID: request.runID),
        validDigest(request.expectedExecutableSHA256),
        request.expectedBundleIdentifier.contains("."),
        (try? HostControlProtocol.encode(
          HostCommandEnvelope(runID: request.runID, nonce: request.nonce, operation: .ping))) != nil
      else { throw HarnessScenarioProgramValidationError.invalidProgram }
    }
    let requests = Dictionary(
      uniqueKeysWithValues: program.authorizedProcesses.map { ($0.role, $0) })
    var plannedLaunches: Set<HarnessProcessRole> = []
    for step in program.steps {
      switch step {
      case let .launch(role, configurationFileURL):
        guard let request = requests[role], !plannedLaunches.contains(role),
          request.configurationFileURL == configurationFileURL
        else { throw HarnessScenarioProgramValidationError.invalidProgram }
        plannedLaunches.insert(role)
      case let .createFixture(fixture):
        let command = HostCommandEnvelope(
          runID: program.identity.runID, nonce: program.runNonce, operation: .createWindow,
          fixtureID: fixture.fixtureID, width: fixture.width, height: fixture.height,
          minimumWidth: fixture.minimumWidth, minimumHeight: fixture.minimumHeight,
          responseDelayMilliseconds: fixture.responseDelayMilliseconds)
        guard plannedLaunches.contains(.windowHost),
          (try? HostControlProtocol.encode(command)) != nil
        else { throw HarnessScenarioProgramValidationError.invalidProgram }
      case let .sendInput(action):
        guard plannedLaunches.contains(.product), validInputAction(action) else {
          throw HarnessScenarioProgramValidationError.invalidProgram
        }
      case let .observe(target, windowIdentifier, expectedFrame, tolerance, timeout):
        let targetRole: HarnessProcessRole = target == .product ? .product : .windowHost
        guard plannedLaunches.contains(targetRole),
          plannedLaunches.contains(.accessibilityObserver),
          !windowIdentifier.isEmpty, windowIdentifier.utf8.count <= 128,
          timeout > 0, timeout <= 30_000, tolerance.isFinite, tolerance >= 0, tolerance <= 1,
          IndependentAXObservationValidator.isValidFrame(expectedFrame)
        else { throw HarnessScenarioProgramValidationError.invalidProgram }
      }
    }
    guard plannedLaunches == Set(requests.keys) else {
      throw HarnessScenarioProgramValidationError.invalidProgram
    }
  }

  private static func validConfigurationURLs(directory: URL?, file: URL?, runID: String) -> Bool {
    guard let directory, let file else { return directory == nil && file == nil }
    guard directory.isFileURL, file.isFileURL, directory.hasDirectoryPath, !file.hasDirectoryPath,
      directory.host == nil, file.host == nil, directory.user == nil, directory.password == nil,
      directory.query == nil, directory.fragment == nil, file.user == nil, file.password == nil,
      file.query == nil, file.fragment == nil
    else { return false }
    let directoryPath = directory.standardizedFileURL.path
    let filePath = file.standardizedFileURL.path
    return directoryPath == directory.path && filePath == file.path
      && directoryPath != "/" && URL(fileURLWithPath: directoryPath).lastPathComponent == runID
      && filePath.hasPrefix(directoryPath + "/")
  }

  private static func validDigest(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }

  private static func validToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
      }
  }

  private static func validInputAction(_ action: HarnessInputAction) -> Bool {
    func validPoint(_ x: Double, _ y: Double) -> Bool {
      x.isFinite && abs(x) <= 1_000_000 && y.isFinite && abs(y) <= 1_000_000
    }
    switch action {
    case let .keyPress(keyCode, modifiers):
      let allowedModifiers: UInt64 = (1 << 17) | (1 << 18) | (1 << 19) | (1 << 20) | (1 << 23)
      return keyCode <= 127 && modifiers & ~allowedModifiers == 0
    case let .pointerMove(x, y):
      return validPoint(x, y)
    case let .pointerButtonDown(button, x, y), let .pointerButtonUp(button, x, y):
      return (0...4).contains(button) && validPoint(x, y)
    case let .pointerDrag(fromX, fromY, toX, toY, duration):
      return validPoint(fromX, fromY) && validPoint(toX, toY) && (1...10_000).contains(duration)
    }
  }
}

import Foundation

public enum HostOperation: String, Codable, Sendable {
  case createWindow
  case closeWindow
  case ping
  case shutdown
}

/// The host can configure a fixture, but this message intentionally has no observed-frame field.
public struct HostCommandEnvelope: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let nonce: String
  public let commandID: String
  public let operation: HostOperation
  public let fixtureID: String?
  public let width: Int?
  public let height: Int?
  public let minimumWidth: Int?
  public let minimumHeight: Int?
  public let responseDelayMilliseconds: Int?

  public init(
    runID: String, nonce: String, commandID: String = UUID().uuidString.lowercased(),
    operation: HostOperation, fixtureID: String? = nil, width: Int? = nil,
    height: Int? = nil, minimumWidth: Int? = nil, minimumHeight: Int? = nil,
    responseDelayMilliseconds: Int? = nil
  ) {
    self.schemaVersion = 1
    self.runID = runID
    self.nonce = nonce
    self.commandID = commandID
    self.operation = operation
    self.fixtureID = fixtureID
    self.width = width
    self.height = height
    self.minimumWidth = minimumWidth
    self.minimumHeight = minimumHeight
    self.responseDelayMilliseconds = responseDelayMilliseconds
  }
}

public enum HostReplyStatus: String, Codable, Sendable {
  case accepted
  case rejected
  case ready
  case closed
  case shuttingDown
}

/// Replies acknowledge only host-owned setup state. AX frames are read by another process.
public struct HostReplyEnvelope: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let runID: String
  public let nonce: String
  public let commandID: String
  public let status: HostReplyStatus
  public let hostPID: Int32
  public let fixtureID: String?

  public init(
    runID: String, nonce: String, commandID: String, status: HostReplyStatus,
    hostPID: Int32, fixtureID: String? = nil
  ) {
    self.schemaVersion = 1
    self.runID = runID
    self.nonce = nonce
    self.commandID = commandID
    self.status = status
    self.hostPID = hostPID
    self.fixtureID = fixtureID
  }
}

public enum HostProtocolError: Error, Equatable, Sendable {
  case messageTooLarge
  case malformedJSON
  case unexpectedFields
  case invalidEnvelope
  case correlationMismatch
  case wrongHostProcess
}

public struct HostLaunchIdentity: Equatable, Sendable {
  public let runID: String
  public let nonce: String

  public init(runID: String, nonce: String) {
    self.runID = runID
    self.nonce = nonce
  }
}

public enum HostControlProtocol {
  public static let maximumMessageBytes = 4_096
  public static let maximumFixtureCount = 16
  public static func generateNonce() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<32).map { _ in
      String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
    }.joined()
  }
  private static let commandKeys: Set<String> = [
    "schemaVersion", "runID", "nonce", "commandID", "operation", "fixtureID",
    "width", "height", "minimumWidth", "minimumHeight", "responseDelayMilliseconds",
  ]
  private static let replyKeys: Set<String> = [
    "schemaVersion", "runID", "nonce", "commandID", "status", "hostPID", "fixtureID",
  ]
  private static let requiredCommandKeys: Set<String> = [
    "schemaVersion", "runID", "nonce", "commandID", "operation",
  ]
  private static let requiredReplyKeys: Set<String> = [
    "schemaVersion", "runID", "nonce", "commandID", "status", "hostPID",
  ]

  public static func launchIdentity(from arguments: [String]) -> HostLaunchIdentity? {
    guard arguments.count == 6, arguments[1] == "--panesketch-e2e-host",
      arguments[2] == "--run-id", arguments[4] == "--nonce"
    else { return nil }
    let runID = arguments[3]
    let nonce = arguments[5]
    let startupCommand = HostCommandEnvelope(runID: runID, nonce: nonce, operation: .ping)
    guard (try? encode(startupCommand)) != nil else { return nil }
    return HostLaunchIdentity(runID: runID, nonce: nonce)
  }

  public static func encode(_ command: HostCommandEnvelope) throws -> Data {
    try validate(command)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(command)
    guard data.count <= maximumMessageBytes else { throw HostProtocolError.messageTooLarge }
    return data
  }

  public static func decodeCommand(_ data: Data) throws -> HostCommandEnvelope {
    guard data.count <= maximumMessageBytes else { throw HostProtocolError.messageTooLarge }
    let object: Any
    do { object = try JSONSerialization.jsonObject(with: data) } catch {
      throw HostProtocolError.malformedJSON
    }
    guard let dictionary = object as? [String: Any] else { throw HostProtocolError.malformedJSON }
    let keys = Set(dictionary.keys)
    guard keys.isSubset(of: commandKeys), requiredCommandKeys.isSubset(of: keys) else {
      throw HostProtocolError.unexpectedFields
    }
    let command: HostCommandEnvelope
    do { command = try JSONDecoder().decode(HostCommandEnvelope.self, from: data) } catch {
      throw HostProtocolError.malformedJSON
    }
    try validate(command)
    return command
  }

  public static func decodeReply(
    _ data: Data, expectedRunID: String, expectedNonce: String, expectedCommandID: String,
    expectedHostPID: Int32, expectedOperation: HostOperation, expectedFixtureID: String?
  ) throws -> HostReplyEnvelope {
    guard data.count <= maximumMessageBytes else { throw HostProtocolError.messageTooLarge }
    let object: Any
    do { object = try JSONSerialization.jsonObject(with: data) } catch {
      throw HostProtocolError.malformedJSON
    }
    guard let dictionary = object as? [String: Any] else { throw HostProtocolError.malformedJSON }
    let keys = Set(dictionary.keys)
    guard keys.isSubset(of: replyKeys), requiredReplyKeys.isSubset(of: keys) else {
      throw HostProtocolError.unexpectedFields
    }
    let reply: HostReplyEnvelope
    do { reply = try JSONDecoder().decode(HostReplyEnvelope.self, from: data) } catch {
      throw HostProtocolError.malformedJSON
    }
    guard reply.schemaVersion == 1, !reply.runID.isEmpty, !reply.nonce.isEmpty,
      !reply.commandID.isEmpty, reply.hostPID > 0
    else { throw HostProtocolError.invalidEnvelope }
    guard reply.runID == expectedRunID, reply.nonce == expectedNonce,
      reply.commandID == expectedCommandID
    else { throw HostProtocolError.correlationMismatch }
    guard reply.hostPID == expectedHostPID else { throw HostProtocolError.wrongHostProcess }
    if let fixtureID = reply.fixtureID, !isValidFixtureID(fixtureID) {
      throw HostProtocolError.invalidEnvelope
    }
    let expectedStatuses: Set<HostReplyStatus>
    switch expectedOperation {
    case .createWindow: expectedStatuses = [.accepted, .rejected]
    case .closeWindow: expectedStatuses = [.closed, .rejected]
    case .ping: expectedStatuses = [.ready, .rejected]
    case .shutdown: expectedStatuses = [.shuttingDown, .rejected]
    }
    guard expectedStatuses.contains(reply.status), reply.fixtureID == expectedFixtureID else {
      throw HostProtocolError.invalidEnvelope
    }
    return reply
  }

  private static func validate(_ command: HostCommandEnvelope) throws {
    guard command.schemaVersion == 1, isToken(command.runID), isValidNonce(command.nonce),
      isToken(command.commandID)
    else { throw HostProtocolError.invalidEnvelope }
    switch command.operation {
    case .createWindow:
      guard let fixtureID = command.fixtureID, isValidFixtureID(fixtureID),
        let width = command.width, (240...2_048).contains(width),
        let height = command.height, (160...1_536).contains(height),
        let minimumWidth = command.minimumWidth, (160...width).contains(minimumWidth),
        let minimumHeight = command.minimumHeight, (120...height).contains(minimumHeight),
        let delay = command.responseDelayMilliseconds, (0...2_000).contains(delay)
      else { throw HostProtocolError.invalidEnvelope }
    case .closeWindow:
      guard let fixtureID = command.fixtureID, isValidFixtureID(fixtureID),
        command.width == nil, command.height == nil, command.minimumWidth == nil,
        command.minimumHeight == nil, command.responseDelayMilliseconds == nil
      else { throw HostProtocolError.invalidEnvelope }
    case .ping, .shutdown:
      guard command.fixtureID == nil, command.width == nil, command.height == nil,
        command.minimumWidth == nil, command.minimumHeight == nil,
        command.responseDelayMilliseconds == nil
      else { throw HostProtocolError.invalidEnvelope }
    }
  }

  private static func isToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && value.unicodeScalars.allSatisfy {
        CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
      }
  }

  private static func isValidFixtureID(_ value: String) -> Bool {
    value.hasPrefix("fixture-") && isToken(value) && value.utf8.count <= 64
  }

  private static func isValidNonce(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "0123456789abcdef").contains($0)
      }
  }
}

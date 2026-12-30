import Foundation
import PaneSketchE2EHarness
import XCTest

final class HostControlProtocolTests: XCTestCase {
  private let runID = "run-20261230-a1"
  private let nonce = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

  func testCreateCommandRoundTripsWithoutObservationFields() throws {
    let command = HostCommandEnvelope(
      runID: runID, nonce: nonce, operation: .createWindow, fixtureID: "fixture-primary",
      width: 720, height: 480, minimumWidth: 320, minimumHeight: 240,
      responseDelayMilliseconds: 125)
    let encoded = try HostControlProtocol.encode(command)
    let decoded = try HostControlProtocol.decodeCommand(encoded)
    XCTAssertEqual(decoded, command)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    XCTAssertNil(object["frame"])
    XCTAssertNil(object["observedFrame"])
  }

  func testCommandParserRejectsUnexpectedGeometryEvenWhenOtherFieldsAreValid() throws {
    let command = HostCommandEnvelope(
      runID: runID, nonce: nonce, operation: .createWindow, fixtureID: "fixture-primary",
      width: 720, height: 480, minimumWidth: 320, minimumHeight: 240,
      responseDelayMilliseconds: 0)
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: HostControlProtocol.encode(command)) as? [String: Any])
    object["observedFrame"] = ["x": 0, "y": 0, "width": 720, "height": 480]
    let data = try JSONSerialization.data(withJSONObject: object)
    XCTAssertThrowsError(try HostControlProtocol.decodeCommand(data)) {
      XCTAssertEqual($0 as? HostProtocolError, .unexpectedFields)
    }
  }

  func testCreateCommandRejectsOutOfBoundsDimensionsAndUnsafeFixtureID() {
    let wide = HostCommandEnvelope(
      runID: runID, nonce: nonce, operation: .createWindow, fixtureID: "fixture-primary",
      width: 20_000, height: 480, minimumWidth: 320, minimumHeight: 240,
      responseDelayMilliseconds: 0)
    let pathLike = HostCommandEnvelope(
      runID: runID, nonce: nonce, operation: .closeWindow, fixtureID: "fixture-../../Other")
    XCTAssertThrowsError(try HostControlProtocol.encode(wide))
    XCTAssertThrowsError(try HostControlProtocol.encode(pathLike))
  }

  func testReplyRequiresCorrelationAndExpectedProcessIdentity() throws {
    let reply = HostReplyEnvelope(
      runID: runID, nonce: nonce, commandID: "command-7", status: .accepted,
      hostPID: 3_214, fixtureID: "fixture-primary")
    let data = try JSONEncoder().encode(reply)
    XCTAssertEqual(
      try HostControlProtocol.decodeReply(
        data, expectedRunID: runID, expectedNonce: nonce,
        expectedCommandID: "command-7", expectedHostPID: 3_214,
        expectedOperation: .createWindow, expectedFixtureID: "fixture-primary"), reply)
    XCTAssertThrowsError(
      try HostControlProtocol.decodeReply(
        data, expectedRunID: runID, expectedNonce: nonce,
        expectedCommandID: "command-8", expectedHostPID: 3_214,
        expectedOperation: .createWindow, expectedFixtureID: "fixture-primary")
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .correlationMismatch)
    }
    XCTAssertThrowsError(
      try HostControlProtocol.decodeReply(
        data, expectedRunID: runID, expectedNonce: nonce,
        expectedCommandID: "command-7", expectedHostPID: 8_765,
        expectedOperation: .createWindow, expectedFixtureID: "fixture-primary")
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .wrongHostProcess)
    }
  }

  func testReplyParserRejectsFrameDataFromHost() throws {
    let reply = HostReplyEnvelope(
      runID: runID, nonce: nonce, commandID: "command-7", status: .accepted, hostPID: 3_214)
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
    object["frame"] = ["x": 20, "y": 40, "width": 100, "height": 100]
    let data = try JSONSerialization.data(withJSONObject: object)
    XCTAssertThrowsError(
      try HostControlProtocol.decodeReply(
        data, expectedRunID: runID, expectedNonce: nonce,
        expectedCommandID: "command-7", expectedHostPID: 3_214,
        expectedOperation: .createWindow, expectedFixtureID: nil)
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .unexpectedFields)
    }
  }

  func testReplyStateAndFixtureMustMatchRequestOperation() throws {
    let commandID = "command-7"
    let closedReply = HostReplyEnvelope(
      runID: runID, nonce: nonce, commandID: commandID, status: .closed,
      hostPID: 3_214, fixtureID: "fixture-primary")
    let data = try JSONEncoder().encode(closedReply)
    XCTAssertThrowsError(
      try HostControlProtocol.decodeReply(
        data, expectedRunID: runID, expectedNonce: nonce, expectedCommandID: commandID,
        expectedHostPID: 3_214, expectedOperation: .createWindow,
        expectedFixtureID: "fixture-primary")
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .invalidEnvelope)
    }
    let wrongFixtureReply = HostReplyEnvelope(
      runID: runID, nonce: nonce, commandID: commandID, status: .accepted,
      hostPID: 3_214, fixtureID: "fixture-other")
    XCTAssertThrowsError(
      try HostControlProtocol.decodeReply(
        try JSONEncoder().encode(wrongFixtureReply), expectedRunID: runID,
        expectedNonce: nonce, expectedCommandID: commandID, expectedHostPID: 3_214,
        expectedOperation: .createWindow, expectedFixtureID: "fixture-primary")
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .invalidEnvelope)
    }
  }

  func testNonceUsesFixedLengthHexAndIsGeneratedFromSystemRandomSource() throws {
    let first = HostControlProtocol.generateNonce()
    let second = HostControlProtocol.generateNonce()
    XCTAssertEqual(first.count, 64)
    XCTAssertNotEqual(first, second)
    XCTAssertNoThrow(
      try HostControlProtocol.encode(
        HostCommandEnvelope(runID: runID, nonce: first, operation: .ping)))
    XCTAssertThrowsError(
      try HostControlProtocol.encode(
        HostCommandEnvelope(
          runID: runID, nonce: String(repeating: "a", count: 32), operation: .ping)))
  }

  func testHostLaunchRequiresExactHarnessMarkerAndValidNonce() throws {
    let valid = [
      "PaneSketchWindowTestHost", "--panesketch-e2e-host", "--run-id", runID,
      "--nonce", nonce,
    ]
    XCTAssertEqual(
      HostControlProtocol.launchIdentity(from: valid),
      HostLaunchIdentity(runID: runID, nonce: nonce))
    XCTAssertNil(HostControlProtocol.launchIdentity(from: ["PaneSketchWindowTestHost"]))
    XCTAssertNil(
      HostControlProtocol.launchIdentity(from: [
        "PaneSketchWindowTestHost", "--run-id", runID,
        "--nonce", nonce,
      ]))
    XCTAssertNil(
      HostControlProtocol.launchIdentity(from: [
        "PaneSketchWindowTestHost", "--panesketch-e2e-host",
        "--run-id", runID, "--nonce", "too-short",
      ]))
  }

  func testProtocolRejectsOversizedMalformedAndMissingFieldMessages() throws {
    XCTAssertThrowsError(
      try HostControlProtocol.decodeCommand(
        Data(repeating: 0x20, count: HostControlProtocol.maximumMessageBytes + 1))
    ) {
      XCTAssertEqual($0 as? HostProtocolError, .messageTooLarge)
    }
    XCTAssertThrowsError(try HostControlProtocol.decodeCommand(Data("not-json".utf8))) {
      XCTAssertEqual($0 as? HostProtocolError, .malformedJSON)
    }
    let missing = Data("{\"schemaVersion\":1,\"runID\":\"x\"}".utf8)
    XCTAssertThrowsError(try HostControlProtocol.decodeCommand(missing)) {
      XCTAssertEqual($0 as? HostProtocolError, .unexpectedFields)
    }
  }
}

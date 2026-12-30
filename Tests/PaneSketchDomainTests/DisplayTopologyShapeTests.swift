import XCTest

@testable import PaneSketchDomain

final class DisplayTopologyShapeTests: XCTestCase {
  func testOriginShiftDoesNotChangeShapeAndReturnsOpaqueMapping() throws {
    let saved = topology(
      DisplaySnapshot(
        id: "saved-main", name: "Private name",
        usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "saved-side", name: "Another name",
        usableFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024),
        fullFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024), scale: 1))
    let current = topology(
      DisplaySnapshot(
        id: "current-main", name: "Changed",
        usableFrame: Rect2D(x: 500, y: 124, width: 1_900, height: 1_056),
        fullFrame: Rect2D(x: 500, y: 100, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "current-side", name: "Changed again",
        usableFrame: Rect2D(x: 2_420, y: 100, width: 1_280, height: 1_024),
        fullFrame: Rect2D(x: 2_420, y: 100, width: 1_280, height: 1_024), scale: 1))

    let shape = try DisplayTopologyShape(topology: saved)
    guard case .uniqueMatch(let mappings) = shape.match(current: current) else {
      return XCTFail("Expected a unique topology match")
    }
    XCTAssertEqual(
      Set(mappings),
      [
        .init(savedDisplayID: "saved-main", currentDisplayID: "current-main"),
        .init(savedDisplayID: "saved-side", currentDisplayID: "current-side"),
      ])
  }

  func testScaleMismatchIsUnknown() throws {
    let saved = topology(
      singleDisplay(
        id: "saved", fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))
    let current = topology(
      singleDisplay(
        id: "current", fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 1))

    let result = try DisplayTopologyShape(topology: saved).match(current: current)
    XCTAssertEqual(result, .unknown(.shapeChanged))
  }

  func testGeometryWithinToleranceMatchesAndGeometryOutsideToleranceIsUnknown() throws {
    let saved = topology(
      singleDisplay(
        id: "saved", fullFrame: Rect2D(x: 0, y: 0, width: 1_000, height: 700), scale: 2))
    let shape = try DisplayTopologyShape(topology: saved)
    let atBoundary = topology(
      singleDisplay(
        id: "current-at-boundary",
        fullFrame: Rect2D(x: 300, y: 50, width: 1_000.5, height: 700), scale: 2))
    guard case .uniqueMatch = shape.match(current: atBoundary) else {
      return XCTFail("A geometry delta equal to the tolerance should match")
    }
    let outsideBoundary = topology(
      singleDisplay(
        id: "current-outside-boundary",
        fullFrame: Rect2D(x: 300, y: 50, width: 1_000.500_1, height: 700), scale: 2))
    XCTAssertEqual(shape.match(current: outsideBoundary), .unknown(.shapeChanged))
  }

  func testTopologyMatchIsIndependentOfCurrentDisplayArrayOrder() throws {
    let saved = topology(
      DisplaySnapshot(
        id: "saved-primary", name: "Primary",
        usableFrame: Rect2D(x: 0, y: 24, width: 1_920, height: 1_056),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "saved-side", name: "Side",
        usableFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024),
        fullFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024), scale: 1))
    let current = topology(
      DisplaySnapshot(
        id: "current-side", name: "Changed side",
        usableFrame: Rect2D(x: 3_120, y: 100, width: 1_280, height: 1_024),
        fullFrame: Rect2D(x: 3_120, y: 100, width: 1_280, height: 1_024), scale: 1),
      DisplaySnapshot(
        id: "current-primary", name: "Changed primary",
        usableFrame: Rect2D(x: 1_200, y: 124, width: 1_920, height: 1_056),
        fullFrame: Rect2D(x: 1_200, y: 100, width: 1_920, height: 1_080), scale: 2))

    guard
      case .uniqueMatch(let mappings) = try DisplayTopologyShape(topology: saved).match(
        current: current)
    else {
      return XCTFail("A complete unequal-shape topology should match after translation")
    }
    XCTAssertEqual(
      Set(mappings),
      [
        .init(savedDisplayID: "saved-primary", currentDisplayID: "current-primary"),
        .init(savedDisplayID: "saved-side", currentDisplayID: "current-side"),
      ])
  }

  func testUsableInsetMismatchIsUnknown() throws {
    let saved = topology(
      singleDisplay(
        id: "saved", usableFrame: Rect2D(x: 0, y: 24, width: 1_920, height: 1_056),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))
    let current = topology(
      singleDisplay(
        id: "current", usableFrame: Rect2D(x: 0, y: 40, width: 1_920, height: 1_040),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))

    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: current), .unknown(.shapeChanged))
  }

  func testDuplicateGeometryIsAmbiguous() throws {
    let duplicateSaved = topology(
      DisplaySnapshot(
        id: "saved-a", name: "A", usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "saved-b", name: "B", usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))
    let duplicateCurrent = topology(
      DisplaySnapshot(
        id: "current-a", name: "A", usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "current-b", name: "B", usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))

    XCTAssertEqual(
      try DisplayTopologyShape(topology: duplicateSaved).match(current: duplicateCurrent),
      .ambiguous)
  }

  func testSideBySideIdenticalDisplayShapesAreAmbiguous() throws {
    let saved = topology(
      DisplaySnapshot(
        id: "saved-left", name: "A",
        usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "saved-right", name: "B",
        usableFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080), scale: 2))
    let current = topology(
      DisplaySnapshot(
        id: "current-left", name: "C",
        usableFrame: Rect2D(x: 100, y: 50, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 100, y: 50, width: 1_920, height: 1_080), scale: 2),
      DisplaySnapshot(
        id: "current-right", name: "D",
        usableFrame: Rect2D(x: 2_020, y: 50, width: 1_920, height: 1_080),
        fullFrame: Rect2D(x: 2_020, y: 50, width: 1_920, height: 1_080), scale: 2))

    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: current), .ambiguous)
  }

  func testCurrentMissingFullFrameIsReportedConservatively() throws {
    let saved = topology(
      singleDisplay(
        id: "saved", fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))
    let current = topology(
      DisplaySnapshot(
        id: "current", name: "Current",
        usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2))

    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: current),
      .unknown(.missingFullFrame))
  }

  func testDuplicateDisplayIDsAreInvalid() throws {
    let duplicateIDs = topology(
      singleDisplay(id: "same", fullFrame: Rect2D(x: 0, y: 0, width: 100, height: 100), scale: 1),
      singleDisplay(id: "same", fullFrame: Rect2D(x: 100, y: 0, width: 100, height: 100), scale: 1))

    XCTAssertThrowsError(try DisplayTopologyShape(topology: duplicateIDs))
  }

  func testDecodingShapeRejectsDuplicateSavedDisplayIDsWithDifferentGeometry() throws {
    let shape = try DisplayTopologyShape(
      topology: topology(
        singleDisplay(
          id: "saved-main", fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          scale: 2),
        singleDisplay(
          id: "saved-side", fullFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024),
          scale: 1)))
    let data = try JSONEncoder().encode(shape)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var descriptors = try XCTUnwrap(object["descriptors"] as? [[String: Any]])
    descriptors[1]["displayID"] = "saved-main"
    object["descriptors"] = descriptors
    let malformedData = try JSONSerialization.data(withJSONObject: object)

    XCTAssertThrowsError(try JSONDecoder().decode(DisplayTopologyShape.self, from: malformedData))
  }

  func testDecodingShapeRejectsNonCanonicalSavedGeometry() throws {
    let shape = try DisplayTopologyShape(
      topology: topology(
        singleDisplay(
          id: "saved-main", fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          scale: 2)))
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(shape)) as? [String: Any])
    var descriptors = try XCTUnwrap(object["descriptors"] as? [[String: Any]])
    var descriptor = try XCTUnwrap(descriptors.first)
    var relativeFrame = try XCTUnwrap(descriptor["relativeFrame"] as? [String: Any])
    var origin = try XCTUnwrap(relativeFrame["origin"] as? [String: Any])
    origin["x"] = -1
    relativeFrame["origin"] = origin
    descriptor["relativeFrame"] = relativeFrame
    descriptors[0] = descriptor
    object["descriptors"] = descriptors
    let malformedData = try JSONSerialization.data(withJSONObject: object)

    XCTAssertThrowsError(try JSONDecoder().decode(DisplayTopologyShape.self, from: malformedData))
  }

  func testCustomConstructionToleranceProducesPersistableCanonicalInsets() throws {
    let topology = topology(
      DisplaySnapshot(
        id: "saved", name: "Saved", usableFrame: Rect2D(x: -0.75, y: 0, width: 100, height: 100),
        fullFrame: Rect2D(x: 0, y: 0, width: 100, height: 100), scale: 2))

    let shape = try DisplayTopologyShape(topology: topology, tolerance: 1)
    let decoded = try JSONDecoder().decode(
      DisplayTopologyShape.self, from: JSONEncoder().encode(shape))

    XCTAssertEqual(decoded, shape)
    XCTAssertEqual(shape.descriptors.first?.usableInsets.left, 0)
    XCTAssertEqual(
      shape.match(current: topology, tolerance: 1),
      .uniqueMatch([
        .init(savedDisplayID: "saved", currentDisplayID: "saved")
      ]))
  }

  func testDecodingShapeRejectsEmptyDegenerateScaleAndInsets() throws {
    let shape = try DisplayTopologyShape(
      topology: topology(
        singleDisplay(
          id: "saved", usableFrame: Rect2D(x: 0, y: 24, width: 1_920, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)))
    let encoded = try JSONEncoder().encode(shape)
    let base = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

    var empty = base
    empty["descriptors"] = [[String: Any]]()
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        DisplayTopologyShape.self, from: JSONSerialization.data(withJSONObject: empty)))

    var zeroSize = base
    var zeroSizeDescriptors = try XCTUnwrap(zeroSize["descriptors"] as? [[String: Any]])
    var zeroSizeDescriptor = try XCTUnwrap(zeroSizeDescriptors.first)
    var zeroSizeFrame = try XCTUnwrap(zeroSizeDescriptor["relativeFrame"] as? [String: Any])
    var zeroSizeDimensions = try XCTUnwrap(zeroSizeFrame["size"] as? [String: Any])
    zeroSizeDimensions["width"] = 0
    zeroSizeFrame["size"] = zeroSizeDimensions
    zeroSizeDescriptor["relativeFrame"] = zeroSizeFrame
    zeroSizeDescriptors[0] = zeroSizeDescriptor
    zeroSize["descriptors"] = zeroSizeDescriptors
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        DisplayTopologyShape.self, from: JSONSerialization.data(withJSONObject: zeroSize)))

    var zeroScale = base
    var zeroScaleDescriptors = try XCTUnwrap(zeroScale["descriptors"] as? [[String: Any]])
    zeroScaleDescriptors[0]["scale"] = 0
    zeroScale["descriptors"] = zeroScaleDescriptors
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        DisplayTopologyShape.self, from: JSONSerialization.data(withJSONObject: zeroScale)))

    var negativeInset = base
    var insetDescriptors = try XCTUnwrap(negativeInset["descriptors"] as? [[String: Any]])
    var insetDescriptor = try XCTUnwrap(insetDescriptors.first)
    var insets = try XCTUnwrap(insetDescriptor["usableInsets"] as? [String: Any])
    insets["top"] = -1
    insetDescriptor["usableInsets"] = insets
    insetDescriptors[0] = insetDescriptor
    negativeInset["descriptors"] = insetDescriptors
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        DisplayTopologyShape.self, from: JSONSerialization.data(withJSONObject: negativeInset)))
  }

  func testEmptyShapeIsRejectedAndEmptyCurrentIsUnknown() throws {
    let empty = topology()
    XCTAssertThrowsError(try DisplayTopologyShape(topology: empty))

    let saved = topology(
      singleDisplay(id: "saved", fullFrame: Rect2D(x: 0, y: 0, width: 100, height: 100), scale: 1))
    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: empty), .unknown(.emptyTopology))
  }

  func testMissingFullFrameAndInvalidTopologyAreConservative() throws {
    let missing = topology(
      DisplaySnapshot(
        id: "saved", name: "Saved", usableFrame: Rect2D(x: 0, y: 0, width: 100, height: 100),
        scale: 1))
    XCTAssertThrowsError(try DisplayTopologyShape(topology: missing))

    let saved = topology(
      singleDisplay(id: "saved", fullFrame: Rect2D(x: 0, y: 0, width: 100, height: 100), scale: 1))
    let invalidCurrent = topology(
      singleDisplay(
        id: "current", fullFrame: Rect2D(x: 0, y: 0, width: .infinity, height: 100), scale: 1))
    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: invalidCurrent),
      .unknown(.invalidTopology))
    XCTAssertEqual(
      try DisplayTopologyShape(topology: saved).match(current: saved, tolerance: -1),
      .unknown(.invalidTolerance))
  }

  private func topology(_ displays: DisplaySnapshot...) -> DisplayTopology {
    DisplayTopology(version: 1, displays: displays)
  }

  private func singleDisplay(
    id: String, usableFrame: Rect2D? = nil, fullFrame: Rect2D, scale: Double
  ) -> DisplaySnapshot {
    DisplaySnapshot(
      id: id, name: id, usableFrame: usableFrame ?? fullFrame, fullFrame: fullFrame, scale: scale)
  }
}

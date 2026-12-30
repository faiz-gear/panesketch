import PaneSketchDomain
import XCTest

final class SnapZoneTests: XCTestCase {
  private let usableFrame = Rect2D(x: -1_440, y: 24, width: 1_440, height: 876)

  func testTriggerUsesNormalizedUsableAreaAndTargetMapsBackToGlobalCoordinates() throws {
    let zone = SnapZoneDefinition(
      id: "corner", name: "Top-left quarter", displayID: "main",
      triggerRegion: Rect2D(x: 0, y: 0, width: 0.12, height: 0.18),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 0.5))

    XCTAssertTrue(zone.matches(Point2D(x: -1_440, y: 24), in: usableFrame))
    XCTAssertTrue(zone.matches(Point2D(x: -1_267.3, y: 181.6), in: usableFrame))
    XCTAssertFalse(zone.matches(Point2D(x: -1_266, y: 34), in: usableFrame))
    XCTAssertFalse(zone.matches(Point2D(x: 0, y: 24), in: usableFrame))
    let trigger = try zone.triggerFrame(in: usableFrame)
    XCTAssertEqual(trigger.origin.x, -1_440, accuracy: 1e-9)
    XCTAssertEqual(trigger.origin.y, 24, accuracy: 1e-9)
    XCTAssertEqual(trigger.size.width, 172.8, accuracy: 1e-9)
    XCTAssertEqual(trigger.size.height, 157.68, accuracy: 1e-9)
    let target = try zone.targetFrame(in: usableFrame)
    XCTAssertEqual(target.origin.x, -1_440, accuracy: 1e-9)
    XCTAssertEqual(target.origin.y, 24, accuracy: 1e-9)
    XCTAssertEqual(target.size.width, 720, accuracy: 1e-9)
    XCTAssertEqual(target.size.height, 438, accuracy: 1e-9)
  }

  func testAdjacentTriggersAreAllowedAndSharedEdgeBelongsToOnlyOneZone() throws {
    let left = SnapZoneDefinition(
      id: "left", name: "Left", displayID: "main",
      triggerRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 1),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 1))
    let right = SnapZoneDefinition(
      id: "right", name: "Right", displayID: "main",
      triggerRegion: Rect2D(x: 0.5, y: 0, width: 0.5, height: 1),
      targetRegion: Rect2D(x: 0.5, y: 0, width: 0.5, height: 1))

    XCTAssertNoThrow(try SnapZoneDefinition.validateCollection([left, right]))
    XCTAssertFalse(left.matches(Point2D(x: -720, y: 400), in: usableFrame))
    XCTAssertTrue(right.matches(Point2D(x: -720, y: 400), in: usableFrame))
    XCTAssertTrue(right.matches(Point2D(x: 0, y: usableFrame.maxY), in: usableFrame))
  }

  func testCollectionRejectsOverlappingTriggersOnSameDisplayButAllowsOtherDisplays() {
    let first = SnapZoneDefinition(
      id: "one", name: "One", displayID: "main",
      triggerRegion: Rect2D(x: 0, y: 0, width: 0.6, height: 0.5),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 0.5))
    let overlap = SnapZoneDefinition(
      id: "two", name: "Two", displayID: "main",
      triggerRegion: Rect2D(x: 0.5, y: 0.2, width: 0.5, height: 0.5),
      targetRegion: Rect2D(x: 0.5, y: 0, width: 0.5, height: 0.5))
    let anotherDisplay = SnapZoneDefinition(
      id: "two", name: "Two", displayID: "external",
      triggerRegion: overlap.triggerRegion, targetRegion: overlap.targetRegion)

    XCTAssertThrowsError(try SnapZoneDefinition.validateCollection([first, overlap])) { error in
      XCTAssertEqual(error as? SnapZoneValidationError, .overlappingTriggers("one", "two"))
    }
    XCTAssertNoThrow(try SnapZoneDefinition.validateCollection([first, anotherDisplay]))
  }

  func testZoneValidationRejectsUnboundedOrDegenerateGeometryAndDuplicateIDs() {
    let invalid = SnapZoneDefinition(
      id: "bad", name: "Bad", displayID: "main",
      triggerRegion: Rect2D(x: 0.9, y: 0, width: 0.2, height: 0.4),
      targetRegion: Rect2D(x: 0, y: 0, width: 0, height: 1))
    XCTAssertThrowsError(try invalid.validate()) { error in
      XCTAssertEqual(error as? SnapZoneValidationError, .invalidRegion)
    }
    XCTAssertThrowsError(try SnapZoneDefinition.validateCollection([invalid, invalid]))

    let valid = SnapZoneDefinition(
      id: "valid", name: "Valid", displayID: "main",
      triggerRegion: Rect2D(x: 0, y: 0, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 0.5))
    XCTAssertThrowsError(try SnapZoneDefinition.validateCollection([valid, valid])) { error in
      XCTAssertEqual(error as? SnapZoneValidationError, .duplicateIdentifier("valid"))
    }
  }
}

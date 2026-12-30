import PaneSketchApplication
import PaneSketchDomain
import XCTest

@testable import PaneSketchInfrastructure

final class AppKitDisplaySnapshotMapperTests: XCTestCase {
  func testPrimaryDisplayMustMatchSystemReportedDisplayID() throws {
    XCTAssertEqual(
      try AppKitDisplaySnapshotMapper.primaryDisplayIndex(
        screenIDs: ["secondary", "primary"], mainDisplayID: "primary"),
      1)
    XCTAssertThrowsError(
      try AppKitDisplaySnapshotMapper.primaryDisplayIndex(
        screenIDs: ["secondary", "other"], mainDisplayID: "primary")
    ) { error in
      XCTAssertEqual(error as? AppKitDisplaySnapshotMappingError, .missingPrimaryDisplay)
    }
  }

  func testVisibleFrameIsMappedOnceAndFullFramePreservesDisplayBounds() throws {
    let snapshot = try AppKitDisplaySnapshotMapper.map(
      id: "display-fixture", name: "Fixture display",
      visibleFrame: Rect2D(x: 0, y: 70, width: 1_440, height: 805),
      fullFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900),
      scale: 2, transform: AppKitToAccessibilityTransform(primaryCocoaTopY: 900))

    XCTAssertEqual(snapshot.id, "display-fixture")
    XCTAssertEqual(snapshot.usableFrame, Rect2D(x: 0, y: 25, width: 1_440, height: 805))
    XCTAssertEqual(snapshot.fullFrame, Rect2D(x: 0, y: 0, width: 1_440, height: 900))
    XCTAssertEqual(snapshot.scale, 2)
  }

  func testInvalidVisibleFrameIsRejectedWithoutProducingASnapshot() {
    XCTAssertThrowsError(
      try AppKitDisplaySnapshotMapper.map(
        id: "display-fixture", name: "Fixture display",
        visibleFrame: Rect2D(x: 0, y: .nan, width: 1_440, height: 805),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900),
        scale: 2, transform: AppKitToAccessibilityTransform(primaryCocoaTopY: 900)))
  }

  func testEmptyIdentifierAndInvalidScalesAreRejected() {
    XCTAssertThrowsError(
      try AppKitDisplaySnapshotMapper.map(
        id: "", name: "Fixture display",
        visibleFrame: Rect2D(x: 0, y: 70, width: 1_440, height: 805),
        fullFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900),
        scale: 2, transform: AppKitToAccessibilityTransform(primaryCocoaTopY: 900))
    ) { error in
      XCTAssertEqual(error as? AppKitDisplaySnapshotMappingError, .invalidIdentifier)
    }
    for scale in [0.0, -.infinity, .nan] {
      XCTAssertThrowsError(
        try AppKitDisplaySnapshotMapper.map(
          id: "display-fixture", name: "Fixture display",
          visibleFrame: Rect2D(x: 0, y: 70, width: 1_440, height: 805),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900),
          scale: scale, transform: AppKitToAccessibilityTransform(primaryCocoaTopY: 900))
      ) { error in
        XCTAssertEqual(error as? AppKitDisplaySnapshotMappingError, .invalidScale)
      }
    }
  }
}

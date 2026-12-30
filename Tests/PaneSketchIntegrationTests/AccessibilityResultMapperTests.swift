import ApplicationServices
import PaneSketchApplication
@testable import PaneSketchInfrastructure
import XCTest

final class AccessibilityResultMapperTests: XCTestCase {
  func testAXRemoteTimeoutAndRevokedTrustMapToStablePortFailures() {
    XCTAssertEqual(
      AccessibilityResultMapper.windowAccessError(for: .cannotComplete), .timeout)
    XCTAssertEqual(
      AccessibilityResultMapper.windowAccessError(for: .apiDisabled), .permissionNotGranted)
    XCTAssertNil(AccessibilityResultMapper.windowAccessError(for: .success))
  }
}

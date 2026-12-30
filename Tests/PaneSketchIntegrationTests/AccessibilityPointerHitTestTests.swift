import PaneSketchApplication
import PaneSketchDomain
import XCTest
@testable import PaneSketchInfrastructure

final class AccessibilityPointerHitTestTests: XCTestCase {
  func testTitlebarRegionRequiresTargetWindowInTheHitTestAncestorPath() {
    XCTAssertEqual(
      AccessibilityPointerRegionResolver.resolve(
        rolesFromHitElementToTargetWindow: ["AXButton", "AXTitleBar"],
        reachedTargetWindow: true),
      .titlebar)
    XCTAssertEqual(
      AccessibilityPointerRegionResolver.resolve(
        rolesFromHitElementToTargetWindow: ["AXButton", "AXTitleBar"],
        reachedTargetWindow: false),
      .unknown)
  }

  func testHitTestWithinTargetWindowWithoutTitlebarRoleIsContent() {
    XCTAssertEqual(
      AccessibilityPointerRegionResolver.resolve(
        rolesFromHitElementToTargetWindow: ["AXTextField", "AXGroup"],
        reachedTargetWindow: true),
      .content)
    XCTAssertEqual(
      AccessibilityPointerRegionResolver.resolve(
        rolesFromHitElementToTargetWindow: [], reachedTargetWindow: true),
      .content)
  }

  func testOverlappingWindowsUseTheExactHitAncestorToSelectTheFrontmostWindow() throws {
    let backWindow = 10
    let frontWindow = 20
    let hitButton = 30
    let titlebar = 40
    let parents = [hitButton: titlebar, titlebar: frontWindow, frontWindow: 0]
    let roles = [hitButton: "AXButton", titlebar: "AXTitleBar", frontWindow: "AXWindow"]

    let result = try XCTUnwrap(
      AccessibilityPointerWindowResolver.resolve(
        hitElement: hitButton, topLevelWindows: [backWindow, frontWindow],
        parent: { parents[$0] }, role: { roles[$0] }, areEqual: ==))

    XCTAssertEqual(result.windowIndex, 1)
    XCTAssertEqual(result.region, .titlebar)
  }

  func testHitPathOutsideKnownTopLevelWindowsIsRejected() throws {
    let result = try AccessibilityPointerWindowResolver.resolve(
      hitElement: 1, topLevelWindows: [10], parent: { $0 == 1 ? 2 : nil },
      role: { _ in "AXGroup" }, areEqual: ==)
    XCTAssertNil(result)
  }

  func testAXFrameWritePolicyRejectsAnAuxiliarySnapshot() {
    let reference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "write-policy", windowToken: "one")
    let standard = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 10, y: 10, width: 300, height: 200),
      role: "standard", kind: .standard, isResizable: true)
    var auxiliary = standard
    auxiliary.kind = .auxiliary

    XCTAssertTrue(AccessibilityFrameWritePolicy.allows(standard, to: reference))
    XCTAssertFalse(AccessibilityFrameWritePolicy.allows(auxiliary, to: reference))
    XCTAssertFalse(AccessibilityFrameWritePolicy.allows(nil, to: reference))
  }

  func testAccessibilitySubroleMapsOnlyStandardWindowToStandardKind() {
    XCTAssertEqual(
      AccessibilityWindowKindResolver.resolve(
        accessibilitySubrole: kAXStandardWindowSubrole as String),
      .standard)
    XCTAssertEqual(
      AccessibilityWindowKindResolver.resolve(accessibilitySubrole: "AXDialog"), .auxiliary)
    XCTAssertEqual(AccessibilityWindowKindResolver.resolve(accessibilitySubrole: nil), .auxiliary)
  }

  func testStaleMonitorCallbackEpochIsRejectedAfterRestart() {
    var gate = PointerMonitorEpochGate()
    let firstEpoch = gate.advance()
    XCTAssertTrue(gate.accepts(firstEpoch))

    let restartedEpoch = gate.advance()
    XCTAssertNotEqual(firstEpoch, restartedEpoch)
    XCTAssertFalse(gate.accepts(firstEpoch))
    XCTAssertTrue(gate.accepts(restartedEpoch))
  }
}

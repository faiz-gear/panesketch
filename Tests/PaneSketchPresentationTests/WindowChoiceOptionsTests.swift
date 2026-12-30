import PaneSketchDomain
import XCTest

@testable import PaneSketchPresentation

final class WindowChoiceOptionsTests: XCTestCase {
  func testIndistinguishableWindowChoicesAreWithheld() {
    let first = snapshot(session: "session-a", token: "window-a")
    let second = snapshot(session: "session-b", token: "window-b")

    let choices = WindowChoiceOptions.selectable(
      candidates: [first.reference, second.reference], among: [first, second])

    XCTAssertTrue(choices.isEmpty)
  }

  func testVisiblyDifferentWindowChoicesRemainSelectable() {
    let first = snapshot(session: "session-a", token: "window-a")
    var second = snapshot(session: "session-b", token: "window-b")
    second.frame = Rect2D(x: 740, y: 80, width: 640, height: 480)

    let choices = WindowChoiceOptions.selectable(
      candidates: [first.reference, second.reference], among: [first, second])

    XCTAssertEqual(choices.map(\.reference), [first.reference, second.reference])
    XCTAssertNotEqual(choices[0].label, choices[1].label)
  }

  func testCandidateWithoutCurrentSnapshotCannotBeSelected() {
    let current = snapshot(session: "current", token: "window-current")
    let stale = snapshot(session: "stale", token: "window-stale")

    let choices = WindowChoiceOptions.selectable(
      candidates: [current.reference, stale.reference], among: [current])

    XCTAssertEqual(choices.map(\.reference), [current.reference])
    XCTAssertFalse(choices.contains { $0.reference == stale.reference })
  }

  func testWindowLabelsEscapeTerminalAndBidirectionalControls() {
    XCTAssertEqual(
      WindowChoiceOptions.displaySafe("Editor\u{001B}\n\u{202E}abc"),
      "Editor\\u{001B}\\u{000A}\\u{202E}abc")
  }

  func testPlanLabelsIncludeSafeWindowIdentityAndGeometry() {
    let window = snapshot(session: "plan-session", token: "plan-window")
    let label = WindowChoiceOptions.displayLabel(for: window.reference, among: [window])
    XCTAssertEqual(label, "Untitled · example.editor")
    XCTAssertEqual(
      WindowChoiceOptions.frameDescription(
        Rect2D(x: -119.7, y: 80.2, width: 640.4, height: 480.1)),
      "-120, 80 · 640×480")
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription(
        "window-not-adjustable", locale: Locale(identifier: "en")),
      "The window cannot be moved or resized")
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription(
        "window-not-adjustable", locale: Locale(identifier: "zh-Hans")),
      "窗口无法移动或调整大小")
    XCTAssertNil(
      WindowChoiceOptions.planReasonDescription("future-reason", locale: Locale(identifier: "en")))
  }

  func testCommitReasonsAreLocalizedAndUnknownCodesAreEscaped() {
    XCTAssertEqual(
      WindowChoiceOptions.operationReasonDescription(
        "window-not-visible;readback-mismatch", locale: Locale(identifier: "en")),
      "The window is not visible · The window did not reach the requested position")
    XCTAssertEqual(
      WindowChoiceOptions.operationReasonDescription(
        "window-not-visible", locale: Locale(identifier: "zh-Hans")),
      "窗口当前不可见")
    XCTAssertEqual(
      WindowChoiceOptions.operationReasonDescription(
        "future-reason\u{202E}", locale: Locale(identifier: "zh-Hans")),
      "操作原因 future-reason\\u{202E}")
  }

  private func snapshot(session: String, token: String) -> WindowSnapshot {
    WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "example.editor", processSession: session, windowToken: token),
      frame: Rect2D(x: 120, y: 80, width: 640, height: 480), role: "standard",
      title: "Untitled", isResizable: true)
  }
}

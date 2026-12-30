import Foundation
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import XCTest

@testable import PaneSketchCLI

@MainActor
private final class Transcript {
  private(set) var output = ""
  private(set) var error = ""
  private var input: [String]
  var beforeReadLine: (() async -> Void)?

  init(input: [String] = []) { self.input = input }

  func io(isTerminal: Bool = false) -> CLIIO {
    CLIIO(
      writeOutput: { [weak self] text in self?.output += text },
      writeError: { [weak self] text in self?.error += text },
      readLine: { [weak self] in
        guard let self, !self.input.isEmpty else { return nil }
        await self.beforeReadLine?()
        return self.input.removeFirst()
      },
      isTerminal: isTerminal)
  }

  func clear() {
    output = ""
    error = ""
  }
}

private actor TestWindows: WindowAccessPort, AccessibilityPermissionPort {
  private var windows: [WindowSnapshot]
  private var authorization: AccessibilityAuthorizationState
  private let rejectedReferences: Set<PaneSketchDomain.WindowRef>
  private(set) var writes: [(PaneSketchDomain.WindowRef, Rect2D)] = []

  init(
    windows: [WindowSnapshot] = [], authorization: AccessibilityAuthorizationState = .granted,
    rejectedReferences: Set<PaneSketchDomain.WindowRef> = []
  ) {
    self.windows = windows
    self.authorization = authorization
    self.rejectedReferences = rejectedReferences
  }

  func currentState() async -> AccessibilityAuthorizationState { authorization }
  func requestAccess() async -> AccessibilityAuthorizationState { authorization }
  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] { windows }
  func readWindow(
    _ reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws -> WindowSnapshot? {
    windows.first { $0.reference == reference }
  }
  func writeFrame(
    _ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws {
    guard !rejectedReferences.contains(reference) else { throw CLITestWindowError.rejected }
    guard let index = windows.firstIndex(where: { $0.reference == reference }) else { return }
    windows[index].frame = frame
    writes.append((reference, frame))
  }

  func writeCount() -> Int { writes.count }
  func writeSnapshot() -> [(PaneSketchDomain.WindowRef, Rect2D)] { writes }
  func replaceWindows(_ windows: [WindowSnapshot]) { self.windows = windows }
  func setAuthorization(_ authorization: AccessibilityAuthorizationState) {
    self.authorization = authorization
  }
}

private enum CLITestWindowError: Error, Sendable {
  case rejected
}

private actor TestDisplays: DisplayTopologyPort {
  var topology: DisplayTopology
  var shouldFail = false

  init(
    displays: [DisplaySnapshot] = [
      DisplaySnapshot(
        id: "main", name: "Main display",
        usableFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900), scale: 2)
    ]
  ) {
    topology = DisplayTopology(version: 1, displays: displays)
  }

  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    if shouldFail { throw CLITestDisplayError.unavailable }
    return topology
  }
  func update(_ topology: DisplayTopology) { self.topology = topology }
  func setFailure(_ shouldFail: Bool) { self.shouldFail = shouldFail }
}

private enum CLITestDisplayError: Error, Sendable { case unavailable }

private struct RejectingMutationLock: WindowMutationLockPort {
  var error: CommandServiceError

  func withWindowMutationLock<T: Sendable>(
    timeout: Duration, operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    throw error
  }
}

private struct CLILayoutTransferFixture: Encodable {
  var formatVersion: Int = 1
  var layout: LayoutDefinition
}

@MainActor
final class PaneSketchCLITests: XCTestCase {
  func testHelpAndCatalogCommandsSupportTextJSONAndMissingArguments() async throws {
    let fixture = try await makeFixture()

    await assertRun(fixture, [], status: 2)
    XCTAssertTrue(
      fixture.transcript.error.contains("panesketch <命令>"),
      fixture.transcript.error.debugDescription)

    let help = try await makeFixture()
    await assertRun(help, ["--help"], status: 0)
    XCTAssertTrue(help.transcript.output.contains("plan preview"))

    let listJSON = try await makeFixture()
    await assertRun(listJSON, ["layouts", "list", "--json"], status: 0)
    let layouts = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(listJSON.transcript.output.utf8))
        as? [[String: String]])
    XCTAssertEqual(
      Set(layouts.compactMap { $0["id"] }),
      [
        "developer-60-20-20", "halves", "thirds",
      ])
    XCTAssertTrue(layouts.allSatisfy { $0["name"] != nil })

    let listText = try await makeFixture()
    await assertRun(listText, ["layouts", "list"], status: 0)
    XCTAssertTrue(listText.transcript.output.contains("developer-60-20-20\t"))

    let configJSON = try await makeFixture()
    await assertRun(configJSON, ["config", "check", "--json"], status: 0)
    let report = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(configJSON.transcript.output.utf8))
        as? [String: Any])
    XCTAssertEqual(report["valid"] as? Bool, true)
    XCTAssertEqual(report["layoutCount"] as? Int, 3)
    XCTAssertEqual(report["snapZoneCount"] as? Int, 0)

    let configText = try await makeFixture()
    await assertRun(configText, ["config", "check"], status: 0)
    XCTAssertTrue(configText.transcript.output.contains("架构"), configText.transcript.output)

    for arguments in [
      ["layouts", "export"], ["layouts", "import"],
      ["workspace", "apply"],
    ] {
      let missing = try await makeFixture()
      await assertRun(missing, arguments, status: 2)
      XCTAssertFalse(missing.transcript.error.isEmpty)
    }
  }

  func testLayoutTransferTextJSONPrivacyAndValidationErrors() async throws {
    let fixture = try await makeFixture()
    let outputURL = fixture.directory.appendingPathComponent("share.json")
    await assertRun(
      fixture,
      [
        "layouts", "export", "--id", "thirds", "--output",
        outputURL.path,
      ], status: 0)
    let exported = try String(contentsOf: outputURL, encoding: .utf8)
    for privateKey in ["processSession", "windowToken", "displayID", "titleEquals"] {
      XCTAssertFalse(exported.contains(privateKey))
    }

    let importedJSON = try await makeFixture()
    await assertRun(
      importedJSON, ["layouts", "import", "--input", outputURL.path, "--json"], status: 0)
    let importedObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(importedJSON.transcript.output.utf8))
        as? [String: String])
    XCTAssertEqual(importedObject["name"], "Thirds")
    XCTAssertNotEqual(importedObject["id"], "thirds")

    let importedText = try await makeFixture()
    await assertRun(
      importedText, ["layouts", "import", "--input", outputURL.path], status: 0)
    XCTAssertTrue(
      importedText.transcript.output.contains("已导入布局"),
      importedText.transcript.output.debugDescription)

    let missingTarget = try await makeFixture()
    let missingURL = fixture.directory.appendingPathComponent("missing.json")
    await assertRun(
      missingTarget,
      [
        "layouts", "export", "--id", "absent", "--output",
        missingURL.path,
      ], status: 4)

    let missingFile = try await makeFixture()
    let absentInput = fixture.directory.appendingPathComponent("absent.json")
    await assertRun(
      missingFile, ["layouts", "import", "--input", absentInput.path], status: 4)

    let malformedURL = fixture.directory.appendingPathComponent("malformed.json")
    try Data("{bad".utf8).write(to: malformedURL)
    let malformed = try await makeFixture()
    await assertRun(
      malformed, ["layouts", "import", "--input", malformedURL.path], status: 4)

    let tooLargeURL = fixture.directory.appendingPathComponent("large.json")
    try Data(repeating: 0x20, count: 1_048_577).write(to: tooLargeURL)
    let tooLarge = try await makeFixture()
    await assertRun(
      tooLarge, ["layouts", "import", "--input", tooLargeURL.path], status: 2)
    XCTAssertTrue(tooLarge.transcript.error.contains("1 MiB"))
  }

  func testUntrustedLayoutTextCannotInjectTerminalControls() async throws {
    let name = "Unsafe\u{001B}]52;c;clipboard\u{0007}\u{202E}\u{2028}\u{2029}\u{0085}"
    let id = "layout\u{001B}[31m"
    let unsafeRegion = "main\u{000A}title\u{202E}"
    let layout = LayoutDefinition(
      id: id, name: name, root: .region(RegionID(unsafeRegion)))
    let data = try JSONEncoder().encode(CLILayoutTransferFixture(layout: layout))
    let fixture = try await makeFixture()
    let inputURL = fixture.directory.appendingPathComponent("untrusted-layout.json")
    try data.write(to: inputURL)

    await assertRun(fixture, ["layouts", "import", "--input", inputURL.path], status: 0)
    let importedOutput = fixture.transcript.output
    for scalar in ["\u{001B}", "\u{0007}", "\u{202E}", "\u{2028}", "\u{2029}", "\u{0085}"] {
      XCTAssertFalse(importedOutput.contains(scalar), importedOutput.debugDescription)
    }
    XCTAssertTrue(importedOutput.contains("\\u{001B}"), importedOutput.debugDescription)
    fixture.transcript.clear()
    await assertRun(fixture, ["layouts", "list"], status: 0)
    XCTAssertFalse(fixture.transcript.output.contains("\u{001B}"))
    XCTAssertFalse(fixture.transcript.output.contains("\u{202E}"))
    fixture.transcript.clear()
    await assertRun(
      fixture,
      ["plan", "preview", "--layout", id, "--display", "main"],
      status: 0)
    XCTAssertFalse(fixture.transcript.output.contains("main\u{000A}title"))
    XCTAssertTrue(fixture.transcript.output.contains("\\u{000A}"))
    XCTAssertTrue(fixture.transcript.output.contains("\\u{202E}"))

    fixture.transcript.clear()
    await assertRun(
      fixture, ["plan", "preview", "--layout", id, "--display", "main", "--json"],
      status: 0)
    let jsonPlan = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8)) as? [String: Any],
      fixture.transcript.output.debugDescription)
    let jsonItem = try XCTUnwrap((jsonPlan["items"] as? [[String: Any]])?.first)
    XCTAssertEqual(jsonItem["region"] as? String, unsafeRegion)
    XCTAssertFalse(fixture.transcript.output.contains("\u{202E}"))
    XCTAssertTrue(fixture.transcript.output.contains("\\u202E"))
  }

  func testPreviewChecksPermissionTargetAndDisplayThenEmitsPlan() async throws {
    let denied = try await makeFixture(authorization: .notGranted)
    await assertRun(denied, ["plan", "preview", "--layout", "halves"], status: 3)
    XCTAssertTrue(denied.transcript.error.contains("辅助功能"), denied.transcript.error)

    let noDisplay = try await makeFixture(displays: [])
    await assertRun(noDisplay, ["plan", "preview", "--layout", "halves"], status: 3)

    let unknownTarget = try await makeFixture()
    await assertRun(unknownTarget, ["plan", "preview", "--layout", "missing"], status: 2)
    XCTAssertTrue(
      unknownTarget.transcript.error.contains("找不到"), unknownTarget.transcript.error)

    let plan = try await makeFixture()
    await assertRun(
      plan,
      [
        "plan", "preview", "--layout", "halves", "--display",
        "main", "--json",
      ], status: 0)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(plan.transcript.output.utf8))
        as? [String: Any])
    XCTAssertEqual(object["layoutID"] as? String, "halves")
    XCTAssertEqual(object["displayID"] as? String, "main")
    XCTAssertNotNil(object["items"] as? [[String: Any]])

    let missingDisplay = try await makeFixture()
    await assertRun(
      missingDisplay,
      [
        "plan", "preview", "--layout", "halves", "--display",
        "absent",
      ], status: 3)
  }

  func testWorkspaceApplyPreviewsThenAppliesAndUndoRestoresWindow() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "cli-session",
      windowToken: "window-a")
    let snapshot = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)
    let fixture = try await makeFixture(windows: [snapshot], input: ["yes"], isTerminal: true)
    let workspace = WorkspaceDefinition(
      id: "dev", name: "Developer", layoutID: "developer-60-20-20",
      displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("editor"),
          rule: WindowMatchRule(bundleIdentifier: "example.editor"))
      ])
    try await fixture.catalog.saveWorkspace(workspace)

    await assertRun(fixture, ["workspace", "apply", "--id", "missing"], status: 2)
    await assertRun(fixture, ["workspace", "apply", "--id", "dev"], status: 3)
    let writesBeforeConfirm = await fixture.windows.writeCount()
    XCTAssertEqual(writesBeforeConfirm, 0)

    let preview = fixture.transcript.output
    XCTAssertTrue(preview.contains("仅预览"), preview.debugDescription)
    XCTAssertFalse(preview.contains(reference.processSession))
    XCTAssertFalse(preview.contains(reference.windowToken))
    fixture.transcript.clear()
    await assertRun(
      fixture, ["workspace", "apply", "--id", "dev", "--confirm", "--json"], status: 0)
    XCTAssertTrue(fixture.transcript.error.contains("layoutID"), fixture.transcript.error)
    XCTAssertTrue(fixture.transcript.error.contains("输入 yes"), fixture.transcript.error)
    let applied = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8))
        as? [String: Any])
    XCTAssertNotNil(applied["operationID"] as? String)
    let appliedWindow = try await fixture.windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertTrue(
      appliedWindow?.frame.approximatelyEquals(
        Rect2D(x: 0, y: 0, width: 864, height: 900), tolerance: 0.01) == true)

    fixture.transcript.clear()
    await assertRun(fixture, ["undo", "--json"], status: 0)
    let undoItems = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8))
        as? [String: Any])
    XCTAssertEqual((undoItems["items"] as? [[String: Any]])?.first?["state"] as? String, "restored")
    let restoredWindow = try await fixture.windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertTrue(
      restoredWindow?.frame.approximatelyEquals(snapshot.frame, tolerance: 0.01) == true)
  }

  func testUndoRejectsInteractiveModesWithoutSafeTerminal() async throws {
    let fixture = try await makeFixture()
    await assertRun(fixture, ["undo", "--interactive"], status: 2)
    XCTAssertTrue(fixture.transcript.error.contains("终端"))

    let selection = try await makeFixture()
    await assertRun(selection, ["undo", "--select-window"], status: 2)
  }

  func testWorkspacePreviewValidatesAuthorizationReferencesDisplayAndAmbiguity() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "preview-session",
      windowToken: "window-a")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 20, y: 30, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)

    let denied = try await makeFixture(authorization: .notGranted, windows: [window])
    try await seedWorkspace(denied, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(denied, ["workspace", "apply", "--id", "dev"], status: 3)
    XCTAssertTrue(denied.transcript.error.contains("辅助功能"))
    let deniedWriteCount = await denied.windows.writeCount()
    XCTAssertEqual(deniedWriteCount, 0)

    let missingLayout = try await makeFixture(windows: [window])
    try await seedWorkspace(
      missingLayout, displayID: "main", layoutID: "absent-layout", reference: reference)
    await assertRun(missingLayout, ["workspace", "apply", "--id", "dev"], status: 2)
    XCTAssertTrue(missingLayout.transcript.error.contains("找不到"))
    let missingLayoutWriteCount = await missingLayout.windows.writeCount()
    XCTAssertEqual(missingLayoutWriteCount, 0)

    let missingDisplay = try await makeFixture(windows: [window])
    try await seedWorkspace(
      missingDisplay, displayID: "disconnected", layoutID: "halves", reference: reference)
    await assertRun(missingDisplay, ["workspace", "apply", "--id", "dev"], status: 3)
    XCTAssertTrue(missingDisplay.transcript.error.contains("显示器"))
    let missingDisplayWriteCount = await missingDisplay.windows.writeCount()
    XCTAssertEqual(missingDisplayWriteCount, 0)

    let secondReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: reference.bundleIdentifier, processSession: "preview-session",
      windowToken: "window-b")
    let ambiguous = try await makeFixture(
      windows: [
        window,
        WindowSnapshot(
          reference: secondReference, frame: Rect2D(x: 800, y: 40, width: 600, height: 400),
          role: "AXWindow", title: "Editor", isResizable: true),
      ])
    try await seedWorkspace(
      ambiguous, displayID: "main", layoutID: "halves", reference: nil,
      rule: WindowMatchRule(bundleIdentifier: reference.bundleIdentifier, titleEquals: "Editor"))
    await assertRun(
      ambiguous, ["workspace", "apply", "--id", "dev", "--json"], status: 3)
    let plan = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(ambiguous.transcript.output.utf8))
        as? [String: Any])
    XCTAssertEqual(plan["layoutID"] as? String, "halves")
    XCTAssertEqual(
      (plan["items"] as? [[String: Any]])?.first?["state"] as? String, "needsSelection")
    XCTAssertTrue(ambiguous.transcript.error.contains("歧义"))
    let ambiguousWriteCount = await ambiguous.windows.writeCount()
    XCTAssertEqual(ambiguousWriteCount, 0)
  }

  func testWorkspaceApplyFailureReportsPartialResultAndNeverRewritesOtherWindow() async throws {
    let failedReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "failed-session",
      windowToken: "failed-window")
    let untouchedReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.terminal", processSession: "failed-session",
      windowToken: "untouched-window")
    let failedWindow = WindowSnapshot(
      reference: failedReference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)
    let untouchedWindow = WindowSnapshot(
      reference: untouchedReference, frame: Rect2D(x: 900, y: 100, width: 500, height: 400),
      role: "AXWindow", title: "Terminal", isResizable: true)
    let fixture = try await makeFixture(
      windows: [failedWindow, untouchedWindow], input: ["yes"], isTerminal: true,
      rejectedReferences: [failedReference])
    try await seedWorkspace(
      fixture, displayID: "main", layoutID: "halves", reference: failedReference)

    await assertRun(
      fixture, ["workspace", "apply", "--id", "dev", "--confirm", "--json"], status: 4)
    let result = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8)) as? [String: Any])
    let items = try XCTUnwrap(result["items"] as? [[String: Any]])
    let failure = try XCTUnwrap(items.first { $0["state"] as? String == "failed" })
    XCTAssertEqual(failure["reason"] as? String, "window-operation-failed")
    XCTAssertTrue(items.contains { $0["state"] as? String == "skipped" })
    let failedWriteCount = await fixture.windows.writeCount()
    XCTAssertEqual(failedWriteCount, 0)
    let untouched = try await fixture.windows.readWindow(untouchedReference, timeout: .seconds(1))
    XCTAssertEqual(
      untouched?.frame, Rect2D(x: 900, y: 100, width: 500, height: 400),
      "A window outside the explicit workspace binding must remain untouched.")
  }

  func testWorkspaceApplyRequiresSameProcessTerminalConfirmation() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "token-session",
      windowToken: "window-a")
    let initial = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)
    let fixture = try await makeFixture(windows: [initial])
    try await seedWorkspace(fixture, displayID: "main", layoutID: "halves", reference: reference)

    await assertRun(
      fixture,
      ["workspace", "apply", "--id", "dev", "--confirm", "--json"],
      status: 3)
    let nonTerminalWriteCount = await fixture.windows.writeCount()
    XCTAssertEqual(nonTerminalWriteCount, 0)
    XCTAssertTrue(fixture.transcript.error.contains("交互式终端"))

    let cancelled = try await makeFixture(
      windows: [initial], input: ["no"], isTerminal: true)
    try await seedWorkspace(cancelled, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(
      cancelled, ["workspace", "apply", "--id", "dev", "--confirm"], status: 3)
    let cancelledWriteCount = await cancelled.windows.writeCount()
    XCTAssertEqual(cancelledWriteCount, 0)
    XCTAssertTrue(cancelled.transcript.error.contains("已取消"))

    let eof = try await makeFixture(windows: [initial], isTerminal: true)
    try await seedWorkspace(eof, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(eof, ["workspace", "apply", "--id", "dev", "--confirm"], status: 3)
    let eofWriteCount = await eof.windows.writeCount()
    XCTAssertEqual(eofWriteCount, 0)
    XCTAssertTrue(eof.transcript.error.contains("已取消"))
  }

  func testWorkspaceConfirmationShowsBoundWindowOriginAndInvalidatesStalePlan() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "confirm-session",
      windowToken: "window-a")
    let original = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 35, y: 45, width: 690, height: 510),
      role: "AXWindow", title: "Project North", isResizable: true)
    let review = try await makeFixture(windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(review, displayID: "main", layoutID: "halves", reference: reference)

    await assertRun(
      review, ["workspace", "apply", "--id", "dev", "--confirm", "--json"],
      status: 0)
    let prompt = ["Apply this exact plan?", "要应用这份计划吗？"].first {
      review.transcript.error.contains($0)
    }
    let impactText = try XCTUnwrap(
      prompt.flatMap { review.transcript.error.components(separatedBy: $0).first })
    let plan = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(impactText.utf8)) as? [String: Any])
    let item = try XCTUnwrap((plan["items"] as? [[String: Any]])?.first)
    XCTAssertEqual(item["windowLabel"] as? String, "Project North · example.editor")
    XCTAssertEqual(item["originalDisplayID"] as? String, "main")
    let originalFrame = try XCTUnwrap(item["originalFrame"] as? [String: Any])
    XCTAssertEqual(
      (originalFrame["origin"] as? [String: Any])?["x"] as? Double, 35)
    XCTAssertEqual(
      (originalFrame["origin"] as? [String: Any])?["y"] as? Double, 45)
    XCTAssertFalse(impactText.contains("processSession"))
    XCTAssertFalse(impactText.contains("windowToken"))

    let stale = try await makeFixture(windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(stale, displayID: "main", layoutID: "halves", reference: reference)
    let changedFrame = Rect2D(x: 600, y: 120, width: 480, height: 390)
    let changedWindows = stale.windows
    stale.transcript.beforeReadLine = {
      await changedWindows.replaceWindows([
        WindowSnapshot(
          reference: reference, frame: changedFrame, role: "AXWindow", title: "Project North",
          isResizable: true)
      ])
    }
    await assertRun(
      stale, ["workspace", "apply", "--id", "dev", "--confirm"], status: 3)
    let staleWriteCount = await stale.windows.writeCount()
    XCTAssertEqual(staleWriteCount, 0)
    let preserved = try await stale.windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertEqual(preserved?.frame, changedFrame)
    XCTAssertTrue(stale.transcript.error.contains("plan-invalidated"))
  }

  func testUndoCanChooseReplacementDisplayInteractivelyOrByFlag() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "display-session", windowToken: "window")
    let original = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)
    let external = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: -1_200, y: 100, width: 1_200, height: 800),
      scale: 2)

    let interactive = try await makeFixture(
      windows: [original], input: ["yes", "0"], isTerminal: true)
    try await seedWorkspace(
      interactive, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(interactive, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)
    await interactive.displays.update(DisplayTopology(version: 2, displays: [external]))
    interactive.transcript.clear()
    await assertRun(interactive, ["undo", "--json"], status: 4)
    let pending = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(interactive.transcript.output.utf8)) as? [String: Any]
    )
    XCTAssertEqual(
      (pending["items"] as? [[String: Any]])?.first?["state"] as? String,
      "needs-display-selection")
    XCTAssertEqual(
      (pending["items"] as? [[String: Any]])?.first?["candidateDisplays"] as? [String], ["external"]
    )
    let writesBeforeChoice = await interactive.windows.writeCount()
    XCTAssertEqual(writesBeforeChoice, 1)
    interactive.transcript.clear()
    await assertRun(interactive, ["undo", "--interactive", "--json"], status: 0)
    XCTAssertTrue(interactive.transcript.error.contains("External"))
    let restored = try await interactive.windows.readWindow(reference, timeout: .seconds(1))
    XCTAssertGreaterThanOrEqual(restored?.frame.minX ?? 0, external.usableFrame.minX)
    XCTAssertGreaterThanOrEqual(restored?.frame.minY ?? 0, external.usableFrame.minY)

    let flag = try await makeFixture(windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(flag, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(flag, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)
    await flag.displays.update(DisplayTopology(version: 2, displays: [external]))
    flag.transcript.clear()
    await assertRun(flag, ["undo", "--display", "external", "--json"], status: 0)
    let flagResult = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(flag.transcript.output.utf8)) as? [String: Any])
    XCTAssertEqual(
      (flagResult["items"] as? [[String: Any]])?.first?["state"] as? String, "restored")
  }

  func testUndoPreservesConflictsUntilExplicitFlagAndEOFDoesNotWrite() async throws {
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "undo-flags", windowToken: "window")
    let original = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)

    let conflict = try await makeFixture(windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(conflict, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(conflict, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)
    let manual = Rect2D(x: 520, y: 150, width: 510, height: 420)
    await conflict.windows.replaceWindows([
      WindowSnapshot(
        reference: reference, frame: manual, role: "AXWindow", title: "Editor", isResizable: true)
    ])
    conflict.transcript.clear()
    await assertRun(conflict, ["undo", "--json"], status: 4)
    let conflictResult = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(conflict.transcript.output.utf8)) as? [String: Any])
    XCTAssertEqual(
      (conflictResult["items"] as? [[String: Any]])?.first?["state"] as? String,
      "conflict-preserved")
    let afterConflict = await conflict.windows.writeCount()
    XCTAssertEqual(afterConflict, 1)
    await assertRun(conflict, ["undo", "--confirm-conflicts", "--json"], status: 0)
    let afterConfirmation = await conflict.windows.writeCount()
    XCTAssertEqual(afterConfirmation, 2)

    let eof = try await makeFixture(windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(eof, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(eof, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)
    let fallback = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: 1_000, y: 100, width: 900, height: 700),
      scale: 2)
    await eof.displays.update(DisplayTopology(version: 2, displays: [fallback]))
    eof.transcript.clear()
    await assertRun(eof, ["undo", "--interactive"], status: 4)
    let afterEOF = await eof.windows.writeCount()
    XCTAssertEqual(afterEOF, 1)
    XCTAssertTrue(eof.transcript.error.contains("显示器编号"))
  }

  func testTopologyAndMutationLockFailuresReturnErrorsWithoutWindowWrites() async throws {
    let brokenTopology = try await makeFixture()
    await brokenTopology.displays.setFailure(true)
    await assertRun(brokenTopology, ["plan", "preview", "--layout", "halves"], status: 4)
    XCTAssertTrue(brokenTopology.transcript.error.contains("operation-failed"))

    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "lock-session", windowToken: "window")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)
    let locked = try await makeFixture(
      windows: [window], input: ["yes"], isTerminal: true,
      mutationLock: RejectingMutationLock(error: .busy))
    try await seedWorkspace(locked, displayID: "main", layoutID: "halves", reference: reference)
    await assertRun(locked, ["workspace", "apply", "--id", "dev", "--confirm"], status: 4)
    XCTAssertTrue(locked.transcript.error.contains("busy"))
    let writes = await locked.windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testPreviewAcceptsWorkspaceTargetAndReportsDisplaySpecificFailures() async throws {
    let fixture = try await makeFixture()
    try await seedWorkspace(fixture, displayID: "main", layoutID: "thirds", reference: nil)
    await assertRun(
      fixture, ["plan", "preview", "--workspace", "dev", "--json"], status: 0)
    let plan = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8)) as? [String: Any])
    XCTAssertEqual(plan["layoutID"] as? String, "thirds")
    XCTAssertEqual(plan["displayID"] as? String, "main")

    let missing = try await makeFixture()
    await assertRun(
      missing,
      ["plan", "preview", "--layout", "halves", "--display", "missing"], status: 3)
    XCTAssertTrue(missing.transcript.error.contains("显示器"))

    let unknownWorkspace = try await makeFixture()
    await assertRun(
      unknownWorkspace, ["plan", "preview", "--workspace", "missing"], status: 2)
    XCTAssertTrue(unknownWorkspace.transcript.error.contains("找不到"))
  }

  func testWorkspacePreviewReportsWindowsLeftInPlaceInTextAndJSON() async throws {
    let assignedReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "private-session-a",
      windowToken: "private-token-a")
    let excludedReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.chat", processSession: "private-session-b",
      windowToken: "private-token-b")
    let overflowReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.notes", processSession: "private-session-c",
      windowToken: "private-token-c")
    let assigned = WindowSnapshot(
      reference: assignedReference, frame: Rect2D(x: 20, y: 30, width: 500, height: 400),
      role: "AXWindow", title: "Editor", isResizable: true)
    let excluded = WindowSnapshot(
      reference: excludedReference, frame: Rect2D(x: 900, y: 30, width: 420, height: 360),
      role: "AXWindow", title: "Chat", isResizable: true)
    let layout = LayoutDefinition(
      id: "two-regions", name: "Two Regions",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: .region(RegionID("bound")), second: .region(RegionID("free"))))
    let notes = WindowSnapshot(
      reference: overflowReference, frame: Rect2D(x: 700, y: 180, width: 420, height: 360),
      role: "AXWindow", title: "Notes", isResizable: true)
    let spare = WindowSnapshot(
      reference: PaneSketchDomain.WindowRef(
        bundleIdentifier: "example.terminal", processSession: "private-session-d",
        windowToken: "private-token-d"),
      frame: Rect2D(x: 280, y: 520, width: 420, height: 320), role: "AXWindow",
      title: "Terminal", isResizable: true)
    let updatedFixture = try await makeFixture(windows: [assigned, excluded, notes, spare])
    try await updatedFixture.catalog.saveLayout(layout)
    try await updatedFixture.catalog.saveWorkspace(
      WorkspaceDefinition(
        id: "dev", name: "Developer", layoutID: layout.id, displayID: "main",
        bindings: [
          WindowBinding(
            regionID: RegionID("bound"),
            rule: WindowMatchRule(explicitReference: assignedReference))
        ],
        mode: .tiling,
        exclusionRules: [
          WindowMatchRule(bundleIdentifier: excludedReference.bundleIdentifier, isExcluded: true)
        ]))

    await assertRun(
      updatedFixture, ["plan", "preview", "--workspace", "dev", "--json"], status: 0)
    let json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(updatedFixture.transcript.output.utf8))
        as? [String: Any])
    let notices = try XCTUnwrap(json["unassignedWindows"] as? [[String: Any]])
    XCTAssertEqual(notices.count, 2)
    XCTAssertTrue(
      notices.contains {
        $0["windowLabel"] as? String == "Chat · example.chat"
          && $0["reason"] as? String == "workspace-excluded"
      })
    XCTAssertTrue(
      notices.contains {
        $0["windowLabel"] as? String == "Terminal · example.terminal"
          && $0["reason"] as? String == "no-free-region"
      })
    XCTAssertFalse(updatedFixture.transcript.output.contains("private-session"))
    XCTAssertFalse(updatedFixture.transcript.output.contains("private-token"))

    updatedFixture.transcript.clear()
    await assertRun(updatedFixture, ["plan", "preview", "--workspace", "dev"], status: 0)
    XCTAssertTrue(updatedFixture.transcript.output.contains("Chat · example.chat"))
    XCTAssertTrue(updatedFixture.transcript.output.contains("Terminal · example.terminal"))
    XCTAssertTrue(updatedFixture.transcript.output.contains("保持原位的窗口"))
    XCTAssertFalse(updatedFixture.transcript.output.contains("private-session"))
    XCTAssertFalse(updatedFixture.transcript.output.contains("private-token"))
  }

  func testInteractiveUndoSelectsAWindowAndEscapesTerminalControls() async throws {
    let originalReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "original-session",
      windowToken: "original-window")
    let bidiTitle = "Project‮cod.exe"
    let original = WindowSnapshot(
      reference: originalReference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: bidiTitle, isResizable: true)
    let fixture = try await makeFixture(windows: [original], input: ["yes", "0"], isTerminal: true)
    try await seedWorkspace(
      fixture, displayID: "main", layoutID: "halves", reference: originalReference)
    await assertRun(
      fixture, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)

    let firstReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: originalReference.bundleIdentifier, processSession: "restarted-session",
      windowToken: "window-1")
    let secondReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: originalReference.bundleIdentifier, processSession: "restarted-session",
      windowToken: "window-2")
    let first = WindowSnapshot(
      reference: firstReference, frame: Rect2D(x: 0, y: 0, width: 720, height: 900),
      role: "AXWindow", title: bidiTitle, isResizable: true)
    let second = WindowSnapshot(
      reference: secondReference, frame: Rect2D(x: 720, y: 0, width: 720, height: 900),
      role: "AXWindow", title: bidiTitle, isResizable: true)
    await fixture.windows.replaceWindows([first, second])
    fixture.transcript.clear()

    await assertRun(fixture, ["undo", "--interactive", "--json"], status: 0)
    XCTAssertTrue(fixture.transcript.error.contains("\\u{202E}"), fixture.transcript.error)
    XCTAssertFalse(fixture.transcript.error.contains("‮"))
    let result = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(fixture.transcript.output.utf8)) as? [String: Any])
    XCTAssertEqual((result["items"] as? [[String: Any]])?.first?["state"] as? String, "restored")
    let after = try await fixture.windows.readWindow(firstReference, timeout: .seconds(1))
    XCTAssertEqual(after?.frame, original.frame)
    let untouched = try await fixture.windows.readWindow(secondReference, timeout: .seconds(1))
    XCTAssertEqual(untouched?.frame, second.frame)
  }

  func testInteractiveUndoOffersRenamedTitleAfterProcessRestart() async throws {
    let originalReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "old-session",
      windowToken: "old-window")
    let original = WindowSnapshot(
      reference: originalReference, frame: Rect2D(x: 40, y: 60, width: 680, height: 510),
      role: "AXWindow", title: "Project North", isResizable: true)
    let fixture = try await makeFixture(windows: [original], input: ["yes", "0"], isTerminal: true)
    try await seedWorkspace(
      fixture, displayID: "main", layoutID: "halves", reference: originalReference)
    await assertRun(fixture, ["workspace", "apply", "--id", "dev", "--confirm"], status: 0)

    let renamed = WindowSnapshot(
      reference: .init(
        bundleIdentifier: originalReference.bundleIdentifier, processSession: "new-session",
        windowToken: "renamed-window"),
      frame: Rect2D(x: 0, y: 0, width: 720, height: 900),
      role: "AXWindow", title: "Project North — Review", isResizable: true)
    let unrelated = WindowSnapshot(
      reference: .init(
        bundleIdentifier: originalReference.bundleIdentifier, processSession: "new-session",
        windowToken: "other-window"),
      frame: Rect2D(x: 720, y: 0, width: 720, height: 900),
      role: "AXWindow", title: "Project South", isResizable: true)
    await fixture.windows.replaceWindows([renamed, unrelated])
    fixture.transcript.clear()

    await assertRun(fixture, ["undo", "--interactive", "--json"], status: 0)
    XCTAssertTrue(fixture.transcript.error.contains("Project North — Review"))
    let renamedRestored = try await fixture.windows.readWindow(
      renamed.reference, timeout: .seconds(1))
    XCTAssertEqual(renamedRestored?.frame, original.frame)
    let otherPreserved = try await fixture.windows.readWindow(
      unrelated.reference, timeout: .seconds(1))
    XCTAssertEqual(otherPreserved?.frame, unrelated.frame)
  }

  func testInteractiveUndoStopsOnIndistinguishableOrInvalidWindowChoices() async throws {
    let originalReference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "old-session", windowToken: "old-window")
    let original = WindowSnapshot(
      reference: originalReference, frame: Rect2D(x: 30, y: 40, width: 700, height: 500),
      role: "AXWindow", title: "Editor", isResizable: true)

    let indistinguishable = try await makeFixture(
      windows: [original], input: ["yes"], isTerminal: true)
    try await seedWorkspace(
      indistinguishable, displayID: "main", layoutID: "halves", reference: originalReference)
    await assertRun(
      indistinguishable,
      ["workspace", "apply", "--id", "dev", "--confirm"],
      status: 0)
    let duplicateA = WindowSnapshot(
      reference: .init(
        bundleIdentifier: originalReference.bundleIdentifier, processSession: "new-session",
        windowToken: "a"), frame: Rect2D(x: 0, y: 0, width: 720, height: 900),
      role: "AXWindow", title: "Editor", isResizable: true)
    let duplicateB = WindowSnapshot(
      reference: .init(
        bundleIdentifier: originalReference.bundleIdentifier, processSession: "new-session",
        windowToken: "b"), frame: duplicateA.frame,
      role: "AXWindow", title: "Editor", isResizable: true)
    await indistinguishable.windows.replaceWindows([duplicateA, duplicateB])
    indistinguishable.transcript.clear()
    await assertRun(
      indistinguishable, ["undo", "--interactive", "--json"], status: 4)
    XCTAssertTrue(
      indistinguishable.transcript.error.contains("无法安全区分"),
      indistinguishable.transcript.error.debugDescription)
    let indistinguishableWriteCount = await indistinguishable.windows.writeCount()
    XCTAssertEqual(indistinguishableWriteCount, 1)

    let invalid = try await makeFixture(
      windows: [original], input: ["yes", "99"], isTerminal: true)
    try await seedWorkspace(
      invalid, displayID: "main", layoutID: "halves", reference: originalReference)
    await assertRun(
      invalid, ["workspace", "apply", "--id", "dev", "--confirm"],
      status: 0)
    var distinctB = duplicateB
    distinctB.frame = Rect2D(x: 720, y: 0, width: 720, height: 900)
    await invalid.windows.replaceWindows([duplicateA, distinctB])
    invalid.transcript.clear()
    await assertRun(invalid, ["undo", "--interactive", "--json"], status: 4)
    XCTAssertTrue(
      invalid.transcript.error.contains("窗口编号"), invalid.transcript.error.debugDescription)
    let invalidWriteCount = await invalid.windows.writeCount()
    XCTAssertEqual(invalidWriteCount, 1)
  }

  private func assertRun(_ fixture: Fixture, _ arguments: [String], status: Int32) async {
    let actual = await fixture.run(arguments)
    XCTAssertEqual(actual, status, "Unexpected exit status for \(arguments)")
  }

  private func makeFixture(
    authorization: AccessibilityAuthorizationState = .granted, displays: [DisplaySnapshot]? = nil,
    windows: [WindowSnapshot] = [], input: [String] = [], isTerminal: Bool = false,
    rejectedReferences: Set<PaneSketchDomain.WindowRef> = [],
    mutationLock: any WindowMutationLockPort = UnlockedWindowMutationPort()
  ) async throws -> Fixture {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchCLITest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let catalog = LayoutWorkspaceUseCases(store: store)
    _ = try await catalog.loadCatalog()
    let windowsPort = TestWindows(
      windows: windows, authorization: authorization, rejectedReferences: rejectedReferences)
    let displayPort = TestDisplays(
      displays: displays ?? [
        DisplaySnapshot(
          id: "main", name: "Main display",
          usableFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900), scale: 2)
      ])
    let commands = WindowCommandService(
      windows: windowsPort, displays: displayPort, configuration: store,
      mutationLock: mutationLock)
    let dependencies = PaneSketchCLIDependencies(
      catalog: catalog, commands: commands, displays: displayPort,
      configuration: store, permission: windowsPort,
      transferFiles: SafeLayoutTransferFileReader())
    let transcript = Transcript(input: input)
    let cli = PaneSketchCLI(dependencies: dependencies, io: transcript.io(isTerminal: isTerminal))
    return Fixture(
      directory: directory, cli: cli, catalog: catalog, windows: windowsPort,
      displays: displayPort, transcript: transcript)
  }

  private func seedWorkspace(
    _ fixture: Fixture, displayID: String, layoutID: String,
    reference: PaneSketchDomain.WindowRef?, rule: WindowMatchRule? = nil
  ) async throws {
    let binding: [WindowBinding]
    if let reference {
      binding = [
        WindowBinding(
          regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: reference))
      ]
    } else if let rule {
      binding = [WindowBinding(regionID: RegionID("left"), rule: rule)]
    } else {
      binding = []
    }
    try await fixture.catalog.saveWorkspace(
      WorkspaceDefinition(
        id: "dev", name: "Developer", layoutID: layoutID, displayID: displayID,
        bindings: binding))
  }
}

private struct Fixture {
  var directory: URL
  var cli: PaneSketchCLI
  var catalog: LayoutWorkspaceUseCases
  var windows: TestWindows
  var displays: TestDisplays
  var transcript: Transcript

  func run(_ arguments: [String]) async -> Int32 { await cli.run(arguments) }
}

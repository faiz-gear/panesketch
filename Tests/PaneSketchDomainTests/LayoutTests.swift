import XCTest

@testable import PaneSketchDomain

private struct ReproducibleGenerator {
  private(set) var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state
  }

  mutating func integer(in range: ClosedRange<Int>) -> Int {
    let count = range.upperBound - range.lowerBound + 1
    return range.lowerBound + Int(next() % UInt64(count))
  }
}

final class LayoutTests: XCTestCase {
  func testSnapDragModifiersRequireTheirCompleteMultiKeyChord() {
    XCTAssertEqual(SnapDragModifier.controlShift.requiredFlags, [.control, .shift])
    XCTAssertTrue(SnapDragModifier.controlShift.matches([.control, .shift]))
    XCTAssertFalse(SnapDragModifier.controlShift.matches([.control, .shift, .option]))
    XCTAssertFalse(SnapDragModifier.controlShift.matches([.control, .shift, .command]))
    XCTAssertFalse(SnapDragModifier.controlShift.matches([.control]))
    XCTAssertFalse(SnapDragModifier.controlShift.matches([.shift]))
    XCTAssertFalse(SnapDragModifier.controlOption.matches([.option]))
    XCTAssertEqual(Set(SnapDragModifier.allCases).count, SnapDragModifier.allCases.count)
  }

  func testDisplaySnapshotFullFrameIsOptionalForExistingEncodedData() throws {
    let legacyData = Data(
      #"{"id":"main","name":"Main","usableFrame":{"origin":{"x":0,"y":0},"size":{"width":900,"height":600}},"scale":2}"#
        .utf8)
    let legacy = try JSONDecoder().decode(DisplaySnapshot.self, from: legacyData)
    XCTAssertNil(legacy.fullFrame)

    let fullFrame = Rect2D(x: -900, y: 0, width: 900, height: 600)
    let snapshot = DisplaySnapshot(
      id: "external", name: "External", usableFrame: fullFrame,
      fullFrame: fullFrame, scale: 1)
    let decoded = try JSONDecoder().decode(
      DisplaySnapshot.self, from: JSONEncoder().encode(snapshot))
    XCTAssertEqual(decoded, snapshot)
  }

  func testSnapSelectorPreviewsOnlyUntilConfirmAndEscCancels() throws {
    var selector = SnapSelectorMachine()
    let bounds = Rect2D(x: -1_440, y: 0, width: 1_440, height: 900)
    try selector.begin(
      displayID: "main", bounds: bounds, pointer: Point2D(x: -1_430, y: 100))
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .topLeft)
    } else {
      XCTFail("Expected a preview state")
    }
    XCTAssertEqual(selector.confirm(), .topLeft)
    XCTAssertEqual(selector.state, .idle)

    try selector.begin(
      displayID: "main", bounds: bounds, pointer: Point2D(x: -720, y: 450))
    selector.cancel()
    XCTAssertEqual(selector.state, .idle)
  }

  func testSnapSelectorSupportsKeyboardSelectionAndRejectsOutOfBoundsPointer() throws {
    var selector = SnapSelectorMachine()
    let bounds = Rect2D(x: 0, y: 0, width: 900, height: 600)
    try selector.begin(displayID: "main", bounds: bounds, pointer: Point2D(x: 450, y: 300))
    selector.moveSelection(.right)
    XCTAssertEqual(selector.confirm(), .rightHalf)

    XCTAssertThrowsError(
      try selector.begin(displayID: "main", bounds: bounds, pointer: Point2D(x: 901, y: 300))
    ) { error in
      XCTAssertEqual(error as? SnapSelectorError, .invalidPointer)
    }
    XCTAssertThrowsError(
      try selector.begin(
        displayID: "main", bounds: Rect2D(x: 0, y: 0, width: 0, height: 600),
        pointer: Point2D(x: 0, y: 0))
    ) { error in
      XCTAssertEqual(error as? SnapSelectorError, .invalidBounds)
    }
  }

  func testSnapSelectorKeyboardNavigationFollowsSpatialNeighborsAndStopsAtEdges() throws {
    var selector = SnapSelectorMachine()
    let bounds = Rect2D(x: 0, y: 0, width: 900, height: 600)
    try selector.begin(displayID: "main", bounds: bounds, pointer: Point2D(x: 10, y: 10))
    selector.moveSelection(.up)
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .topLeft)
    } else {
      XCTFail("Expected a preview state")
    }
    selector.moveSelection(.right)
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .topRight)
    } else {
      XCTFail("Expected a preview state")
    }
    selector.moveSelection(.down)
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .bottomRight)
    } else {
      XCTFail("Expected a preview state")
    }
    selector.moveSelection(.down)
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .bottomRight)
    } else {
      XCTFail("Expected a preview state")
    }
  }

  func testSnapSelectorMoveUpdatesPreviewAndInvalidMoveKeepsCurrentSelection() throws {
    var selector = SnapSelectorMachine()
    let bounds = Rect2D(x: -900, y: 100, width: 900, height: 600)
    try selector.begin(displayID: "main", bounds: bounds, pointer: Point2D(x: -890, y: 110))
    try selector.move(pointer: Point2D(x: -10, y: 590))
    if case .preview(_, _, _, let action) = selector.state {
      XCTAssertEqual(action, .bottomRight)
    } else {
      XCTFail("Expected a preview state")
    }
    XCTAssertThrowsError(try selector.move(pointer: Point2D(x: 10, y: 200)))
    if case .preview(_, _, let pointer, let action) = selector.state {
      XCTAssertEqual(pointer, Point2D(x: -10, y: 590))
      XCTAssertEqual(action, .bottomRight)
    } else {
      XCTFail("Invalid movement must retain the existing preview")
    }
    selector.cancel()
    XCTAssertEqual(selector.confirm(), nil)
  }

  func testEverySnapActionCanBePreviewedThenConfirmedOrCancelled() throws {
    let bounds = Rect2D(x: -1_440, y: 120, width: 1_440, height: 900)
    var selector = SnapSelectorMachine()
    try selector.begin(
      displayID: "external", bounds: bounds,
      pointer: Point2D(x: bounds.minX + bounds.width / 2, y: bounds.minY + bounds.height / 2))
    XCTAssertEqual(
      selector.state,
      .preview(
        displayID: "external", bounds: bounds,
        pointer: Point2D(x: bounds.minX + bounds.width / 2, y: bounds.minY + bounds.height / 2),
        action: nil))

    for action in WindowSnapAction.allCases {
      selector.choose(action)
      XCTAssertEqual(selector.confirm(), action)
      XCTAssertEqual(selector.state, .idle)
      try selector.begin(
        displayID: "external", bounds: bounds,
        pointer: Point2D(
          x: bounds.minX + bounds.width / 2, y: bounds.minY + bounds.height / 2))
    }
    selector.cancel()
    XCTAssertNil(selector.confirm())
  }

  func testWorkspaceModePolicyKeepsFloatingExplicitAndFiltersTilingAndHybrid() {
    let editor = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "com.editor", processSession: "p1", windowToken: "w1"),
      frame: Rect2D(x: 0, y: 0, width: 400, height: 300), title: "Project", isResizable: true)
    let browser = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.browser", processSession: "p2", windowToken: "w2"),
      frame: Rect2D(x: 0, y: 0, width: 400, height: 300), title: "Docs", isResizable: true)
    let panel = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.editor", processSession: "p1", windowToken: "panel"),
      frame: Rect2D(x: 0, y: 0, width: 200, height: 200), kind: .auxiliary,
      title: "Panel", isResizable: true)
    let excludedBrowser = WindowBinding(
      regionID: RegionID("browser"),
      rule: WindowMatchRule(bundleIdentifier: "com.browser", isExcluded: true))
    let editorBinding = WindowBinding(
      regionID: RegionID("editor"), rule: WindowMatchRule(bundleIdentifier: "com.editor"))
    let windows = [editor, browser, panel]
    let floatingWindows = WorkspaceModePolicy.managedWindows(
      mode: .floating, windows: windows, bindings: [editorBinding])
    XCTAssertTrue(floatingWindows.isEmpty)
    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .tiling, windows: windows, bindings: [excludedBrowser]),
      [editor])
    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .hybrid, windows: windows, bindings: [editorBinding, excludedBrowser]),
      [editor])
    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .tiling, windows: windows, bindings: [editorBinding],
        exclusionRules: [WindowMatchRule(bundleIdentifier: "com.browser")]),
      [editor])
    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .hybrid, windows: windows,
        bindings: [
          WindowBinding(
            regionID: RegionID("browser"),
            rule: WindowMatchRule(bundleIdentifier: "com.browser"))
        ], exclusionRules: [WindowMatchRule(bundleIdentifier: "com.browser")]),
      [])
  }

  func testWorkspaceWithoutExclusionRulesDecodesWithAnEmptyList() throws {
    let data = Data(
      #"{"id":"workspace","name":"Workspace","layoutID":"layout","displayID":"display","bindings":[]}"#
        .utf8)

    let workspace = try JSONDecoder().decode(WorkspaceDefinition.self, from: data)

    XCTAssertEqual(workspace.mode, .floating)
    XCTAssertEqual(workspace.exclusionRules, [])
  }

  func testLegacyExcludedBindingMigratesAwayFromItsLayoutRegion() throws {
    let legacyRule = WindowMatchRule(
      bundleIdentifier: "com.example.browser", role: "standard",
      titleEquals: "Docs", isExcluded: true)
    let legacyBinding = WindowBinding(regionID: RegionID("browser"), rule: legacyRule)
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: "layout", displayID: "display",
      bindings: [legacyBinding])

    XCTAssertEqual(workspace.bindings, [])
    XCTAssertEqual(workspace.exclusionRules, [legacyRule])

    let legacyJSON = Data(
      #"{"id":"legacy","name":"Legacy","layoutID":"layout","displayID":"display","bindings":[{"regionID":{"rawValue":"browser"},"rule":{"bundleIdentifier":"com.example.browser","role":"standard","titleEquals":"Docs","isExcluded":true}}]}"#
        .utf8)
    let decoded = try JSONDecoder().decode(WorkspaceDefinition.self, from: legacyJSON)
    XCTAssertEqual(decoded.bindings, [])
    XCTAssertEqual(decoded.exclusionRules, [legacyRule])
  }

  func testWorkspaceModeExclusionsOverridePositiveRulesAndCapabilityFiltersApply() {
    let editor = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "com.editor", processSession: "p1", windowToken: "e"),
      frame: Rect2D(x: 0, y: 0, width: 400, height: 300), title: "Project", isResizable: true)
    let browser = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "com.browser", processSession: "p2", windowToken: "b"),
      frame: Rect2D(x: 0, y: 0, width: 400, height: 300), title: "Docs", isResizable: true)
    let immovable = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "com.other", processSession: "p3", windowToken: "o"),
      frame: Rect2D(x: 0, y: 0, width: 400, height: 300), title: "Other", isResizable: false)
    let bindings = [
      WindowBinding(
        regionID: RegionID("editor"), rule: WindowMatchRule(bundleIdentifier: "com.editor")),
      WindowBinding(
        regionID: RegionID("browser"),
        rule: WindowMatchRule(bundleIdentifier: "com.browser", isExcluded: true)),
      WindowBinding(
        regionID: RegionID("exclude-editor"),
        rule: WindowMatchRule(bundleIdentifier: "com.editor", isExcluded: true)),
    ]

    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .hybrid, windows: [editor, browser, immovable], bindings: bindings),
      [])
    XCTAssertEqual(
      WorkspaceModePolicy.managedWindows(
        mode: .tiling, windows: [editor, browser, immovable], bindings: bindings),
      [immovable])
  }

  func testTilingAssignmentFillsUnboundRegionsWithNearestEligibleWindowsDeterministically() {
    let left = RegionID("left")
    let center = RegionID("center")
    let right = RegionID("right")
    let regions = [
      ResolvedRegion(id: left, frame: Rect2D(x: 0, y: 0, width: 300, height: 600)),
      ResolvedRegion(id: center, frame: Rect2D(x: 300, y: 0, width: 300, height: 600)),
      ResolvedRegion(id: right, frame: Rect2D(x: 600, y: 0, width: 300, height: 600)),
    ]
    let first = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "first"),
      frame: Rect2D(x: 0, y: 100, width: 200, height: 400), isResizable: true)
    let second = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "second"),
      frame: Rect2D(x: 350, y: 100, width: 200, height: 400), isResizable: true)
    let third = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "third"),
      frame: Rect2D(x: 650, y: 100, width: 200, height: 400), isResizable: true)
    let auxiliary = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "panel"),
      frame: Rect2D(x: 300, y: 0, width: 200, height: 300), kind: .auxiliary,
      isResizable: true)

    let assignments = TilingAssignmentPlanner.assign(
      regions: regions, windows: [third, auxiliary, first, second],
      reservedRegions: [left], reservedWindows: [first.reference])

    XCTAssertEqual(
      assignments,
      [
        TilingAssignment(regionID: center, windowReference: second.reference),
        TilingAssignment(regionID: right, windowReference: third.reference),
      ])
    XCTAssertEqual(
      TilingAssignmentPlanner.assign(
        regions: regions, windows: [second, first, third, auxiliary],
        reservedRegions: [left], reservedWindows: [first.reference]),
      assignments)
  }

  func testTilingAssignmentMinimizesTotalDistanceInsteadOfChoosingTheClosestEdgeFirst() {
    let firstRegion = RegionID("first")
    let secondRegion = RegionID("second")
    let regions = [
      ResolvedRegion(id: firstRegion, frame: Rect2D(x: -1, y: -1, width: 2, height: 2)),
      ResolvedRegion(id: secondRegion, frame: Rect2D(x: 99, y: -1, width: 2, height: 2)),
    ]
    let nearFirstRegion = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "near"),
      frame: Rect2D(x: 48, y: -1, width: 2, height: 2), isResizable: true)
    let fartherFirstButBetterGlobal = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "app", processSession: "s", windowToken: "global"),
      frame: Rect2D(x: -1, y: 50, width: 2, height: 2), isResizable: true)

    let assignments = TilingAssignmentPlanner.assign(
      regions: regions, windows: [nearFirstRegion, fartherFirstButBetterGlobal],
      reservedRegions: [], reservedWindows: [])

    XCTAssertEqual(
      assignments,
      [
        TilingAssignment(
          regionID: firstRegion, windowReference: fartherFirstButBetterGlobal.reference),
        TilingAssignment(regionID: secondRegion, windowReference: nearFirstRegion.reference),
      ])
  }

  func testTilingAssignmentPlacesFewerWindowsInTheirMinimumCostRegions() {
    let regions = [
      ResolvedRegion(id: RegionID("first"), frame: Rect2D(x: -1, y: -1, width: 2, height: 2)),
      ResolvedRegion(id: RegionID("middle"), frame: Rect2D(x: 99, y: -1, width: 2, height: 2)),
      ResolvedRegion(id: RegionID("last"), frame: Rect2D(x: 199, y: -1, width: 2, height: 2)),
    ]
    let first = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "first"),
      frame: Rect2D(x: 9, y: -1, width: 2, height: 2), isResizable: true)
    let last = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "last"),
      frame: Rect2D(x: 189, y: -1, width: 2, height: 2), isResizable: true)

    let assignments = TilingAssignmentPlanner.assign(
      regions: regions, windows: [last, first], reservedRegions: [], reservedWindows: [])

    XCTAssertEqual(
      assignments,
      [
        TilingAssignment(regionID: regions[0].id, windowReference: first.reference),
        TilingAssignment(regionID: regions[2].id, windowReference: last.reference),
      ])
  }

  func testTilingAssignmentChoosesTheGloballyBestTwoOfThreeWindows() {
    let firstRegion = RegionID("first")
    let secondRegion = RegionID("second")
    let regions = [
      ResolvedRegion(id: firstRegion, frame: Rect2D(x: -1, y: -1, width: 2, height: 2)),
      ResolvedRegion(id: secondRegion, frame: Rect2D(x: 8, y: -1, width: 2, height: 2)),
    ]
    let closestToFirst = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "first"),
      frame: Rect2D(x: 3, y: -1, width: 2, height: 2), isResizable: true)
    let closerToSecond = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "second"),
      frame: Rect2D(x: -6, y: -1, width: 2, height: 2), isResizable: true)
    let spare = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "spare"),
      frame: Rect2D(x: 49, y: -1, width: 2, height: 2), isResizable: true)

    let assignments = TilingAssignmentPlanner.assign(
      regions: regions, windows: [closestToFirst, spare, closerToSecond],
      reservedRegions: [], reservedWindows: [])

    XCTAssertEqual(
      assignments,
      [
        TilingAssignment(regionID: firstRegion, windowReference: closerToSecond.reference),
        TilingAssignment(regionID: secondRegion, windowReference: closestToFirst.reference),
      ])
  }

  func testWindowPlanDecodesLegacyPayloadWithoutUnassignedWindowNotices() throws {
    let plan = WindowPlan(
      layoutID: "legacy", displayID: "main", topologyVersion: 4,
      entries: [
        WindowPlanEntry(
          regionID: RegionID("only"), reference: nil, originalFrame: nil,
          targetFrame: Rect2D(x: 0, y: 0, width: 500, height: 700), status: .skipped,
          reasonCode: "unbound-region")
      ])
    let encoded = try JSONEncoder().encode(plan)
    var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    payload.removeValue(forKey: "unassignedWindows")
    payload.removeValue(forKey: "automaticReflowEligible")
    let legacyEncoded = try JSONSerialization.data(withJSONObject: payload)

    let decoded = try JSONDecoder().decode(WindowPlan.self, from: legacyEncoded)

    XCTAssertEqual(decoded.unassignedWindows, [])
    XCTAssertFalse(decoded.automaticReflowEligible)
    XCTAssertEqual(
      try JSONDecoder().decode(WindowPlan.self, from: JSONEncoder().encode(plan)), plan)
  }

  func testTilingAssignmentFiltersIneligibleWindowsAndUsesStructuredTieBreaking() {
    let region = ResolvedRegion(
      id: RegionID("only"), frame: Rect2D(x: -1, y: -1, width: 2, height: 2))
    func window(
      _ reference: PaneSketchDomain.WindowRef, x: Double, y: Double = 0, resizable: Bool = true,
      movable: Bool = true, visible: Bool = true, fullScreen: Bool = false
    ) -> WindowSnapshot {
      WindowSnapshot(
        reference: reference, frame: Rect2D(x: x - 1, y: y - 1, width: 2, height: 2),
        isResizable: resizable, isMovable: movable, isVisible: visible, isFullScreen: fullScreen)
    }
    let firstTie = window(
      WindowRef(bundleIdentifier: "a", processSession: "b:c", windowToken: "d"), x: -20)
    let secondTie = window(
      WindowRef(bundleIdentifier: "a:b", processSession: "c", windowToken: "d"), x: 20)
    XCTAssertEqual(firstTie.reference.description, secondTie.reference.description)
    let invalidFrame = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "nan"),
      frame: Rect2D(x: .nan, y: 0, width: 2, height: 2), isResizable: true)
    let ineligible = [
      window(
        WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "hidden"),
        x: 0, visible: false),
      window(
        WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "fixed"),
        x: 0, movable: false),
      window(
        WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "fixed-size"),
        x: 0, resizable: false),
      window(
        WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "fullscreen"),
        x: 0, fullScreen: true),
      invalidFrame,
    ]

    let forward = TilingAssignmentPlanner.assign(
      regions: [region], windows: [secondTie] + ineligible + [firstTie],
      reservedRegions: [], reservedWindows: [])
    let reverse = TilingAssignmentPlanner.assign(
      regions: [region], windows: [firstTie] + Array(ineligible.reversed()) + [secondTie],
      reservedRegions: [], reservedWindows: [])

    XCTAssertEqual(forward, reverse)
    XCTAssertEqual(
      forward, [TilingAssignment(regionID: region.id, windowReference: firstTie.reference)])
  }

  func testTilingAssignmentSkipsEveryReferenceWithConflictingSnapshots() {
    let firstRegion = ResolvedRegion(
      id: RegionID("first"), frame: Rect2D(x: -1, y: -1, width: 2, height: 2))
    let secondRegion = ResolvedRegion(
      id: RegionID("second"), frame: Rect2D(x: 99, y: -1, width: 2, height: 2))
    let repeatedReference = WindowRef(
      bundleIdentifier: "app", processSession: "s", windowToken: "ambiguous")
    let eligibleSnapshot = WindowSnapshot(
      reference: repeatedReference, frame: Rect2D(x: -1, y: -1, width: 2, height: 2),
      isResizable: true)
    let ineligibleSnapshot = WindowSnapshot(
      reference: repeatedReference, frame: Rect2D(x: 99, y: -1, width: 2, height: 2),
      isResizable: true, isVisible: false)
    let unambiguous = WindowSnapshot(
      reference: WindowRef(bundleIdentifier: "app", processSession: "s", windowToken: "safe"),
      frame: Rect2D(x: 99, y: -1, width: 2, height: 2), isResizable: true)

    let assignments = TilingAssignmentPlanner.assign(
      regions: [firstRegion, secondRegion],
      windows: [eligibleSnapshot, unambiguous, ineligibleSnapshot],
      reservedRegions: [], reservedWindows: [])

    XCTAssertEqual(
      assignments,
      [TilingAssignment(regionID: secondRegion.id, windowReference: unambiguous.reference)])
  }

  func testSplitAndMergeSelectedRegionPreserveSiblingTree() throws {
    let split = try LayoutEditing.split(
      .developerWorkspace, regionID: RegionID("editor"), newRegionID: RegionID("notes"),
      axis: .vertical, ratio: 0.4)
    XCTAssertEqual(
      split.regionIDs,
      [
        RegionID("editor"), RegionID("notes"),
        RegionID("browser"), RegionID("terminal"),
      ])
    let frames = try LayoutResolver.resolve(
      split, in: Rect2D(x: 0, y: 0, width: 1_440, height: 900))
    XCTAssertEqual(frames.first(where: { $0.id == RegionID("editor") })?.frame.height, 360)
    XCTAssertEqual(frames.first(where: { $0.id == RegionID("notes") })?.frame.height, 540)

    let merged = try LayoutEditing.merge(split, removingRegionID: RegionID("notes"))
    XCTAssertEqual(merged, .developerWorkspace)
  }

  func testNestedSplitDescriptorsAndRatioUpdatesUseStableTreePaths() throws {
    let layout = LayoutDefinition(
      id: "nested-edit", name: "Nested Edit",
      root: .split(
        axis: .horizontal, ratio: 0.6, gap: 20,
        first: .split(
          axis: .vertical, ratio: 0.4, gap: 10,
          first: .region(RegionID("upper-left")),
          second: .region(RegionID("lower-left"))),
        second: .split(
          axis: .vertical, ratio: 0.25, gap: 6,
          first: .region(RegionID("upper-right")),
          second: .split(
            axis: .horizontal, ratio: 0.5, gap: 4,
            first: .region(RegionID("lower-center")),
            second: .region(RegionID("lower-right"))))))
    let bounds = Rect2D(x: -400, y: 120, width: 1_000, height: 700)

    let descriptors = try LayoutEditing.splitDescriptors(layout, in: bounds)
    XCTAssertEqual(descriptors.map(\.path), [[], [false], [true], [true, true]])
    XCTAssertEqual(descriptors.map(\.id), ["", "0", "1", "1.1"])
    XCTAssertEqual(descriptors.map(\.axis), [.horizontal, .vertical, .vertical, .horizontal])
    XCTAssertEqual(descriptors[0].frame, bounds)
    XCTAssertEqual(
      descriptors[1].frame,
      Rect2D(x: -400, y: 120, width: 588, height: 700))
    XCTAssertEqual(
      descriptors[2].frame,
      Rect2D(x: 208, y: 120, width: 392, height: 700))
    XCTAssertEqual(
      descriptors[3].frame,
      Rect2D(x: 208, y: 120 + (700 - 6) * 0.25 + 6, width: 392, height: 700 - (700 - 6) * 0.25 - 6))

    let scale = 0.43
    for descriptor in descriptors {
      let origin = descriptor.axis == .horizontal ? bounds.minX : bounds.minY
      let scaledFrame = Rect2D(
        x: (descriptor.frame.minX - bounds.minX) * scale,
        y: (descriptor.frame.minY - bounds.minY) * scale,
        width: descriptor.frame.width * scale, height: descriptor.frame.height * scale)
      let scaledDivider = (descriptor.dividerCoordinate - origin) * scale
      XCTAssertEqual(
        try LayoutEditing.ratio(
          atCoordinate: scaledDivider, in: scaledFrame, axis: descriptor.axis,
          gap: descriptor.gap * scale),
        descriptor.ratio, accuracy: 0.000_001)
    }

    let movedLeftDivider = try LayoutEditing.updateSplitRatio(layout, at: [false], ratio: 0.5)
    XCTAssertEqual(LayoutEditing.ratio(at: [false], in: movedLeftDivider), 0.5)
    let leftRegions = try LayoutResolver.resolve(movedLeftDivider, in: bounds)
    let upperLeft = try XCTUnwrap(leftRegions.first { $0.id == RegionID("upper-left") })
    let lowerLeft = try XCTUnwrap(leftRegions.first { $0.id == RegionID("lower-left") })
    XCTAssertEqual(upperLeft.frame.height, 345, accuracy: 0.000_001)
    XCTAssertEqual(lowerLeft.frame.minY, 475, accuracy: 0.000_001)

    let movedDeepDivider = try LayoutEditing.updateSplitRatio(layout, at: [true, true], ratio: 0.7)
    XCTAssertEqual(LayoutEditing.ratio(at: [true, true], in: movedDeepDivider), 0.7)
    XCTAssertEqual(LayoutEditing.ratio(at: [false], in: movedDeepDivider), 0.4)
    XCTAssertEqual(LayoutEditing.ratio(at: [true], in: movedDeepDivider), 0.25)
    XCTAssertNil(LayoutEditing.ratio(at: [false, false], in: movedDeepDivider))

    let widenedRootGap = try LayoutEditing.updateSplitGap(layout, at: [], gap: 18)
    let rootSplit = try XCTUnwrap(
      LayoutEditing.splitDescriptors(widenedRootGap, in: bounds).first { $0.path.isEmpty })
    XCTAssertEqual(rootSplit.gap, 18)
    XCTAssertEqual(LayoutEditing.ratio(at: [false], in: widenedRootGap), 0.4)
    XCTAssertThrowsError(try LayoutEditing.updateSplitGap(layout, at: [false, true], gap: 18)) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidSplitPath)
    }
    XCTAssertThrowsError(try LayoutEditing.updateSplitGap(layout, at: [], gap: -.infinity)) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidGap))
    }
  }

  func testSplitDescriptorAndRatioUpdateRejectInvalidGeometryAndPaths() throws {
    let layout = LayoutPresets.halfAndHalf
    XCTAssertThrowsError(
      try LayoutEditing.splitDescriptors(layout, in: Rect2D(x: 0, y: 0, width: 0, height: 10)))
    XCTAssertThrowsError(try LayoutEditing.updateSplitRatio(layout, at: [false], ratio: 0.5)) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidSplitPath)
    }
    XCTAssertThrowsError(try LayoutEditing.updateSplitRatio(layout, at: [], ratio: .nan)) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidRatio))
    }
    XCTAssertThrowsError(
      try LayoutEditing.splitDescriptors(
        LayoutDefinition(
          id: "bad-gap", name: "Bad Gap",
          root: .split(
            axis: .horizontal, ratio: 0.5, gap: 500,
            first: .region(RegionID("a")), second: .region(RegionID("b")))),
        in: Rect2D(x: 10, y: -5, width: 500, height: 300))
    ) {
      XCTAssertEqual($0 as? LayoutError, .invalidGap)
    }
    for invalidGap in [-1.0, .nan, .infinity] {
      let layoutWithInvalidGap = LayoutDefinition(
        id: "invalid-gap-\(invalidGap)", name: "Invalid Gap",
        root: .split(
          axis: .horizontal, ratio: 0.5, gap: invalidGap,
          first: .region(RegionID("a")), second: .region(RegionID("b"))))
      XCTAssertThrowsError(
        try LayoutEditing.splitDescriptors(
          layoutWithInvalidGap, in: Rect2D(x: 0, y: 0, width: 600, height: 400))
      ) {
        XCTAssertEqual($0 as? LayoutError, .invalidGap)
      }
    }
    let invalidRatio = LayoutDefinition(
      id: "invalid-ratio", name: "Invalid Ratio",
      root: .split(
        axis: .horizontal, ratio: .nan, gap: 0,
        first: .region(RegionID("a")), second: .region(RegionID("b"))))
    XCTAssertThrowsError(
      try LayoutEditing.splitDescriptors(
        invalidRatio, in: Rect2D(x: 0, y: 0, width: 600, height: 400))
    ) {
      XCTAssertEqual($0 as? LayoutError, .invalidRatio)
    }

    var nextRegion = 0
    func balancedTree(depth: Int) -> LayoutNode {
      guard depth > 0 else {
        defer { nextRegion += 1 }
        return .region(RegionID("region-\(nextRegion)"))
      }
      return .split(
        axis: depth.isMultiple(of: 2) ? .horizontal : .vertical,
        ratio: 0.5, gap: 0,
        first: balancedTree(depth: depth - 1), second: balancedTree(depth: depth - 1))
    }
    let tooManyNodes = LayoutDefinition(
      id: "too-many-nodes", name: "Too Many Nodes", root: balancedTree(depth: 8))
    XCTAssertThrowsError(
      try LayoutEditing.splitDescriptors(
        tooManyNodes, in: Rect2D(x: 0, y: 0, width: 1_440, height: 900))
    ) {
      XCTAssertEqual($0 as? LayoutError, .excessiveComplexity)
    }
  }

  func testSplitGapEditValidatesAgainstExplicitDisplayBounds() throws {
    let bounds = Rect2D(x: -1_920, y: 0, width: 3_840, height: 2_160)
    let layout = LayoutDefinition(
      id: "wide-display-nested-gap", name: "Wide display nested gap",
      root: .split(
        axis: .horizontal, ratio: 0.05, gap: 0,
        first: .split(
          axis: .horizontal, ratio: 0.5, gap: 0,
          first: .region(RegionID("nested-left")),
          second: .region(RegionID("nested-right"))),
        second: .region(RegionID("wide-right"))))

    XCTAssertThrowsError(try LayoutEditing.updateSplitGap(layout, at: [false], gap: 80)) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidGap))
    }

    let edited = try LayoutEditing.updateSplitGap(layout, at: [false], gap: 80, in: bounds)
    let descriptor = try XCTUnwrap(
      LayoutEditing.splitDescriptors(edited, in: bounds).first { $0.path == [false] })
    XCTAssertEqual(descriptor.frame.width, 192, accuracy: 0.000_001)
    XCTAssertEqual(descriptor.gap, 80)
    XCTAssertNoThrow(try LayoutResolver.resolve(edited, in: bounds))
  }

  func testPointerCoordinateMapsToHorizontalAndVerticalSplitRatios() throws {
    let horizontalFrame = Rect2D(x: -400, y: 80, width: 600, height: 300)
    let horizontalDivider = horizontalFrame.minX + (horizontalFrame.width - 20) * 0.65 + 10
    XCTAssertEqual(
      try LayoutEditing.ratio(
        atCoordinate: horizontalDivider, in: horizontalFrame, axis: .horizontal, gap: 20),
      0.65, accuracy: 0.000_001)

    let verticalFrame = Rect2D(x: 200, y: -300, width: 480, height: 900)
    let verticalDivider = verticalFrame.minY + (verticalFrame.height - 6) * 0.25 + 3
    XCTAssertEqual(
      try LayoutEditing.ratio(
        atCoordinate: verticalDivider, in: verticalFrame, axis: .vertical, gap: 6),
      0.25, accuracy: 0.000_001)
    XCTAssertThrowsError(
      try LayoutEditing.ratio(
        atCoordinate: .infinity, in: verticalFrame, axis: .vertical, gap: 6)
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidBounds))
    }
    for gap in [-1.0, .nan, .infinity] {
      XCTAssertThrowsError(
        try LayoutEditing.ratio(
          atCoordinate: 20, in: horizontalFrame, axis: .horizontal, gap: gap)
      ) {
        XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidGap))
      }
    }
    XCTAssertThrowsError(
      try LayoutEditing.ratio(
        atCoordinate: 10, in: Rect2D(x: 0, y: 0, width: 10, height: 20),
        axis: .horizontal, gap: 10)
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidLayout(.invalidGap))
    }
  }

  func testSplitPathLookupAndStructureValidationAreBounded() throws {
    let layout = LayoutDefinition.developerWorkspace
    XCTAssertNoThrow(try LayoutResolver.validateStructure(layout))
    XCTAssertEqual(LayoutEditing.deepestSplitPath(layout, containing: RegionID("editor")), [])
    XCTAssertEqual(
      LayoutEditing.deepestSplitPath(layout, containing: RegionID("terminal")), [true])
    XCTAssertNil(LayoutEditing.deepestSplitPath(layout, containing: RegionID("missing")))
    XCTAssertEqual(LayoutEditing.ratio(at: [true, true], in: layout), nil)
    XCTAssertNil(LayoutEditing.ratio(at: [false, false], in: layout))

    let duplicate = LayoutDefinition(
      id: "duplicate", name: "Duplicate",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: .region(RegionID("same")), second: .region(RegionID("same"))))
    XCTAssertThrowsError(try LayoutResolver.validateStructure(duplicate)) {
      XCTAssertEqual($0 as? LayoutError, .duplicateRegion(RegionID("same")))
    }
    XCTAssertNil(LayoutEditing.deepestSplitPath(duplicate, containing: RegionID("same")))

    var root: LayoutNode = .region(RegionID("leaf"))
    for index in 0..<LayoutResolver.maximumDepth + 2 {
      root = .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: root, second: .region(RegionID("leaf-\(index)")))
    }
    let overDepth = LayoutDefinition(id: "deep-edit", name: "Deep Edit", root: root)
    XCTAssertThrowsError(try LayoutResolver.validateStructure(overDepth)) {
      XCTAssertEqual($0 as? LayoutError, .excessiveComplexity)
    }
    XCTAssertNil(LayoutEditing.deepestSplitPath(overDepth, containing: RegionID("leaf")))
    XCTAssertLessThanOrEqual(overDepth.regionIDs.count, LayoutResolver.maximumNodeCount)
  }

  func testMergeRecursesIntoSecondSubtreeAndRatioUpdateRejectsLeafPath() throws {
    let merged = try LayoutEditing.merge(LayoutPresets.thirds, removingRegionID: RegionID("center"))
    XCTAssertEqual(merged.regionIDs, [RegionID("left"), RegionID("right")])
    XCTAssertThrowsError(
      try LayoutEditing.updateSplitRatio(LayoutPresets.thirds, at: [false, false], ratio: 0.7)
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .invalidSplitPath)
    }
  }

  func testLayoutEditRejectsMissingDuplicateAndUnmergeableRegions() throws {
    XCTAssertThrowsError(
      try LayoutEditing.split(
        LayoutPresets.halfAndHalf, regionID: RegionID("missing"),
        newRegionID: RegionID("new"), axis: .horizontal)
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .regionNotFound(RegionID("missing")))
    }
    XCTAssertThrowsError(
      try LayoutEditing.split(
        LayoutPresets.halfAndHalf, regionID: RegionID("left"),
        newRegionID: RegionID("right"), axis: .vertical)
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .duplicateRegion(RegionID("right")))
    }
    XCTAssertThrowsError(
      try LayoutEditing.merge(
        LayoutDefinition(id: "single", name: "Single", root: .region(RegionID("one"))),
        removingRegionID: RegionID("one"))
    ) {
      XCTAssertEqual($0 as? LayoutEditError, .regionCannotBeMerged(RegionID("one")))
    }
  }

  func testFixedDeveloperLayoutAndTranslatedOrigin() throws {
    let regions = try LayoutResolver.resolve(
      .developerWorkspace,
      in: Rect2D(x: 0, y: 0, width: 1_440, height: 900)
    )
    XCTAssertEqual(
      regions.first(where: { $0.id.rawValue == "editor" })?.frame,
      Rect2D(x: 0, y: 0, width: 864, height: 900))
    XCTAssertEqual(
      regions.first(where: { $0.id.rawValue == "browser" })?.frame,
      Rect2D(x: 864, y: 0, width: 576, height: 450))
    XCTAssertEqual(
      regions.first(where: { $0.id.rawValue == "terminal" })?.frame,
      Rect2D(x: 864, y: 450, width: 576, height: 450))

    let shifted = try LayoutResolver.resolve(
      .developerWorkspace,
      in: Rect2D(x: -1_440, y: 120, width: 1_440, height: 900)
    )
    XCTAssertEqual(
      shifted.first(where: { $0.id.rawValue == "terminal" })?.frame,
      Rect2D(x: -576, y: 570, width: 576, height: 450))
  }

  func testRegionIdentifiersFollowPresetTreeOrder() {
    XCTAssertEqual(
      LayoutPresets.halfAndHalf.regionIDs, [RegionID("left"), RegionID("right")])
    XCTAssertEqual(
      LayoutPresets.thirds.regionIDs,
      [RegionID("left"), RegionID("center"), RegionID("right")])
  }

  func testGeometryContainmentValidationAndInsets() {
    let bounds = Rect2D(x: 10, y: -4, width: 20, height: 12)
    XCTAssertTrue(bounds.contains(Point2D(x: 10, y: -4)))
    XCTAssertTrue(bounds.contains(Point2D(x: 30, y: 8)))
    XCTAssertTrue(bounds.contains(Point2D(x: 30.5, y: 8.5), tolerance: 1))
    XCTAssertFalse(bounds.contains(Point2D(x: 31.1, y: 8.5), tolerance: 1))
    XCTAssertTrue(bounds.approximatelyEquals(bounds, tolerance: 0))
    XCTAssertFalse(bounds.approximatelyEquals(Rect2D(x: 10, y: -4, width: 21, height: 12)))
    XCTAssertTrue(Size2D(width: 0, height: 1).isFiniteAndNonnegative)
    XCTAssertFalse(Size2D(width: -1, height: 1).isFiniteAndNonnegative)
    XCTAssertFalse(Size2D(width: .infinity, height: 1).isFiniteAndNonnegative)
    XCTAssertEqual(Insets2D(top: 1, right: 2, bottom: 3, left: 4).left, 4)
    XCTAssertEqual(Insets2D().top, 0)
  }

  func testInvalidCoordinateTransformInputsFailDeterministically() {
    let invalidDisplay = DisplayCoordinateTransform(
      cocoaScreenFrame: Rect2D(x: 0, y: 0, width: 0, height: 900),
      paneTopLeftOrigin: Point2D(x: 0, y: 0))
    XCTAssertThrowsError(
      try invalidDisplay.toPaneCoordinates(Rect2D(x: 0, y: 0, width: 20, height: 20)))
    let validDisplay = DisplayCoordinateTransform(
      cocoaScreenFrame: Rect2D(x: 0, y: 0, width: 100, height: 100),
      paneTopLeftOrigin: Point2D(x: 0, y: 0))
    XCTAssertThrowsError(
      try validDisplay.toCocoaCoordinates(
        Rect2D(x: 0, y: 0, width: .nan, height: 20)))
    XCTAssertThrowsError(
      try AppKitToAccessibilityTransform(primaryCocoaTopY: .infinity)
        .toAccessibilityCoordinates(Rect2D(x: 0, y: 0, width: 10, height: 10)))
    XCTAssertThrowsError(
      try AppKitToAccessibilityTransform(primaryCocoaTopY: 100)
        .toAppKitCoordinates(Rect2D(x: 0, y: 0, width: -1, height: 10)))
  }

  func testResolverRejectsInvalidBoundsAndMinimumSizes() {
    XCTAssertThrowsError(
      try LayoutResolver.resolve(
        LayoutPresets.halfAndHalf, in: Rect2D(x: 0, y: 0, width: .nan, height: 10)))
    XCTAssertThrowsError(
      try LayoutResolver.resolve(
        LayoutPresets.halfAndHalf, in: Rect2D(x: 0, y: 0, width: 10, height: 10),
        minimumSizes: [RegionID("left"): Size2D(width: -.infinity, height: 1)]))
  }

  func testNonIntegralSplitPreservesExactOuterBounds() throws {
    let regions = try LayoutResolver.resolve(
      LayoutPresets.halfAndHalf,
      in: Rect2D(x: -22, y: 3, width: 1_441, height: 811)
    )
    XCTAssertEqual(regions.count, 2)
    XCTAssertEqual(regions[0].frame.minX, -22)
    XCTAssertEqual(regions[0].frame.width, 720.5, accuracy: 0.000_000_1)
    XCTAssertEqual(regions[1].frame.minX, 698.5, accuracy: 0.000_000_1)
    XCTAssertEqual(regions[1].frame.width, 720.5, accuracy: 0.000_000_1)
    XCTAssertEqual(regions[1].frame.maxX, 1_419, accuracy: 0.000_000_1)
    XCTAssertEqual(regions[0].frame.width + regions[1].frame.width, 1_441, accuracy: 0.000_000_1)
    XCTAssertEqual(regions[0].frame.maxX, regions[1].frame.minX, accuracy: 0.000_000_1)
  }

  func testGapAndMinimumConstraints() throws {
    let layout = LayoutDefinition(
      id: "gap",
      name: "Gap",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 12, first: .region(RegionID("a")),
        second: .region(RegionID("b")))
    )
    let result = try LayoutResolver.resolve(
      layout, in: Rect2D(x: 0, y: 0, width: 1_000, height: 700))
    XCTAssertEqual(result[0].frame.width, 494)
    XCTAssertEqual(result[1].frame.minX, 506)
    XCTAssertThrowsError(
      try LayoutResolver.resolve(
        layout, in: Rect2D(x: 0, y: 0, width: 1_000, height: 700),
        minimumSizes: [RegionID("a"): Size2D(width: 495, height: 1)]))
  }

  func testInvalidRatioGapDuplicateAndUnknownMinimumAreRejected() {
    let bounds = Rect2D(x: 0, y: 0, width: 500, height: 500)
    let invalidRatio = LayoutDefinition(
      id: "bad", name: "Bad",
      root: .split(
        axis: .horizontal, ratio: 1, gap: 0, first: .region(RegionID("a")),
        second: .region(RegionID("b"))))
    XCTAssertThrowsError(try LayoutResolver.resolve(invalidRatio, in: bounds))
    let invalidGap = LayoutDefinition(
      id: "bad-gap", name: "Bad",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 500, first: .region(RegionID("a")),
        second: .region(RegionID("b"))))
    XCTAssertThrowsError(try LayoutResolver.resolve(invalidGap, in: bounds))
    let duplicate = LayoutDefinition(
      id: "dupe", name: "Duplicate",
      root: .split(
        axis: .vertical, ratio: 0.5, gap: 0, first: .region(RegionID("same")),
        second: .region(RegionID("same"))))
    XCTAssertThrowsError(try LayoutResolver.resolve(duplicate, in: bounds))
    XCTAssertThrowsError(
      try LayoutResolver.resolve(
        LayoutPresets.halfAndHalf, in: bounds,
        minimumSizes: [RegionID("missing"): Size2D(width: 1, height: 1)]))
  }

  func testCoordinateTransformRoundTripsAndSupportsNegativeOrigins() throws {
    let transform = DisplayCoordinateTransform(
      cocoaScreenFrame: Rect2D(x: -1_440, y: 0, width: 1_440, height: 900),
      paneTopLeftOrigin: Point2D(x: -1_440, y: 120)
    )
    let cocoa = Rect2D(x: -576, y: 0, width: 576, height: 450)
    let pane = try transform.toPaneCoordinates(cocoa)
    XCTAssertEqual(pane, Rect2D(x: -576, y: 570, width: 576, height: 450))
    XCTAssertEqual(try transform.toCocoaCoordinates(pane), cocoa)
  }

  func testAppKitDisplayFrameConvertsOnceToAXTopLeftSpace() throws {
    let transform = AppKitToAccessibilityTransform(primaryCocoaTopY: 900)
    let visibleCocoaFrame = Rect2D(x: 0, y: 0, width: 1_440, height: 875)
    let visibleAXFrame = try transform.toAccessibilityCoordinates(visibleCocoaFrame)
    XCTAssertEqual(visibleAXFrame, Rect2D(x: 0, y: 25, width: 1_440, height: 875))

    let windowCocoaFrame = Rect2D(x: 200, y: 200, width: 600, height: 400)
    let windowAXFrame = try transform.toAccessibilityCoordinates(windowCocoaFrame)
    XCTAssertEqual(windowAXFrame, Rect2D(x: 200, y: 300, width: 600, height: 400))
    XCTAssertEqual(try transform.toAppKitCoordinates(windowAXFrame), windowCocoaFrame)
  }

  func testWindowMatcherHandlesExclusionMissingAndUnconstrainedRules() {
    let window = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "example.app", processSession: "session", windowToken: "window"),
      frame: Rect2D(x: 0, y: 0, width: 100, height: 80), role: "standard",
      title: "Editor", isResizable: true)
    XCTAssertFalse(WindowMatchRule(isExcluded: true).matches(window))
    XCTAssertEqual(
      WindowMatcher.match(WindowMatchRule(isExcluded: true), among: [window]), .excluded)
    XCTAssertEqual(WindowMatcher.match(WindowMatchRule(), among: [window]), .notFound)
    XCTAssertEqual(
      WindowMatcher.match(
        WindowMatchRule(bundleIdentifier: "missing.app"), among: [window]), .notFound)
    XCTAssertFalse(
      WindowMatchRule(bundleIdentifier: "example.app", isExcluded: true).matches(window))
    let secondWindow = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "example.app", processSession: "session", windowToken: "window-2"),
      frame: Rect2D(x: 120, y: 0, width: 100, height: 80), role: "standard",
      title: "Second Editor", isResizable: true)
    XCTAssertEqual(
      WindowMatcher.match(
        WindowMatchRule(bundleIdentifier: "example.app"), among: [window, secondWindow]),
      .needsSelection([window.reference, secondWindow.reference]))
    XCTAssertTrue(window.isMovable)
    XCTAssertTrue(window.isVisible)
    XCTAssertFalse(window.isFullScreen)
  }

  func testExactTitleRuleCanPersistUniqueWindowsAndKeepsDuplicateTitlesAmbiguous() {
    let firstReference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "first-session", windowToken: "one")
    let secondReference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "second-session", windowToken: "two")
    let first = WindowSnapshot(
      reference: firstReference, frame: Rect2D(x: 0, y: 0, width: 500, height: 400),
      role: "standard", title: "Project Alpha", isResizable: true)
    let second = WindowSnapshot(
      reference: secondReference, frame: Rect2D(x: 500, y: 0, width: 500, height: 400),
      role: "standard", title: "Project Beta", isResizable: true)

    XCTAssertEqual(
      WindowMatcher.match(
        WindowMatchRule(bundleIdentifier: "example.editor", titleEquals: "Project Alpha"),
        among: [first, second]), .selected(firstReference))
    let duplicateTitle = WindowSnapshot(
      reference: secondReference, frame: second.frame, role: "standard", title: first.title,
      isResizable: true)
    XCTAssertEqual(
      WindowMatcher.match(
        WindowMatchRule(bundleIdentifier: "example.editor", titleEquals: "Project Alpha"),
        among: [first, duplicateTitle]), .needsSelection([firstReference, secondReference]))
  }

  func testExternalPreviewURLParserAcceptsOnlyKnownActionsAndSafeIDs() throws {
    XCTAssertEqual(
      try PaneSketchExternalCommandParser.parse(
        XCTUnwrap(URL(string: "panesketch://preview/layout/developer-60-20-20"))),
      .previewLayout("developer-60-20-20"))
    XCTAssertEqual(
      try PaneSketchExternalCommandParser.parse(
        XCTUnwrap(URL(string: "panesketch://preview/workspace/editor-work_1"))),
      .previewWorkspace("editor-work_1"))

    let rejectedURLs = [
      "panesketch://apply/workspace/editor-work",
      "panesketch://preview/script/anything",
      "panesketch://preview/layout/editor-work?confirm=true",
      "panesketch://preview/layout/editor-work#apply",
      "panesketch://user@preview/layout/editor-work",
      "panesketch://preview//layout/editor-work",
      "panesketch://preview/layout//editor-work",
      "panesketch://preview/layout/editor-work/",
      "https://preview/layout/editor-work",
    ]
    for value in rejectedURLs {
      XCTAssertThrowsError(
        try PaneSketchExternalCommandParser.parse(XCTUnwrap(URL(string: value))), value)
    }
  }

  func testExternalPreviewCommandsBuildOnlyRoundTrippingSafeURLs() throws {
    let layout = PaneSketchExternalCommand.previewLayout("developer-60-20-20")
    let workspace = PaneSketchExternalCommand.previewWorkspace("editor-work_1")
    let international = PaneSketchExternalCommand.previewLayout("面板布局 / 开发")
    let layoutURL = try XCTUnwrap(layout.previewURL)
    let workspaceURL = try XCTUnwrap(workspace.previewURL)
    let internationalURL = try XCTUnwrap(international.previewURL)

    XCTAssertEqual(try PaneSketchExternalCommandParser.parse(layoutURL), layout)
    XCTAssertEqual(try PaneSketchExternalCommandParser.parse(workspaceURL), workspace)
    XCTAssertEqual(try PaneSketchExternalCommandParser.parse(internationalURL), international)
    XCTAssertNil(PaneSketchExternalCommand.previewLayout("hidden\u{202E}name").previewURL)
    XCTAssertNil(PaneSketchExternalCommand.previewLayout("../outside").previewURL)
    XCTAssertThrowsError(
      try PaneSketchExternalCommandParser.parse(
        XCTUnwrap(URL(string: "panesketch://preview/layout/%2E%2E%2Foutside"))))
  }

  func testRecursiveLayoutEditsRejectOversizedTreesBeforeTraversal() {
    var root: LayoutNode = .region(RegionID("deep-0"))
    for index in 1...80 {
      root = .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: root,
        second: .region(RegionID("deep-\(index)")))
    }
    let oversized = LayoutDefinition(id: "oversized-edit", name: "Oversized", root: root)
    let expected = LayoutEditError.invalidLayout(.excessiveComplexity)

    XCTAssertThrowsError(
      try LayoutEditing.updateSplitRatio(
        oversized, at: Array(repeating: false, count: 80), ratio: 0.6)
    ) { XCTAssertEqual($0 as? LayoutEditError, expected) }
    XCTAssertThrowsError(
      try LayoutEditing.split(
        oversized, regionID: RegionID("deep-80"), newRegionID: RegionID("extra"),
        axis: .vertical)
    ) { XCTAssertEqual($0 as? LayoutEditError, expected) }
    XCTAssertThrowsError(
      try LayoutEditing.merge(oversized, removingRegionID: RegionID("deep-80"))
    ) { XCTAssertEqual($0 as? LayoutEditError, expected) }
  }

  func testWindowMatcherExcludesAuxiliaryWindowSubroles() {
    let panel = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "example.app", processSession: "session", windowToken: "panel"),
      frame: Rect2D(x: 0, y: 0, width: 320, height: 180), role: "AXWindow",
      kind: .auxiliary, title: "Inspector", isResizable: true)
    XCTAssertFalse(panel.isStandardWindow)
    XCTAssertEqual(
      WindowMatcher.match(WindowMatchRule(bundleIdentifier: "example.app"), among: [panel]),
      .notFound)
  }

  func testPropertyInvariantsForOneThousandSeededNestedLayouts() throws {
    let seed: UInt64 = 0x5041_4E45_534B_4554
    let sampleCount = 1_000
    var generator = ReproducibleGenerator(seed: seed)
    for iteration in 0..<sampleCount {
      var regionIndex = 0
      func makeNode(depth: Int, generator: inout ReproducibleGenerator) -> LayoutNode {
        if depth == 0 {
          defer { regionIndex += 1 }
          return .region(RegionID("region-\(regionIndex)"))
        }
        let axis: SplitAxis = generator.next().isMultiple(of: 2) ? .horizontal : .vertical
        let ratio = Double(generator.integer(in: 3_000...7_000)) / 10_000
        let gap = Double(generator.integer(in: 0...4))
        let first = makeNode(depth: depth - 1, generator: &generator)
        let second = makeNode(depth: depth - 1, generator: &generator)
        return .split(
          axis: axis, ratio: ratio, gap: gap,
          first: first, second: second)
      }
      let depth = generator.integer(in: 1...3)
      let root = makeNode(depth: depth, generator: &generator)
      let width = Double(generator.integer(in: 800...2_600))
      let height = Double(generator.integer(in: 600...1_800))
      let bounds = Rect2D(
        x: Double(generator.integer(in: -5_000...5_000)),
        y: Double(generator.integer(in: -5_000...5_000)), width: width, height: height)
      let layout = LayoutDefinition(id: "property-\(iteration)", name: "Property", root: root)
      let encoded = try JSONEncoder().encode(layout)
      let sample = String(decoding: encoded, as: UTF8.self)
      let context = "seed=\(seed) iteration=\(iteration) bounds=\(bounds) layout=\(sample)"
      let regions = try LayoutResolver.resolve(layout, in: bounds)
      XCTAssertEqual(regions.count, 1 << depth, context)
      XCTAssertEqual(try LayoutResolver.resolve(layout, in: bounds), regions, context)
      XCTAssertEqual(Set(regions.map(\.id)).count, regions.count, context)
      for region in regions {
        XCTAssertGreaterThanOrEqual(region.frame.minX, bounds.minX - 0.000_001, context)
        XCTAssertGreaterThanOrEqual(region.frame.minY, bounds.minY - 0.000_001, context)
        XCTAssertLessThanOrEqual(region.frame.maxX, bounds.maxX + 0.000_001, context)
        XCTAssertLessThanOrEqual(region.frame.maxY, bounds.maxY + 0.000_001, context)
      }
      for firstIndex in regions.indices {
        for secondIndex in regions.indices where secondIndex > firstIndex {
          let first = regions[firstIndex].frame
          let second = regions[secondIndex].frame
          let overlapWidth = min(first.maxX, second.maxX) - max(first.minX, second.minX)
          let overlapHeight = min(first.maxY, second.maxY) - max(first.minY, second.minY)
          XCTAssertFalse(overlapWidth > 0.000_001 && overlapHeight > 0.000_001, context)
        }
      }
      let actualArea = regions.reduce(0.0) { $0 + $1.frame.width * $1.frame.height }
      let expectedGapArea = propertyGapArea(layout.root, in: bounds)
      XCTAssertEqual(
        actualArea + expectedGapArea, bounds.width * bounds.height,
        accuracy: max(0.000_001, bounds.width * bounds.height * 1e-10), context)
      XCTAssertEqual(
        try JSONDecoder().decode(LayoutDefinition.self, from: encoded), layout, context)

      let selected = regions[generator.integer(in: 0...(regions.count - 1))].id
      let inserted = RegionID("inserted-\(iteration)")
      let split = try LayoutEditing.split(
        layout, regionID: selected, newRegionID: inserted,
        axis: generator.next().isMultiple(of: 2) ? .horizontal : .vertical,
        ratio: Double(generator.integer(in: 4_000...6_000)) / 10_000,
        gap: Double(generator.integer(in: 0...4)))
      XCTAssertEqual(
        try LayoutEditing.merge(split, removingRegionID: inserted), layout, context)
    }
    print(
      "PANESKETCH_PROPERTY name=testPropertyInvariantsForOneThousandSeededNestedLayouts samples=\(sampleCount) seed=0x\(String(seed, radix: 16).uppercased())"
    )
  }

  func testOneThousandSeededDisplayCoordinateTransformsRoundTrip() throws {
    let seed: UInt64 = 0x5343_5245_454E_5631
    let sampleCount = 1_000
    var generator = ReproducibleGenerator(seed: seed)
    for iteration in 0..<sampleCount {
      let screenWidth = generator.integer(in: 800...4_000)
      let screenHeight = generator.integer(in: 600...3_000)
      let screen = Rect2D(
        x: Double(generator.integer(in: -8_000...8_000)),
        y: Double(generator.integer(in: -8_000...8_000)),
        width: Double(screenWidth), height: Double(screenHeight))
      let left = generator.integer(in: 0...(screenWidth - 1))
      let bottom = generator.integer(in: 0...(screenHeight - 1))
      let cocoaFrame = Rect2D(
        x: screen.minX + Double(left), y: screen.minY + Double(bottom),
        width: Double(generator.integer(in: 1...(screenWidth - left))),
        height: Double(generator.integer(in: 1...(screenHeight - bottom))))
      let paneOrigin = Point2D(
        x: Double(generator.integer(in: -8_000...8_000)),
        y: Double(generator.integer(in: -8_000...8_000)))
      let transform = DisplayCoordinateTransform(
        cocoaScreenFrame: screen, paneTopLeftOrigin: paneOrigin)
      let paneFrame = try transform.toPaneCoordinates(cocoaFrame)
      let roundTrip = try transform.toCocoaCoordinates(paneFrame)
      let context = "seed=\(seed) iteration=\(iteration) screen=\(screen) frame=\(cocoaFrame)"
      XCTAssertTrue(roundTrip.approximatelyEquals(cocoaFrame, tolerance: 0.000_001), context)

      let primaryTop = Double(generator.integer(in: -8_000...8_000))
      let globalTransform = AppKitToAccessibilityTransform(primaryCocoaTopY: primaryTop)
      let accessibilityFrame = try globalTransform.toAccessibilityCoordinates(cocoaFrame)
      XCTAssertTrue(
        try globalTransform.toAppKitCoordinates(accessibilityFrame)
          .approximatelyEquals(cocoaFrame, tolerance: 0.000_001), context)
    }
    print(
      "PANESKETCH_PROPERTY name=testOneThousandSeededDisplayCoordinateTransformsRoundTrip samples=\(sampleCount) seed=0x\(String(seed, radix: 16).uppercased())"
    )
  }

  private func propertyGapArea(_ node: LayoutNode, in frame: Rect2D) -> Double {
    guard case .split(let axis, let ratio, let gap, let first, let second) = node else { return 0 }
    let extent = axis == .horizontal ? frame.width : frame.height
    let usable = extent - gap
    let firstExtent = usable * ratio
    let secondExtent = usable - firstExtent
    let firstFrame: Rect2D
    let secondFrame: Rect2D
    if axis == .horizontal {
      firstFrame = Rect2D(
        x: frame.minX, y: frame.minY, width: firstExtent, height: frame.height)
      secondFrame = Rect2D(
        x: frame.minX + firstExtent + gap, y: frame.minY, width: secondExtent,
        height: frame.height)
    } else {
      firstFrame = Rect2D(
        x: frame.minX, y: frame.minY, width: frame.width, height: firstExtent)
      secondFrame = Rect2D(
        x: frame.minX, y: frame.minY + firstExtent + gap, width: frame.width,
        height: secondExtent)
    }
    let gapArea = gap * (axis == .horizontal ? frame.height : frame.width)
    return gapArea + propertyGapArea(first, in: firstFrame)
      + propertyGapArea(second, in: secondFrame)
  }

  func testSnapActionsUseAvailableGlobalDisplayBoundsAndNeverEnterFullScreen() throws {
    let bounds = Rect2D(x: -1_440, y: 120, width: 1_440, height: 900)
    XCTAssertEqual(
      try WindowSnapAction.leftHalf.target(in: bounds),
      Rect2D(x: -1_440, y: 120, width: 720, height: 900))
    XCTAssertEqual(
      try WindowSnapAction.bottomRight.target(in: bounds),
      Rect2D(x: -720, y: 570, width: 720, height: 450))
    XCTAssertEqual(
      try WindowSnapAction.centerThird.target(in: bounds),
      Rect2D(x: -960, y: 120, width: 480, height: 900))
    XCTAssertEqual(
      try WindowSnapAction.bottomThird.target(in: bounds),
      Rect2D(x: -1_440, y: 720, width: 1_440, height: 300))
    XCTAssertEqual(try WindowSnapAction.fillAvailable.target(in: bounds), bounds)
    let centered = try WindowSnapAction.center.target(in: bounds)
    XCTAssertEqual(centered.width, 864)
    XCTAssertEqual(centered.height, 630)
    XCTAssertEqual(centered.minX, -1_152)
    XCTAssertEqual(centered.minY, 255)
    XCTAssertThrowsError(
      try WindowSnapAction.leftHalf.target(in: Rect2D(x: 0, y: 0, width: 0, height: 700)))
  }
}

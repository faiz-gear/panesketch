import PaneSketchApplication
import PaneSketchDomain
import XCTest

typealias DomainWindowRef = PaneSketchDomain.WindowRef

private enum StubError: Error, Sendable { case rejected }

private actor StubWriteBarrier {
  private var writeStarted = false
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  private var startWaiters: [CheckedContinuation<Void, Never>] = []

  func pause() async {
    writeStarted = true
    for waiter in startWaiters { waiter.resume() }
    startWaiters.removeAll()
    await withCheckedContinuation { continuation in
      releaseContinuation = continuation
    }
  }

  func waitUntilStarted() async {
    if writeStarted { return }
    await withCheckedContinuation { continuation in
      startWaiters.append(continuation)
    }
  }

  func release() {
    let continuation = releaseContinuation
    releaseContinuation = nil
    continuation?.resume()
  }
}

private actor StubWindows: WindowAccessPort {
  private var state: [DomainWindowRef: WindowSnapshot]
  private var rejected: Set<DomainWindowRef>
  private var partialWriteFailures: Set<DomainWindowRef>
  private var rejectedWriteCalls: Set<Int> = []
  private var writeCallCount = 0
  private var readCallCount = 0
  private var listCallCount = 0
  private var failedReadCalls: Set<Int> = []
  private var unavailableReadCalls: Set<Int> = []
  private var auxiliaryReadCalls: Set<Int> = []
  private var successfulWriteOverrides: [Int: Rect2D] = [:]
  private var nextWriteBarrier: StubWriteBarrier?
  private var displaysToChangeAfterWrite: StubDisplays?
  private var topologyChangeAfterRead:
    (call: Int, displays: StubDisplays, topology: DisplayTopology)?
  private(set) var writes: [(DomainWindowRef, Rect2D)] = []
  private var listTimeouts: [Duration] = []
  private var readTimeouts: [Duration] = []
  private var writeTimeouts: [Duration] = []
  private var timeOutNextList = false
  private var listOverride: [WindowSnapshot]?

  init(
    _ windows: [WindowSnapshot], rejected: Set<DomainWindowRef> = [],
    partialWriteFailures: Set<DomainWindowRef> = [],
    displaysToChangeAfterWrite: StubDisplays? = nil
  ) {
    state = Dictionary(uniqueKeysWithValues: windows.map { ($0.reference, $0) })
    self.rejected = rejected
    self.partialWriteFailures = partialWriteFailures
    self.displaysToChangeAfterWrite = displaysToChangeAfterWrite
  }

  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] {
    listCallCount += 1
    listTimeouts.append(timeout)
    if timeOutNextList {
      timeOutNextList = false
      throw WindowAccessPortError.timeout
    }
    return listOverride ?? Array(state.values)
  }
  func overrideListWindows(with windows: [WindowSnapshot]) { listOverride = windows }
  func readWindow(_ reference: DomainWindowRef, timeout: Duration) async throws -> WindowSnapshot? {
    readTimeouts.append(timeout)
    readCallCount += 1
    if failedReadCalls.contains(readCallCount) { throw StubError.rejected }
    if unavailableReadCalls.contains(readCallCount) { return nil }
    if auxiliaryReadCalls.contains(readCallCount), var window = state[reference] {
      window.kind = .auxiliary
      state[reference] = window
    }
    if let change = topologyChangeAfterRead, change.call == readCallCount {
      topologyChangeAfterRead = nil
      await change.displays.update(change.topology)
    }
    return state[reference]
  }
  func writeFrame(_ frame: Rect2D, to reference: DomainWindowRef, timeout: Duration) async throws {
    writeTimeouts.append(timeout)
    if let barrier = nextWriteBarrier {
      nextWriteBarrier = nil
      await barrier.pause()
    }
    writeCallCount += 1
    guard !rejected.contains(reference), !rejectedWriteCalls.contains(writeCallCount),
      var window = state[reference]
    else {
      throw StubError.rejected
    }
    if partialWriteFailures.contains(reference) {
      window.frame = Rect2D(
        x: frame.minX, y: frame.minY, width: window.frame.width, height: window.frame.height)
      state[reference] = window
      writes.append((reference, window.frame))
      throw StubError.rejected
    }
    window.frame = successfulWriteOverrides[writeCallCount] ?? frame
    state[reference] = window
    writes.append((reference, window.frame))
    if writes.count == 1, let displaysToChangeAfterWrite {
      await displaysToChangeAfterWrite.update(
        DisplayTopology(
          version: 2,
          displays: [
            DisplaySnapshot(
              id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 900, height: 650),
              scale: 2)
          ]))
    }
  }
  func moveManually(_ frame: Rect2D, reference: DomainWindowRef) {
    guard var window = state[reference] else { return }
    window.frame = frame
    state[reference] = window
  }
  func writeCount() -> Int { writes.count }
  func failRead(on call: Int) { failedReadCalls.insert(call) }
  func makeReadUnavailable(on call: Int) { unavailableReadCalls.insert(call) }
  func makeAuxiliary(onRead call: Int) { auxiliaryReadCalls.insert(call) }
  func rejectWrite(on call: Int) { rejectedWriteCalls.insert(call) }
  func overrideSuccessfulWrite(on call: Int, with frame: Rect2D) {
    successfulWriteOverrides[call] = frame
  }
  func pauseNextWrite() -> StubWriteBarrier {
    let barrier = StubWriteBarrier()
    nextWriteBarrier = barrier
    return barrier
  }
  func readCount() -> Int { readCallCount }
  func listCount() -> Int { listCallCount }
  func changeTopology(
    afterRead call: Int, displays: StubDisplays, to topology: DisplayTopology
  ) {
    topologyChangeAfterRead = (call, displays, topology)
  }
  func attemptedWriteCount() -> Int { writeCallCount }
  func seedFrame(_ frame: Rect2D, for reference: DomainWindowRef) {
    guard var window = state[reference] else { return }
    window.frame = frame
    state[reference] = window
  }
  func replaceSnapshot(_ snapshot: WindowSnapshot) { state[snapshot.reference] = snapshot }
  func clearWriteRejections() {
    rejected.removeAll()
    rejectedWriteCalls.removeAll()
  }
  func allowPartialWrites() { partialWriteFailures.removeAll() }
  func requestedTimeouts() -> (list: [Duration], read: [Duration], write: [Duration]) {
    (listTimeouts, readTimeouts, writeTimeouts)
  }
  func timeoutNextListRequest() { timeOutNextList = true }
}

private actor StubDisplays: DisplayTopologyPort {
  var topology: DisplayTopology
  private var requestedTimeouts: [Duration] = []
  init(_ topology: DisplayTopology) { self.topology = topology }
  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    requestedTimeouts.append(timeout)
    return topology
  }
  func update(_ value: DisplayTopology) { topology = value }
  func timeoutRequests() -> [Duration] { requestedTimeouts }
}

private actor StubConfiguration: WindowConfigurationPort {
  var snapDragModifierValue = SnapDragModifier.controlShift
  var record: UndoRecord?
  var consumed: Set<UUID> = []
  var layouts: [LayoutDefinition] = []
  var workspaces: [WorkspaceDefinition] = []
  var failSaveUndo = false
  var updateCalls = 0
  var failingUpdateCalls: Set<Int> = []
  func snapDragModifier() async throws -> SnapDragModifier { snapDragModifierValue }
  func saveSnapDragModifier(_ modifier: SnapDragModifier) async throws {
    snapDragModifierValue = modifier
  }
  func allLayouts() async throws -> [LayoutDefinition] { layouts }
  func saveLayout(_ layout: LayoutDefinition) async throws {
    layouts.removeAll { $0.id == layout.id }
    layouts.append(layout)
  }
  func insertImportedLayout(_ layout: LayoutDefinition) async throws -> LayoutDefinition {
    var inserted = layout
    if layouts.contains(where: { $0.id == inserted.id }) {
      inserted.id = "imported-\(UUID().uuidString)"
    }
    layouts.append(inserted)
    return inserted
  }
  func deleteLayout(id: String) async throws { layouts.removeAll { $0.id == id } }
  func allWorkspaces() async throws -> [WorkspaceDefinition] { workspaces }
  func saveWorkspace(_ workspace: WorkspaceDefinition) async throws { workspaces.append(workspace) }
  func deleteWorkspace(id: String) async throws { workspaces.removeAll { $0.id == id } }
  func seedWorkspace(_ workspace: WorkspaceDefinition, layout: LayoutDefinition) {
    workspaces = [workspace]
    layouts = [layout]
  }
  func replaceWorkspace(_ workspace: WorkspaceDefinition) {
    workspaces.removeAll { $0.id == workspace.id }
    workspaces.append(workspace)
  }
  func saveUndoRecord(_ value: UndoRecord) async throws {
    if failSaveUndo {
      failSaveUndo = false
      throw StubError.rejected
    }
    record = value
  }
  func updateUndoRecord(_ value: UndoRecord) async throws {
    updateCalls += 1
    if failingUpdateCalls.remove(updateCalls) != nil { throw StubError.rejected }
    record = value
  }
  func failTheNextUndoSave() { failSaveUndo = true }
  func failUndoUpdate(number: Int) { failingUpdateCalls.insert(number) }
  func updateCount() -> Int { updateCalls }
  func storedUndoRecord() -> UndoRecord? { record }
  func seedUndoRecord(_ value: UndoRecord) {
    record = value
    consumed.remove(value.id)
  }
  func latestUndoRecord() async throws -> UndoRecord? {
    record.flatMap { consumed.contains($0.id) ? nil : $0 }
  }
  func markUndoRecordConsumed(_ id: UUID) async throws { consumed.insert(id) }
  func discardUndoRecord(_ id: UUID) async throws {
    if record?.id == id { record = nil }
  }
}

final class WindowCommandServiceTests: XCTestCase {
  private let display = DisplaySnapshot(
    id: "main", name: "Main", usableFrame: Rect2D(x: 0, y: 0, width: 1_000, height: 700), scale: 2)

  private func makeWindow(
    _ token: String, title: String = "Editor", x: Double = 50,
    kind: WindowKind = .standard
  ) -> WindowSnapshot {
    WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.editor", processSession: "session-a", windowToken: token),
      frame: Rect2D(x: x, y: 60, width: 400, height: 300),
      role: "standard", kind: kind, title: title, isResizable: true
    )
  }

  private func service(
    _ windows: [WindowSnapshot], rejected: Set<DomainWindowRef> = [],
    partialWriteFailures: Set<DomainWindowRef> = [],
    displaysToChangeAfterWrite: Bool = false, timeout: Duration = .milliseconds(600)
  ) -> (
    WindowCommandService, StubWindows, StubDisplays, StubConfiguration
  ) {
    let topology = DisplayTopology(version: 1, displays: [display])
    let displayStore = StubDisplays(topology)
    let windowStore = StubWindows(
      windows, rejected: rejected, partialWriteFailures: partialWriteFailures,
      displaysToChangeAfterWrite: displaysToChangeAfterWrite ? displayStore : nil)
    let configStore = StubConfiguration()
    return (
      WindowCommandService(
        windows: windowStore, displays: displayStore, configuration: configStore,
        mutationLock: UnlockedWindowMutationPort(), timeout: timeout), windowStore,
      displayStore, configStore
    )
  }

  func testPrepareAndCommitPassConfiguredTimeoutToExternalPorts() async throws {
    let window = makeWindow("timeout")
    let expectedTimeout = Duration.milliseconds(73)
    let (sut, windowStore, displayStore, _) = service([window], timeout: expectedTimeout)
    let region = RegionID("only")
    let layout = LayoutDefinition(id: "timeout-layout", name: "Timeout", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(explicitReference: window.reference))

    let plan = try await sut.prepare(layout: layout, displayID: display.id, bindings: [binding])
    _ = try await sut.commit(plan, confirmed: false)

    let windowTimeouts = await windowStore.requestedTimeouts()
    let displayTimeouts = await displayStore.timeoutRequests()
    XCTAssertEqual(windowTimeouts.list, [expectedTimeout])
    XCTAssertFalse(windowTimeouts.read.isEmpty)
    XCTAssertFalse(windowTimeouts.write.isEmpty)
    XCTAssertTrue(
      (windowTimeouts.list + windowTimeouts.read + windowTimeouts.write).allSatisfy {
        $0 == expectedTimeout
      })
    XCTAssertTrue(displayTimeouts.count >= 2)
    XCTAssertTrue(displayTimeouts.allSatisfy { $0 == expectedTimeout })
  }

  func testWorkspaceTopologyShapeResolvesRenamedDisplayID() throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Saved",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let currentTopology = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "current-main", name: "Current",
          usableFrame: Rect2D(x: 500, y: 124, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 500, y: 100, width: 1_920, height: 1_080), scale: 2)
      ])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("main")))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology), bindings: [])

    XCTAssertEqual(
      try WindowCommandService.resolveWorkspaceDisplayID(workspace, in: currentTopology),
      "current-main")
    let missingSavedDisplay = WorkspaceDefinition(
      id: "missing-saved-display", name: "Workspace", layoutID: layout.id,
      displayID: "not-in-saved-shape", displayTopologyShape: workspace.displayTopologyShape,
      bindings: [])
    XCTAssertThrowsError(
      try WindowCommandService.resolveWorkspaceDisplayID(missingSavedDisplay, in: currentTopology)
    ) {
      XCTAssertEqual($0 as? CommandServiceError, .workspaceTopologyChanged)
    }
  }

  func testWorkspaceTopologyShapeRejectsChangedAndAmbiguousTopology() throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved", name: "Saved",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let shape = try DisplayTopologyShape(topology: savedTopology)
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: "layout", displayID: "saved",
      displayTopologyShape: shape, bindings: [])
    let changed = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "current", name: "Current",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_800, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_820, height: 1_080), scale: 2)
      ])
    XCTAssertThrowsError(try WindowCommandService.resolveWorkspaceDisplayID(workspace, in: changed))
    {
      XCTAssertEqual($0 as? CommandServiceError, .workspaceTopologyChanged)
    }

    let duplicate = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "left", name: "Left", usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
        DisplaySnapshot(
          id: "right", name: "Right",
          usableFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080), scale: 2),
      ])
    let duplicateShape = try DisplayTopologyShape(topology: duplicate)
    let duplicateWorkspace = WorkspaceDefinition(
      id: "duplicate-workspace", name: "Duplicate", layoutID: "layout",
      displayID: "left", displayTopologyShape: duplicateShape, bindings: [])
    XCTAssertThrowsError(
      try WindowCommandService.resolveWorkspaceDisplayID(duplicateWorkspace, in: duplicate)
    ) {
      XCTAssertEqual($0 as? CommandServiceError, .workspaceTopologyAmbiguous)
    }
  }

  func testPrepareUsesCurrentDisplayIDAfterUniqueWorkspaceTopologyMatch() async throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Saved",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let currentTopology = DisplayTopology(
      version: 2,
      displays: [
        DisplaySnapshot(
          id: "current-main", name: "Current",
          usableFrame: Rect2D(x: 500, y: 124, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 500, y: 100, width: 1_920, height: 1_080), scale: 2)
      ])
    let window = makeWindow("topology-remap")
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "topology-layout", name: "Topology", root: .region(region))
    let workspace = WorkspaceDefinition(
      id: "topology-workspace", name: "Topology", layoutID: layout.id,
      displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology),
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: window.reference))
      ],
      mode: .tiling, automaticReflowEnabled: true)
    let (sut, windows, displays, configuration) = service([window])
    await displays.update(currentTopology)
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: "current-main", bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)

    XCTAssertEqual(plan.displayID, "current-main")
    XCTAssertEqual(plan.entries.first?.status, .pending)
    XCTAssertEqual(plan.entries.first?.targetFrame, currentTopology.displays[0].usableFrame)
    XCTAssertTrue(plan.automaticReflowEligible)
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testPrepareRejectsAmbiguousWorkspaceTopologyBeforeWindowEnumeration() async throws {
    let savedTopology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-left", name: "Left",
          usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
        DisplaySnapshot(
          id: "saved-right", name: "Right",
          usableFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 1_920, y: 0, width: 1_920, height: 1_080), scale: 2),
      ])
    let window = makeWindow("topology-ambiguous")
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "topology-layout", name: "Topology", root: .region(region))
    let workspace = WorkspaceDefinition(
      id: "topology-workspace", name: "Topology", layoutID: layout.id,
      displayID: "saved-left",
      displayTopologyShape: try DisplayTopologyShape(topology: savedTopology),
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: window.reference))
      ])
    let (sut, windows, displays, configuration) = service([window])
    await displays.update(savedTopology)
    await configuration.seedWorkspace(workspace, layout: layout)

    do {
      _ = try await sut.prepare(
        layout: layout, displayID: "saved-left", bindings: workspace.bindings,
        mode: workspace.mode, workspaceSnapshot: workspace)
      XCTFail("An indistinguishable saved panel must require an explicit display choice")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .workspaceTopologyAmbiguous)
    }
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
    let enumerations = await windows.listCount()
    XCTAssertEqual(enumerations, 0)

    do {
      _ = try await sut.prepare(
        layout: layout, displayID: "saved-left", bindings: workspace.bindings,
        mode: workspace.mode, workspaceSnapshot: workspace, workspaceDisplayChoice: "saved-left",
        workspaceDisplayChoiceTopologyVersion: 0)
      XCTFail("An explicit selection from a stale topology must be rejected")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let staleChoiceEnumerations = await windows.listCount()
    XCTAssertEqual(staleChoiceEnumerations, 0)

    let selectedPlan = try await sut.prepare(
      layout: layout, displayID: "saved-left", bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace, workspaceDisplayChoice: "saved-left",
      workspaceDisplayChoiceTopologyVersion: savedTopology.version)
    XCTAssertEqual(selectedPlan.displayID, "saved-left")
    XCTAssertEqual(selectedPlan.displayUsableFrame, savedTopology.displays[0].usableFrame)
    XCTAssertFalse(selectedPlan.automaticReflowEligible)
    let writesAfterSelection = await windows.writeCount()
    XCTAssertEqual(writesAfterSelection, 0)

    await displays.update(
      DisplayTopology(
        version: 2,
        displays: [
          DisplaySnapshot(
            id: "replacement", name: "Replacement",
            usableFrame: Rect2D(x: 0, y: 0, width: 1_600, height: 900),
            fullFrame: Rect2D(x: 0, y: 0, width: 1_600, height: 900), scale: 2)
        ]))
    do {
      _ = try await sut.commit(selectedPlan, confirmed: true)
      XCTFail("A recovery preview must be invalidated when topology changes before confirmation")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writesAfterTopologyChange = await windows.writeCount()
    XCTAssertEqual(writesAfterTopologyChange, 0)
  }

  func testPreparePreservesWindowAccessTimeoutFailure() async throws {
    let window = makeWindow("timeout")
    let (sut, windowStore, _, _) = service([window])
    await windowStore.timeoutNextListRequest()
    let layout = LayoutDefinition(
      id: "timeout-layout", name: "Timeout", root: .region(.init("only")))

    do {
      _ = try await sut.prepare(layout: layout, displayID: display.id, bindings: [])
      XCTFail("A window-access timeout must stop preview preparation")
    } catch let error as WindowAccessPortError {
      XCTAssertEqual(error, .timeout)
    }
  }

  func testAmbiguousMatchingProducesSelectionAndWritesNothing() async throws {
    let a = makeWindow("a", title: "Project")
    let b = makeWindow("b", title: "Project", x: 500)
    let (sut, store, _, _) = service([a, b])
    let binding = WindowBinding(
      regionID: RegionID("left"),
      rule: WindowMatchRule(bundleIdentifier: "com.example.editor", role: "standard"))
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    XCTAssertEqual(plan.entries.first?.status, .needsSelection)
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertEqual(result.items.count, 1)
    guard case .needsSelection = result.items[0] else {
      return XCTFail("Expected explicit selection")
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testDuplicateSnapshotsCannotSatisfyAnExplicitWindowBindingOrSingleWindowSnap()
    async
    throws
  {
    let reference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "same-session", windowToken: "42")
    let visible = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 40, y: 60, width: 420, height: 320),
      role: "standard", title: "Project", isResizable: true)
    let conflicting = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 540, y: 80, width: 380, height: 280),
      role: "standard", title: "Project", isResizable: true, isVisible: false)
    let (sut, store, _, _) = service([visible])
    await store.overrideListWindows(with: [visible, conflicting])
    let region = RegionID("left")
    let layout = LayoutDefinition(id: "duplicate-ref", name: "Duplicate", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(explicitReference: reference))

    let plan = try await sut.prepare(layout: layout, displayID: display.id, bindings: [binding])
    XCTAssertEqual(plan.entries.first?.status, .skipped)
    XCTAssertEqual(plan.entries.first?.reasonCode, "ambiguous-window-reference")
    let result = try await sut.commit(plan, confirmed: true)
    guard case .skipped(_, let reason) = result.items.first else {
      return XCTFail("A duplicated reference must not produce a window write")
    }
    XCTAssertEqual(reason, "ambiguous-window-reference")
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)

    do {
      _ = try await sut.prepareSingleWindow(reference, action: .leftHalf, displayID: display.id)
      XCTFail("A snap must reject a reference with conflicting enumerated snapshots")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
  }

  func testHybridModeExclusionOverridesAnOtherwiseMatchingBinding() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let bindings = [
      WindowBinding(regionID: left, rule: WindowMatchRule(explicitReference: window.reference)),
      WindowBinding(
        regionID: right,
        rule: WindowMatchRule(bundleIdentifier: window.reference.bundleIdentifier, isExcluded: true)
      ),
    ]

    let plan = try await sut.prepare(
      layout: layout, displayID: "main", bindings: bindings, mode: .hybrid)

    XCTAssertEqual(plan.entries.map(\.status), [.skipped, .skipped])
    XCTAssertEqual(plan.entries.first?.reasonCode, "workspace-excluded")
    XCTAssertEqual(plan.entries.last?.reasonCode, "excluded")
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertNil(result.undoRecord)
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testHybridManualMoveExclusionProtectsItsCurrentAreaFromOtherTargets() async throws {
    let manuallyMoved = makeWindow("manual", x: 600)
    let browser = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.browser", processSession: "session-browser",
        windowToken: "browser"),
      frame: Rect2D(x: 40, y: 60, width: 400, height: 300), role: "standard",
      title: "Browser", isResizable: true)
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "manual-move-protection", name: "Manual Move Protection",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let workspace = WorkspaceDefinition(
      id: "manual-move-protection", name: "Manual Move Protection", layoutID: layout.id,
      displayID: display.id,
      bindings: [
        WindowBinding(regionID: right, rule: WindowMatchRule(explicitReference: browser.reference))
      ],
      mode: .hybrid)
    let manualExclusion =
      WindowMatchRule(explicitReference: manuallyMoved.reference, isExcluded: true)
    let (sut, windows, _, configuration) = service([manuallyMoved, browser])
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: .hybrid,
      workspaceSnapshot: workspace, additionalExclusionRules: [manualExclusion])

    XCTAssertEqual(
      plan.entries.map(\.reasonCode), ["unbound-region", "manual-window-occupies-target"])
    XCTAssertTrue(plan.entries.allSatisfy { $0.status == .skipped })
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertNil(result.undoRecord)
    let writeCount = await windows.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testManagementModesFilterExplicitWorkspacePreviewEntries() async throws {
    let editor = makeWindow("editor")
    let browser = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.browser", processSession: "session-b", windowToken: "browser"
      ),
      frame: Rect2D(x: 500, y: 60, width: 400, height: 300), role: "standard", title: "Docs",
      isResizable: true)
    let (sut, _, _, _) = service([editor, browser])
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let bindings = [
      WindowBinding(regionID: left, rule: WindowMatchRule(explicitReference: editor.reference)),
      WindowBinding(regionID: right, rule: WindowMatchRule(explicitReference: browser.reference)),
      WindowBinding(
        regionID: RegionID("exclude-browser"),
        rule: WindowMatchRule(
          bundleIdentifier: browser.reference.bundleIdentifier, isExcluded: true)),
    ]

    let floating = try await sut.prepare(
      layout: layout, displayID: "main", bindings: bindings, mode: .floating)
    let tiling = try await sut.prepare(
      layout: layout, displayID: "main", bindings: bindings, mode: .tiling)
    let hybrid = try await sut.prepare(
      layout: layout, displayID: "main", bindings: bindings, mode: .hybrid)

    XCTAssertEqual(floating.entries.map(\.status), [.pending, .skipped])
    XCTAssertEqual(floating.entries.last?.reasonCode, "workspace-excluded")
    XCTAssertEqual(tiling.entries.map(\.status), [.pending, .skipped])
    XCTAssertEqual(tiling.entries.last?.reasonCode, "unbound-region")
    XCTAssertEqual(tiling.unassignedWindows.map(\.reference), [browser.reference])
    XCTAssertEqual(tiling.unassignedWindows.first?.reasonCode, "workspace-excluded")
    XCTAssertEqual(hybrid.entries.map(\.status), [.pending, .skipped])
    XCTAssertEqual(hybrid.entries.last?.reasonCode, "workspace-excluded")
  }

  func testTilingPreviewAssignsUnboundRegionsAndLeavesHybridFreeWindowsUnchanged() async throws {
    let editor = makeWindow("editor", x: 20)
    let browser = makeWindow("browser", title: "Browser", x: 360)
    let terminal = makeWindow("terminal", title: "Terminal", x: 700)
    let otherDisplay = makeWindow("other-display", title: "Other Display", x: 1_200)
    let left = RegionID("left")
    let center = RegionID("center")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "three-columns", name: "Three Columns",
      root: .split(
        axis: .horizontal, ratio: 1.0 / 3.0, gap: 0,
        first: .region(left),
        second: .split(
          axis: .horizontal, ratio: 0.5, gap: 0,
          first: .region(center), second: .region(right))))
    let binding = WindowBinding(
      regionID: left, rule: WindowMatchRule(explicitReference: editor.reference))
    let (sut, _, _, _) = service([terminal, browser, editor, otherDisplay])

    let tiling = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: [binding], mode: .tiling)
    let hybrid = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: [binding], mode: .hybrid)

    XCTAssertEqual(tiling.entries.map { $0.status.rawValue }, ["pending", "pending", "pending"])
    XCTAssertEqual(
      tiling.entries.map { $0.reference },
      [editor.reference, browser.reference, terminal.reference])
    XCTAssertFalse(tiling.entries.contains { $0.reference == otherDisplay.reference })
    XCTAssertEqual(hybrid.entries.map { $0.status.rawValue }, ["pending", "skipped", "skipped"])
    XCTAssertEqual(
      hybrid.entries.dropFirst().map { $0.reasonCode }, ["unbound-region", "unbound-region"])
  }

  func testTilingExclusionsLeaveWindowsFreeAndDoNotReserveTheirBoundRegion() async throws {
    let editor = makeWindow("editor", x: 20)
    let browser = makeWindow("excluded-browser", title: "Browser", x: 360)
    let terminal = makeWindow("terminal", title: "Terminal", x: 550)
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two-columns", name: "Two Columns",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [
        WindowBinding(
          regionID: left,
          rule: WindowMatchRule(
            bundleIdentifier: editor.reference.bundleIdentifier, titleEquals: editor.title))
      ], mode: .tiling,
      exclusionRules: [
        WindowMatchRule(
          bundleIdentifier: browser.reference.bundleIdentifier, titleEquals: browser.title)
      ])
    let (sut, windows, _, configuration) = service([browser, terminal, editor])
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: .tiling,
      workspaceSnapshot: workspace)

    XCTAssertEqual(plan.entries.map(\.reference), [editor.reference, terminal.reference])
    XCTAssertEqual(plan.entries.map(\.status), [.pending, .pending])
    XCTAssertEqual(
      plan.entries.map(\.targetFrame),
      [
        Rect2D(x: 0, y: 0, width: 500, height: 700),
        Rect2D(x: 500, y: 0, width: 500, height: 700),
      ])
    let previewWriteCount = await windows.writeCount()
    XCTAssertEqual(previewWriteCount, 0)

    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertEqual(result.items.count, 2)
    for (entry, item) in zip(plan.entries, result.items) {
      guard case .succeeded(let reference, let actual) = item else {
        return XCTFail("Eligible Tiling assignments should succeed")
      }
      XCTAssertEqual(reference, entry.reference)
      XCTAssertEqual(actual, entry.targetFrame)
      let readBack = try await windows.readWindow(reference, timeout: .seconds(1))
      XCTAssertEqual(readBack?.frame, entry.targetFrame)
    }
  }

  func testTilingPlanExplainsExcludedAndOverflowWindowsLeftInPlace() async throws {
    let editor = makeWindow("editor", x: 20)
    let nearby = makeWindow("nearby", title: "Nearby", x: 570)
    let overflow = makeWindow("overflow", title: "Overflow", x: 300)
    let excluded = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.chat", processSession: "session-b", windowToken: "chat"),
      frame: Rect2D(x: 600, y: 60, width: 400, height: 300), role: "standard",
      title: "Chat", isResizable: true)
    let ambiguousReference = WindowRef(
      bundleIdentifier: "com.example.notes", processSession: "session-c", windowToken: "ambiguous")
    let ambiguousA = WindowSnapshot(
      reference: ambiguousReference, frame: Rect2D(x: 100, y: 70, width: 380, height: 270),
      role: "standard", title: "Notes A", isResizable: true)
    let ambiguousB = WindowSnapshot(
      reference: ambiguousReference, frame: Rect2D(x: 620, y: 90, width: 360, height: 250),
      role: "standard", title: "Notes B", isResizable: true)
    let first = RegionID("first")
    let second = RegionID("second")
    let layout = LayoutDefinition(
      id: "two-columns", name: "Two Columns",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: .region(first), second: .region(second)))
    let bindings = [
      WindowBinding(regionID: first, rule: WindowMatchRule(explicitReference: editor.reference))
    ]
    let exclusions = [
      WindowMatchRule(bundleIdentifier: excluded.reference.bundleIdentifier, isExcluded: true)
    ]
    let (sut, windows, _, _) = service([overflow, excluded, editor, nearby])
    await windows.overrideListWindows(
      with: [overflow, excluded, editor, nearby, ambiguousA, ambiguousB])

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: bindings, mode: .tiling,
      exclusionRules: exclusions)

    XCTAssertEqual(plan.entries.map(\.reference), [editor.reference, nearby.reference])
    XCTAssertEqual(
      Set(plan.unassignedWindows.map(\.reference)),
      Set([overflow.reference, excluded.reference, ambiguousReference]))
    XCTAssertEqual(
      Dictionary(
        uniqueKeysWithValues: plan.unassignedWindows.map { ($0.reference, $0.reasonCode) }),
      [
        overflow.reference: "no-free-region", excluded.reference: "workspace-excluded",
        ambiguousReference: "ambiguous-window-reference",
      ])
    XCTAssertEqual(
      plan.unassignedWindows.map(\.reference),
      [excluded.reference, overflow.reference, ambiguousReference])
  }

  func testTilingAssignmentsCommitAndUndoAsOneExplicitBatch() async throws {
    let editor = makeWindow("editor", x: 20)
    let browser = makeWindow("browser", title: "Browser", x: 360)
    let terminal = makeWindow("terminal", title: "Terminal", x: 550)
    let left = RegionID("left")
    let center = RegionID("center")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "three-columns", name: "Three Columns",
      root: .split(
        axis: .horizontal, ratio: 1.0 / 3.0, gap: 0,
        first: .region(left),
        second: .split(
          axis: .horizontal, ratio: 0.5, gap: 0,
          first: .region(center), second: .region(right))))
    let binding = WindowBinding(
      regionID: left, rule: WindowMatchRule(explicitReference: editor.reference))
    let (sut, store, _, configuration) = service([terminal, browser, editor])

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: [binding], mode: .tiling)
    let committed = try await sut.commit(plan, confirmed: true)

    XCTAssertEqual(
      plan.entries.map(\.reference), [editor.reference, browser.reference, terminal.reference])
    XCTAssertEqual(committed.items.count, plan.entries.count)
    for (entry, item) in zip(plan.entries, committed.items) {
      guard case .succeeded(let reference, let actual) = item else {
        return XCTFail("Every eligible Tiling assignment should succeed")
      }
      XCTAssertEqual(reference, entry.reference)
      XCTAssertEqual(actual, entry.targetFrame)
      let readBack = try await store.readWindow(reference, timeout: .seconds(1))
      XCTAssertEqual(readBack?.frame, entry.targetFrame)
    }
    XCTAssertEqual(committed.undoRecord?.entries.count, 3)
    XCTAssertEqual(committed.items.count, 3)
    let writeCountAfterCommit = await store.writeCount()
    XCTAssertEqual(writeCountAfterCommit, 3)

    let undone = try await sut.undoLatest()
    XCTAssertEqual(
      Set(
        undone.items.compactMap { result -> DomainWindowRef? in
          if case .restored(let reference) = result { return reference }
          return nil
        }), Set([editor.reference, browser.reference, terminal.reference]))
    for window in [editor, browser, terminal] {
      let restored = try await store.readWindow(window.reference, timeout: .seconds(1))
      XCTAssertEqual(restored?.frame, window.frame)
    }
    let record = try await configuration.latestUndoRecord()
    XCTAssertNil(record)
  }

  func testModeFilterKeepsSpecificReasonForAnUnadjustableMatchedWindow() async throws {
    let window = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.editor", processSession: "session-a", windowToken: "fixed"),
      frame: Rect2D(x: 50, y: 60, width: 400, height: 300), role: "standard",
      title: "Fixed window", isResizable: false, isMovable: true)
    let (sut, _, _, _) = service([window])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(explicitReference: window.reference))

    let plan = try await sut.prepare(
      layout: layout, displayID: "main", bindings: [binding], mode: .hybrid)

    XCTAssertEqual(plan.entries.first?.status, .skipped)
    XCTAssertEqual(plan.entries.first?.reasonCode, "window-not-adjustable")
  }

  func testWorkspaceExclusionOverridesAPositiveWindowBindingWithoutWriting() async throws {
    let window = makeWindow("editor")
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(region))
    let rule = WindowMatchRule(
      bundleIdentifier: window.reference.bundleIdentifier, titleEquals: window.title)
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [WindowBinding(regionID: region, rule: rule)], mode: .hybrid,
      exclusionRules: [rule])
    let (sut, windows, _, configuration) = service([window])
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)

    XCTAssertEqual(plan.entries.first?.reference, window.reference)
    XCTAssertEqual(plan.entries.first?.status, .skipped)
    XCTAssertEqual(plan.entries.first?.reasonCode, "workspace-excluded")
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertEqual(result.items, [.skipped(region, reason: "workspace-excluded")])
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testWorkspaceExclusionsAreRemovedFromPositiveBindingCandidates() async throws {
    let browser = makeWindow("browser", title: "Browser", x: 100)
    let terminal = makeWindow("terminal", title: "Terminal", x: 550)
    let region = RegionID("main")
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(region))
    let binding = WindowBinding(
      regionID: region,
      rule: WindowMatchRule(bundleIdentifier: browser.reference.bundleIdentifier))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [binding], mode: .tiling,
      exclusionRules: [
        WindowMatchRule(
          bundleIdentifier: browser.reference.bundleIdentifier, titleEquals: browser.title)
      ])
    let (sut, windows, _, configuration) = service([browser, terminal])
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)

    XCTAssertEqual(plan.entries.count, 1)
    XCTAssertEqual(plan.entries.first?.status, .pending)
    XCTAssertEqual(plan.entries.first?.reference, terminal.reference)
    let previewWrites = await windows.writeCount()
    XCTAssertEqual(previewWrites, 0)
  }

  func testWorkspaceRuleChangeAfterPreviewInvalidatesBeforeAnyWrite() async throws {
    let window = makeWindow("a")
    let (sut, store, _, configuration) = service([window])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(bundleIdentifier: window.reference.bundleIdentifier))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [binding], mode: .hybrid)
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)
    XCTAssertEqual(plan.entries.first?.status, .pending)
    let updated = WorkspaceDefinition(
      id: workspace.id, name: workspace.name, layoutID: layout.id, displayID: display.id,
      bindings: [
        WindowBinding(
          regionID: region,
          rule: WindowMatchRule(
            bundleIdentifier: window.reference.bundleIdentifier, isExcluded: true))
      ], mode: .hybrid)
    await configuration.replaceWorkspace(updated)

    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("Expected workspace rule changes to invalidate the plan")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testWorkspaceModeChangeAfterPreviewInvalidatesBeforeAnyWrite() async throws {
    let window = makeWindow("a")
    let (sut, store, _, configuration) = service([window])
    let region = RegionID("editor")
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(bundleIdentifier: window.reference.bundleIdentifier))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [binding], mode: .hybrid)
    await configuration.seedWorkspace(workspace, layout: layout)
    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)
    let updated = WorkspaceDefinition(
      id: workspace.id, name: workspace.name, layoutID: layout.id, displayID: display.id,
      bindings: workspace.bindings, mode: .floating)
    await configuration.replaceWorkspace(updated)

    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("Expected a changed management mode to invalidate the plan")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testWorkspaceExclusionChangeAfterPreviewInvalidatesBeforeAnyWrite() async throws {
    let editor = makeWindow("editor")
    let browser = makeWindow("browser", title: "Browser", x: 550)
    let terminal = makeWindow("terminal", title: "Terminal", x: 700)
    let (sut, store, _, configuration) = service([editor, browser, terminal])
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two-columns", name: "Two Columns",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let binding = WindowBinding(
      regionID: left,
      rule: WindowMatchRule(
        bundleIdentifier: editor.reference.bundleIdentifier, titleEquals: editor.title))
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: layout.id, displayID: display.id,
      bindings: [binding], mode: .tiling,
      exclusionRules: [
        WindowMatchRule(
          bundleIdentifier: browser.reference.bundleIdentifier, titleEquals: browser.title)
      ])
    await configuration.seedWorkspace(workspace, layout: layout)

    let plan = try await sut.prepare(
      layout: layout, displayID: display.id, bindings: workspace.bindings, mode: workspace.mode,
      workspaceSnapshot: workspace)
    XCTAssertEqual(plan.entries.map(\.reference), [editor.reference, terminal.reference])
    XCTAssertEqual(plan.entries.map(\.status), [.pending, .pending])
    let updated = WorkspaceDefinition(
      id: workspace.id, name: workspace.name, layoutID: layout.id, displayID: display.id,
      bindings: workspace.bindings, mode: workspace.mode,
      exclusionRules: [
        WindowMatchRule(
          bundleIdentifier: terminal.reference.bundleIdentifier, titleEquals: terminal.title)
      ])
    await configuration.replaceWorkspace(updated)

    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("Expected a changed exclusion rule to invalidate the plan")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testCommitReadbackAndUndoRestoreOnlyChangedWindow() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    let committed = try await sut.commit(plan, confirmed: false)
    XCTAssertEqual(committed.undoRecord?.entries.count, 1)
    guard case .succeeded(let reference, let actual) = committed.items.first else {
      return XCTFail("Expected success")
    }
    XCTAssertEqual(reference, window.reference)
    XCTAssertEqual(actual, Rect2D(x: 0, y: 0, width: 1_000, height: 700))
    let undone = try await sut.undoLatest()
    XCTAssertEqual(undone.items, [.restored(window.reference)])
    let restoredSnapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(restoredSnapshot?.frame, window.frame)
  }

  func testUndoPreservesLaterManualMove() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    _ = try await sut.commit(plan, confirmed: true)
    let manualFrame = Rect2D(x: 120, y: 90, width: 520, height: 420)
    await store.moveManually(manualFrame, reference: window.reference)
    let result = try await sut.undoLatest()
    guard case .conflict(let reference, let current) = result.items.first else {
      return XCTFail("Expected protected conflict")
    }
    XCTAssertEqual(reference, window.reference)
    XCTAssertEqual(current, manualFrame)
    let currentSnapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(currentSnapshot?.frame, manualFrame)
  }

  func testChangedTopologyInvalidatesPlanBeforeWrite() async throws {
    let window = makeWindow("a")
    let (sut, store, displays, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    await displays.update(DisplayTopology(version: 2, displays: [display]))
    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("Expected stale plan rejection")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testRejectedWindowIsReportedAndNoUndoRecordCreated() async throws {
    let window = makeWindow("a")
    let (sut, _, _, _) = service([window], rejected: [window.reference])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertNil(result.undoRecord)
    guard case .failed = result.items.first else {
      return XCTFail("Expected explicit write failure")
    }
  }

  func testCandidateSelectionRebuildsAndRevalidatesPlan() async throws {
    let a = makeWindow("a", title: "Project")
    let b = makeWindow("b", title: "Project", x: 500)
    let (sut, _, _, _) = service([a, b])
    let binding = WindowBinding(
      regionID: RegionID("left"),
      rule: WindowMatchRule(bundleIdentifier: "com.example.editor", role: "standard"))
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let ambiguous = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    let selected = try await sut.prepare(
      layout: layout, displayID: "main", bindings: [binding],
      selections: [RegionID("left"): b.reference])
    XCTAssertEqual(ambiguous.entries.first?.status, .needsSelection)
    XCTAssertEqual(selected.entries.first?.reference, b.reference)
    XCTAssertEqual(selected.entries.first?.status, .pending)
  }

  func testDuplicateRegionBindingReturnsErrorInsteadOfTrapping() async throws {
    let window = makeWindow("a")
    let (sut, _, _, _) = service([window])
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    do {
      _ = try await sut.prepare(
        layout: layout, displayID: "main", bindings: [binding, binding])
      XCTFail("Expected duplicate region binding error")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .duplicateRegionBinding(RegionID("left")))
    }
  }

  func testSameWindowCannotBeBoundToTwoRegions() async throws {
    let window = makeWindow("a")
    let (sut, _, _, _) = service([window])
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let rule = WindowMatchRule(explicitReference: window.reference)
    do {
      _ = try await sut.prepare(
        layout: layout, displayID: "main",
        bindings: [
          WindowBinding(regionID: left, rule: rule), WindowBinding(regionID: right, rule: rule),
        ])
      XCTFail("Expected duplicate window binding error")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .duplicateWindowBinding(window.reference))
    }
  }

  func testTopologyChangeDuringBatchStopsRemainingWritesAndKeepsUndo() async throws {
    let first = makeWindow("a")
    let second = makeWindow("b", x: 500)
    let (sut, store, _, _) = service([first, second], displaysToChangeAfterWrite: true)
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(regionID: left, rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(regionID: right, rule: WindowMatchRule(explicitReference: second.reference)),
      ])
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertTrue(result.wasInvalidated)
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 1)
    XCTAssertEqual(result.undoRecord?.entries.count, 1)
    XCTAssertTrue(result.items.contains(.skipped(right, reason: "plan-invalidated")))
  }

  func testPartialUndoIsIdempotentAcrossRetries() async throws {
    let first = makeWindow("a")
    let second = makeWindow("b", x: 500)
    let (sut, store, _, _) = service([first, second])
    let left = RegionID("left")
    let right = RegionID("right")
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(left), second: .region(right)))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(regionID: left, rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(regionID: right, rule: WindowMatchRule(explicitReference: second.reference)),
      ])
    _ = try await sut.commit(plan, confirmed: true)
    await store.moveManually(
      Rect2D(x: 700, y: 110, width: 450, height: 350), reference: second.reference)
    let firstUndo = try await sut.undoLatest()
    XCTAssertTrue(firstUndo.items.contains(.restored(first.reference)))
    XCTAssertTrue(
      firstUndo.items.contains {
        if case .conflict(let reference, _) = $0 { return reference == second.reference }
        return false
      })
    let retryUndo = try await sut.undoLatest()
    XCTAssertEqual(retryUndo.items.count, 1)
    guard case .conflict(let reference, _) = retryUndo.items[0] else {
      return XCTFail("Expected only the remaining conflict")
    }
    XCTAssertEqual(reference, second.reference)
  }

  func testJournalSaveFailurePreventsAnyWindowWrite() async throws {
    let window = makeWindow("a")
    let (sut, store, _, configuration) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    await configuration.failTheNextUndoSave()
    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("Expected journal failure")
    } catch {
      XCTAssertTrue(error is StubError)
    }
    let writes = await store.writeCount()
    let record = await configuration.storedUndoRecord()
    XCTAssertEqual(writes, 0)
    XCTAssertNil(record)
  }

  func testPartialWindowWriteIsRecordedAndCanBeUndone() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window], partialWriteFailures: [window.reference])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    let result = try await sut.commit(plan, confirmed: true)
    guard case .failed = result.items.first, let record = result.undoRecord else {
      return XCTFail("Expected failed write with an undo record")
    }
    let partial = try XCTUnwrap(record.entries.first?.expectedAfter)
    XCTAssertEqual(partial.minX, 0)
    XCTAssertEqual(partial.width, window.frame.width)
    XCTAssertEqual(record.entries.first?.verification, .confirmed)

    await store.allowPartialWrites()
    let undone = try await sut.undoLatest(recoveryRecord: record)
    XCTAssertEqual(undone.items, [.restored(window.reference)])
    let snapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(snapshot?.frame, window.frame)
  }

  func testPostWriteJournalFailureCanUseReturnedRecoveryRecord() async throws {
    let window = makeWindow("a")
    let (sut, store, _, configuration) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: [binding])
    await configuration.failUndoUpdate(number: 2)
    let result = try await sut.commit(plan, confirmed: true)
    guard case .failed = result.items.first, let record = result.undoRecord else {
      return XCTFail("Expected a visible journal failure and recovery record")
    }
    let moved = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertNotEqual(moved?.frame, window.frame)

    let undone = try await sut.undoLatest(recoveryRecord: record)
    XCTAssertEqual(undone.items, [.restored(window.reference)])
    let restored = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, window.frame)
  }

  func testLayoutCatalogSeedsDefaultsAndChecksConfiguration() async throws {
    let store = StubConfiguration()
    let catalog = LayoutWorkspaceUseCases(store: store)
    let first = try await catalog.loadCatalog()
    let second = try await catalog.loadCatalog()
    XCTAssertEqual(first.layouts.map(\.id), second.layouts.map(\.id))
    XCTAssertEqual(
      Set(first.layouts.map(\.id)), ["developer-60-20-20", "halves", "thirds"])
    let report = try await catalog.checkConfiguration()
    XCTAssertEqual(report.schemaVersion, 1)
    XCTAssertEqual(report.layoutCount, 3)
    XCTAssertEqual(report.workspaceCount, 0)
    XCTAssertFalse(report.hasUndoRecord)
  }

  func testWorkspaceNamesAreTrimmedAndWhitespaceNamesAreRejected() async throws {
    let store = StubConfiguration()
    let catalog = LayoutWorkspaceUseCases(store: store)
    let trimmed = WorkspaceDefinition(
      id: "workspace-trimmed", name: "  Morning  ", layoutID: "layout",
      displayID: "display", bindings: [])
    try await catalog.saveWorkspace(trimmed)
    let saved = try await store.allWorkspaces()
    XCTAssertEqual(saved.first?.name, "Morning")

    let blank = WorkspaceDefinition(
      id: "workspace-blank", name: "  \n ", layoutID: "layout",
      displayID: "display", bindings: [])
    do {
      try await catalog.saveWorkspace(blank)
      XCTFail("Expected an empty workspace name to be rejected")
    } catch let error as LayoutWorkspaceError {
      XCTAssertEqual(error, .invalidWorkspaceName)
    }
    let remaining = try await store.allWorkspaces()
    XCTAssertEqual(remaining.map(\.id), ["workspace-trimmed"])
  }

  func testPrepareReportsMissingDisplayAndRejectsStaleCandidateSelection() async throws {
    let window = makeWindow("a")
    let (sut, _, displays, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    do {
      _ = try await sut.prepare(layout: layout, displayID: "missing", bindings: [])
      XCTFail("Expected missing display error")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .displayNotFound)
    }

    await displays.update(DisplayTopology(version: 2, displays: [display]))
    let rule = WindowMatchRule(bundleIdentifier: "com.example.editor")
    do {
      _ = try await sut.prepare(
        layout: layout, displayID: "main",
        bindings: [WindowBinding(regionID: RegionID("left"), rule: rule)],
        selections: [
          RegionID("left"): WindowRef(
            bundleIdentifier: "com.example.other", processSession: "old", windowToken: "gone")
        ])
      XCTFail("Expected stale candidate rejection")
    } catch let error as CommandServiceError {
      guard case .invalidCandidateSelection(RegionID("left"), _) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
    }
  }

  func testPrepareClassifiesInvisibleFixedFullScreenExcludedMissingAndUnboundRegions()
    async
    throws
  {
    let invisible = WindowSnapshot(
      reference: makeWindow("invisible").reference,
      frame: Rect2D(x: 20, y: 20, width: 300, height: 200), isResizable: true,
      isVisible: false)
    let fixed = WindowSnapshot(
      reference: makeWindow("fixed").reference,
      frame: Rect2D(x: 30, y: 30, width: 300, height: 200), isResizable: false)
    let fullScreen = WindowSnapshot(
      reference: makeWindow("full").reference, frame: display.usableFrame,
      isResizable: true, isFullScreen: true)
    let (sut, _, _, _) = service([invisible, fixed, fullScreen])
    let regions = ["invisible", "fixed", "full", "excluded", "missing", "unbound"]
      .map(RegionID.init)
    var root: LayoutNode = .region(regions[0])
    for region in regions.dropFirst() {
      root = .split(axis: .horizontal, ratio: 0.5, gap: 0, first: root, second: .region(region))
    }
    let layout = LayoutDefinition(id: "many", name: "Many", root: root)
    let bindings = [
      WindowBinding(
        regionID: regions[0], rule: WindowMatchRule(explicitReference: invisible.reference)),
      WindowBinding(
        regionID: regions[1], rule: WindowMatchRule(explicitReference: fixed.reference)),
      WindowBinding(
        regionID: regions[2], rule: WindowMatchRule(explicitReference: fullScreen.reference)),
      WindowBinding(regionID: regions[3], rule: WindowMatchRule(isExcluded: true)),
      WindowBinding(
        regionID: regions[4], rule: WindowMatchRule(bundleIdentifier: "missing.application")),
    ]
    let plan = try await sut.prepare(layout: layout, displayID: "main", bindings: bindings)
    XCTAssertEqual(
      plan.entries.map(\.reasonCode),
      [
        "window-not-visible", "window-not-adjustable", "window-not-adjustable", "excluded",
        "no-window-match", "unbound-region",
      ])
    XCTAssertTrue(plan.entries.allSatisfy { $0.status == .skipped })
  }

  func testPrepareNeverSelectsAnAuxiliaryPanelAsAStandardWindow() async throws {
    let panel = makeWindow("panel", kind: .auxiliary)
    let (sut, store, _, _) = service([panel])
    let region = RegionID("app")
    let layout = LayoutDefinition(
      id: "panel-check", name: "Panel check", root: .region(region))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: region,
          rule: WindowMatchRule(bundleIdentifier: panel.reference.bundleIdentifier))
      ])
    XCTAssertEqual(plan.entries.first?.status, .skipped)
    XCTAssertEqual(plan.entries.first?.reasonCode, "no-window-match")
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testMultiWindowCommitRequiresConfirmationBeforeAnySideEffect() async throws {
    let first = makeWindow("a")
    let second = makeWindow("b", x: 500)
    let (sut, store, _, configuration) = service([first, second])
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(RegionID("left")),
        second: .region(RegionID("right"))))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(
          regionID: RegionID("right"),
          rule: WindowMatchRule(explicitReference: second.reference)),
      ])
    do {
      _ = try await sut.commit(plan, confirmed: false)
      XCTFail("Expected confirmation requirement")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .confirmationRequired)
    }
    let attemptedWriteCount = await store.attemptedWriteCount()
    let storedUndoRecord = await configuration.storedUndoRecord()
    XCTAssertEqual(attemptedWriteCount, 0)
    XCTAssertNil(storedUndoRecord)
  }

  func testCommitReadbackUnavailableLeavesUnknownRecoveryAndSkipsRemainingEntries() async throws {
    let first = makeWindow("a")
    let second = makeWindow("b", x: 500)
    let (sut, store, _, _) = service([first, second])
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(RegionID("left")),
        second: .region(RegionID("right"))))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(
          regionID: RegionID("right"),
          rule: WindowMatchRule(explicitReference: second.reference)),
      ])
    await store.makeReadUnavailable(on: 4)
    let result = try await sut.commit(plan, confirmed: true)
    guard let record = result.undoRecord,
      let firstEntry = record.entries.first(where: { $0.reference == first.reference })
    else {
      return XCTFail("Expected a retained recovery record")
    }
    XCTAssertEqual(firstEntry.verification, .unknown)
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 1)
    XCTAssertTrue(
      result.items.contains(.failed(first.reference, reason: "readback-unavailable", actual: nil)))
    XCTAssertTrue(
      result.items.contains(.skipped(RegionID("right"), reason: "plan-invalidated")))
  }

  func testCommitRejectsAWindowChangedAfterPlanValidationAndDoesNotWriteIt() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: window.reference))
      ])
    await store.makeReadUnavailable(on: 2)
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertTrue(result.wasInvalidated)
    XCTAssertTrue(result.items.contains(.skipped(RegionID("left"), reason: "plan-invalidated")))
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testUndoReportsUnavailableAndDoesNotApplyAPlannedJournalEntry() async throws {
    let window = makeWindow("a")
    let (sut, _, _, configuration) = service([window])
    do {
      _ = try await sut.undoLatest()
      XCTFail("Expected undo to be unavailable")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .undoUnavailable)
    }
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: nil,
          verification: .planned)
      ])
    await configuration.seedUndoRecord(record)
    let result = try await sut.undoLatest()
    XCTAssertEqual(result.items, [.notApplied(window.reference)])
  }

  func testUndoWriteFailureKeepsRecoveryEntryAndCanBeRetried() async throws {
    let window = makeWindow("a")
    let target = Rect2D(x: 0, y: 0, width: 1_000, height: 700)
    let (sut, store, _, configuration) = service([window])
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: target,
          verification: .confirmed)
      ])
    await store.seedFrame(target, for: window.reference)
    await configuration.seedUndoRecord(record)
    await store.rejectWrite(on: 1)
    let failed = try await sut.undoLatest()
    guard case .failed(let reference, _) = failed.items.first else {
      return XCTFail("Expected a visible failed undo")
    }
    XCTAssertEqual(reference, window.reference)
    let storedRecord = await configuration.storedUndoRecord()
    XCTAssertEqual(storedRecord?.entries.first?.expectedAfter, target)
    await store.clearWriteRejections()
    let retried = try await sut.undoLatest()
    XCTAssertEqual(retried.items, [.restored(window.reference)])
    let restoredSnapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(restoredSnapshot?.frame, window.frame)
  }

  func testUndoRecoversPendingOrUnknownJournalWhenTargetFrameWasWrittenBeforeCrash() async throws {
    let window = makeWindow("crashed-write")
    let expected = Rect2D(x: 0, y: 0, width: 1_000, height: 700)

    for verification in [UndoVerification.pending, .unknown] {
      let (sut, windows, _, configuration) = service([window])
      await windows.seedFrame(expected, for: window.reference)
      let record = UndoRecord(
        operationID: UUID(),
        entries: [
          UndoEntry(
            reference: window.reference, before: window.frame, expectedAfter: expected,
            verification: verification, displayID: "main",
            displayUsableFrame: display.usableFrame)
        ])
      await configuration.seedUndoRecord(record)

      let result = try await sut.undoLatest()
      XCTAssertEqual(result.items, [.restored(window.reference)])
      let restored = try await windows.readWindow(window.reference, timeout: .seconds(1))
      XCTAssertEqual(restored?.frame, window.frame)
      XCTAssertNil(result.recoveryRecord)
    }
  }

  func testUndoKeepsPendingJournalWhenCurrentFrameIsNeitherBeforeNorExpected() async throws {
    let window = makeWindow("partial-crashed-write")
    let expected = Rect2D(x: 0, y: 0, width: 1_000, height: 700)
    let partial = Rect2D(x: 10, y: 15, width: 800, height: 600)
    let (sut, windows, _, configuration) = service([window])
    await windows.seedFrame(partial, for: window.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expected,
          verification: .pending, displayID: "main",
          displayUsableFrame: display.usableFrame)
      ])
    await configuration.seedUndoRecord(record)

    let result = try await sut.undoLatest()
    XCTAssertEqual(result.items, [.conflict(window.reference, current: partial)])
    XCTAssertEqual(result.recoveryRecord?.entries.count, 1)
    let writeCount = await windows.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testUndoRecoversPersistedPositionOnlyHalfWriteAfterProcessInterruption() async throws {
    let window = makeWindow("partial-undo-crash")
    let expectedAfter = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let interruptedFrame = Rect2D(
      x: window.frame.minX, y: window.frame.minY,
      width: expectedAfter.width, height: expectedAfter.height)
    let (sut, windows, _, configuration) = service([window])
    await windows.seedFrame(interruptedFrame, for: window.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expectedAfter,
          verification: .confirmed, displayID: "main",
          displayUsableFrame: display.usableFrame, undoTargetFrame: window.frame)
      ])
    await configuration.seedUndoRecord(record)

    let result = try await sut.undoLatest()
    XCTAssertEqual(result.items, [.restored(window.reference)])
    let restored = try await windows.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, window.frame)
    XCTAssertNil(result.recoveryRecord)
  }

  func testUndoContinuationStopsWhenAnotherOperationReplacesLatestRecord() async throws {
    let window = makeWindow("stale-continuation")
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let manual = Rect2D(x: 90, y: 110, width: 420, height: 320)
    let (sut, windows, _, configuration) = service([window])
    await windows.seedFrame(manual, for: window.reference)
    let firstRecord = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main",
          displayUsableFrame: display.usableFrame)
      ])
    await configuration.seedUndoRecord(firstRecord)
    let firstAttempt = try await sut.undoLatest()
    guard case .conflict = firstAttempt.items.first, let continuation = firstAttempt.recoveryRecord
    else { return XCTFail("Expected a resumable conflict record") }
    let replacementRecord = UndoRecord(operationID: UUID(), entries: firstRecord.entries)
    await configuration.seedUndoRecord(replacementRecord)

    do {
      _ = try await sut.undoLatest(recoveryRecord: continuation)
      XCTFail("Expected a stale continuation to be rejected")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .undoRecordChanged)
    }
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testUndoContinuationUsesPersistedProgressWhenSameRecordWasUpdated() async throws {
    let window = makeWindow("stale-same-id-continuation")
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let manual = Rect2D(x: 90, y: 110, width: 420, height: 320)
    let (sut, windows, _, configuration) = service([window])
    await windows.seedFrame(manual, for: window.reference)
    let original = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame)
      ])
    await configuration.seedUndoRecord(original)
    let firstAttempt = try await sut.undoLatest()
    guard case .conflict = firstAttempt.items.first, let continuation = firstAttempt.recoveryRecord
    else { return XCTFail("Expected a resumable conflict record") }

    var concurrentProgress = continuation
    concurrentProgress.entries[0].expectedAfter = Rect2D(
      x: 600, y: 20, width: 800, height: 600)
    await configuration.seedUndoRecord(concurrentProgress)
    let result = try await sut.undoLatest(recoveryRecord: continuation)
    XCTAssertEqual(result.items, [.conflict(window.reference, current: manual)])
    XCTAssertEqual(result.recoveryRecord, concurrentProgress)
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testExplicitConflictConfirmationFollowsCrossProcessWindowSelection() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "old-session",
      windowToken: "old-token")
    var replacement = makeWindow("new-token")
    replacement.reference = WindowRef(
      bundleIdentifier: replacement.reference.bundleIdentifier, processSession: "new-session",
      windowToken: replacement.reference.windowToken)
    let manual = Rect2D(x: 90, y: 110, width: 420, height: 320)
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let windows = StubWindows([replacement])
    let displays = StubDisplays(DisplayTopology(version: 1, displays: [display]))
    let configuration = StubConfiguration()
    let sut = WindowCommandService(
      windows: windows, displays: displays, configuration: configuration,
      mutationLock: UnlockedWindowMutationPort())
    await windows.seedFrame(manual, for: replacement.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: persistedReference, before: replacement.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main",
          displayUsableFrame: display.usableFrame, windowRole: replacement.role,
          windowTitle: replacement.title)
      ])
    await configuration.seedUndoRecord(record)

    let needsSelection = try await sut.undoLatest()
    guard case .needsWindowSelection = needsSelection.items.first else {
      return XCTFail("Expected explicit selection after the app process changed")
    }
    let confirmed = try await sut.undoLatest(
      confirming: [persistedReference],
      windowChoices: [persistedReference: replacement.reference],
      recoveryRecord: needsSelection.recoveryRecord)
    XCTAssertEqual(confirmed.items, [.restored(replacement.reference)])
    let restored = try await windows.readWindow(replacement.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, replacement.frame)
  }

  func testDuplicateWindowReferencesInUndoRecordAreRejectedWithoutWrites() async throws {
    let window = makeWindow("duplicate-undo-reference")
    let (sut, windows, _, configuration) = service([window])
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(reference: window.reference, before: window.frame, expectedAfter: window.frame),
        UndoEntry(reference: window.reference, before: window.frame, expectedAfter: window.frame),
      ])
    await configuration.seedUndoRecord(record)
    do {
      _ = try await sut.undoLatest()
      XCTFail("Expected duplicate references to be rejected")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .invalidUndoRecord)
    }
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testUndoConfirmationAndReadbackMismatchAreReportedWithoutLosingJournal() async throws {
    let window = makeWindow("a")
    let expected = Rect2D(x: 0, y: 0, width: 1_000, height: 700)
    let manual = Rect2D(x: 900, y: 300, width: 220, height: 140)
    let (sut, store, _, configuration) = service(
      [window], partialWriteFailures: [window.reference])
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expected,
          verification: .confirmed)
      ])
    await store.seedFrame(manual, for: window.reference)
    await configuration.seedUndoRecord(record)
    let conflict = try await sut.undoLatest()
    XCTAssertEqual(conflict.items, [.conflict(window.reference, current: manual)])
    let attemptedWriteCount = await store.attemptedWriteCount()
    XCTAssertEqual(attemptedWriteCount, 0)

    let failed = try await sut.undoLatest(confirming: [window.reference])
    guard case .failed(let reference, _) = failed.items.first else {
      return XCTFail("Expected confirmed write failure to be reported")
    }
    XCTAssertEqual(reference, window.reference)
    let storedRecord = await configuration.storedUndoRecord()
    XCTAssertEqual(storedRecord?.entries.count, 1)
  }

  func testCancelledBatchKeepsCompletedUndoAndSkipsRemainingWindows() async throws {
    let first = makeWindow("a")
    let second = makeWindow("b", x: 500)
    let (sut, store, _, _) = service([first, second])
    let layout = LayoutDefinition(
      id: "two", name: "Two",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0, first: .region(RegionID("left")),
        second: .region(RegionID("right"))))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(
          regionID: RegionID("right"),
          rule: WindowMatchRule(explicitReference: second.reference)),
      ])
    let barrier = await store.pauseNextWrite()
    let task = Task { try await sut.commit(plan, confirmed: true) }
    await barrier.waitUntilStarted()
    task.cancel()
    await barrier.release()
    let result = try await task.value
    XCTAssertTrue(
      result.items.contains { item in
        if case .succeeded(let reference, _) = item { return reference == first.reference }
        return false
      })
    XCTAssertTrue(result.items.contains(.skipped(RegionID("right"), reason: "cancelled")))
    XCTAssertEqual(result.undoRecord?.entries.map(\.reference), [first.reference])
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 1)
  }

  func testSelectedCandidateMustStillMatchAndPlanWithoutIdentityCannotWrite() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let binding = WindowBinding(
      regionID: RegionID("left"), rule: WindowMatchRule(explicitReference: window.reference))
    let accepted = try await sut.prepare(
      layout: layout, displayID: "main", bindings: [binding],
      selections: [RegionID("left"): window.reference])
    XCTAssertEqual(accepted.entries.first?.reference, window.reference)

    let malformed = WindowPlan(
      layoutID: layout.id, displayID: "main", topologyVersion: 1,
      entries: [
        WindowPlanEntry(
          regionID: RegionID("left"), reference: nil, originalFrame: nil,
          targetFrame: display.usableFrame, status: .pending)
      ])
    do {
      _ = try await sut.commit(malformed, confirmed: true)
      XCTFail("Expected malformed identity to invalidate the plan")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writeCount = await store.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testCommitRejectsForgedPlanWithDuplicatePendingReferenceBeforeAnyWrite() async throws {
    let window = makeWindow("duplicate-action")
    let (sut, store, _, configuration) = service([window])
    let firstRegion = RegionID("first")
    let secondRegion = RegionID("second")
    let forgedPlan = WindowPlan(
      layoutID: "forged", displayID: display.id, topologyVersion: 1,
      entries: [
        WindowPlanEntry(
          regionID: firstRegion, reference: window.reference, originalFrame: window.frame,
          targetFrame: Rect2D(x: 0, y: 0, width: 500, height: 700), status: .pending),
        WindowPlanEntry(
          regionID: secondRegion, reference: window.reference, originalFrame: window.frame,
          targetFrame: Rect2D(x: 500, y: 0, width: 500, height: 700), status: .pending),
      ])

    do {
      _ = try await sut.commit(forgedPlan, confirmed: true)
      XCTFail("A mutable plan with duplicate references must be rejected")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let attemptedWrites = await store.attemptedWriteCount()
    XCTAssertEqual(attemptedWrites, 0)
    let undoRecord = try await configuration.latestUndoRecord()
    XCTAssertNil(undoRecord)
  }

  func testCommitRejectsForgedTargetGeometryBeforeAnyWriteOrUndoJournal() async throws {
    let window = makeWindow("forged-target")
    let (sut, store, _, configuration) = service([window])
    let region = RegionID("target")
    let layout = LayoutDefinition(id: "safe-target", name: "Safe Target", root: .region(region))
    let binding = WindowBinding(
      regionID: region, rule: WindowMatchRule(explicitReference: window.reference))
    let invalidTargets = [
      Rect2D(x: -2, y: 0, width: 500, height: 500),
      Rect2D(x: 500, y: 0, width: 501, height: 500),
      Rect2D(x: 10, y: 10, width: 0, height: 500),
      Rect2D(x: 10, y: 10, width: .infinity, height: 500),
    ]

    for target in invalidTargets {
      var plan = try await sut.prepare(layout: layout, displayID: display.id, bindings: [binding])
      plan.entries[0].targetFrame = target
      do {
        _ = try await sut.commit(plan, confirmed: true)
        XCTFail("A forged target frame must be rejected before writing")
      } catch let error as CommandServiceError {
        XCTAssertEqual(error, .planInvalidated)
      }
      let writeCount = await store.writeCount()
      let undoRecord = try await configuration.latestUndoRecord()
      XCTAssertEqual(writeCount, 0)
      XCTAssertNil(undoRecord)
    }
  }

  func testWriteFailureWithUnavailableReadbackMarksUndoStateUnknown() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window], rejected: [window.reference])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: window.reference))
      ])
    await store.makeReadUnavailable(on: 3)
    let result = try await sut.commit(plan, confirmed: true)
    XCTAssertEqual(result.undoRecord?.entries.first?.verification, .unknown)
    XCTAssertTrue(
      result.items.contains(
        .failed(
          window.reference, reason: "window-operation-failed;readback-unavailable", actual: nil)))
  }

  func testUndoReadbackMismatchUpdatesRecoveryAndSafeRetryCompletes() async throws {
    let window = makeWindow("a")
    let (sut, store, _, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: window.reference))
      ])
    let committed = try await sut.commit(plan, confirmed: true)
    let partialRestore = Rect2D(
      x: window.frame.minX, y: window.frame.minY + 15,
      width: window.frame.width - 40, height: window.frame.height)
    await store.overrideSuccessfulWrite(on: 2, with: partialRestore)
    let firstUndo = try await sut.undoLatest()
    guard
      case .failed(let failedReference, reason: "undo-readback-mismatch") = firstUndo.items.first
    else {
      return XCTFail("Expected a visible partial restore failure")
    }
    XCTAssertEqual(failedReference, window.reference)
    XCTAssertEqual(firstUndo.recoveryRecord?.entries.first?.expectedAfter, partialRestore)

    let retry = try await sut.undoLatest(recoveryRecord: firstUndo.recoveryRecord)
    XCTAssertEqual(retry.items, [.restored(window.reference)])
    let snapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    XCTAssertEqual(snapshot?.frame, window.frame)
    XCTAssertNotNil(committed.undoRecord)
  }

  func testUndoWaitsForVisibleDisplayChoiceWhenOriginalDisplayIsDisconnected() async throws {
    let window = makeWindow("a")
    let (sut, store, displays, _) = service([window])
    let layout = LayoutDefinition(id: "one", name: "One", root: .region(RegionID("left")))
    let plan = try await sut.prepare(
      layout: layout, displayID: "main",
      bindings: [
        WindowBinding(
          regionID: RegionID("left"),
          rule: WindowMatchRule(explicitReference: window.reference))
      ])
    let committed = try await sut.commit(plan, confirmed: true)
    let replacement = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: 1_000, y: 200, width: 800, height: 600), scale: 2)
    await displays.update(DisplayTopology(version: 2, displays: [replacement]))

    let needsChoice = try await sut.undoLatest()
    guard case .needsDisplaySelection(_, _, let candidates) = needsChoice.items.first else {
      return XCTFail("Expected a visible fallback choice")
    }
    XCTAssertEqual(candidates, [replacement])
    let writesBeforeChoice = await store.writeCount()
    XCTAssertEqual(writesBeforeChoice, 1)

    let restored = try await sut.undoLatest(
      displayChoices: [window.reference: replacement.id], recoveryRecord: needsChoice.recoveryRecord
    )
    XCTAssertEqual(restored.items, [.restored(window.reference)])
    let snapshot = try await store.readWindow(window.reference, timeout: .seconds(1))
    guard let actual = snapshot?.frame else { return XCTFail("Expected a restored window") }
    XCTAssertGreaterThanOrEqual(actual.minX, replacement.usableFrame.minX)
    XCTAssertGreaterThanOrEqual(actual.minY, replacement.usableFrame.minY)
    XCTAssertLessThanOrEqual(actual.maxX, replacement.usableFrame.maxX)
    XCTAssertLessThanOrEqual(actual.maxY, replacement.usableFrame.maxY)
    XCTAssertEqual(committed.undoRecord?.entries.first?.displayID, "main")
  }

  func testCrossDisplayUndoReturnsToTheSourceDisplay() async throws {
    let target = display
    let source = DisplaySnapshot(
      id: "source", name: "Source",
      usableFrame: Rect2D(x: 1_000, y: 0, width: 1_000, height: 700), scale: 2)
    let topology = DisplayTopology(version: 1, displays: [target, source])
    let displays = StubDisplays(topology)
    let original = makeWindow("cross-display", x: 1_200)
    let windows = StubWindows([original])
    let configuration = StubConfiguration()
    let sut = WindowCommandService(
      windows: windows, displays: displays, configuration: configuration,
      mutationLock: UnlockedWindowMutationPort())
    let region = RegionID("whole")
    let plan = try await sut.prepare(
      layout: LayoutDefinition(id: "single", name: "Single", root: .region(region)),
      displayID: target.id,
      bindings: [
        WindowBinding(
          regionID: region, rule: WindowMatchRule(explicitReference: original.reference))
      ])
    XCTAssertEqual(plan.entries.first?.originalDisplayID, source.id)
    XCTAssertEqual(plan.entries.first?.originalDisplayUsableFrame, source.usableFrame)
    let committed = try await sut.commit(plan, confirmed: true)
    XCTAssertEqual(committed.undoRecord?.entries.first?.displayID, source.id)

    let undone = try await sut.undoLatest()
    XCTAssertEqual(undone.items, [.restored(original.reference)])
    let actual = try await windows.readWindow(original.reference, timeout: .seconds(1))
    XCTAssertEqual(actual?.frame, original.frame)
  }

  func testPlanInfersSourceDisplayByOverlapAndLeavesEqualOverlapUnresolved() async throws {
    let main = display
    let external = DisplaySnapshot(
      id: "external", name: "External",
      usableFrame: Rect2D(x: 1_200, y: 0, width: 1_000, height: 700), scale: 2)
    let displays = StubDisplays(DisplayTopology(version: 1, displays: [main, external]))
    let first = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.editor", processSession: "overlap-a", windowToken: "a"),
      frame: Rect2D(x: 850, y: 60, width: 400, height: 300), role: "standard",
      title: "Project A", isResizable: true)
    let second = WindowSnapshot(
      reference: WindowRef(
        bundleIdentifier: "com.example.editor", processSession: "overlap-b", windowToken: "b"),
      frame: Rect2D(x: 900, y: 60, width: 400, height: 300), role: "standard",
      title: "Project B", isResizable: true)
    let windows = StubWindows([first, second])
    let sut = WindowCommandService(
      windows: windows, displays: displays, configuration: StubConfiguration(),
      mutationLock: UnlockedWindowMutationPort())
    let firstRegion = RegionID("first")
    let secondRegion = RegionID("second")
    let layout = LayoutDefinition(
      id: "two-regions", name: "Two Regions",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: 0,
        first: .region(firstRegion), second: .region(secondRegion)))

    let plan = try await sut.prepare(
      layout: layout, displayID: main.id,
      bindings: [
        WindowBinding(
          regionID: firstRegion, rule: WindowMatchRule(explicitReference: first.reference)),
        WindowBinding(
          regionID: secondRegion, rule: WindowMatchRule(explicitReference: second.reference)),
      ])

    XCTAssertEqual(plan.entries.first { $0.regionID == firstRegion }?.originalDisplayID, main.id)
    XCTAssertNil(plan.entries.first { $0.regionID == secondRegion }?.originalDisplayID)
  }

  func testUndoRevalidatesDisplayTopologyImmediatelyBeforeWriting() async throws {
    let window = makeWindow("topology-change")
    let (sut, windows, displays, configuration) = service([window])
    let expected = Rect2D(x: 500, y: 50, width: 400, height: 300)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: window.reference, before: window.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame)
      ])
    await windows.seedFrame(expected, for: window.reference)
    await configuration.seedUndoRecord(record)
    let replacement = DisplaySnapshot(
      id: "replacement", name: "Replacement",
      usableFrame: Rect2D(x: 1_000, y: 0, width: 800, height: 600), scale: 2)
    await windows.changeTopology(
      afterRead: 1, displays: displays,
      to: DisplayTopology(version: 2, displays: [replacement]))

    let result = try await sut.undoLatest()
    guard
      case .needsDisplaySelection(_, _, let candidates) = result.items.first
    else {
      return XCTFail("Expected topology revalidation to request a visible destination")
    }
    XCTAssertEqual(candidates, [replacement])
    let writeCount = await windows.writeCount()
    XCTAssertEqual(writeCount, 0)
    XCTAssertEqual(result.recoveryRecord?.entries.first?.reference, window.reference)
  }

  func testUndoRebindsPersistedReferenceAcrossIndependentCLIProcess() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "session-a",
      windowToken: "old-process-token")
    let freshWindow = makeWindow("new-process-token")
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let (sut, windows, _, configuration) = service([freshWindow])
    await windows.seedFrame(expected, for: freshWindow.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: persistedReference, before: freshWindow.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame,
          windowRole: freshWindow.role, windowTitle: freshWindow.title)
      ])
    await configuration.seedUndoRecord(record)

    let needsSelection = try await sut.undoLatest()
    guard case .needsWindowSelection(_, _, let candidates) = needsSelection.items.first else {
      return XCTFail("Expected an explicit cross-process window choice")
    }
    XCTAssertEqual(candidates.map(\.reference), [freshWindow.reference])
    let writesBeforeSelection = await windows.writeCount()
    XCTAssertEqual(writesBeforeSelection, 0)

    let result = try await sut.undoLatest(
      windowChoices: [persistedReference: freshWindow.reference],
      recoveryRecord: needsSelection.recoveryRecord)
    XCTAssertEqual(result.items, [.restored(freshWindow.reference)])
    let restored = try await windows.readWindow(freshWindow.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, freshWindow.frame)
    XCTAssertEqual(result.recoveryRecord, nil)
  }

  func testUndoRejectsDuplicateCrossProcessWindowRemappingBeforeAnyWrite() async throws {
    let firstPersistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "old-session",
      windowToken: "old-window-a")
    let secondPersistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "old-session",
      windowToken: "old-window-b")
    let freshWindow = makeWindow("new-process-window")
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let (sut, windows, _, configuration) = service([freshWindow])
    await windows.seedFrame(expected, for: freshWindow.reference)
    let originalRecord = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: firstPersistedReference, before: freshWindow.frame,
          expectedAfter: expected, verification: .confirmed, displayID: "main",
          displayUsableFrame: display.usableFrame, windowRole: freshWindow.role,
          windowTitle: freshWindow.title),
        UndoEntry(
          reference: secondPersistedReference,
          before: Rect2D(x: 80, y: 90, width: 300, height: 200), expectedAfter: expected,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame,
          windowRole: freshWindow.role, windowTitle: freshWindow.title),
      ])
    await configuration.seedUndoRecord(originalRecord)

    let result = try await sut.undoLatest(
      windowChoices: [
        firstPersistedReference: freshWindow.reference,
        secondPersistedReference: freshWindow.reference,
      ])

    XCTAssertEqual(result.items.count, 2)
    for item in result.items {
      guard case .needsWindowSelection(_, _, let candidates) = item else {
        return XCTFail("A duplicate mapping must request a distinct window choice")
      }
      XCTAssertEqual(candidates.map { $0.reference }, [freshWindow.reference])
    }
    let writeCount = await windows.writeCount()
    XCTAssertEqual(writeCount, 0)
    XCTAssertEqual(result.recoveryRecord, originalRecord)
    let storedRecord = await configuration.storedUndoRecord()
    XCTAssertEqual(storedRecord, originalRecord)
  }

  func testUndoShowsAllSameIdentityWindowsEvenWhenOnlyOneMatchesExpectedFrame() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "session-a",
      windowToken: "closed-original")
    let replacement = makeWindow("unrelated-same-title")
    let other = makeWindow("other-same-title", x: 720)
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    let (sut, windows, _, configuration) = service([replacement, other])
    await windows.seedFrame(expected, for: replacement.reference)
    await configuration.seedUndoRecord(
      UndoRecord(
        operationID: UUID(),
        entries: [
          UndoEntry(
            reference: persistedReference, before: replacement.frame, expectedAfter: expected,
            verification: .confirmed, displayID: "main",
            displayUsableFrame: display.usableFrame, windowRole: replacement.role,
            windowTitle: replacement.title)
        ]))

    let result = try await sut.undoLatest()
    guard case .needsWindowSelection(_, _, let candidates) = result.items.first else {
      return XCTFail("A matching frame cannot establish window identity")
    }
    XCTAssertEqual(Set(candidates.map(\.reference)), [replacement.reference, other.reference])
    let writes = await windows.writeCount()
    XCTAssertEqual(writes, 0)
  }

  func testUndoRemappingSkipsDuplicatedSnapshotReferences() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "old-session",
      windowToken: "old-token")
    let duplicateReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "fresh-session",
      windowToken: "duplicate-token")
    let duplicateA = WindowSnapshot(
      reference: duplicateReference, frame: Rect2D(x: 40, y: 60, width: 400, height: 300),
      role: "standard", title: "Project", isResizable: true)
    let duplicateB = WindowSnapshot(
      reference: duplicateReference, frame: Rect2D(x: 520, y: 80, width: 360, height: 280),
      role: "standard", title: "Project", isResizable: true)
    let unique = makeWindow("fresh-unique", title: "Other Project", x: 300)
    let (sut, windows, _, configuration) = service([unique])
    await windows.overrideListWindows(with: [duplicateA, unique, duplicateB])
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: persistedReference, before: unique.frame,
          expectedAfter: Rect2D(x: 500, y: 0, width: 1_000, height: 700),
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame,
          windowRole: unique.role, windowTitle: unique.title)
      ])
    await configuration.seedUndoRecord(record)

    let result = try await sut.undoLatest()

    guard case .needsWindowSelection(_, _, let candidates) = result.items.first else {
      return XCTFail("A reference with duplicate snapshots must not be offered for selection")
    }
    XCTAssertEqual(candidates.map(\.reference), [unique.reference])
    XCTAssertFalse(candidates.contains { $0.reference == duplicateReference })
    let writeCount = await windows.writeCount()
    XCTAssertEqual(writeCount, 0)
  }

  func testCrossProcessWindowAndDisplayChoicesSurviveSourceDisplayDisconnect() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "session-a",
      windowToken: "old-process-token")
    let replacementWindow = makeWindow("fresh-token")
    let replacementDisplay = DisplaySnapshot(
      id: "replacement", name: "Replacement",
      usableFrame: Rect2D(x: 0, y: 0, width: 900, height: 650), scale: 2)
    let topology = DisplayTopology(version: 2, displays: [replacementDisplay])
    let windows = StubWindows([replacementWindow])
    let displays = StubDisplays(topology)
    let configuration = StubConfiguration()
    let sut = WindowCommandService(
      windows: windows, displays: displays, configuration: configuration,
      mutationLock: UnlockedWindowMutationPort())
    let expected = Rect2D(x: 500, y: 0, width: 1_000, height: 700)
    await windows.seedFrame(expected, for: replacementWindow.reference)
    let original = Rect2D(x: 1_100, y: 60, width: 400, height: 300)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: persistedReference, before: original, expectedAfter: expected,
          verification: .confirmed, displayID: "disconnected",
          displayUsableFrame: Rect2D(x: 1_000, y: 0, width: 1_000, height: 700),
          windowRole: replacementWindow.role, windowTitle: replacementWindow.title)
      ])
    await configuration.seedUndoRecord(record)

    let needsSelection = try await sut.undoLatest()
    guard case .needsWindowSelection = needsSelection.items.first else {
      return XCTFail("Expected the missing process-local AX reference to need selection")
    }
    let selected = try await sut.undoLatest(
      displayChoices: [persistedReference: replacementDisplay.id],
      windowChoices: [persistedReference: replacementWindow.reference],
      recoveryRecord: needsSelection.recoveryRecord)
    XCTAssertEqual(selected.items, [.restored(replacementWindow.reference)])
    let restored = try await windows.readWindow(replacementWindow.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame.minX ?? -1, 83.33333333333333, accuracy: 0.000_001)
    XCTAssertEqual(restored?.frame.minY ?? -1, 52.5, accuracy: 0.000_001)
    XCTAssertEqual(restored?.frame.size.width ?? -1, original.width)
    XCTAssertEqual(restored?.frame.size.height ?? -1, original.height)
  }

  func testUndoRequiresExplicitSelectionWhenFreshProcessIdentityIsAmbiguous() async throws {
    let persistedReference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "session-a",
      windowToken: "old-process-token")
    let first = makeWindow("fresh-a", x: 60)
    let second = makeWindow("fresh-b", x: 520)
    let (sut, windows, _, configuration) = service([first, second])
    let expected = Rect2D(x: 800, y: 0, width: 200, height: 200)
    await windows.seedFrame(expected, for: first.reference)
    await windows.seedFrame(expected, for: second.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: persistedReference, before: first.frame, expectedAfter: expected,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame,
          windowRole: first.role, windowTitle: first.title)
      ])
    await configuration.seedUndoRecord(record)

    let needsChoice = try await sut.undoLatest()
    guard case .needsWindowSelection(_, _, let candidates) = needsChoice.items.first else {
      return XCTFail("Expected explicit selection for identical fresh-process candidates")
    }
    XCTAssertEqual(candidates.map(\.reference), [first.reference, second.reference])
    let writesBeforeSelection = await windows.writeCount()
    XCTAssertEqual(writesBeforeSelection, 0)

    let selected = try await sut.undoLatest(
      windowChoices: [persistedReference: second.reference],
      recoveryRecord: needsChoice.recoveryRecord)
    XCTAssertEqual(selected.items, [.restored(second.reference)])
    let untouched = try await windows.readWindow(first.reference, timeout: .seconds(1))
    let restored = try await windows.readWindow(second.reference, timeout: .seconds(1))
    XCTAssertEqual(untouched?.frame, expected)
    XCTAssertEqual(restored?.frame, first.frame)
  }

  func testUndoIteratesSafelyWhenEarlierEntryIsConsumed() async throws {
    let first = makeWindow("already-restored")
    let second = makeWindow("still-applied", x: 520)
    let (sut, windows, _, configuration) = service([first, second])
    let expectedSecond = Rect2D(x: 700, y: 40, width: 300, height: 250)
    await windows.seedFrame(expectedSecond, for: second.reference)
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: first.reference, before: first.frame, expectedAfter: first.frame,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame),
        UndoEntry(
          reference: second.reference, before: second.frame, expectedAfter: expectedSecond,
          verification: .confirmed, displayID: "main", displayUsableFrame: display.usableFrame),
      ])
    await configuration.seedUndoRecord(record)

    let result = try await sut.undoLatest()
    XCTAssertEqual(result.items, [.restored(first.reference), .restored(second.reference)])
    XCTAssertNil(result.recoveryRecord)
    let restoredSecond = try await windows.readWindow(second.reference, timeout: .seconds(1))
    XCTAssertEqual(restoredSecond?.frame, second.frame)
  }

  func testSingleWindowSnapPlanNeverMovesTheOtherWindowAndCanBeUndone() async throws {
    let selected = makeWindow("selected")
    let unrelated = makeWindow("unrelated", x: 540)
    let (sut, windows, _, _) = service([selected, unrelated])
    let plan = try await sut.prepareSingleWindow(
      selected.reference, action: .bottomRight, displayID: display.id)
    XCTAssertEqual(plan.entries.count, 1)
    XCTAssertEqual(plan.entries.first?.reference, selected.reference)
    XCTAssertEqual(
      plan.entries.first?.targetFrame,
      Rect2D(x: 500, y: 350, width: 500, height: 350))

    let result = try await sut.commit(plan, confirmed: true)
    guard case .succeeded(let reference, let actual) = result.items.first else {
      return XCTFail("Expected the selected standard window to be repositioned")
    }
    XCTAssertEqual(reference, selected.reference)
    XCTAssertEqual(actual, plan.entries[0].targetFrame)
    let otherBeforeUndo = try await windows.readWindow(unrelated.reference, timeout: .seconds(1))
    XCTAssertEqual(otherBeforeUndo?.frame, unrelated.frame)
    let undone = try await sut.undoLatest()
    XCTAssertEqual(undone.items, [.restored(selected.reference)])
    let selectedAfterUndo = try await windows.readWindow(selected.reference, timeout: .seconds(1))
    let otherAfterUndo = try await windows.readWindow(unrelated.reference, timeout: .seconds(1))
    XCTAssertEqual(selectedAfterUndo?.frame, selected.frame)
    XCTAssertEqual(otherAfterUndo?.frame, unrelated.frame)
  }

  func testCustomSingleWindowTargetUsesSameReadbackAndUndoPath() async throws {
    let selected = makeWindow("custom-target")
    let (sut, windows, _, _) = service([selected])
    let target = Rect2D(x: 125, y: 70, width: 750, height: 560)
    let plan = try await sut.prepareSingleWindowTarget(
      selected.reference, targetFrame: target, displayID: display.id, expectedTopologyVersion: 1)
    XCTAssertEqual(plan.layoutID, "single-window-custom")
    XCTAssertEqual(plan.entries.map(\.targetFrame), [target])

    let result = try await sut.commit(plan, confirmed: true)
    guard case .succeeded(let reference, let actual) = result.items.first else {
      return XCTFail("Expected custom target to be written and read back")
    }
    XCTAssertEqual(reference, selected.reference)
    XCTAssertEqual(actual, target)
    let undo = try await sut.undoLatest()
    XCTAssertEqual(undo.items, [.restored(selected.reference)])
    let restored = try await windows.readWindow(selected.reference, timeout: .seconds(1))
    XCTAssertEqual(restored?.frame, selected.frame)
  }

  func testSingleWindowCommitIsInvalidatedIfTargetBecomesAuxiliaryAfterPreview() async throws {
    let selected = makeWindow("changes-subrole")
    let (sut, windows, _, _) = service([selected])
    let plan = try await sut.prepareSingleWindow(
      selected.reference, action: .leftHalf, displayID: display.id)
    await windows.replaceSnapshot(
      WindowSnapshot(
        reference: selected.reference, frame: selected.frame, role: selected.role,
        kind: .auxiliary, title: selected.title, isResizable: selected.isResizable,
        isMovable: selected.isMovable, isVisible: selected.isVisible,
        isFullScreen: selected.isFullScreen, processIdentifier: selected.processIdentifier))

    do {
      _ = try await sut.commit(plan, confirmed: true)
      XCTFail("A preview must be invalidated if its target becomes auxiliary")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let attemptedWrites = await windows.attemptedWriteCount()
    XCTAssertEqual(attemptedWrites, 0)
  }

  func testCommitRechecksStandardWindowImmediatelyBeforeEachWrite() async throws {
    let selected = makeWindow("changes-before-write")
    let (sut, windows, _, _) = service([selected])
    let plan = try await sut.prepareSingleWindow(
      selected.reference, action: .leftHalf, displayID: display.id)
    await windows.makeAuxiliary(onRead: 2)

    let result = try await sut.commit(plan, confirmed: true)

    XCTAssertTrue(result.wasInvalidated)
    XCTAssertEqual(result.items, [.skipped(RegionID("window"), reason: "plan-invalidated")])
    let attemptedWrites = await windows.attemptedWriteCount()
    XCTAssertEqual(attemptedWrites, 0)
  }

  func testCustomSingleWindowTargetOutsideUsableAreaIsRejectedBeforeMutation() async throws {
    let selected = makeWindow("custom-target-invalid")
    let (sut, windows, _, _) = service([selected])
    do {
      _ = try await sut.prepareSingleWindowTarget(
        selected.reference, targetFrame: Rect2D(x: -1, y: 0, width: 200, height: 200),
        displayID: display.id)
      XCTFail("A custom target must fit within the usable display area")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .invalidTargetFrame)
    }
    let writes = await windows.attemptedWriteCount()
    XCTAssertEqual(writes, 0)
  }

  func testSingleWindowSnapSkipsUnavailableAndAuxiliaryTargetsWithoutWrites() async throws {
    let panel = makeWindow("panel", kind: .auxiliary)
    let (sut, windows, _, _) = service([panel])
    do {
      _ = try await sut.prepareSingleWindow(panel.reference, action: .leftHalf, displayID: "main")
      XCTFail("Expected an auxiliary window reference to be rejected")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writes = await windows.attemptedWriteCount()
    XCTAssertEqual(writes, 0)
  }

  func testSingleWindowSnapRejectsDisplayTopologyChangedWhileSelectorWasOpen() async throws {
    let selected = makeWindow("selected")
    let (sut, windows, displays, _) = service([selected])
    await displays.update(DisplayTopology(version: 2, displays: [display]))

    do {
      _ = try await sut.prepareSingleWindow(
        selected.reference, action: .leftHalf, displayID: display.id,
        expectedTopologyVersion: 1)
      XCTFail("A snap preview must be invalidated when the display topology changes")
    } catch let error as CommandServiceError {
      XCTAssertEqual(error, .planInvalidated)
    }
    let writes = await windows.attemptedWriteCount()
    XCTAssertEqual(writes, 0)
  }
}

import Foundation
import PaneSketchDomain
@testable import PaneSketchInfrastructure
import XCTest

private actor MutationLockProbe {
  private var active = 0
  private var maximumActive = 0

  func enter() {
    active += 1
    maximumActive = max(maximumActive, active)
  }

  func leave() { active -= 1 }
  func maximum() -> Int { maximumActive }
}

private actor CompletionFlag {
  private var outcome: Bool?

  func mark(succeeded: Bool = true) { outcome = succeeded }
  func value() -> Bool { outcome != nil }
  func result() -> Bool? { outcome }
}

private actor ReadCancellationGate {
  private var blocked = false
  private var continuation: CheckedContinuation<Void, Never>?

  func wait() async {
    await withCheckedContinuation { continuation in
      blocked = true
      self.continuation = continuation
    }
  }

  func waitUntilBlocked() async {
    while !blocked { await Task.yield() }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

private actor AsyncSignal {
  private var isSignalled = false

  func signal() { isSignalled = true }

  func wait(timeout: Duration = .seconds(5)) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !isSignalled {
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
    }
    return true
  }
}

private actor LockWaiterSignals {
  private var enqueueCount = 0
  let second = AsyncSignal()
  let third = AsyncSignal()

  func recordEnqueue() async {
    enqueueCount += 1
    if enqueueCount == 1 { await second.signal() }
    if enqueueCount == 2 { await third.signal() }
  }
}

final class FileConfigurationStoreTests: XCTestCase {
  func testLayoutTransferReaderPropagatesCancellationBeforeReading() async throws {
    let (directory, fileURL) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(repeating: 0x61, count: 256_000).write(to: fileURL)

    let gate = ReadCancellationGate()
    let reader = SafeLayoutTransferFileReader()
    let task = Task {
      await gate.wait()
      return try await reader.readRegularFile(at: fileURL, maximumBytes: 512_000)
    }
    await gate.waitUntilBlocked()
    task.cancel()
    await gate.release()

    do {
      _ = try await task.value
      XCTFail("Expected cancellation to stop the read before returning data")
    } catch is CancellationError {
      XCTAssertTrue(true)
    }
  }

  private func waitForCompletion(
    _ completion: CompletionFlag, timeout: Duration = .seconds(5)
  ) async -> Bool? {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await completion.result() == nil {
      guard ContinuousClock.now < deadline else { return nil }
      do { try await Task.sleep(for: .milliseconds(1)) } catch { return nil }
    }
    return await completion.result()
  }

  private func makeTemporaryURL() throws -> (URL, URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return (directory, directory.appendingPathComponent("configuration.json"))
  }

  private func sampleLayout(id: String = "sample", name: String = "Sample") -> LayoutDefinition {
    LayoutDefinition(id: id, name: name, root: .region(RegionID("main")))
  }

  func testLayoutsAndUndoJournalPersistAcrossStoreInstances() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let layout = sampleLayout()
    let reference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "session", windowToken: "window")
    let record = UndoRecord(
      operationID: UUID(),
      entries: [
        UndoEntry(
          reference: reference,
          before: Rect2D(x: 1, y: 2, width: 300, height: 200),
          expectedAfter: Rect2D(x: 0, y: 0, width: 500, height: 400),
          verification: .confirmed,
        )
      ])
    let writer = FileConfigurationStore(fileURL: url)
    try await writer.saveLayout(layout)
    try await writer.saveUndoRecord(record)
    let reader = FileConfigurationStore(fileURL: url)
    let layouts = try await reader.allLayouts()
    let undo = try await reader.latestUndoRecord()
    XCTAssertEqual(layouts, [layout])
    XCTAssertEqual(undo, record)
    try await reader.markUndoRecordConsumed(record.id)
    let consumedReader = FileConfigurationStore(fileURL: url)
    let latest = try await consumedReader.latestUndoRecord()
    XCTAssertNil(latest)
  }

  func testCustomSnapZonesPersistAndOverlappingTriggersAreRejected() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = SnapZoneDefinition(
      id: "top-left", name: "Top left", displayID: "main",
      triggerRegion: Rect2D(x: 0, y: 0, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0, y: 0, width: 0.5, height: 0.5))
    let second = SnapZoneDefinition(
      id: "bottom-right", name: "Bottom right", displayID: "main",
      triggerRegion: Rect2D(x: 0.8, y: 0.8, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    let writer = FileConfigurationStore(fileURL: url)

    try await writer.saveSnapZones([first, second])
    let reader = FileConfigurationStore(fileURL: url)
    let loadedZones = try await reader.snapZones()
    XCTAssertEqual(loadedZones, [first, second])

    let overlap = SnapZoneDefinition(
      id: "overlap", name: "Overlap", displayID: "main",
      triggerRegion: Rect2D(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0, y: 0, width: 1, height: 1))
    do {
      try await writer.saveSnapZones([first, overlap])
      XCTFail("Overlapping custom triggers must be rejected")
    } catch let error as SnapZoneValidationError {
      XCTAssertEqual(error, .overlappingTriggers("top-left", "overlap"))
    }
    let afterRejectedSave = try await reader.snapZones()
    XCTAssertEqual(afterRejectedSave, [first, second])
  }

  func testConcurrentLiveStoresReloadUnderLockAndPreserveBothUpdates() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstStore = FileConfigurationStore(fileURL: url)
    let secondStore = FileConfigurationStore(fileURL: url)
    let firstInitialLayouts = try await firstStore.allLayouts()
    let secondInitialLayouts = try await secondStore.allLayouts()
    XCTAssertTrue(firstInitialLayouts.isEmpty)
    XCTAssertTrue(secondInitialLayouts.isEmpty)

    let firstLayout = sampleLayout(id: "first", name: "First")
    let secondLayout = sampleLayout(id: "second", name: "Second")
    async let firstSave: Void = firstStore.saveLayout(firstLayout)
    async let secondSave: Void = secondStore.saveLayout(secondLayout)
    try await firstSave
    try await secondSave

    let savedLayouts = try await FileConfigurationStore(fileURL: url).allLayouts()
    XCTAssertEqual(Set(savedLayouts.map(\.id)), ["first", "second"])
  }

  func testConcurrentImportsWithSameSourceIDBothReceiveDistinctStoredIDs() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstStore = FileConfigurationStore(fileURL: url)
    let secondStore = FileConfigurationStore(fileURL: url)
    let firstLayout = sampleLayout(id: "shared-source-id", name: "First Imported")
    let secondLayout = sampleLayout(id: "shared-source-id", name: "Second Imported")

    async let first = firstStore.insertImportedLayout(firstLayout)
    async let second = secondStore.insertImportedLayout(secondLayout)
    let inserted = try await [first, second]
    XCTAssertEqual(Set(inserted.map(\.name)), ["First Imported", "Second Imported"])
    XCTAssertEqual(Set(inserted.map(\.id)).count, 2)
    let stored = try await FileConfigurationStore(fileURL: url).allLayouts()
    XCTAssertEqual(Set(stored.map(\.id)), Set(inserted.map(\.id)))
    XCTAssertEqual(Set(stored.map(\.name)), Set(inserted.map(\.name)))
  }

  func testWindowMutationLockSerializesStoresWithDifferentConfigurationPaths() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstStore = FileConfigurationStore(fileURL: url)
    let secondStore = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("alternate-cli-configuration.json"))
    let probe = MutationLockProbe()
    let firstAcquired = AsyncSignal()
    let releaseFirst = AsyncSignal()
    let secondWaiting = AsyncSignal()
    let firstCompletion = CompletionFlag()
    let secondCompletion = CompletionFlag()
    await secondStore.setMutationLockWaitObserverForTesting { await secondWaiting.signal() }

    _ = Task {
      do {
        try await firstStore.withWindowMutationLock(timeout: .seconds(2)) {
          await probe.enter()
          await firstAcquired.signal()
          _ = await releaseFirst.wait()
          await probe.leave()
        }
        await firstCompletion.mark()
      } catch {
        await firstCompletion.mark(succeeded: false)
      }
    }
    let firstDidAcquire = await firstAcquired.wait()
    XCTAssertTrue(firstDidAcquire)
    _ = Task {
      do {
        try await secondStore.withWindowMutationLock(timeout: .seconds(2)) {
          await probe.enter()
          await probe.leave()
        }
        await secondCompletion.mark()
      } catch {
        await secondCompletion.mark(succeeded: false)
      }
    }
    let secondWasWaiting = await secondWaiting.wait()
    XCTAssertTrue(secondWasWaiting)
    let maximumBeforeRelease = await probe.maximum()
    XCTAssertEqual(maximumBeforeRelease, 1)
    await releaseFirst.signal()
    let firstResult = await waitForCompletion(firstCompletion)
    let secondResult = await waitForCompletion(secondCompletion)
    let maximumConcurrentSections = await probe.maximum()
    XCTAssertEqual(firstResult, true)
    XCTAssertEqual(secondResult, true)
    XCTAssertEqual(maximumConcurrentSections, 1)
  }

  func testWorkspaceConfigurationEditsWaitForWindowMutationLock() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let holder = FileConfigurationStore(fileURL: url)
    let writer = FileConfigurationStore(fileURL: url)
    let flag = CompletionFlag()
    let holderAcquired = AsyncSignal()
    let releaseHolder = AsyncSignal()
    let writerWaiting = AsyncSignal()
    let lockCompletion = CompletionFlag()
    await writer.setMutationLockWaitObserverForTesting { await writerWaiting.signal() }
    let workspace = WorkspaceDefinition(
      id: "workspace", name: "Workspace", layoutID: "layout", displayID: "main", bindings: [],
      mode: .hybrid)

    _ = Task {
      do {
        try await holder.withWindowMutationLock(timeout: .seconds(2)) {
          await holderAcquired.signal()
          _ = await releaseHolder.wait()
        }
        await lockCompletion.mark()
      } catch {
        await lockCompletion.mark(succeeded: false)
      }
    }
    let holderDidAcquire = await holderAcquired.wait()
    XCTAssertTrue(holderDidAcquire)
    _ = Task {
      do {
        try await writer.saveWorkspace(workspace)
        await flag.mark()
      } catch {
        await flag.mark(succeeded: false)
      }
    }
    let writerDidWait = await writerWaiting.wait()
    XCTAssertTrue(writerDidWait)
    let completedBeforeRelease = await flag.value()
    XCTAssertFalse(completedBeforeRelease)

    await releaseHolder.signal()
    let lockResult = await waitForCompletion(lockCompletion)
    let saveResult = await waitForCompletion(flag)
    let completedAfterRelease = await flag.value()
    let storedWorkspaces = try await writer.allWorkspaces()
    XCTAssertEqual(lockResult, true)
    XCTAssertEqual(saveResult, true)
    XCTAssertTrue(completedAfterRelease)
    XCTAssertEqual(storedWorkspaces, [workspace])
  }

  func testCancelledGrantedProcessLockWaiterTransfersLockToNextWaiter() async throws {
    let registry = ProcessFileLockRegistry.shared
    let key = "PaneSketchProcessLock-\(UUID().uuidString)"
    let firstAcquired = AsyncSignal()
    let releaseFirst = AsyncSignal()
    let grantPaused = AsyncSignal()
    let continueGrant = AsyncSignal()
    let thirdAcquired = AsyncSignal()
    let firstCompletion = CompletionFlag()
    let secondCompletion = CompletionFlag()
    let thirdCompletion = CompletionFlag()
    let enqueues = LockWaiterSignals()
    await registry.setWaiterObserversForTesting(
      onEnqueue: { observedKey in
        guard observedKey == key else { return }
        Task { await enqueues.recordEnqueue() }
      },
      beforeResume: { observedKey in
        guard observedKey == key else { return }
        await grantPaused.signal()
        _ = await continueGrant.wait()
      })

    _ = Task {
      do {
        try await registry.acquire(key, until: ContinuousClock.now.advanced(by: .seconds(3)))
        await firstAcquired.signal()
        _ = await releaseFirst.wait()
        await registry.release(key)
        await firstCompletion.mark()
      } catch {
        await firstCompletion.mark(succeeded: false)
      }
    }
    let firstDidAcquire = await firstAcquired.wait()
    XCTAssertTrue(firstDidAcquire)

    let second = Task {
      var didAcquire = false
      do {
        try await registry.acquire(key, until: ContinuousClock.now.advanced(by: .seconds(3)))
        didAcquire = true
        try Task.checkCancellation()
        await registry.release(key)
        didAcquire = false
        await secondCompletion.mark()
      } catch {
        if didAcquire { await registry.release(key) }
        await secondCompletion.mark(succeeded: false)
      }
    }
    let secondWasQueued = await enqueues.second.wait()
    XCTAssertTrue(secondWasQueued)
    _ = Task {
      do {
        try await registry.acquire(key, until: ContinuousClock.now.advanced(by: .seconds(3)))
        await thirdAcquired.signal()
        await registry.release(key)
        await thirdCompletion.mark()
      } catch {
        await thirdCompletion.mark(succeeded: false)
      }
    }
    let thirdWasQueued = await enqueues.third.wait()
    XCTAssertTrue(thirdWasQueued)

    await releaseFirst.signal()
    let grantWasPaused = await grantPaused.wait()
    XCTAssertTrue(grantWasPaused)
    second.cancel()
    await continueGrant.signal()

    let secondResult = await waitForCompletion(secondCompletion)
    let thirdDidAcquire = await thirdAcquired.wait()
    let firstResult = await waitForCompletion(firstCompletion)
    let thirdResult = await waitForCompletion(thirdCompletion)
    XCTAssertEqual(secondResult, false)
    XCTAssertTrue(thirdDidAcquire)
    XCTAssertEqual(firstResult, true)
    XCTAssertEqual(thirdResult, true)
    await registry.setWaiterObserversForTesting(onEnqueue: nil, beforeResume: nil)
  }

  func testSavingConfigurationPreservesExistingDirectoryPermissions() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchPermissions-\(UUID().uuidString)", isDirectory: true)
    let directory = root.appendingPathComponent("Shared", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.setAttributes(
      [.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: directory.path)
    let beforeAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
    let before = beforeAttributes[.posixPermissions] as? NSNumber
    let store = FileConfigurationStore(
      fileURL: directory.appendingPathComponent("configuration.json"))
    try await store.saveLayout(sampleLayout())
    let afterAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
    let after = afterAttributes[.posixPermissions] as? NSNumber
    XCTAssertEqual(before?.intValue, 0o755)
    XCTAssertEqual(after?.intValue, before?.intValue)
  }

  func testStoreRejectsInvalidLayoutBeforeWriting() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: url)
    let invalid = LayoutDefinition(
      id: "invalid", name: "Invalid",
      root: .split(
        axis: .horizontal, ratio: 0.5, gap: -1,
        first: .region(RegionID("a")), second: .region(RegionID("b"))))

    do {
      try await store.saveLayout(invalid)
      XCTFail("Expected invalid layout to be rejected")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .invalidLayout)
    }
    let savedLayouts = try await store.allLayouts()
    XCTAssertTrue(savedLayouts.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  func testWorkspaceStorageDropsProcessSessionWindowReferences() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reference = WindowRef(
      bundleIdentifier: "com.example.editor", processSession: "private-session",
      windowToken: "volatile-window")
    let workspace = WorkspaceDefinition(
      id: "work", name: "Work", layoutID: "sample", displayID: "display",
      bindings: [
        WindowBinding(
          regionID: RegionID("editor"),
          rule: WindowMatchRule(
            explicitReference: reference, role: "standard", titleEquals: "Project Alpha"))
      ])
    let store = FileConfigurationStore(fileURL: url)
    try await store.saveWorkspace(workspace)
    let loaded = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    XCTAssertNil(loaded.first?.bindings.first?.rule.explicitReference)
    XCTAssertEqual(loaded.first?.bindings.first?.rule.bundleIdentifier, "com.example.editor")
    XCTAssertEqual(loaded.first?.bindings.first?.rule.role, "standard")
    XCTAssertEqual(loaded.first?.bindings.first?.rule.titleEquals, "Project Alpha")
  }

  func testWorkspaceDisplayTopologyShapeRoundTripsAndLegacyWorkspaceDefaultsToNil() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let topology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-display", name: "Private display name",
          usableFrame: Rect2D(x: 0, y: 24, width: 1_900, height: 1_056),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2)
      ])
    let shape = try DisplayTopologyShape(topology: topology)
    let workspace = WorkspaceDefinition(
      id: "work", name: "Work", layoutID: "sample", displayID: "saved-display",
      displayTopologyShape: shape, bindings: [])
    let store = FileConfigurationStore(fileURL: url)
    try await store.saveWorkspace(workspace)
    let loaded = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    XCTAssertEqual(loaded.first?.displayTopologyShape, shape)

    let legacyURL = url.deletingLastPathComponent().appendingPathComponent("legacy.json")
    let legacyWorkspace: [String: Any] = [
      "id": "legacy", "name": "Legacy", "layoutID": "sample",
      "displayID": "opaque-display", "bindings": [],
    ]
    let document: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "workspaces": [legacyWorkspace],
      "undoRecords": [], "consumedUndoRecordIDs": [],
    ]
    try JSONSerialization.data(withJSONObject: document).write(to: legacyURL)
    let legacy = try await FileConfigurationStore(fileURL: legacyURL).allWorkspaces()
    XCTAssertNil(legacy.first?.displayTopologyShape)
  }

  func testCorruptWorkspaceTopologyShapeIsRejectedAtConfigurationBoundary() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let topology = DisplayTopology(
      version: 1,
      displays: [
        DisplaySnapshot(
          id: "saved-main", name: "Main",
          usableFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080),
          fullFrame: Rect2D(x: 0, y: 0, width: 1_920, height: 1_080), scale: 2),
        DisplaySnapshot(
          id: "saved-side", name: "Side",
          usableFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024),
          fullFrame: Rect2D(x: 1_920, y: 0, width: 1_280, height: 1_024), scale: 1),
      ])
    let workspace = WorkspaceDefinition(
      id: "malformed-topology", name: "Malformed", layoutID: "layout", displayID: "saved-main",
      displayTopologyShape: try DisplayTopologyShape(topology: topology), bindings: [])
    var workspaceObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
    var shape = try XCTUnwrap(workspaceObject["displayTopologyShape"] as? [String: Any])
    var descriptors = try XCTUnwrap(shape["descriptors"] as? [[String: Any]])
    descriptors[1]["displayID"] = "saved-main"
    shape["descriptors"] = descriptors
    workspaceObject["displayTopologyShape"] = shape
    let document: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "workspaces": [workspaceObject],
      "undoRecords": [], "consumedUndoRecordIDs": [],
    ]
    try JSONSerialization.data(withJSONObject: document).write(to: url)

    do {
      _ = try await FileConfigurationStore(fileURL: url).allWorkspaces()
      XCTFail("A duplicate saved display identifier must invalidate the configuration")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .corruptConfiguration)
    }
  }

  func testDecodingWorkspaceDropsTransientReferencesFromExistingConfiguration() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "undoRecords": [],
      "consumedUndoRecordIDs": [],
      "workspaces": [
        [
          "id": "work", "name": "Work", "layoutID": "layout",
          "displayID": "display",
          "bindings": [
            [
              "regionID": ["rawValue": "editor"],
              "rule": [
                "explicitReference": [
                  "bundleIdentifier": "example.editor",
                  "processSession": "private-session", "windowToken": "private-token",
                ],
                "bundleIdentifier": "example.editor", "isExcluded": false,
              ],
            ]
          ],
        ]
      ],
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: url)

    let workspaces = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    let rule = try XCTUnwrap(workspaces.first?.bindings.first?.rule)
    XCTAssertNil(rule.explicitReference)
    XCTAssertEqual(rule.bundleIdentifier, "example.editor")
    let primary = String(decoding: try Data(contentsOf: url), as: UTF8.self)
    let backup = String(
      decoding: try Data(contentsOf: url.appendingPathExtension("backup")), as: UTF8.self)
    XCTAssertFalse(primary.contains("private-token"))
    XCTAssertFalse(backup.contains("private-token"))
  }

  func testSchemaOneLegacyExcludedBindingIsPersistentlyMigratedToExclusionRules() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "undoRecords": [],
      "consumedUndoRecordIDs": [],
      "workspaces": [
        [
          "id": "work", "name": "Work", "layoutID": "layout",
          "displayID": "display",
          "bindings": [
            [
              "regionID": ["rawValue": "browser"],
              "rule": ["bundleIdentifier": "example.browser", "isExcluded": true],
            ]
          ],
        ]
      ],
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: url)

    let workspaces = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    let workspace = try XCTUnwrap(workspaces.first)
    XCTAssertTrue(workspace.bindings.isEmpty)
    XCTAssertEqual(
      workspace.exclusionRules,
      [WindowMatchRule(bundleIdentifier: "example.browser", isExcluded: true)])
    for location in [url, url.appendingPathExtension("backup")] {
      let data = try Data(contentsOf: location)
      let document = try XCTUnwrap(
        try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let persistedWorkspaces = try XCTUnwrap(document["workspaces"] as? [[String: Any]])
      let persistedWorkspace = try XCTUnwrap(persistedWorkspaces.first)
      XCTAssertTrue((persistedWorkspace["bindings"] as? [[String: Any]] ?? []).isEmpty)
      XCTAssertEqual((persistedWorkspace["exclusionRules"] as? [[String: Any]])?.count, 1)
    }
  }

  func testSchemaOneExclusionRuleWithTransientReferenceIsPersistentlySanitized() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "undoRecords": [],
      "consumedUndoRecordIDs": [],
      "workspaces": [
        [
          "id": "work", "name": "Work", "layoutID": "layout",
          "displayID": "display", "bindings": [],
          "exclusionRules": [
            [
              "explicitReference": [
                "bundleIdentifier": "example.browser", "processSession": "private-session",
                "windowToken": "private-token",
              ],
              "role": "standard", "titleEquals": "Project", "isExcluded": true,
            ]
          ],
        ]
      ],
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: url)

    let workspaces = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    let rule = try XCTUnwrap(workspaces.first?.exclusionRules.first)
    XCTAssertNil(rule.explicitReference)
    XCTAssertEqual(rule.bundleIdentifier, "example.browser")
    XCTAssertEqual(rule.role, "standard")
    XCTAssertEqual(rule.titleEquals, "Project")
    XCTAssertTrue(rule.isExcluded)
    for location in [url, url.appendingPathExtension("backup")] {
      let encoded = String(decoding: try Data(contentsOf: location), as: UTF8.self)
      XCTAssertFalse(encoded.contains("private-session"))
      XCTAssertFalse(encoded.contains("private-token"))
    }
  }

  func testSchemaOneDuplicateExclusionRulesArePersistentlyDeduplicated() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let rule: [String: Any] = [
      "bundleIdentifier": "example.browser", "role": "standard", "isExcluded": true,
    ]
    let root: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "undoRecords": [],
      "consumedUndoRecordIDs": [],
      "workspaces": [
        [
          "id": "work", "name": "Work", "layoutID": "layout",
          "displayID": "display", "bindings": [], "exclusionRules": [rule, rule],
        ]
      ],
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: url)

    let workspaces = try await FileConfigurationStore(fileURL: url).allWorkspaces()
    let workspace = try XCTUnwrap(workspaces.first)
    XCTAssertEqual(workspace.exclusionRules.count, 1)
    for location in [url, url.appendingPathExtension("backup")] {
      let data = try Data(contentsOf: location)
      let document = try XCTUnwrap(
        try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let workspaces = try XCTUnwrap(document["workspaces"] as? [[String: Any]])
      let stored = try XCTUnwrap(workspaces.first?["exclusionRules"] as? [[String: Any]])
      XCTAssertEqual(stored.count, 1)
    }
  }

  func testDuplicatePersistedWorkspaceBindingsAreRejected() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reference = WindowRef(
      bundleIdentifier: "example.editor", processSession: "session", windowToken: "window")
    let binding = WindowBinding(
      regionID: RegionID("editor"), rule: WindowMatchRule(explicitReference: reference))
    let workspace = WorkspaceDefinition(
      id: "work", name: "Work", layoutID: "layout", displayID: "display",
      bindings: [binding])
    let workspaceObject = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
    let bindingObject = try XCTUnwrap(
      (workspaceObject["bindings"] as? [[String: Any]])?.first)
    var duplicateWorkspace = workspaceObject
    duplicateWorkspace["bindings"] = [bindingObject, bindingObject]
    let root: [String: Any] = [
      "schemaVersion": 1, "layouts": [], "undoRecords": [],
      "consumedUndoRecordIDs": [], "workspaces": [duplicateWorkspace],
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: url)
    do {
      _ = try await FileConfigurationStore(fileURL: url).allWorkspaces()
      XCTFail("Expected duplicate bindings to be rejected")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .invalidWorkspaceBindings)
    }
  }

  func testCorruptPrimaryRecoversBackupAndPreservesLastGoodLayout() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let writer = FileConfigurationStore(fileURL: url)
    try await writer.saveLayout(sampleLayout(name: "First"))
    try await writer.saveLayout(sampleLayout(name: "Second"))
    try Data("{broken".utf8).write(to: url, options: .atomic)
    let recovered = FileConfigurationStore(fileURL: url)
    let layouts = try await recovered.allLayouts()
    XCTAssertEqual(layouts.first?.name, "First")
    let mainData = try Data(contentsOf: url)
    XCTAssertNoThrow(try JSONSerialization.jsonObject(with: mainData))
  }

  func testOversizedPrimaryAndBackupAreRejectedWithoutReplacingEitherFile() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: url)
    try await store.saveLayout(sampleLayout(name: "First"))

    let oversized = Data(repeating: 0x20, count: FileConfigurationStore.maximumBytes + 1)
    try oversized.write(to: url, options: .atomic)
    do {
      _ = try await store.allLayouts()
      XCTFail("Expected the oversized primary document to be rejected")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .fileTooLarge)
    }
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
      NSNumber(value: oversized.count))

    let backupTestURL = directory.appendingPathComponent("backup-configuration.json")
    let backupStore = FileConfigurationStore(fileURL: backupTestURL)
    try await backupStore.saveLayout(sampleLayout(name: "First backup source"))
    try await backupStore.saveLayout(sampleLayout(name: "Second backup source"))
    let backupURL = backupTestURL.appendingPathExtension("backup")
    try Data("{broken".utf8).write(to: backupTestURL, options: .atomic)
    try oversized.write(to: backupURL, options: .atomic)
    do {
      _ = try await backupStore.allLayouts()
      XCTFail("Expected the oversized backup document to be rejected")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .fileTooLarge)
    }
    XCTAssertEqual(try Data(contentsOf: backupTestURL), Data("{broken".utf8))
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: backupURL.path)[.size] as? NSNumber,
      NSNumber(value: oversized.count))
  }

  func testUnknownFutureVersionIsReadOnlyAndNotOverwritten() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bytes = Data(
      #"{"schemaVersion":99,"layouts":[],"undoRecords":[],"consumedUndoRecordIDs":[]}"#.utf8)
    try bytes.write(to: url)
    let store = FileConfigurationStore(fileURL: url)
    do {
      _ = try await store.allLayouts()
      XCTFail("Expected unsupported version")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .unsupportedVersion(99))
    }
    XCTAssertEqual(try Data(contentsOf: url), bytes)
  }

  func testLegacyVersionZeroMigratesToCurrentSchema() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let layoutData = try JSONEncoder().encode(sampleLayout())
    let layoutJSON = String(decoding: layoutData, as: UTF8.self)
    let source = "{\"schemaVersion\":0,\"layouts\":[\(layoutJSON)]}"
    try Data(source.utf8).write(to: url)
    let store = FileConfigurationStore(fileURL: url)
    let layouts = try await store.allLayouts()
    XCTAssertEqual(layouts, [sampleLayout()])
    let root = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    XCTAssertEqual(root["schemaVersion"] as? Int, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("backup").path))
  }

  func testExcessivelyNestedConfigurationIsRejectedBeforeDecode() async throws {
    let (directory, url) = try makeTemporaryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let nested = String(repeating: "[", count: 70) + "0" + String(repeating: "]", count: 70)
    let source =
      "{\"schemaVersion\":1,\"layouts\":\(nested),\"undoRecords\":[],\"consumedUndoRecordIDs\":[]}"
    try Data(source.utf8).write(to: url)
    let store = FileConfigurationStore(fileURL: url)
    do {
      _ = try await store.allLayouts()
      XCTFail("Expected a nesting-limit failure")
    } catch let error as ConfigurationStoreError {
      XCTAssertEqual(error, .excessiveNesting)
    }
  }
}

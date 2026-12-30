import AppKit
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import SwiftUI
import XCTest

@testable import PaneSketchPresentation

private actor SnapshotWindowAccess: WindowAccessPort {
  private var snapshots: [WindowSnapshot]

  init(snapshot: WindowSnapshot) { snapshots = [snapshot] }

  func listWindows(timeout: Duration) async throws -> [WindowSnapshot] { snapshots }

  func readWindow(_ reference: PaneSketchDomain.WindowRef, timeout: Duration) async throws
    -> WindowSnapshot?
  { snapshots.first { $0.reference == reference } }

  func writeFrame(
    _ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws {
    guard let index = snapshots.firstIndex(where: { $0.reference == reference }) else { return }
    snapshots[index].frame = frame
  }
}

private actor SnapshotDisplayTopology: DisplayTopologyPort {
  private var displayName: String
  private var hasDisplay = true
  private var hasExternalDisplay = false
  private var version: UInt64 = 1

  init(displayName: String = "Main display") { self.displayName = displayName }

  func setDisplayName(_ name: String) {
    guard displayName != name else { return }
    displayName = name
    version &+= 1
  }

  func setDisplaysAvailable(_ available: Bool) {
    guard hasDisplay != available else { return }
    hasDisplay = available
    version &+= 1
  }

  func setExternalDisplayAvailable(_ available: Bool) {
    guard hasExternalDisplay != available else { return }
    hasExternalDisplay = available
    version &+= 1
  }

  func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    DisplayTopology(
      version: version,
      displays: hasDisplay
        ? [
          DisplaySnapshot(
            id: "snapshot-main", name: displayName,
            usableFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900),
            fullFrame: Rect2D(x: 0, y: 0, width: 1_440, height: 900), scale: 2)
        ]
          + (hasExternalDisplay
            ? [
              DisplaySnapshot(
                id: "snapshot-external", name: "External display",
                usableFrame: Rect2D(x: 1_440, y: 0, width: 1_280, height: 1_024),
                fullFrame: Rect2D(x: 1_440, y: 0, width: 1_280, height: 1_024), scale: 1)
            ] : []) : [])
  }
}

private struct SnapshotPermission: AccessibilityPermissionPort {
  var state: AccessibilityAuthorizationState = .granted
  func currentState() async -> AccessibilityAuthorizationState { state }
  func requestAccess() async -> AccessibilityAuthorizationState { state }
}

@MainActor
private final class SnapshotSoftwareUpdateSettings: SoftwareUpdateSettingsPort {
  let isAvailable = true
  var automaticallyChecksForUpdates = false

  func startAutomaticChecksIfEnabled() {}
  func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    automaticallyChecksForUpdates = enabled
  }
  func checkForUpdates() {}
}

@MainActor
private final class SnapshotPointerEvents: GlobalPointerEventPort {
  var eventStreamGeneration: UInt64 = 0
  var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization = .granted
  private var continuation: AsyncStream<GlobalPointerEvent>.Continuation?

  func currentEventStreamGeneration() async -> UInt64 { eventStreamGeneration }
  func startObserving() -> AsyncStream<GlobalPointerEvent> {
    eventStreamGeneration &+= 1
    let pair = AsyncStream<GlobalPointerEvent>.makeStream()
    continuation = pair.continuation
    return pair.stream
  }
  func stopObserving() {
    eventStreamGeneration &+= 1
    continuation?.finish()
    continuation = nil
  }
  func requestKeyboardObservationAuthorization() -> GlobalKeyboardObservationAuthorization {
    keyboardObservationAuthorization
  }
  func setKeyboardObservationEnabled(_ enabled: Bool) {}
}

@MainActor
final class LayoutEditorSnapshotTests: XCTestCase {
  func testEditorRendersLightAndDarkOffscreenSnapshots() async throws {
    _ = NSApplication.shared.setActivationPolicy(.prohibited)
    let reference = PaneSketchDomain.WindowRef(
      bundleIdentifier: "example.editor", processSession: "snapshot-session",
      windowToken: "snapshot-window")
    let window = WindowSnapshot(
      reference: reference, frame: Rect2D(x: 90, y: 70, width: 640, height: 480),
      role: "standard", title: "Sample Editor", isResizable: true)
    let windows = SnapshotWindowAccess(snapshot: window)
    let displays = SnapshotDisplayTopology()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PaneSketchSnapshot-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configurationURL = directory.appendingPathComponent("config.json")
    let store = FileConfigurationStore(fileURL: configurationURL)
    let pointerEvents = SnapshotPointerEvents()
    let snapshotDisplayFrame = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
    let snapshotTopologyShape = try DisplayTopologyShape(
      topology: DisplayTopology(
        version: 1,
        displays: [
          DisplaySnapshot(
            id: "snapshot-main", name: "Main display",
            usableFrame: snapshotDisplayFrame, fullFrame: snapshotDisplayFrame, scale: 2)
        ]))
    let automaticWorkspace = WorkspaceDefinition(
      id: "snapshot-automatic-reflow", name: "Automatic Workspace",
      layoutID: LayoutDefinition.developerWorkspace.id, displayID: "snapshot-main",
      displayTopologyShape: snapshotTopologyShape,
      bindings: [
        WindowBinding(
          regionID: RegionID("editor"), rule: WindowMatchRule(explicitReference: reference))
      ], mode: .tiling, automaticReflowEnabled: true)
    try await store.saveWorkspace(automaticWorkspace)
    try await store.saveSnapZones([
      SnapZoneDefinition(
        id: "snapshot-center", name: "Centered editing area", displayID: "snapshot-main",
        triggerRegion: Rect2D(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
        targetRegion: Rect2D(x: 0.15, y: 0.1, width: 0.7, height: 0.8))
    ])
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: SnapshotPermission(), pointerEvents: pointerEvents,
      snapDragSessionCoordinator: SnapDragSessionCoordinator(
        clock: FixedMonotonicClock(),
        windows: windows, displays: displays, pointerEvents: pointerEvents))
    await model.load()
    await model.refreshWindows()
    model.bind(window, to: RegionID("editor"))
    await model.preparePreview()
    XCTAssertEqual(
      model.previewPlan?.entries.first(where: { $0.regionID == RegionID("editor") })?.status,
      .pending)
    let configuredUpdatesModel = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: SnapshotPermission(), softwareUpdates: SnapshotSoftwareUpdateSettings())
    await configuredUpdatesModel.load()

    let snapshotDirectory =
      ProcessInfo.processInfo.environment["PANESKETCH_EVIDENCE_DIR"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? directory.appendingPathComponent("snapshots", isDirectory: true)
    try FileManager.default.createDirectory(
      at: snapshotDirectory, withIntermediateDirectories: true)

    let locales = [
      ("en", Locale(identifier: "en")),
      ("zh-Hans", Locale(identifier: "zh-Hans")),
    ]
    let schemes = [("light", ColorScheme.light), ("dark", ColorScheme.dark)]
    for (localeName, locale) in locales {
      await displays.setDisplayName(localeName == "zh-Hans" ? "主显示器" : "Main display")
      _ = await model.refreshWindows()
      await model.preparePreview()
      for (schemeName, scheme) in schemes {
        let editorView = LayoutEditorView(model: model)
          .environment(\.locale, locale)
          .environment(\.colorScheme, scheme)
        try render(
          editorView, named: "editor-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 1_040, height: 700))
        try render(
          editorView, named: "editor-narrow-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 880, height: 680))
        if schemeName == "light" {
          try render(
            editorView, named: "plan-review-\(localeName)-light",
            into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))
          let planID = try XCTUnwrap(model.previewPlan?.id)
          model.setPreviewReviewAcknowledged(true, for: planID)
          try render(
            editorView, named: "plan-review-confirmed-\(localeName)-light",
            into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))
          model.setPreviewReviewAcknowledged(false, for: planID)
        }

        await displays.setExternalDisplayAvailable(true)
        _ = await model.refreshWindows()
        let multiDisplayView = LayoutEditorView(model: model)
          .environment(\.locale, locale)
          .environment(\.colorScheme, scheme)
        try render(
          multiDisplayView, named: "editor-multidisplay-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 1_040, height: 700))
        try render(
          multiDisplayView, named: "editor-multidisplay-narrow-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 880, height: 680))
        await displays.setExternalDisplayAvailable(false)
        _ = await model.refreshWindows()

        let settingsView = PaneSketchSettingsView(model: model)
          .environment(\.locale, locale)
          .environment(\.colorScheme, scheme)
        try render(
          settingsView, named: "settings-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 540, height: 540))
        try render(
          settingsView, named: "settings-updates-unconfigured-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 560, height: 1_320))
        try render(
          PaneSketchSettingsView(model: configuredUpdatesModel)
            .environment(\.locale, locale)
            .environment(\.colorScheme, scheme),
          named: "settings-updates-configured-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 560, height: 1_320))
        let primaryFrame = Rect2D(x: 0, y: 0, width: 1_440, height: 900)
        let externalFrame = Rect2D(x: -1_280, y: 0, width: 1_280, height: 1_024)
        let dragPreview = SnapDragPreview(
          window: window, displayID: "snapshot-main", displayBounds: primaryFrame,
          displays: [
            DisplaySnapshot(
              id: "snapshot-external", name: "External", usableFrame: externalFrame,
              fullFrame: externalFrame, scale: 1),
            DisplaySnapshot(
              id: "snapshot-main", name: "Main display", usableFrame: primaryFrame,
              fullFrame: primaryFrame, scale: 2),
          ],
          pointer: Point2D(x: 1_320, y: 690), appKitPointer: Point2D(x: 1_320, y: 210),
          action: .bottomRight, topologyVersion: 1)
        try render(
          SnapDragOverlayView(preview: dragPreview, keyboardControlsEnabled: false)
            .environment(\.locale, locale)
            .environment(\.colorScheme, scheme),
          named: "snap-drag-preview-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 252, height: 220), pixelScale: 2)
        try render(
          SnapDragOverlayView(preview: dragPreview, keyboardControlsEnabled: true)
            .environment(\.locale, locale)
            .environment(\.colorScheme, scheme),
          named: "snap-drag-preview-keyboard-enabled-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 252, height: 220), pixelScale: 2)
        let customDragPreview = SnapDragPreview(
          window: window, displayID: "snapshot-main", displayBounds: primaryFrame,
          displays: dragPreview.displays, pointer: Point2D(x: 720, y: 450),
          appKitPointer: Point2D(x: 720, y: 450), action: nil,
          customZoneName: "Centered editing area",
          customTriggerFrame: Rect2D(x: 576, y: 360, width: 288, height: 180),
          customTargetFrame: Rect2D(x: 216, y: 90, width: 1_008, height: 720),
          topologyVersion: 1)
        try render(
          SnapDragOverlayView(preview: customDragPreview, keyboardControlsEnabled: false)
            .environment(\.locale, locale)
            .environment(\.colorScheme, scheme),
          named: "snap-drag-custom-zone-\(localeName)-\(schemeName)",
          into: snapshotDirectory, size: NSSize(width: 252, height: 220), pixelScale: 2)
      }
    }

    let disconnectedZone = SnapZoneDefinition(
      id: "snapshot-center", name: "Centered editing area",
      displayID: "disconnected-display",
      triggerRegion: Rect2D(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
      targetRegion: Rect2D(x: 0.15, y: 0.1, width: 0.7, height: 0.8))
    await model.saveCustomSnapZones([disconnectedZone])
    for (localeName, locale) in locales {
      let disconnectedSettings = PaneSketchSettingsView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        disconnectedSettings, named: "settings-disconnected-display-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 540, height: 960))
    }
    await model.saveCustomSnapZones([
      SnapZoneDefinition(
        id: "snapshot-center", name: "Centered editing area", displayID: "snapshot-main",
        triggerRegion: Rect2D(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
        targetRegion: Rect2D(x: 0.15, y: 0.1, width: 0.7, height: 0.8))
    ])
    let invalidZone = SnapZoneDefinition(
      id: "snapshot-invalid", name: "Invalid zone", displayID: "snapshot-main",
      triggerRegion: Rect2D(x: 0.9, y: 0.9, width: 0.3, height: 0.3),
      targetRegion: Rect2D(x: 0.1, y: 0.1, width: 0.7, height: 0.8))
    await model.saveCustomSnapZones([invalidZone])
    XCTAssertEqual(model.statusKey, "status.snapZonesInvalidRegion")
    for (localeName, locale) in locales {
      let invalidSettings = PaneSketchSettingsView(
        model: model, initialSnapZoneDrafts: [invalidZone]
      )
      .environment(\.locale, locale)
      .environment(\.colorScheme, .light)
      try render(
        invalidSettings, named: "settings-invalid-zone-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 540, height: 960))
      XCTAssertEqual(model.statusKey, "status.snapZonesInvalidRegion")
    }
    let validZones = model.snapZones
    try FileManager.default.removeItem(at: configurationURL)
    try FileManager.default.createDirectory(at: configurationURL, withIntermediateDirectories: true)
    await model.saveCustomSnapZones(validZones)
    XCTAssertEqual(model.statusKey, "status.configurationError")
    for (localeName, locale) in locales {
      let failedSaveSettings = PaneSketchSettingsView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        failedSaveSettings, named: "settings-save-error-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 540, height: 960))
    }
    try FileManager.default.removeItem(at: configurationURL)
    await model.saveCustomSnapZones([
      SnapZoneDefinition(
        id: "snapshot-center", name: "Centered editing area", displayID: "snapshot-main",
        triggerRegion: Rect2D(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
        targetRegion: Rect2D(x: 0.15, y: 0.1, width: 0.7, height: 0.8))
    ])

    model.enableSnapDragKeyboardControls()
    for (localeName, locale) in locales {
      let enabledSettings = PaneSketchSettingsView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        enabledSettings, named: "settings-keyboard-enabled-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 540, height: 620))
    }

    let didPrepareAutomaticWorkspace = await model.applyWorkspace(automaticWorkspace)
    XCTAssertTrue(didPrepareAutomaticWorkspace)
    XCTAssertEqual(model.automaticReflowSessionState, .waitingForApply)
    for (localeName, locale) in locales {
      let waitingView = LayoutEditorView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        waitingView, named: "auto-reflow-waiting-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))
      try render(
        waitingView, named: "auto-reflow-waiting-narrow-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 880, height: 680))
    }
    let automaticPlanID = try XCTUnwrap(model.previewPlan?.id)
    model.setPreviewReviewAcknowledged(true, for: automaticPlanID)
    await model.applyPreview()
    XCTAssertEqual(model.automaticReflowSessionState, .active)
    for (localeName, locale) in locales {
      let activeView = LayoutEditorView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        activeView, named: "auto-reflow-active-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))
      try render(
        activeView, named: "auto-reflow-active-narrow-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 880, height: 680))
      model.togglePaused()
      XCTAssertEqual(model.automaticReflowSessionState, .paused)
      let pausedView = LayoutEditorView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        pausedView, named: "auto-reflow-paused-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))
      try render(
        pausedView, named: "auto-reflow-paused-narrow-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 880, height: 680))
      model.togglePaused()
    }

    model.workspaceMode = .hybrid
    for (localeName, locale) in locales {
      let expectedDisplayName = localeName == "zh-Hans" ? "主显示器" : "Main display"
      await displays.setDisplayName(expectedDisplayName)
      let didRefresh = await model.refreshWindows()
      XCTAssertTrue(didRefresh)
      XCTAssertEqual(model.selectedDisplay?.name, expectedDisplayName)
      XCTAssertEqual(model.workspaceMode, .hybrid)
      let focusedView = LayoutEditorView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        focusedView, named: "workspace-mode-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 1_040, height: 1_180))

      let selectorView = SnapSelectorPopover(
        displayID: "snapshot-external",
        displayFrame: Rect2D(x: -1_440, y: 120, width: 1_440, height: 900),
        displays: [
          DisplaySnapshot(
            id: "snapshot-external", name: "External",
            usableFrame: Rect2D(x: -1_440, y: 120, width: 1_440, height: 900), scale: 2),
          DisplaySnapshot(
            id: "snapshot-main", name: "Main",
            usableFrame: Rect2D(x: 0, y: 120, width: 1_440, height: 900), scale: 2),
        ],
        targetWindowLabel: "Example Editor · Project",
        title: PresentationLocalization.string("snap.selector.title", locale: locale),
        instruction: PresentationLocalization.string("snap.selector.instruction", locale: locale),
        confirmTitle: PresentationLocalization.string("snap.selector.confirm", locale: locale),
        cancelTitle: PresentationLocalization.string("snap.selector.cancel", locale: locale),
        actionTitle: {
          PresentationLocalization.string(WindowSnapPresentation.titleKey(for: $0), locale: locale)
        },
        onConfirm: { _ in }, onCancel: {}
      )
      .environment(\.locale, locale)
      .environment(\.colorScheme, .light)
      try render(
        selectorView, named: "snap-selector-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 500, height: 560))

      let narrowSelectionView = SnapSelectorPopover(
        displayID: "snapshot-external",
        displayFrame: Rect2D(x: -1_440, y: 120, width: 1_440, height: 900),
        displays: [
          DisplaySnapshot(
            id: "snapshot-external", name: "External",
            usableFrame: Rect2D(x: -1_440, y: 120, width: 1_440, height: 900), scale: 2),
          DisplaySnapshot(
            id: "snapshot-main", name: "Main",
            usableFrame: Rect2D(x: 0, y: 120, width: 1_440, height: 900), scale: 2),
        ],
        targetWindowLabel: "Example Editor · Project",
        title: PresentationLocalization.string("snap.selector.title", locale: locale),
        instruction: PresentationLocalization.string("snap.selector.instruction", locale: locale),
        confirmTitle: PresentationLocalization.string("snap.selector.confirm", locale: locale),
        cancelTitle: PresentationLocalization.string("snap.selector.cancel", locale: locale),
        actionTitle: {
          PresentationLocalization.string(WindowSnapPresentation.titleKey(for: $0), locale: locale)
        },
        onConfirm: { _ in }, onCancel: {}, initialAction: .leftThird
      )
      .environment(\.locale, locale)
      .environment(\.colorScheme, .light)
      try render(
        narrowSelectionView, named: "snap-selector-selected-left-third-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 500, height: 560))
    }

    await displays.setDisplaysAvailable(false)
    let didPrepareWithoutDisplays = await model.applyWorkspace(automaticWorkspace)
    XCTAssertFalse(didPrepareWithoutDisplays)
    XCTAssertEqual(model.statusKey, "status.workspaceNoDisplays")
    for (localeName, locale) in locales {
      let noDisplayView = LayoutEditorView(model: model)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
      try render(
        noDisplayView, named: "workspace-no-displays-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 1_040, height: 700))
      try render(
        noDisplayView, named: "workspace-no-displays-narrow-\(localeName)-light",
        into: snapshotDirectory, size: NSSize(width: 880, height: 680))
    }
  }

  func testEditorRendersPermissionPromptOffscreen() async throws {
    _ = NSApplication.shared.setActivationPolicy(.prohibited)
    let windows = SnapshotWindowAccess(
      snapshot: WindowSnapshot(
        reference: PaneSketchDomain.WindowRef(
          bundleIdentifier: "example.editor", processSession: "permission-session",
          windowToken: "permission-window"),
        frame: Rect2D(x: 80, y: 60, width: 600, height: 400), role: "standard",
        title: "Example", isResizable: true))
    let displays = SnapshotDisplayTopology()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PaneSketchPermissionSnapshot-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    let model = LayoutEditorModel(
      commands: WindowCommandService(
        windows: windows, displays: displays, configuration: store,
        mutationLock: UnlockedWindowMutationPort()),
      windowAccess: windows, displays: displays, catalog: LayoutWorkspaceUseCases(store: store),
      permission: SnapshotPermission(state: .notGranted))
    await model.load()

    let destination =
      ProcessInfo.processInfo.environment["PANESKETCH_EVIDENCE_DIR"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? directory
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try render(
      LayoutEditorView(model: model)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .dark),
      named: "editor-permission-required-en", into: destination,
      size: NSSize(width: 1_040, height: 700))
    try render(
      LayoutEditorView(model: model)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
        .environment(\.colorScheme, .dark),
      named: "editor-permission-required-zh-Hans", into: destination,
      size: NSSize(width: 1_040, height: 700))
    for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans")] {
      let title = PresentationLocalization.string(
        "onboarding.example.confirm.title", locale: locale)
      let message = PresentationLocalization.string(
        "onboarding.example.confirm.message", locale: locale)
      let confirm = PresentationLocalization.string("onboarding.example.use", locale: locale)
      let cancel = PresentationLocalization.string("snap.selector.cancel", locale: locale)
      XCTAssertFalse(title.isEmpty)
      XCTAssertFalse(message.isEmpty)
      XCTAssertFalse(confirm.isEmpty)
      XCTAssertFalse(cancel.isEmpty)
    }
  }

  private func render<Content: View>(
    _ content: Content, named name: String, into directory: URL, size: NSSize,
    pixelScale: CGFloat? = nil
  ) throws {
    let hostingView = NSHostingView(rootView: content)
    hostingView.frame = NSRect(origin: .zero, size: size)
    hostingView.needsLayout = true
    hostingView.layoutSubtreeIfNeeded()
    hostingView.needsDisplay = true
    let bitmap: NSBitmapImageRep
    if let pixelScale {
      bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: Int(size.width * pixelScale),
          pixelsHigh: Int(size.height * pixelScale),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      bitmap.size = size
    } else {
      bitmap = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
    }
    hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
    XCTAssertGreaterThan(bitmap.pixelsWide, 400)
    XCTAssertGreaterThan(bitmap.pixelsHigh, 300)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: directory.appendingPathComponent("\(name).png"))
  }

}

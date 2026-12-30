import Combine
import Foundation
import PaneSketchApplication
import PaneSketchDomain

public enum AutomaticReflowSessionState: Equatable, Sendable {
  case off
  case waitingForApply
  case active
  case paused
}

@MainActor
public final class LayoutEditorModel: ObservableObject {
  private enum DisplayTopologyStability {
    case stable(DisplayTopology)
    case retryAfterBusyOperation
    case didNotSettle
  }

  public static let defaultWorkspaceName = "Developer Workspace"

  static func shouldApplyDisplayChangeRefresh(
    generation: UInt64, currentGeneration: UInt64, isCancelled: Bool, isBusy: Bool
  ) -> Bool {
    generation == currentGeneration && !isCancelled && !isBusy
  }

  static func displayChangeRetryDelay(forAttempt attempt: Int) -> Duration {
    let delays: [Duration] = [
      .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8),
    ]
    return delays[min(max(attempt, 0), delays.count - 1)]
  }

  @Published public private(set) var layout: LayoutDefinition = .developerWorkspace
  @Published public private(set) var layouts: [LayoutDefinition] = []
  @Published public private(set) var workspaces: [WorkspaceDefinition] = []
  @Published public private(set) var selectedWorkspaceID: String?
  @Published public private(set) var pendingWorkspaceRecovery: WorkspaceDefinition?
  @Published public private(set) var windows: [WindowSnapshot] = []
  @Published public private(set) var ambiguousWindowReferenceCount = 0
  @Published public private(set) var exclusionRules: [WindowMatchRule] = []
  @Published public private(set) var topology: DisplayTopology?
  @Published public private(set) var selectedDisplayID: String?
  @Published public private(set) var previewPlan: WindowPlan?
  @Published public private(set) var isPreviewReviewAcknowledged = false
  @Published public private(set) var commitResult: CommitResult?
  @Published public private(set) var undoResult: UndoResult?
  @Published public private(set) var undoRecoveryRecord: UndoRecord?
  @Published public private(set) var snapDragPreview: SnapDragPreview?
  @Published public private(set) var snapZones: [SnapZoneDefinition] = []
  @Published public private(set) var snapDragModifier: SnapDragModifier = .controlShift
  @Published public private(set) var keyboardObservationAuthorization:
    GlobalKeyboardObservationAuthorization = .unavailable
  @Published public private(set) var isSnapDragKeyboardControlEnabled = false
  @Published public private(set) var authorization: AccessibilityAuthorizationState = .notGranted
  @Published public private(set) var statusKey = "status.ready"
  @Published public private(set) var statusDetail = ""
  @Published public private(set) var isBusy = false
  @Published public private(set) var isMutatingWindows = false
  @Published public private(set) var isPaused = false
  @Published public private(set) var softwareUpdateAvailable = false
  @Published public private(set) var automaticallyChecksForUpdates = false
  @Published public var selectedRegionID = RegionID("editor")
  @Published public var layoutName = "Developer 60/20/20" {
    didSet {
      if oldValue != layoutName { invalidatePreview() }
    }
  }
  @Published public var mainRatio = 0.6
  @Published public var secondaryRatio = 0.5
  @Published public var workspaceName = LayoutEditorModel.defaultWorkspaceName {
    didSet {
      if oldValue != workspaceName { isUsingDefaultWorkspaceName = false }
    }
  }
  @Published public private(set) var isUsingDefaultWorkspaceName = true
  @Published public var workspaceMode: WindowManagementMode = .floating {
    didSet {
      if oldValue != workspaceMode {
        if workspaceMode == .floating { automaticReflowEnabled = false }
        invalidatePreview(statusKey: "status.modeChanged")
      }
    }
  }
  @Published public var automaticReflowEnabled = false {
    didSet {
      if oldValue != automaticReflowEnabled {
        invalidatePreview(statusKey: "status.workspaceBehaviorChanged")
      }
    }
  }

  private let commands: WindowCommandService
  private let windowAccess: any WindowAccessPort
  private let displays: any DisplayTopologyPort
  private let catalog: LayoutWorkspaceUseCases
  private let permission: any AccessibilityPermissionPort
  private let softwareUpdates: any SoftwareUpdateSettingsPort
  private let layoutTransferFiles: (any LayoutTransferFilePort)?
  private let displayChanges: (any DisplayTopologyChangePort)?
  private let displayChangeDebounce: Duration
  private let displayTopologySampleInterval: Duration
  private let displayTopologyStableSampleCount: Int
  private let displayTopologyMaximumSamples: Int
  private let displayChangeSleep: @MainActor @Sendable (Duration) async -> Bool
  private let windowChanges: (any WindowChangeNotificationPort)?
  private let pointerEvents: (any GlobalPointerEventPort)?
  private let snapDragSession: SnapDragSessionCoordinator?
  private let windowChangeDebounce: Duration
  private var bindings: [RegionID: WindowMatchRule] = [:]
  private var selectedCandidates: [RegionID: WindowRef] = [:]
  private var inputRevision: UInt64 = 0
  private var activeOperations = 0
  private var displayChangeRefreshTask: Task<Void, Never>?
  private var displayChangeRefreshPending = false
  private var displayChangeRefreshGeneration: UInt64 = 0
  private var displayChangeRetryAttempt = 0
  private var windowChangeTask: Task<Void, Never>?
  private var windowReflowTask: Task<Void, Never>?
  private var windowGeometryRefreshTask: Task<Void, Never>?
  private var pointerEventTask: Task<Void, Never>?
  private var windowReflowPending = false
  private var armedAutomaticWorkspace: WorkspaceDefinition?
  private var armedAutomaticLayout: LayoutDefinition?
  private var manualWindowOverrides: [String: Set<WindowRef>] = [:]
  private var undoDisplayChoices: [WindowRef: String] = [:]
  private var undoWindowChoices: [WindowRef: WindowRef] = [:]
  private var layoutUndoStack: [LayoutDefinition] = []
  private var layoutRedoStack: [LayoutDefinition] = []
  private let maximumLayoutHistory = 100
  private var layoutEditInteractionBaseline: LayoutDefinition?
  private var hasLoaded = false
  private var loadTask: Task<Void, Never>?
  private var startupTask: Task<Void, Never>?
  private var hasStarted = false

  public init(
    commands: WindowCommandService,
    windowAccess: any WindowAccessPort,
    displays: any DisplayTopologyPort,
    catalog: LayoutWorkspaceUseCases,
    permission: any AccessibilityPermissionPort,
    softwareUpdates: (any SoftwareUpdateSettingsPort)? = nil,
    layoutTransferFiles: (any LayoutTransferFilePort)? = nil,
    displayChanges: (any DisplayTopologyChangePort)? = nil,
    displayChangeDebounce: Duration = .milliseconds(250),
    displayTopologySampleInterval: Duration = .milliseconds(100),
    displayTopologyStableSampleCount: Int = 3,
    displayTopologyMaximumSamples: Int = 20,
    displayChangeSleep: @escaping @MainActor @Sendable (Duration) async -> Bool = { duration in
      do {
        try await Task.sleep(for: duration)
        return true
      } catch {
        return false
      }
    },
    windowChanges: (any WindowChangeNotificationPort)? = nil,
    windowChangeDebounce: Duration = .milliseconds(320),
    pointerEvents: (any GlobalPointerEventPort)? = nil,
    snapDragSessionCoordinator: SnapDragSessionCoordinator? = nil
  ) {
    precondition(pointerEvents == nil || snapDragSessionCoordinator != nil)
    precondition(displayTopologyStableSampleCount >= 2)
    precondition(displayTopologyMaximumSamples >= displayTopologyStableSampleCount)
    self.commands = commands
    self.windowAccess = windowAccess
    self.displays = displays
    self.catalog = catalog
    self.permission = permission
    self.softwareUpdates = softwareUpdates ?? UnavailableSoftwareUpdateSettings()
    softwareUpdateAvailable = self.softwareUpdates.isAvailable
    automaticallyChecksForUpdates = self.softwareUpdates.automaticallyChecksForUpdates
    self.layoutTransferFiles = layoutTransferFiles
    self.displayChanges = displayChanges
    self.displayChangeDebounce = displayChangeDebounce
    self.displayTopologySampleInterval = displayTopologySampleInterval
    self.displayTopologyStableSampleCount = displayTopologyStableSampleCount
    self.displayTopologyMaximumSamples = displayTopologyMaximumSamples
    self.displayChangeSleep = displayChangeSleep
    self.windowChanges = windowChanges
    self.windowChangeDebounce = windowChangeDebounce
    self.pointerEvents = pointerEvents
    self.snapDragSession = snapDragSessionCoordinator
    keyboardObservationAuthorization =
      pointerEvents?.keyboardObservationAuthorization ?? .unavailable
  }

  isolated deinit {
    displayChangeRefreshTask?.cancel()
    windowChangeTask?.cancel()
    windowReflowTask?.cancel()
    windowGeometryRefreshTask?.cancel()
    pointerEventTask?.cancel()
    pointerEvents?.stopObserving()
    windowChanges?.stopObserving()
  }

  public var selectedDisplay: DisplaySnapshot? {
    guard let topology else { return nil }
    return topology.displays.first(where: { $0.id == selectedDisplayID }) ?? topology.displays.first
  }

  private var layoutEditingBounds: Rect2D {
    selectedDisplay?.usableFrame ?? Rect2D(x: 0, y: 0, width: 1_440, height: 900)
  }

  public var developerSplitGaps: (main: Double, secondary: Double) {
    guard case .split(let mainAxis, _, let mainGap, _, let nested) = layout.root,
      mainAxis == .horizontal,
      case .split(let secondaryAxis, _, let secondaryGap, _, _) = nested,
      secondaryAxis == .vertical
    else { return (0, 0) }
    return (mainGap, secondaryGap)
  }

  public var canUndoLayoutEdit: Bool { !layoutUndoStack.isEmpty }
  public var canRedoLayoutEdit: Bool { !layoutRedoStack.isEmpty }
  public var canUndoWindowOperation: Bool {
    !isBusy && (undoRecoveryRecord != nil || commitResult?.undoRecord != nil)
  }
  public var canMergeSelectedRegion: Bool {
    do {
      _ = try LayoutEditing.merge(
        layout, removingRegionID: selectedRegionID, in: layoutEditingBounds)
      return true
    } catch {
      return false
    }
  }
  public var showsDeveloperRatioControls: Bool {
    guard case .split(let mainAxis, _, _, let first, let nested) = layout.root,
      mainAxis == .horizontal, case .region(let firstID) = first, firstID == RegionID("editor"),
      case .split(let nestedAxis, _, _, let upper, let lower) = nested, nestedAxis == .vertical,
      case .region(let upperID) = upper, upperID == RegionID("browser"),
      case .region(let lowerID) = lower, lowerID == RegionID("terminal")
    else { return false }
    return true
  }
  public var selectedSplitPath: [Bool]? {
    LayoutEditing.deepestSplitPath(layout, containing: selectedRegionID)
  }
  public var selectedSplitRatio: Double? {
    guard let path = selectedSplitPath else { return nil }
    return LayoutEditing.ratio(at: path, in: layout)
  }
  public var selectedSplitAxis: SplitAxis? {
    guard let path = selectedSplitPath,
      let descriptor = try? LayoutEditing.splitDescriptors(
        layout,
        in: selectedDisplay?.usableFrame
          ?? Rect2D(x: 0, y: 0, width: 1_440, height: 900))
    else { return nil }
    return descriptor.first(where: { $0.path == path })?.axis
  }
  public var selectedSplitGap: Double? {
    guard let path = selectedSplitPath,
      let descriptor = try? LayoutEditing.splitDescriptors(
        layout,
        in: selectedDisplay?.usableFrame
          ?? Rect2D(x: 0, y: 0, width: 1_440, height: 900))
    else { return nil }
    return descriptor.first(where: { $0.path == path })?.gap
  }

  public var currentBindings: [WindowBinding] {
    bindings.map { WindowBinding(regionID: $0.key, rule: $0.value) }
      .sorted { $0.regionID.rawValue < $1.regionID.rawValue }
  }

  public func isExcludedFromWorkspace(_ window: WindowSnapshot) -> Bool {
    exclusionRules.contains { $0.matchesIgnoringExclusion(window) }
  }

  public var workspaceExclusionCandidates: [WindowMatchRule] {
    var seenRules: Set<WindowMatchRule> = []
    let candidates = windows.filter { $0.isStandardWindow && $0.isVisible }.compactMap {
      window -> WindowMatchRule? in
      let rule = Self.exclusionRule(for: window)
      return seenRules.insert(rule).inserted ? rule : nil
    }
    return candidates.sorted { lhs, rhs in
      let leftKey = [
        lhs.bundleIdentifier ?? "", lhs.role ?? "", lhs.titleEquals ?? "",
        lhs.titleContains ?? "",
      ]
      let rightKey = [
        rhs.bundleIdentifier ?? "", rhs.role ?? "", rhs.titleEquals ?? "",
        rhs.titleContains ?? "",
      ]
      return leftKey.lexicographicallyPrecedes(rightKey)
    }
  }

  public var selectedWindowReference: WindowRef? {
    bindings[selectedRegionID]?.explicitReference ?? selectedCandidates[selectedRegionID]
  }

  public var automaticReflowSessionState: AutomaticReflowSessionState {
    guard automaticReflowEnabled, workspaceMode != .floating else { return .off }
    guard let workspace = selectedAutomaticWorkspace, armedAutomaticWorkspace == workspace else {
      return .waitingForApply
    }
    return isPaused ? .paused : .active
  }

  public func load() async {
    guard !hasLoaded else { return }
    if let loadTask {
      await loadTask.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performLoad()
    }
    loadTask = task
    await task.value
  }

  public func startup() async {
    guard !hasStarted else { return }
    if let startupTask {
      await startupTask.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performStartup()
    }
    startupTask = task
    await task.value
  }

  private func performStartup() async {
    await load()
    softwareUpdates.startAutomaticChecksIfEnabled()
    if authorization == .granted {
      _ = await refreshWindows()
      startPointerEventObservationIfNeeded()
    }
    hasStarted = true
    startupTask = nil
  }

  private func performLoad() async {
    defer { loadTask = nil }
    do {
      authorization = await permission.currentState()
      let storedCatalog = try await catalog.loadCatalog()
      snapDragModifier = try await catalog.snapDragModifier()
      layouts = storedCatalog.layouts
      if let selected = layouts.first(where: { $0.id == layout.id }) ?? layouts.first {
        selectLayout(selected)
      }
      workspaces = storedCatalog.workspaces
      snapZones = try await catalog.snapZones()
      try await snapDragSession?.setCustomSnapZones(snapZones)
      hasLoaded = true
      statusKey = authorization == .granted ? "status.ready" : "status.permissionRequired"
    } catch {
      hasLoaded = true
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
    }
  }

  /// Keeps display snapshots current without coupling the editor to AppKit notifications.
  public func observeDisplayChanges() async {
    guard let displayChanges else { return }
    for await _ in displayChanges.topologyChanges() {
      guard !Task.isCancelled else { return }
      scheduleDisplayChangeRefresh()
    }
  }

  /// Listens for privacy-safe AX changes. Automatic reflow is scheduled only for a saved,
  /// explicitly enabled Tiling or Hybrid workspace that still matches the editor state.
  public func observeWindowChanges() async {
    guard activeAutomaticWorkspace != nil else { return }
    startWindowChangeObservation()
    await windowChangeTask?.value
  }

  private func startWindowChangeObservation() {
    guard activeAutomaticWorkspace != nil, let windowChanges, windowChangeTask == nil else {
      return
    }
    let stream = windowChanges.windowChanges()
    windowChangeTask = Task { @MainActor [weak self, windowChanges] in
      for await signal in stream {
        guard !Task.isCancelled else { return }
        guard let self else { return }
        self.processWindowChange(signal, through: windowChanges)
      }
    }
  }

  func processWindowChange(
    _ signal: WindowChangeSignal, through windowChanges: any WindowChangeNotificationPort
  ) {
    guard let workspace = activeAutomaticWorkspace else { return }
    if signal.kind != .windowSetChanged {
      guard case .bundle(let bundleIdentifier) = signal.scope,
        automaticWorkspaceMayObserve(bundleIdentifier, workspace: workspace)
      else { return }
    }
    switch signal.kind {
    case .observerUnavailable:
      statusKey = "status.observerUnavailable"
      statusDetail = ""
      return
    case .applicationLaunched, .windowCreated, .windowClosed:
      switch signal.scope {
      case .bundle(let bundleIdentifier):
        windowChanges.refreshObservers(forBundleIdentifier: bundleIdentifier)
      case .allApplications:
        windowChanges.refreshObserversForAllRunningApplications()
      }
    case .applicationTerminated:
      break
    case .windowMoved, .windowResized:
      scheduleWindowGeometryRefresh()
      return
    case .windowSetChanged:
      if case .bundle(let bundleIdentifier) = signal.scope,
        !automaticWorkspaceMayObserve(bundleIdentifier, workspace: workspace)
      {
        return
      }
      refreshObserversForCurrentWorkspaceWindows()
    }
    scheduleWindowReflow()
  }

  public func refreshPermission() async {
    authorization = await permission.currentState()
    await updatePermissionDependentState()
  }

  public func requestPermission() async {
    authorization = await permission.requestAccess()
    await updatePermissionDependentState()
  }

  private func updatePermissionDependentState() async {
    statusDetail = ""
    guard authorization == .granted else {
      stopPointerEventObservation()
      invalidatePreview()
      windows = []
      ambiguousWindowReferenceCount = 0
      topology = nil
      statusKey = "status.permissionRequired"
      return
    }
    statusKey = "status.ready"
    await refreshWindows()
    startPointerEventObservationIfNeeded()
    refreshObserversForCurrentWorkspaceWindows()
    startWindowChangeObservation()
  }

  public func saveSnapDragModifier(_ modifier: SnapDragModifier) async {
    guard !isBusy, modifier != snapDragModifier else { return }
    beginOperation()
    defer { endOperation() }
    do {
      try await catalog.saveSnapDragModifier(modifier)
      snapDragModifier = modifier
      snapDragPreview = nil
      await snapDragSession?.cancel()
      statusKey = "status.snapModifierSaved"
      statusDetail = ""
    } catch {
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
    }
  }

  public func saveCustomSnapZones(_ zones: [SnapZoneDefinition]) async {
    guard !isBusy else { return }
    do {
      try SnapZoneDefinition.validateCollection(zones)
      beginOperation()
      defer { endOperation() }
      await snapDragSession?.cancel()
      snapDragPreview = nil
      try await catalog.saveSnapZones(zones)
      try await snapDragSession?.setCustomSnapZones(zones)
      snapZones = zones
      statusKey = "status.snapZonesSaved"
      statusDetail = "\(zones.count)"
    } catch SnapZoneValidationError.overlappingTriggers {
      statusKey = "status.snapZonesConflict"
      statusDetail = ""
    } catch SnapZoneValidationError.invalidRegion {
      statusKey = "status.snapZonesInvalidRegion"
      statusDetail = ""
    } catch SnapZoneValidationError.invalidDisplayIdentifier {
      statusKey = "status.snapZonesInvalidDisplay"
      statusDetail = ""
    } catch SnapZoneValidationError.invalidName {
      statusKey = "status.snapZonesInvalidName"
      statusDetail = ""
    } catch SnapZoneValidationError.tooManyZones {
      statusKey = "status.snapZonesInvalidCount"
      statusDetail = ""
    } catch SnapZoneValidationError.invalidIdentifier,
      SnapZoneValidationError.duplicateIdentifier
    {
      statusKey = "status.snapZonesInvalidIdentifier"
      statusDetail = ""
    } catch {
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
    }
  }

  public func customSnapZonesDraftDidChange() {
    guard statusKey == "status.snapZonesSaved" else { return }
    statusKey = "status.ready"
    statusDetail = ""
  }

  public func enableSnapDragKeyboardControls() {
    guard !isBusy else { return }
    guard let pointerEvents else {
      keyboardObservationAuthorization = .unavailable
      return
    }
    keyboardObservationAuthorization = pointerEvents.requestKeyboardObservationAuthorization()
    guard keyboardObservationAuthorization == .granted else {
      statusKey = "status.snapKeyboardPermissionRequired"
      statusDetail = ""
      return
    }
    pointerEvents.setKeyboardObservationEnabled(true)
    isSnapDragKeyboardControlEnabled = true
    restartPointerEventObservation()
    statusKey = "status.snapKeyboardEnabled"
    statusDetail = ""
  }

  public func disableSnapDragKeyboardControls() {
    guard !isBusy else { return }
    guard let pointerEvents, isSnapDragKeyboardControlEnabled else { return }
    pointerEvents.setKeyboardObservationEnabled(false)
    isSnapDragKeyboardControlEnabled = false
    restartPointerEventObservation()
    statusKey = "status.snapKeyboardDisabled"
    statusDetail = ""
  }

  public func openSnapDragKeyboardSettings() {
    pointerEvents?.openKeyboardObservationSettings()
  }

  public func setAutomaticUpdateChecks(_ enabled: Bool) {
    guard softwareUpdates.isAvailable else {
      automaticallyChecksForUpdates = false
      return
    }
    softwareUpdates.setAutomaticallyChecksForUpdates(enabled)
    automaticallyChecksForUpdates = softwareUpdates.automaticallyChecksForUpdates
  }

  public func checkForUpdates() {
    guard softwareUpdates.isAvailable else { return }
    softwareUpdates.checkForUpdates()
  }

  private func startPointerEventObservationIfNeeded() {
    guard authorization == .granted, !isPaused, let pointerEvents, pointerEventTask == nil else {
      return
    }
    let stream = pointerEvents.startObserving()
    pointerEventTask = Task { @MainActor [weak self] in
      for await event in stream {
        guard let self, !Task.isCancelled else { return }
        await self.processGlobalPointerEvent(event)
      }
    }
  }

  private func stopPointerEventObservation() {
    let stoppedStreamGeneration = pointerEvents?.eventStreamGeneration
    pointerEventTask?.cancel()
    pointerEventTask = nil
    pointerEvents?.stopObserving()
    snapDragPreview = nil
    if let stoppedStreamGeneration {
      Task { await snapDragSession?.cancel(streamGeneration: stoppedStreamGeneration) }
    } else {
      Task { await snapDragSession?.cancel() }
    }
  }

  private func restartPointerEventObservation() {
    guard let pointerEvents else { return }
    let previousStreamGeneration = pointerEvents.eventStreamGeneration
    pointerEvents.stopObserving()
    pointerEventTask?.cancel()
    pointerEventTask = nil
    snapDragPreview = nil
    Task { await snapDragSession?.cancel(streamGeneration: previousStreamGeneration) }
    startPointerEventObservationIfNeeded()
  }

  private func processGlobalPointerEvent(_ event: GlobalPointerEvent) async {
    guard let snapDragSession else { return }
    guard authorization == .granted, !isPaused, !isBusy else {
      snapDragPreview = nil
      await snapDragSession.cancel(streamGeneration: event.streamGeneration)
      return
    }
    guard isCurrentPointerEvent(event) else {
      snapDragPreview = nil
      await snapDragSession.cancel(streamGeneration: event.streamGeneration)
      return
    }
    let update = await snapDragSession.consume(event, modifier: snapDragModifier)
    guard isCurrentPointerEvent(event) else {
      snapDragPreview = nil
      await snapDragSession.cancel(streamGeneration: event.streamGeneration)
      return
    }
    switch update {
    case .idle:
      if event.kind == .leftMouseDown { snapDragPreview = nil }
    case .preview(let preview):
      snapDragPreview = preview
    case .cancelled:
      snapDragPreview = nil
    case .commit(let request):
      snapDragPreview = nil
      guard isCurrentPointerEvent(event) else {
        await snapDragSession.cancel(streamGeneration: event.streamGeneration)
        return
      }
      if let index = windows.firstIndex(where: { $0.reference == request.window.reference }) {
        windows[index] = request.window
      } else {
        windows.append(request.window)
      }
      if let customTargetFrame = request.customTargetFrame {
        await snapWindow(
          to: customTargetFrame, reference: request.window.reference,
          displayID: request.displayID, expectedTopologyVersion: request.topologyVersion)
      } else if let action = request.action {
        await snapWindow(
          action, reference: request.window.reference, displayID: request.displayID,
          expectedTopologyVersion: request.topologyVersion)
      } else {
        statusKey = "status.planInvalidated"
        statusDetail = ""
      }
    }
  }

  private func isCurrentPointerEvent(_ event: GlobalPointerEvent) -> Bool {
    guard let pointerEvents else { return true }
    return event.streamGeneration == pointerEvents.eventStreamGeneration
  }

  public func selectLayout(_ value: LayoutDefinition) {
    guard !isMutatingWindows else { return }
    invalidatePreview()
    layoutUndoStack.removeAll()
    layoutRedoStack.removeAll()
    layout = value
    layoutName = value.name
    if value.id == LayoutDefinition.developerWorkspace.id {
      if case .split(let mainAxis, let loadedMainRatio, _, _, let nested) = value.root,
        mainAxis == .horizontal,
        case .split(let secondaryAxis, let loadedSecondaryRatio, _, _, _) = nested,
        secondaryAxis == .vertical
      {
        mainRatio = loadedMainRatio
        secondaryRatio = loadedSecondaryRatio
      } else {
        mainRatio = 0.6
        secondaryRatio = 0.5
      }
    }
    if !value.regionIDs.contains(selectedRegionID), let firstRegion = value.regionIDs.first {
      selectedRegionID = firstRegion
    }
    commitResult = nil
    bindings = [:]
    selectedCandidates = [:]
  }

  @discardableResult
  public func duplicateCurrentLayout(named requestedName: String) async -> Bool {
    guard !isBusy, !isMutatingWindows else { return false }
    let trimmedName = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty, trimmedName.count <= 128 else {
      statusKey = "status.layoutNameInvalid"
      statusDetail = ""
      return false
    }
    beginOperation()
    defer { endOperation() }
    let retainedBindings = bindings
    let retainedCandidates = selectedCandidates
    let duplicate = LayoutDefinition(
      id: UUID().uuidString, name: trimmedName, root: layout.root)
    do {
      try await catalog.saveLayout(duplicate)
      layouts = try await catalog.loadCatalog().layouts
      selectLayout(duplicate)
      bindings = retainedBindings.filter { duplicate.regionIDs.contains($0.key) }
      selectedCandidates = retainedCandidates.filter { duplicate.regionIDs.contains($0.key) }
      statusKey = "status.layoutDuplicated"
      statusDetail = trimmedName
      return true
    } catch {
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
      return false
    }
  }

  func selectExampleLayout() {
    guard !isBusy else { return }
    startNewWorkspace(named: LayoutDefinition.developerWorkspace.name)
    selectLayout(.developerWorkspace)
  }

  public func updateRatio(_ value: Double) {
    updateSplitRatio(at: [], value: value, minimum: 0.35, maximum: 0.75)
    mainRatio = LayoutEditing.ratio(at: [], in: layout) ?? mainRatio
  }

  public func updateSecondaryRatio(_ value: Double) {
    updateSplitRatio(at: [true], value: value, minimum: 0.25, maximum: 0.75)
    secondaryRatio = LayoutEditing.ratio(at: [true], in: layout) ?? secondaryRatio
  }

  public func updateSelectedSplitRatio(_ value: Double) {
    guard let selectedSplitPath else { return }
    updateSplitRatio(at: selectedSplitPath, value: value, minimum: 0.15, maximum: 0.85)
  }

  public func updateSplitRatio(at path: [Bool], value: Double) {
    updateSplitRatio(at: path, value: value, minimum: 0.15, maximum: 0.85)
  }

  public func updateSplitGap(at path: [Bool], value: Double) {
    guard !isMutatingWindows, value.isFinite else { return }
    let frame =
      selectedDisplay?.usableFrame
      ?? Rect2D(x: 0, y: 0, width: 1_440, height: 900)
    guard
      let descriptor = try? LayoutEditing.splitDescriptors(layout, in: frame)
        .first(where: { $0.path == path })
    else { return }
    let axis = descriptor.axis
    let extent = axis == .horizontal ? descriptor.frame.width : descriptor.frame.height
    let newGap = min(max(value, 0), max(0, min(80, extent - 1)))
    guard abs(descriptor.gap - newGap) > 0.000_001 else { return }
    let baseline = layout
    do {
      var edited = try LayoutEditing.updateSplitGap(layout, at: path, gap: newGap, in: frame)
      edited.name = layoutName
      invalidatePreview()
      layout = edited
      if layoutEditInteractionBaseline == nil { appendLayoutHistory(baseline) }
    } catch {
      statusKey = "status.layoutEditError"
      statusDetail = "invalid-gap"
    }
  }

  public func setLayoutEditInteraction(_ isEditing: Bool) {
    if isEditing {
      guard !isMutatingWindows else { return }
      if layoutEditInteractionBaseline == nil { layoutEditInteractionBaseline = layout }
      return
    }
    guard let baseline = layoutEditInteractionBaseline else { return }
    layoutEditInteractionBaseline = nil
    guard baseline != layout else { return }
    appendLayoutHistory(baseline)
  }

  private func updateSplitRatio(
    at path: [Bool], value: Double, minimum: Double, maximum: Double
  ) {
    guard !isMutatingWindows else { return }
    let newRatio = min(max(value, minimum), maximum)
    guard let oldRatio = LayoutEditing.ratio(at: path, in: layout),
      abs(oldRatio - newRatio) > 0.000_001
    else { return }
    let baseline = layout
    do {
      var edited = try LayoutEditing.updateSplitRatio(
        layout, at: path, ratio: newRatio, in: layoutEditingBounds)
      edited.name = layoutName
      invalidatePreview()
      layout = edited
      if layoutEditInteractionBaseline == nil { appendLayoutHistory(baseline) }
      switch path {
      case []: mainRatio = newRatio
      case [true]: secondaryRatio = newRatio
      default: break
      }
    } catch {
      statusKey = "status.layoutEditError"
      statusDetail = "invalid-ratio"
    }
  }

  public func splitSelectedRegion(axis: SplitAxis) {
    guard !isMutatingWindows else { return }
    let used = Set(layout.regionIDs.map(\.rawValue))
    var suffix = 1
    while used.contains("area-\(suffix)") { suffix += 1 }
    let newRegionID = RegionID("area-\(suffix)")
    do {
      let edited = try LayoutEditing.split(
        layout, regionID: selectedRegionID, newRegionID: newRegionID, axis: axis,
        in: layoutEditingBounds)
      recordLayoutEdit()
      layout = edited
      selectedRegionID = newRegionID
      statusKey = "status.regionSplit"
      statusDetail = newRegionID.rawValue
    } catch {
      statusKey = "status.layoutEditError"
      statusDetail = "split-failed"
    }
  }

  public func mergeSelectedRegion() {
    guard !isMutatingWindows else { return }
    do {
      let edited = try LayoutEditing.merge(
        layout, removingRegionID: selectedRegionID, in: layoutEditingBounds)
      recordLayoutEdit()
      layout = edited
      selectedRegionID = edited.regionIDs.first ?? RegionID("")
      statusKey = "status.regionMerged"
      statusDetail = ""
    } catch {
      statusKey = "status.layoutEditError"
      statusDetail = "merge-failed"
    }
  }

  public func undoLayoutEdit() {
    guard !isMutatingWindows else { return }
    guard let previous = layoutUndoStack.popLast() else { return }
    layoutRedoStack.append(layout)
    layout = previous
    layout.name = layoutName
    synchronizeRatiosFromLayout()
    if !layout.regionIDs.contains(selectedRegionID), let first = layout.regionIDs.first {
      selectedRegionID = first
    }
    invalidatePreview()
    statusKey = "status.layoutEditUndone"
    statusDetail = ""
  }

  public func redoLayoutEdit() {
    guard !isMutatingWindows else { return }
    guard let next = layoutRedoStack.popLast() else { return }
    layoutUndoStack.append(layout)
    if layoutUndoStack.count > maximumLayoutHistory { layoutUndoStack.removeFirst() }
    layout = next
    layout.name = layoutName
    synchronizeRatiosFromLayout()
    if !layout.regionIDs.contains(selectedRegionID), let first = layout.regionIDs.first {
      selectedRegionID = first
    }
    invalidatePreview()
    statusKey = "status.layoutEditRedone"
    statusDetail = ""
  }

  private func recordLayoutEdit() {
    let previous = layout
    appendLayoutHistory(previous)
    invalidatePreview()
  }

  private func appendLayoutHistory(_ previous: LayoutDefinition) {
    layoutUndoStack.append(previous)
    if layoutUndoStack.count > maximumLayoutHistory { layoutUndoStack.removeFirst() }
    layoutRedoStack.removeAll()
  }

  private func synchronizeRatiosFromLayout() {
    if let ratio = LayoutEditing.ratio(at: [], in: layout) { mainRatio = ratio }
    if let ratio = LayoutEditing.ratio(at: [true], in: layout) { secondaryRatio = ratio }
  }

  public func saveLayout() async {
    beginOperation()
    defer { endOperation() }
    let capturedRevision = inputRevision
    let value = LayoutDefinition(id: layout.id, name: layoutName, root: layout.root)
    do {
      try await catalog.saveLayout(value)
      layouts = try await catalog.loadCatalog().layouts
      if capturedRevision == inputRevision { layout = value }
      statusKey = "status.layoutSaved"
      statusDetail = ""
    } catch {
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
    }
  }

  public func exportLayoutData() async -> Data? {
    guard !isBusy else { return nil }
    beginOperation()
    defer { endOperation() }
    do {
      let currentLayout = LayoutDefinition(id: layout.id, name: layoutName, root: layout.root)
      let data = try await catalog.exportLayout(currentLayout)
      statusKey = "status.layoutReadyToExport"
      statusDetail = ""
      return data
    } catch {
      statusKey = "status.layoutExportError"
      statusDetail = Self.errorCode(error)
      return nil
    }
  }

  public func importLayoutData(_ data: Data) async -> Bool {
    guard !isBusy else {
      statusKey = "status.operationBusy"
      statusDetail = ""
      return false
    }
    beginOperation()
    defer { endOperation() }
    return await importLayoutDataUnderOperation(data)
  }

  public func importLayoutFile(at url: URL) async -> Bool {
    guard !isBusy else {
      statusKey = "status.operationBusy"
      statusDetail = ""
      return false
    }
    guard let layoutTransferFiles else {
      statusKey = "status.layoutImportFileError"
      statusDetail = ""
      return false
    }
    beginOperation()
    defer { endOperation() }
    do {
      let data = try await layoutTransferFiles.readRegularFile(
        at: url, maximumBytes: 1_048_576)
      try Task.checkCancellation()
      return await importLayoutDataUnderOperation(data)
    } catch is CancellationError {
      statusKey = "status.layoutImportCancelled"
      statusDetail = ""
      return false
    } catch LayoutTransferFileReadError.tooLarge {
      statusKey = "status.layoutImportTooLarge"
      statusDetail = ""
      return false
    } catch LayoutTransferFileReadError.nonRegularFile {
      statusKey = "status.layoutImportFileError"
      statusDetail = ""
      return false
    } catch {
      statusKey = "status.layoutImportFileError"
      statusDetail = Self.errorCode(error)
      return false
    }
  }

  private func importLayoutDataUnderOperation(_ data: Data) async -> Bool {
    do {
      let imported = try await catalog.importLayout(data)
      layouts = try await catalog.loadCatalog().layouts
      selectLayout(imported)
      statusKey = "status.layoutImported"
      statusDetail = ""
      return true
    } catch let error as LayoutTransferError {
      statusKey = Self.layoutTransferErrorKey(error)
      statusDetail = ""
      return false
    } catch {
      statusKey = "status.layoutImportError"
      statusDetail = Self.errorCode(error)
      return false
    }
  }

  public func completeLayoutExport() {
    statusKey = "status.layoutExported"
    statusDetail = ""
  }

  public func failLayoutExport() {
    statusKey = "status.layoutExportError"
    statusDetail = ""
  }

  public func reportLayoutImportFileFailure(isTooLarge: Bool) {
    statusKey = isTooLarge ? "status.layoutImportTooLarge" : "status.layoutImportFileError"
    statusDetail = ""
  }

  @discardableResult
  public func refreshWindows() async -> Bool {
    await refreshWindows(requiringTopology: nil)
  }

  @discardableResult
  private func refreshWindows(requiringTopology expectedTopology: DisplayTopology?) async -> Bool {
    guard !isBusy else { return false }
    invalidatePreview(disarmsAutomaticReflow: false)
    beginOperation()
    defer { endOperation() }
    authorization = await permission.currentState()
    guard authorization == .granted else {
      stopPointerEventObservation()
      disarmAutomaticReflow()
      windows = []
      ambiguousWindowReferenceCount = 0
      topology = nil
      statusKey = "status.permissionRequired"
      statusDetail = ""
      return false
    }
    do {
      async let discovered = windowAccess.listWindows(timeout: .seconds(2))
      async let currentTopology = displays.currentTopology(timeout: .seconds(2))
      let refreshedWindows = try await discovered
      let refreshedTopology = try await currentTopology
      if let expectedTopology, expectedTopology != refreshedTopology {
        scheduleDisplayChangeRefresh()
        return false
      }
      let currentAuthorization = await permission.currentState()
      guard currentAuthorization == .granted else {
        authorization = currentAuthorization
        stopPointerEventObservation()
        disarmAutomaticReflow()
        windows = []
        ambiguousWindowReferenceCount = 0
        topology = nil
        statusKey = "status.permissionRequired"
        statusDetail = ""
        return false
      }
      authorization = currentAuthorization
      let topologyChanged = topology != refreshedTopology
      let windowsByReference = Dictionary(grouping: refreshedWindows, by: \.reference)
      ambiguousWindowReferenceCount = windowsByReference.values.filter { $0.count > 1 }.count
      let uniqueWindows = refreshedWindows.filter { windowsByReference[$0.reference]?.count == 1 }
      if let activeWorkspace = selectedAutomaticWorkspace,
        armedAutomaticWorkspace == activeWorkspace
      {
        let previousByReference = Dictionary(
          uniqueKeysWithValues: windows.map { ($0.reference, $0) })
        let changedReferences = uniqueWindows.compactMap { current -> WindowRef? in
          guard let previous = previousByReference[current.reference],
            !previous.frame.approximatelyEquals(current.frame, tolerance: 1)
          else { return nil }
          return current.reference
        }
        manualWindowOverrides[activeWorkspace.id, default: []].formUnion(changedReferences)
      }
      let currentReferences = Set(uniqueWindows.map(\.reference))
      for workspaceID in Array(manualWindowOverrides.keys) {
        manualWindowOverrides[workspaceID]?.formIntersection(currentReferences)
      }
      windows = uniqueWindows
      topology = refreshedTopology
      if topologyChanged {
        snapDragPreview = nil
        await snapDragSession?.cancel()
      }
      if !refreshedTopology.displays.contains(where: { $0.id == selectedDisplayID }) {
        selectedDisplayID = refreshedTopology.displays.first?.id
      }
      var topologyRecoveryStatus: String?
      var topologyRecoveryDetail = ""
      if topologyChanged, let selectedWorkspaceID,
        workspaces.filter({ $0.id == selectedWorkspaceID }).count == 1,
        let workspace = workspaces.first(where: { $0.id == selectedWorkspaceID })
      {
        if refreshedTopology.displays.isEmpty {
          topologyRecoveryStatus = "status.workspaceNoDisplays"
          pendingWorkspaceRecovery = workspace
        } else {
          do {
            let resolvedDisplayID = try WindowCommandService.resolveWorkspaceDisplayID(
              workspace, in: refreshedTopology)
            guard refreshedTopology.displays.contains(where: { $0.id == resolvedDisplayID }) else {
              throw CommandServiceError.displayNotFound
            }
            selectedDisplayID = resolvedDisplayID
          } catch CommandServiceError.workspaceTopologyAmbiguous {
            topologyRecoveryStatus = "status.workspaceTopologyAmbiguous"
            pendingWorkspaceRecovery = workspace
          } catch {
            topologyRecoveryStatus = "status.workspaceTopologyChanged"
            topologyRecoveryDetail = workspace.displayID
            pendingWorkspaceRecovery = workspace
          }
        }
        if topologyRecoveryStatus != nil {
          automaticReflowEnabled = false
          disarmAutomaticReflow()
        }
      }
      if let topologyRecoveryStatus {
        statusKey = topologyRecoveryStatus
        statusDetail = topologyRecoveryDetail
      } else if pendingWorkspaceRecovery != nil, refreshedTopology.displays.isEmpty {
        statusKey = "status.workspaceNoDisplays"
        statusDetail = ""
      } else {
        statusKey = "status.windowsRefreshed"
        statusDetail = "\(windows.count)"
      }
      return true
    } catch {
      windows = []
      ambiguousWindowReferenceCount = 0
      topology = nil
      let currentAuthorization = await permission.currentState()
      authorization = currentAuthorization
      if currentAuthorization != .granted {
        stopPointerEventObservation()
        disarmAutomaticReflow()
      }
      if currentAuthorization == .granted {
        statusKey = "status.windowDiscoveryError"
        statusDetail = Self.errorCode(error)
      } else {
        statusKey = "status.permissionRequired"
        statusDetail = ""
      }
      return false
    }
  }

  public func bind(_ window: WindowSnapshot, to regionID: RegionID) {
    guard !isMutatingWindows else { return }
    invalidatePreview()
    bindings[regionID] = WindowMatchRule(
      explicitReference: window.reference,
      bundleIdentifier: window.reference.bundleIdentifier,
      role: window.role,
      titleEquals: window.title?.isEmpty == false ? window.title : nil)
    selectedCandidates[regionID] = window.reference
    statusKey = "status.windowBound"
    statusDetail = WindowChoiceOptions.displaySafe(
      window.title ?? window.reference.bundleIdentifier)
  }

  public func toggleWorkspaceExclusion(for window: WindowSnapshot) {
    guard !isMutatingWindows, window.isStandardWindow else { return }
    toggleWorkspaceExclusion(Self.exclusionRule(for: window))
  }

  public func toggleWorkspaceExclusion(_ rule: WindowMatchRule) {
    guard !isMutatingWindows else { return }
    if let index = exclusionRules.firstIndex(of: rule) {
      exclusionRules.remove(at: index)
      invalidatePreview()
      statusKey = "status.workspaceExclusionRemoved"
    } else {
      exclusionRules.append(rule)
      invalidatePreview()
      statusKey = "status.workspaceExclusionAdded"
    }
    statusDetail = WindowChoiceOptions.displaySafe(Self.exclusionLabel(rule))
  }

  public func removeWorkspaceExclusion(_ rule: WindowMatchRule) {
    guard !isMutatingWindows, let index = exclusionRules.firstIndex(of: rule) else { return }
    exclusionRules.remove(at: index)
    invalidatePreview()
    statusKey = "status.workspaceExclusionRemoved"
    statusDetail = WindowChoiceOptions.displaySafe(Self.exclusionLabel(rule))
  }

  public static func exclusionLabel(_ rule: WindowMatchRule) -> String {
    rule.titleEquals ?? rule.titleContains ?? rule.role ?? rule.bundleIdentifier ?? ""
  }

  private static func exclusionRule(for window: WindowSnapshot) -> WindowMatchRule {
    WindowMatchRule(
      bundleIdentifier: window.reference.bundleIdentifier, role: window.role,
      titleEquals: window.title?.isEmpty == false ? window.title : nil, isExcluded: true)
  }

  public func unbind(_ regionID: RegionID) {
    guard !isMutatingWindows else { return }
    invalidatePreview()
    bindings.removeValue(forKey: regionID)
    selectedCandidates.removeValue(forKey: regionID)
  }

  /// Moves a binding to an empty region or swaps it with the destination region's binding.
  /// The operation changes only the editable mapping and invalidates any stale window plan.
  @discardableResult
  public func reassignBinding(from source: RegionID, to destination: RegionID) -> Bool {
    guard !isMutatingWindows, source != destination,
      layout.regionIDs.contains(source), layout.regionIDs.contains(destination),
      let sourceRule = bindings[source]
    else { return false }

    let destinationRule = bindings[destination]
    let sourceCandidate = selectedCandidates[source]
    let destinationCandidate = selectedCandidates[destination]
    invalidatePreview()

    if let destinationRule {
      bindings[source] = destinationRule
    } else {
      bindings.removeValue(forKey: source)
    }
    bindings[destination] = sourceRule

    if let destinationCandidate {
      selectedCandidates[source] = destinationCandidate
    } else {
      selectedCandidates.removeValue(forKey: source)
    }
    if let sourceCandidate {
      selectedCandidates[destination] = sourceCandidate
    } else {
      selectedCandidates.removeValue(forKey: destination)
    }
    statusKey = "status.bindingReassigned"
    statusDetail = ""
    return true
  }

  public func selectDisplay(_ displayID: String) {
    guard !isMutatingWindows else { return }
    guard topology?.displays.contains(where: { $0.id == displayID }) == true else { return }
    guard selectedDisplayID != displayID else { return }
    invalidatePreview()
    selectedDisplayID = displayID
  }

  public func preparePreview() async {
    guard !isBusy else { return }
    disarmAutomaticReflow()
    guard await refreshWindows(), let display = selectedDisplay else { return }
    _ = await makePlan(for: display)
  }

  public func chooseCandidate(_ reference: WindowRef, for regionID: RegionID) async {
    guard !isMutatingWindows else { return }
    guard let candidate = windows.first(where: { $0.reference == reference }) else {
      statusKey = "status.windowNeedsSelection"
      statusDetail = ""
      return
    }
    invalidatePreview()
    selectedCandidates[regionID] = reference
    bindings[regionID] = WindowMatchRule(
      explicitReference: reference, bundleIdentifier: reference.bundleIdentifier,
      role: candidate.role, titleEquals: candidate.title?.isEmpty == false ? candidate.title : nil)
    await preparePreview()
  }

  public func applyPreview() async {
    guard !isBusy, let previewPlan else { return }
    guard isPreviewReviewAcknowledged else {
      statusKey = "status.previewReviewRequired"
      statusDetail = ""
      return
    }
    guard !isPaused else {
      statusKey = "status.paused"
      return
    }
    beginWindowMutation()
    defer { endWindowMutation() }
    do {
      let result = try await commands.commit(previewPlan, confirmed: true)
      acceptCommitResult(result)
      let hasUnresolvedItems = result.items.contains { item in
        switch item {
        case .failed, .needsSelection: true
        case .succeeded, .skipped: false
        }
      }
      if !result.wasInvalidated, !hasUnresolvedItems, previewPlan.automaticReflowEligible,
        let workspace = previewPlan.workspaceSnapshot, workspace.automaticReflowEnabled,
        let layoutSnapshot = previewPlan.layoutSnapshot
      {
        armedAutomaticWorkspace = workspace
        armedAutomaticLayout = layoutSnapshot
        manualWindowOverrides[workspace.id] = []
        refreshObserversForCurrentWorkspaceWindows()
      }
      self.previewPlan = nil
      isPreviewReviewAcknowledged = false
      statusKey = result.wasInvalidated ? "status.planInvalidated" : "status.applyFinished"
      statusDetail = "\(result.items.count)"
    } catch {
      statusKey = "status.applyError"
      statusDetail = Self.errorCode(error)
      self.previewPlan = nil
      isPreviewReviewAcknowledged = false
    }
  }

  private func refreshObserversForCurrentWorkspaceWindows() {
    guard let windowChanges else { return }
    guard let workspace = activeAutomaticWorkspace else {
      stopWindowChangeObservation()
      return
    }
    startWindowChangeObservation()
    let hasUnscopedPositiveBinding = workspace.bindings.contains { binding in
      !binding.rule.isExcluded && binding.rule.explicitReference == nil
        && binding.rule.bundleIdentifier == nil
    }
    if workspace.mode == .tiling || hasUnscopedPositiveBinding {
      windowChanges.refreshObserversForAllRunningApplications()
      return
    }
    let bundleIdentifiers = Set<String>(
      workspace.bindings.compactMap { binding in
        guard !binding.rule.isExcluded else { return nil }
        return binding.rule.bundleIdentifier ?? binding.rule.explicitReference?.bundleIdentifier
      })
    windowChanges.refreshObservers(forBundleIdentifiers: bundleIdentifiers)
  }

  private func automaticWorkspaceMayObserve(
    _ bundleIdentifier: String, workspace: WorkspaceDefinition
  ) -> Bool {
    if workspace.mode == .tiling { return true }
    return workspace.bindings.contains { binding in
      guard !binding.rule.isExcluded else { return false }
      if binding.rule.bundleIdentifier == bundleIdentifier
        || binding.rule.explicitReference?.bundleIdentifier == bundleIdentifier
      {
        return true
      }
      return binding.rule.bundleIdentifier == nil && binding.rule.explicitReference == nil
    }
  }

  public func setPreviewReviewAcknowledged(_ acknowledged: Bool, for planID: UUID) {
    guard previewPlan?.id == planID else { return }
    isPreviewReviewAcknowledged = acknowledged
  }

  public func snapSelectedWindow(_ action: WindowSnapAction) async {
    guard !isBusy, !isPaused else { return }
    guard authorization == .granted else {
      statusKey = "status.permissionRequired"
      return
    }
    guard let reference = selectedWindowReference, let display = selectedDisplay else {
      statusKey = "status.windowNeedsSelection"
      return
    }
    await snapWindow(action, reference: reference, displayID: display.id)
  }

  public func snapWindow(
    _ action: WindowSnapAction, reference: WindowRef, displayID: String,
    expectedTopologyVersion: UInt64? = nil
  ) async {
    await executeSingleWindowSnap(
      reference: reference, displayID: displayID,
      expectedTopologyVersion: expectedTopologyVersion
    ) {
      try await self.commands.prepareSingleWindow(
        reference, action: action, displayID: displayID,
        expectedTopologyVersion: expectedTopologyVersion)
    }
  }

  public func snapWindow(
    to targetFrame: Rect2D, reference: WindowRef, displayID: String,
    expectedTopologyVersion: UInt64? = nil
  ) async {
    await executeSingleWindowSnap(
      reference: reference, displayID: displayID,
      expectedTopologyVersion: expectedTopologyVersion
    ) {
      try await self.commands.prepareSingleWindowTarget(
        reference, targetFrame: targetFrame, displayID: displayID,
        expectedTopologyVersion: expectedTopologyVersion)
    }
  }

  private func executeSingleWindowSnap(
    reference: WindowRef, displayID: String, expectedTopologyVersion: UInt64?,
    prepare: @MainActor () async throws -> WindowPlan
  ) async {
    guard !isBusy, !isPaused else { return }
    guard authorization == .granted else {
      statusKey = "status.permissionRequired"
      return
    }
    guard topology?.displays.contains(where: { $0.id == displayID }) == true else {
      statusKey = "status.displayUnavailable"
      return
    }
    if let expectedTopologyVersion, topology?.version != expectedTopologyVersion {
      statusKey = "status.planInvalidated"
      return
    }
    guard windows.contains(where: { $0.reference == reference }) else {
      statusKey = "status.windowNeedsSelection"
      return
    }
    beginWindowMutation()
    defer { endWindowMutation() }
    do {
      let plan = try await prepare()
      let result = try await commands.commit(plan, confirmed: true)
      let workspaceForManualSnap = activeAutomaticWorkspace
      acceptCommitResult(result)
      previewPlan = nil
      if result.wasInvalidated {
        statusKey = "status.planInvalidated"
        statusDetail = ""
      } else {
        switch result.items.first {
        case .succeeded:
          if let workspaceForManualSnap {
            manualWindowOverrides[workspaceForManualSnap.id, default: []].insert(reference)
          }
          statusKey = "status.applyFinished"
          statusDetail = "1"
        case .skipped(_, let reason):
          statusKey = "status.snapSkipped"
          statusDetail = reason
        case .failed(_, let reason, _):
          if await refreshAuthorizationAfterWindowOperation() { return }
          statusKey = "status.applyError"
          statusDetail = reason
        case .needsSelection:
          statusKey = "status.windowNeedsSelection"
          statusDetail = ""
        case nil:
          statusKey = "status.applyError"
          statusDetail = "empty-result"
        }
      }
    } catch {
      if await refreshAuthorizationAfterWindowOperation() { return }
      statusKey = "status.applyError"
      statusDetail = Self.errorCode(error)
    }
  }

  private func refreshAuthorizationAfterWindowOperation() async -> Bool {
    let latestAuthorization = await permission.currentState()
    guard latestAuthorization == .granted else {
      authorization = latestAuthorization
      await updatePermissionDependentState()
      return true
    }
    guard latestAuthorization != authorization else { return false }
    authorization = latestAuthorization
    await updatePermissionDependentState()
    return false
  }

  private func acceptCommitResult(_ result: CommitResult) {
    commitResult = result
    undoResult = nil
    for item in result.items {
      let reference: WindowRef
      let actualFrame: Rect2D
      switch item {
      case .succeeded(let succeededReference, let frame):
        reference = succeededReference
        actualFrame = frame
      case .failed(let failedReference, _, let frame):
        guard let frame else { continue }
        reference = failedReference
        actualFrame = frame
      case .skipped, .needsSelection:
        continue
      }
      guard let index = windows.firstIndex(where: { $0.reference == reference }) else { continue }
      windows[index].frame = actualFrame
    }
    guard let latestUndoRecord = result.undoRecord else { return }
    undoRecoveryRecord = latestUndoRecord
    undoDisplayChoices.removeAll()
    undoWindowChoices.removeAll()
  }

  public func togglePaused() {
    guard !isMutatingWindows else { return }
    isPaused.toggle()
    if isPaused {
      stopPointerEventObservation()
      stopWindowChangeObservation()
    } else {
      refreshObserversForCurrentWorkspaceWindows()
      startPointerEventObservationIfNeeded()
    }
    statusKey = isPaused ? "status.paused" : "status.ready"
    statusDetail = ""
  }

  public func undo() async {
    await performUndo(displayChoice: nil, windowChoice: nil)
  }

  public func undo(confirming reference: WindowRef) async {
    await performUndo(displayChoice: nil, windowChoice: nil, confirming: [reference])
  }

  public func undo(onDisplay displayID: String, for reference: WindowRef) async {
    await performUndo(displayChoice: (reference, displayID), windowChoice: nil)
  }

  public func undo(usingWindow selected: WindowRef, for reference: WindowRef) async {
    await performUndo(displayChoice: nil, windowChoice: (reference, selected))
  }

  private func performUndo(
    displayChoice: (WindowRef, String)?, windowChoice: (WindowRef, WindowRef)?,
    confirming: Set<WindowRef> = []
  ) async {
    guard !isBusy else { return }
    if let displayChoice { undoDisplayChoices[displayChoice.0] = displayChoice.1 }
    if let windowChoice { undoWindowChoices[windowChoice.0] = windowChoice.1 }
    beginWindowMutation()
    defer { endWindowMutation() }
    do {
      let result = try await commands.undoLatest(
        confirming: confirming,
        displayChoices: undoDisplayChoices,
        windowChoices: undoWindowChoices,
        recoveryRecord: undoRecoveryRecord ?? commitResult?.undoRecord)
      undoResult = result
      undoRecoveryRecord = result.recoveryRecord
      if var latestCommit = commitResult {
        latestCommit.undoRecord = result.recoveryRecord
        commitResult = latestCommit
      }
      if result.recoveryRecord == nil {
        undoDisplayChoices.removeAll()
        undoWindowChoices.removeAll()
      }
      statusKey = "status.undoFinished"
      statusDetail = "\(undoResult?.items.count ?? 0)"
    } catch {
      statusKey = "status.undoError"
      statusDetail = Self.errorCode(error)
    }
  }

  public func saveWorkspace(named requestedName: String? = nil) async {
    guard let display = selectedDisplay else {
      statusKey = "status.displayUnavailable"
      return
    }
    guard !isBusy else { return }
    let requestedName = requestedName ?? workspaceName
    let trimmedName = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty, trimmedName.count <= 128 else {
      statusKey = "status.workspaceNameInvalid"
      statusDetail = ""
      return
    }
    beginOperation()
    defer { endOperation() }
    let workspaceID = selectedWorkspaceID ?? UUID().uuidString
    let workspace = WorkspaceDefinition(
      id: workspaceID, name: trimmedName, layoutID: layout.id,
      displayID: display.id,
      displayTopologyShape: topology.flatMap { try? DisplayTopologyShape(topology: $0) },
      bindings: currentBindings, mode: workspaceMode,
      exclusionRules: exclusionRules,
      automaticReflowEnabled: automaticReflowEnabled && workspaceMode != .floating)
    do {
      try await catalog.saveWorkspace(workspace)
      workspaces = try await catalog.loadCatalog().workspaces
      automaticReflowEnabled =
        workspaces.first(where: { $0.id == workspace.id })?.automaticReflowEnabled ?? false
      exclusionRules = workspaces.first(where: { $0.id == workspace.id })?.exclusionRules ?? []
      workspaceName = trimmedName
      isUsingDefaultWorkspaceName = false
      selectedWorkspaceID = workspace.id
      if armedAutomaticWorkspace?.id == workspace.id,
        armedAutomaticWorkspace != workspace
      {
        disarmAutomaticReflow()
      }
      statusKey = "status.workspaceSaved"
      statusDetail = workspace.name
    } catch LayoutWorkspaceError.invalidWorkspaceName {
      statusKey = "status.workspaceNameInvalid"
      statusDetail = ""
    } catch {
      statusKey = "status.configurationError"
      statusDetail = Self.errorCode(error)
    }
  }

  public func startNewWorkspace(named name: String) {
    guard !isBusy else { return }
    invalidatePreview()
    selectedWorkspaceID = nil
    workspaceMode = .floating
    automaticReflowEnabled = false
    exclusionRules = []
    setWorkspaceName(name)
  }

  public func setWorkspaceName(_ name: String) {
    isUsingDefaultWorkspaceName = false
    workspaceName = name
  }

  @discardableResult
  public func handleExternalURL(_ url: URL) async -> Bool {
    let command: PaneSketchExternalCommand
    do {
      command = try PaneSketchExternalCommandParser.parse(url)
    } catch {
      invalidatePreview()
      statusKey = "status.externalCommandRejected"
      statusDetail = ""
      return false
    }
    invalidatePreview()
    guard !isBusy else {
      statusKey = "status.externalCommandBusy"
      statusDetail = ""
      return false
    }
    await startup()
    guard !isBusy else {
      statusKey = "status.externalCommandBusy"
      statusDetail = ""
      return false
    }
    switch command {
    case .previewLayout(let id):
      guard let value = layouts.first(where: { $0.id == id }) else {
        statusKey = "status.externalTargetMissing"
        statusDetail = ""
        return false
      }
      selectLayout(value)
      await preparePreview()
      return previewPlan?.layoutID == value.id
    case .previewWorkspace(let id):
      guard let workspace = workspaces.first(where: { $0.id == id }) else {
        statusKey = "status.externalTargetMissing"
        statusDetail = ""
        return false
      }
      return await applyWorkspace(workspace)
    }
  }

  @discardableResult
  public func applyWorkspace(_ workspace: WorkspaceDefinition) async -> Bool {
    await prepareWorkspace(workspace, chosenDisplayID: nil)
  }

  @discardableResult
  public func previewPendingWorkspaceOnSelectedDisplay() async -> Bool {
    guard let workspace = pendingWorkspaceRecovery else {
      statusKey = "status.workspaceDisplayMissing"
      statusDetail = ""
      return false
    }
    guard let currentTopology = topology, !currentTopology.displays.isEmpty else {
      statusKey = "status.workspaceNoDisplays"
      statusDetail = ""
      return false
    }
    guard let display = selectedDisplay else {
      statusKey = "status.workspaceDisplayMissing"
      statusDetail = ""
      return false
    }
    return await prepareWorkspace(
      workspace, chosenDisplayID: display.id, chosenTopologyVersion: currentTopology.version)
  }

  private func prepareWorkspace(
    _ workspace: WorkspaceDefinition, chosenDisplayID: String?, chosenTopologyVersion: UInt64? = nil
  ) async -> Bool {
    guard !isBusy else {
      statusKey = "status.externalCommandBusy"
      statusDetail = ""
      return false
    }
    if chosenDisplayID == nil { pendingWorkspaceRecovery = nil }
    invalidatePreview()
    guard let storedLayout = layouts.first(where: { $0.id == workspace.layoutID }) else {
      statusKey = "status.workspaceLayoutMissing"
      statusDetail = ""
      return false
    }
    var workspaceBindings: [RegionID: WindowMatchRule] = [:]
    for binding in workspace.bindings {
      guard workspaceBindings[binding.regionID] == nil else {
        statusKey = "status.workspaceInvalid"
        statusDetail = "duplicate-region-binding"
        return false
      }
      workspaceBindings[binding.regionID] = binding.rule
    }
    guard await refreshWindows() else { return false }
    guard let currentTopology = topology else {
      statusKey = "status.workspaceTopologyChanged"
      statusDetail = workspace.displayID
      pendingWorkspaceRecovery = workspace
      return false
    }
    guard !currentTopology.displays.isEmpty else {
      statusKey = "status.workspaceNoDisplays"
      statusDetail = ""
      pendingWorkspaceRecovery = workspace
      return false
    }
    if chosenDisplayID != nil, chosenTopologyVersion != currentTopology.version {
      statusKey = "status.workspaceTopologyChanged"
      statusDetail = workspace.displayID
      pendingWorkspaceRecovery = workspace
      return false
    }
    let resolvedDisplayID: String
    if let chosenDisplayID {
      guard currentTopology.displays.contains(where: { $0.id == chosenDisplayID }) else {
        statusKey = "status.workspaceDisplayMissing"
        statusDetail = chosenDisplayID
        pendingWorkspaceRecovery = workspace
        return false
      }
      resolvedDisplayID = chosenDisplayID
    } else {
      do {
        resolvedDisplayID = try WindowCommandService.resolveWorkspaceDisplayID(
          workspace, in: currentTopology)
      } catch CommandServiceError.workspaceTopologyAmbiguous {
        statusKey = "status.workspaceTopologyAmbiguous"
        statusDetail = ""
        pendingWorkspaceRecovery = workspace
        return false
      } catch {
        statusKey = "status.workspaceTopologyChanged"
        statusDetail = workspace.displayID
        pendingWorkspaceRecovery = workspace
        return false
      }
    }
    guard let display = currentTopology.displays.first(where: { $0.id == resolvedDisplayID }) else {
      statusKey = "status.workspaceDisplayMissing"
      statusDetail = resolvedDisplayID
      pendingWorkspaceRecovery = workspace
      return false
    }
    selectLayout(storedLayout)
    setWorkspaceName(workspace.name)
    workspaceMode = workspace.mode
    automaticReflowEnabled =
      chosenDisplayID == nil
      && workspace.displayTopologyShape != nil && workspace.automaticReflowEnabled
    selectedWorkspaceID = workspace.id
    selectedDisplayID = display.id
    bindings = workspaceBindings
    exclusionRules = workspace.exclusionRules
    let planned = await makePlan(
      for: display, workspaceSnapshot: workspace, workspaceDisplayChoice: chosenDisplayID,
      workspaceDisplayChoiceTopologyVersion: chosenTopologyVersion)
    let succeeded =
      planned && previewPlan?.layoutID == workspace.layoutID
      && previewPlan?.workspaceSnapshot?.id == workspace.id
    if succeeded {
      pendingWorkspaceRecovery = nil
    } else if chosenDisplayID != nil {
      pendingWorkspaceRecovery = workspace
    }
    return succeeded
  }

  private func makePlan(
    for display: DisplaySnapshot, workspaceSnapshot: WorkspaceDefinition? = nil,
    additionalExclusionRules: [WindowMatchRule] = [], workspaceDisplayChoice: String? = nil,
    workspaceDisplayChoiceTopologyVersion: UInt64? = nil
  ) async -> Bool {
    beginOperation()
    defer { endOperation() }
    let capturedRevision = inputRevision
    let capturedLayout = layout
    let capturedBindings = currentBindings
    let capturedExclusionRules = exclusionRules
    let capturedSelections = selectedCandidates
    let capturedMode = workspaceMode
    do {
      let plan = try await commands.prepare(
        layout: capturedLayout, displayID: display.id, bindings: capturedBindings,
        selections: capturedSelections, mode: capturedMode,
        workspaceSnapshot: workspaceSnapshot, exclusionRules: capturedExclusionRules,
        additionalExclusionRules: additionalExclusionRules,
        workspaceDisplayChoice: workspaceDisplayChoice,
        workspaceDisplayChoiceTopologyVersion: workspaceDisplayChoiceTopologyVersion)
      guard capturedRevision == inputRevision else { return false }
      previewPlan = plan
      isPreviewReviewAcknowledged = false
      commitResult = nil
      undoResult = nil
      statusKey = "status.previewReady"
      statusDetail = "\(plan.entries.filter { $0.status == .pending }.count)"
      return true
    } catch {
      guard capturedRevision == inputRevision else { return false }
      previewPlan = nil
      isPreviewReviewAcknowledged = false
      statusKey = "status.previewError"
      statusDetail = Self.errorCode(error)
      return false
    }
  }

  private func invalidatePreview(
    statusKey replacementStatusKey: String? = nil, disarmsAutomaticReflow: Bool = true
  ) {
    let hadPreview = previewPlan != nil
    let hadResults = commitResult != nil || undoResult != nil
    inputRevision &+= 1
    previewPlan = nil
    isPreviewReviewAcknowledged = false
    commitResult = nil
    undoResult = nil
    if disarmsAutomaticReflow { disarmAutomaticReflow() }
    if hadPreview || hadResults {
      statusKey = replacementStatusKey ?? "status.previewInvalidated"
      statusDetail = ""
    }
  }

  private func disarmAutomaticReflow() {
    armedAutomaticWorkspace = nil
    armedAutomaticLayout = nil
    windowReflowTask?.cancel()
    windowReflowTask = nil
    windowReflowPending = false
    stopWindowChangeObservation()
  }

  private func stopWindowChangeObservation() {
    windowChangeTask?.cancel()
    windowChangeTask = nil
    windowChanges?.stopObserving()
  }

  private func beginOperation() {
    activeOperations += 1
    isBusy = activeOperations > 0
  }

  private func endOperation() {
    activeOperations = max(0, activeOperations - 1)
    isBusy = activeOperations > 0
    if !isBusy {
      if displayChangeRefreshPending { scheduleDisplayChangeRefresh() }
      if windowReflowPending { scheduleWindowReflow() }
    }
  }

  private func scheduleDisplayChangeRefresh(resetRetryBackoff: Bool = true) {
    if resetRetryBackoff { displayChangeRetryAttempt = 0 }
    displayChangeRefreshPending = true
    snapDragPreview = nil
    invalidatePreview(statusKey: "status.planInvalidated", disarmsAutomaticReflow: false)
    windowReflowTask?.cancel()
    windowReflowTask = nil
    windowReflowPending = false
    Task { await snapDragSession?.cancel() }
    displayChangeRefreshTask?.cancel()
    displayChangeRefreshGeneration &+= 1
    let generation = displayChangeRefreshGeneration
    // Keep a zero-duration test or injected debounce asynchronous for one run-loop turn.
    // This lets a burst of topology notifications collapse into one refresh.
    let debounce = max(displayChangeDebounce, .milliseconds(1))
    displayChangeRefreshTask = Task { @MainActor [weak self] in
      guard await self?.displayChangeSleep(debounce) == true else { return }
      guard let self,
        Self.shouldApplyDisplayChangeRefresh(
          generation: generation, currentGeneration: self.displayChangeRefreshGeneration,
          isCancelled: Task.isCancelled, isBusy: self.isBusy)
      else { return }
      let stability = await self.sampleUntilDisplayTopologyIsStable(generation: generation)
      guard generation == self.displayChangeRefreshGeneration, !Task.isCancelled else { return }
      switch stability {
      case .stable(let stableTopology):
        guard !self.isBusy else { return }
        self.displayChangeRefreshPending = false
        let didRefresh = await self.refreshWindows(requiringTopology: stableTopology)
        guard generation == self.displayChangeRefreshGeneration, !Task.isCancelled else { return }
        if !didRefresh, self.authorization == .granted {
          self.displayChangeRefreshPending = true
          self.scheduleDisplayChangeRetry(generation: generation)
        }
      case .retryAfterBusyOperation:
        return
      case .didNotSettle:
        self.statusKey = "status.displaysStillChanging"
        self.statusDetail = ""
        self.scheduleDisplayChangeRetry(generation: generation)
      }
    }
  }

  private func scheduleDisplayChangeRetry(generation: UInt64) {
    let delay = Self.displayChangeRetryDelay(forAttempt: displayChangeRetryAttempt)
    displayChangeRetryAttempt = min(displayChangeRetryAttempt + 1, 4)
    displayChangeRefreshTask = Task { @MainActor [weak self] in
      guard let self,
        await self.displayChangeSleep(delay), !Task.isCancelled,
        generation == self.displayChangeRefreshGeneration,
        self.displayChangeRefreshPending
      else { return }
      self.scheduleDisplayChangeRefresh(resetRetryBackoff: false)
    }
  }

  private func sampleUntilDisplayTopologyIsStable(
    generation: UInt64
  ) async -> DisplayTopologyStability {
    var previous: DisplayTopology?
    var consecutiveSamples = 0
    for _ in 0..<displayTopologyMaximumSamples {
      guard generation == displayChangeRefreshGeneration, !Task.isCancelled else {
        return .retryAfterBusyOperation
      }
      guard !isBusy else { return .retryAfterBusyOperation }
      let interval = max(displayTopologySampleInterval, .milliseconds(1))
      guard await displayChangeSleep(interval) else { return .retryAfterBusyOperation }
      guard generation == displayChangeRefreshGeneration, !Task.isCancelled else {
        return .retryAfterBusyOperation
      }
      guard !isBusy else { return .retryAfterBusyOperation }
      do {
        let current = try await displays.currentTopology(timeout: .milliseconds(500))
        if current == previous {
          consecutiveSamples += 1
        } else {
          previous = current
          consecutiveSamples = 1
        }
        if consecutiveSamples >= displayTopologyStableSampleCount {
          return .stable(current)
        }
      } catch {
        previous = nil
        consecutiveSamples = 0
      }
    }
    return .didNotSettle
  }

  private func scheduleWindowReflow() {
    guard activeAutomaticWorkspace != nil else { return }
    windowReflowPending = true
    statusKey = "status.autoReflowScheduled"
    statusDetail = ""
    windowReflowTask?.cancel()
    let debounce = windowChangeDebounce
    windowReflowTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: debounce) } catch { return }
      guard let self, !Task.isCancelled else { return }
      if let geometryRefresh = self.windowGeometryRefreshTask {
        await geometryRefresh.value
      }
      guard !Task.isCancelled else { return }
      guard !self.isBusy else { return }
      self.windowReflowPending = false
      await self.reflowActiveWorkspace()
    }
  }

  private func scheduleWindowGeometryRefresh() {
    windowGeometryRefreshTask?.cancel()
    windowGeometryRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      while self.isBusy {
        do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
      }
      _ = await self.refreshWindows()
    }
  }

  private var selectedAutomaticWorkspace: WorkspaceDefinition? {
    guard let selectedWorkspaceID,
      workspaces.filter({ $0.id == selectedWorkspaceID }).count == 1,
      let workspace = workspaces.first(where: { $0.id == selectedWorkspaceID }),
      workspace.mode != .floating, workspace.automaticReflowEnabled,
      workspace.displayTopologyShape != nil,
      armedAutomaticWorkspace == workspace,
      let currentTopology = topology,
      let resolvedDisplayID = try? WindowCommandService.resolveWorkspaceDisplayID(
        workspace, in: currentTopology),
      let display = selectedDisplay, display.id == resolvedDisplayID,
      let storedLayout = layouts.first(where: { $0.id == workspace.layoutID }),
      layout == storedLayout, armedAutomaticLayout == storedLayout
    else { return nil }
    let activeWorkspaceInputs = WorkspaceDefinition(
      id: workspace.id, name: workspace.name, layoutID: layout.id, displayID: workspace.displayID,
      displayTopologyShape: workspace.displayTopologyShape,
      bindings: currentBindings, mode: workspaceMode, exclusionRules: exclusionRules,
      automaticReflowEnabled: automaticReflowEnabled)
    return activeWorkspaceInputs == workspace ? workspace : nil
  }

  private var activeAutomaticWorkspace: WorkspaceDefinition? {
    guard authorization == .granted, !isPaused, !displayChangeRefreshPending,
      let workspace = selectedAutomaticWorkspace, armedAutomaticWorkspace == workspace
    else { return nil }
    return workspace
  }

  private func reflowActiveWorkspace() async {
    guard !isBusy, let workspace = activeAutomaticWorkspace else { return }
    let didRefresh = await refreshWindows()
    let resolvedDisplayID = topology.flatMap {
      try? WindowCommandService.resolveWorkspaceDisplayID(workspace, in: $0)
    }
    guard didRefresh,
      let resolvedDisplayID,
      let display = topology?.displays.first(where: { $0.id == resolvedDisplayID }),
      activeAutomaticWorkspace == workspace
    else { return }
    let capturedRevision = inputRevision
    let initialManualExclusions = (manualWindowOverrides[workspace.id] ?? []).map { reference in
      WindowMatchRule(explicitReference: reference, isExcluded: true)
    }
    guard
      await makePlan(
        for: display, workspaceSnapshot: workspace,
        additionalExclusionRules: initialManualExclusions),
      capturedRevision == inputRevision, activeAutomaticWorkspace == workspace,
      let firstPlan = previewPlan, firstPlan.workspaceSnapshot?.id == workspace.id
    else { return }

    var plan = firstPlan
    while true {
      let frameDrifts = manuallyMovedWindows(in: plan, comparedWith: windows)
      guard !frameDrifts.isEmpty else { break }
      let knownOverrides = manualWindowOverrides[workspace.id] ?? []
      let newlyMovedWindows = frameDrifts.subtracting(knownOverrides)
      guard !newlyMovedWindows.isEmpty else { return }
      manualWindowOverrides[workspace.id, default: []].formUnion(newlyMovedWindows)
      let manualExclusions = (manualWindowOverrides[workspace.id] ?? []).map { reference in
        WindowMatchRule(explicitReference: reference, isExcluded: true)
      }
      guard
        await makePlan(
          for: display, workspaceSnapshot: workspace, additionalExclusionRules: manualExclusions),
        capturedRevision == inputRevision, activeAutomaticWorkspace == workspace,
        let updatedPlan = previewPlan, updatedPlan.workspaceSnapshot?.id == workspace.id
      else { return }
      plan = updatedPlan
    }
    refreshObserversForCurrentWorkspaceWindows()
    guard plan.entries.contains(where: { $0.status == .pending }) else {
      previewPlan = nil
      isPreviewReviewAcknowledged = false
      statusKey = "status.autoReflowFinished"
      statusDetail = "0"
      return
    }

    beginWindowMutation()
    let result: CommitResult
    do {
      result = try await commands.commit(plan, confirmed: true)
    } catch {
      endWindowMutation()
      if await refreshAuthorizationAfterWindowOperation() { return }
      previewPlan = nil
      isPreviewReviewAcknowledged = false
      statusKey = "status.autoReflowError"
      statusDetail = Self.errorCode(error)
      return
    }
    endWindowMutation()

    acceptCommitResult(result)
    previewPlan = nil
    isPreviewReviewAcknowledged = false
    _ = await refreshWindows()
    refreshObserversForCurrentWorkspaceWindows()
    statusKey = result.wasInvalidated ? "status.planInvalidated" : "status.autoReflowFinished"
    statusDetail = "\(result.items.count)"
  }

  private func manuallyMovedWindows(
    in plan: WindowPlan, comparedWith baseline: [WindowSnapshot]
  ) -> Set<WindowRef> {
    let baselineByReference = Dictionary(grouping: baseline, by: \.reference)
    return Set(
      plan.entries.compactMap { entry in
        guard entry.status == .pending, let reference = entry.reference,
          let plannedOriginalFrame = entry.originalFrame,
          let matchingBaseline = baselineByReference[reference], matchingBaseline.count == 1,
          let baselineFrame = matchingBaseline.first?.frame,
          !baselineFrame.approximatelyEquals(plannedOriginalFrame, tolerance: 1)
        else { return nil }
        return reference
      })
  }

  private func beginWindowMutation() {
    isMutatingWindows = true
    beginOperation()
  }

  private func endWindowMutation() {
    isMutatingWindows = false
    endOperation()
  }

  private nonisolated static func errorCode(_ error: Error) -> String {
    if let accessError = error as? WindowAccessPortError {
      switch accessError {
      case .permissionNotGranted: return "permission-not-granted"
      case .timeout: return "timeout"
      }
    }
    if let value = error as? CommandServiceError {
      switch value {
      case .displayNotFound: return "display-not-found"
      case .planInvalidated: return "plan-invalidated"
      case .confirmationRequired: return "confirmation-required"
      case .invalidCandidateSelection: return "invalid-candidate-selection"
      case .duplicateRegionBinding: return "duplicate-region-binding"
      case .duplicateWindowBinding: return "duplicate-window-binding"
      case .busy: return "busy"
      case .timeout: return "timeout"
      case .undoUnavailable: return "undo-unavailable"
      case .undoRecordChanged: return "undo-record-changed"
      case .invalidUndoRecord: return "undo-record-invalid"
      case .invalidTargetFrame: return "invalid-target-frame"
      case .workspaceTopologyChanged: return "workspace-topology-changed"
      case .workspaceTopologyAmbiguous: return "workspace-topology-ambiguous"
      }
    }
    if error is CancellationError { return "cancelled" }
    return "operation-failed"
  }

  private nonisolated static func layoutTransferErrorKey(_ error: LayoutTransferError) -> String {
    switch error {
    case .tooLarge: return "status.layoutImportTooLarge"
    case .excessiveNesting: return "status.layoutImportTooDeep"
    case .malformed: return "status.layoutImportMalformed"
    case .unsupportedVersion: return "status.layoutImportVersion"
    case .invalidLayout: return "status.layoutImportInvalid"
    }
  }
}

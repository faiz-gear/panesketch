import Foundation
import PaneSketchDomain

public enum AccessibilityAuthorizationState: String, Sendable {
  case granted
  case notGranted
}

/// Stable failures surfaced by the window adapter so callers can distinguish a bounded remote
/// timeout from a window that simply no longer exists.
public enum WindowAccessPortError: Error, Equatable, Sendable {
  case permissionNotGranted
  case timeout
}

public protocol AccessibilityPermissionPort: Sendable {
  func currentState() async -> AccessibilityAuthorizationState
  func requestAccess() async -> AccessibilityAuthorizationState
}

public protocol WindowAccessPort: Sendable {
  /// Implementations must bound the total remote work to the supplied duration.
  /// Callers still treat repeated references as ambiguous and never choose by enumeration order.
  func listWindows(timeout: Duration) async throws -> [WindowSnapshot]
  /// Returns nil when the reference is unavailable or cannot be resolved uniquely.
  func readWindow(_ reference: WindowRef, timeout: Duration) async throws -> WindowSnapshot?
  /// Identifies a unique visible window at a pointer location for a known source process.
  /// Implementations without semantic hit-test information return an unknown region. Callers
  /// that need a title-bar gesture must fail closed when the region is not confirmed.
  func hitTestWindow(
    at position: Point2D, in processIdentifier: Int32, timeout: Duration
  ) async throws -> WindowHitTestResult?
  func writeFrame(_ frame: Rect2D, to reference: WindowRef, timeout: Duration) async throws
}

public enum WindowHitTestRegion: Equatable, Sendable {
  case titlebar
  case content
  case unknown
}

public struct WindowHitTestResult: Equatable, Sendable {
  public var window: WindowSnapshot
  public var region: WindowHitTestRegion

  public init(window: WindowSnapshot, region: WindowHitTestRegion) {
    self.window = window
    self.region = region
  }
}

public extension WindowAccessPort {
  func hitTestWindow(
    at position: Point2D, in processIdentifier: Int32, timeout: Duration
  ) async throws -> WindowHitTestResult? {
    let matches = try await listWindows(timeout: timeout).filter { window in
      window.processIdentifier == processIdentifier && window.isStandardWindow
        && window.isVisible && window.frame.contains(position)
    }
    guard matches.count == 1 else { return nil }
    guard let window = matches.first else { return nil }
    return WindowHitTestResult(window: window, region: .unknown)
  }
}

public protocol DisplayTopologyPort: Sendable {
  func currentTopology(timeout: Duration) async throws -> DisplayTopology
}

public enum GlobalPointerEventKind: Equatable, Sendable {
  case leftMouseDown
  case leftMouseDragged
  case leftMouseUp
  case flagsChanged
  case escape
  case arrowUp
  case arrowDown
  case arrowLeft
  case arrowRight
  case confirm
}

/// Converts event-stream overflow into cancellation so a lost mouse-up cannot later commit.
public enum GlobalPointerEventDelivery {
  @discardableResult
  public static func yield(
    _ event: GlobalPointerEvent,
    generation: inout UInt64,
    to continuation: AsyncStream<GlobalPointerEvent>.Continuation
  ) -> Bool {
    guard case .dropped = continuation.yield(event) else { return false }
    generation &+= 1
    var cancellation = event
    cancellation.kind = .escape
    cancellation.modifiers = []
    cancellation.streamGeneration = generation
    _ = continuation.yield(cancellation)
    return true
  }
}

public struct GlobalPointerEvent: Equatable, Sendable {
  public var kind: GlobalPointerEventKind
  public var accessibilityPosition: Point2D
  public var appKitPosition: Point2D
  public var processIdentifier: Int32?
  public var modifiers: PointerModifierFlags
  public var streamGeneration: UInt64
  /// Monotonic event time used to prove a source-window hit test completed before native dragging.
  public var systemUptime: TimeInterval

  public init(
    kind: GlobalPointerEventKind, accessibilityPosition: Point2D,
    appKitPosition: Point2D, processIdentifier: Int32?, modifiers: PointerModifierFlags,
    streamGeneration: UInt64 = 0, systemUptime: TimeInterval
  ) {
    self.kind = kind
    self.accessibilityPosition = accessibilityPosition
    self.appKitPosition = appKitPosition
    self.processIdentifier = processIdentifier
    self.modifiers = modifiers
    self.streamGeneration = streamGeneration
    self.systemUptime = systemUptime
  }
}

/// Supplies a monotonic timestamp at an application boundary without coupling use cases to a
/// platform clock. Event sources and asynchronous completion checks share the same clock domain.
public protocol MonotonicClockPort: Sendable {
  var now: TimeInterval { get }
}

@MainActor
public protocol GlobalPointerEventPort: Sendable {
  var eventStreamGeneration: UInt64 { get }
  func currentEventStreamGeneration() async -> UInt64
  var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization { get }
  func startObserving() -> AsyncStream<GlobalPointerEvent>
  func stopObserving()
  /// Called only after the user explicitly enables keyboard control for the snap selector.
  func requestKeyboardObservationAuthorization() -> GlobalKeyboardObservationAuthorization
  func setKeyboardObservationEnabled(_ enabled: Bool)
  func openKeyboardObservationSettings()
}

public enum GlobalKeyboardObservationAuthorization: Equatable, Sendable {
  case granted
  case requiresUserAction
  case unavailable
}

public extension GlobalPointerEventPort {
  func openKeyboardObservationSettings() {}
}

/// Used by hosts and previews that do not install a global event monitor.
@MainActor
public final class NoGlobalPointerEventPort: GlobalPointerEventPort {
  public var eventStreamGeneration: UInt64 { 0 }
  public var keyboardObservationAuthorization: GlobalKeyboardObservationAuthorization {
    .unavailable
  }

  public init() {}

  public func currentEventStreamGeneration() async -> UInt64 { 0 }
  public func startObserving() -> AsyncStream<GlobalPointerEvent> { AsyncStream { $0.finish() } }
  public func stopObserving() {}
  public func requestKeyboardObservationAuthorization() -> GlobalKeyboardObservationAuthorization {
    .unavailable
  }

  public func setKeyboardObservationEnabled(_ enabled: Bool) {}
}

/// Publishes an event after the operating system reports a display-parameter change.
@MainActor
public protocol DisplayTopologyChangePort: Sendable {
  func topologyChanges() -> AsyncStream<Void>
}

public enum WindowChangeKind: String, Equatable, Sendable {
  case applicationLaunched
  case windowCreated
  case windowMoved
  case windowResized
  case windowClosed
  case applicationTerminated
  case windowSetChanged
  case observerUnavailable
}

public enum WindowChangeScope: Equatable, Sendable {
  case bundle(String)
  case allApplications
}

/// A privacy-safe signal that a window may need to be reconciled with an explicitly enabled
/// workspace. It carries no title, process session, window token, or frame.
public struct WindowChangeSignal: Equatable, Sendable {
  public var scope: WindowChangeScope
  public var kind: WindowChangeKind

  public var bundleIdentifier: String? {
    guard case .bundle(let bundleIdentifier) = scope else { return nil }
    return bundleIdentifier
  }

  public init(bundleIdentifier: String, kind: WindowChangeKind) {
    scope = .bundle(bundleIdentifier)
    self.kind = kind
  }

  public init(scope: WindowChangeScope, kind: WindowChangeKind) {
    self.scope = scope
    self.kind = kind
  }
}

@MainActor
public protocol WindowChangeNotificationPort: Sendable {
  func windowChanges() -> AsyncStream<WindowChangeSignal>
  func refreshObservers(forBundleIdentifier bundleIdentifier: String)
  func refreshObservers(forBundleIdentifiers bundleIdentifiers: Set<String>)
  func refreshObserversForAllRunningApplications()
  func stopObservingApplications()
  func stopObserving()
}

public enum LayoutTransferFileReadError: Error, Equatable, Sendable {
  case unavailable
  case nonRegularFile
  case tooLarge
}

/// Reads user-selected transfer files through a bounded, no-follow system adapter.
public protocol LayoutTransferFilePort: Sendable {
  func readRegularFile(at url: URL, maximumBytes: Int) async throws -> Data
}

/// Controls software updates without exposing Sparkle types outside the update adapter.
/// Implementations must not create an updater or make a request while unavailable.
@MainActor
public protocol SoftwareUpdateSettingsPort: Sendable {
  var isAvailable: Bool { get }
  var automaticallyChecksForUpdates: Bool { get }
  /// Starts the updater only when the persisted automatic-check preference is enabled.
  func startAutomaticChecksIfEnabled()
  func setAutomaticallyChecksForUpdates(_ enabled: Bool)
  func checkForUpdates()
}

public extension SoftwareUpdateSettingsPort {
  func startAutomaticChecksIfEnabled() {}
}

@MainActor
public final class UnavailableSoftwareUpdateSettings: SoftwareUpdateSettingsPort {
  public let isAvailable = false
  public private(set) var automaticallyChecksForUpdates = false

  public init() {}

  public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    automaticallyChecksForUpdates = false
  }

  public func checkForUpdates() {}
}

public protocol WindowConfigurationPort: Sendable {
  func snapDragModifier() async throws -> SnapDragModifier
  func saveSnapDragModifier(_ modifier: SnapDragModifier) async throws
  func snapZones() async throws -> [SnapZoneDefinition]
  func saveSnapZones(_ zones: [SnapZoneDefinition]) async throws
  func allLayouts() async throws -> [LayoutDefinition]
  func saveLayout(_ layout: LayoutDefinition) async throws
  /// Inserts an imported layout atomically, assigning a fresh ID when the source ID is in use.
  func insertImportedLayout(_ layout: LayoutDefinition) async throws -> LayoutDefinition
  func deleteLayout(id: String) async throws
  func allWorkspaces() async throws -> [WorkspaceDefinition]
  func saveWorkspace(_ workspace: WorkspaceDefinition) async throws
  func deleteWorkspace(id: String) async throws
  /// Atomically inserts or replaces the record with the same ID.
  func saveUndoRecord(_ record: UndoRecord) async throws
  /// Atomically replaces the previously saved record with the same ID.
  func updateUndoRecord(_ record: UndoRecord) async throws
  func latestUndoRecord() async throws -> UndoRecord?
  func markUndoRecordConsumed(_ id: UUID) async throws
  func discardUndoRecord(_ id: UUID) async throws
}

public enum WindowConfigurationPortError: Error, Equatable, Sendable {
  case snapZonesUnavailable
}

public extension WindowConfigurationPort {
  func snapZones() async throws -> [SnapZoneDefinition] { [] }
  func saveSnapZones(_ zones: [SnapZoneDefinition]) async throws {
    throw WindowConfigurationPortError.snapZonesUnavailable
  }
}

/// Serializes external window mutations across the app and independently launched CLI processes.
public protocol WindowMutationLockPort: Sendable {
  func withWindowMutationLock<T: Sendable>(
    timeout: Duration, operation: @escaping @Sendable () async throws -> T
  ) async throws -> T
}

/// Explicit fallback for isolated tests that do not share an operating-system process lock.
public struct UnlockedWindowMutationPort: WindowMutationLockPort {
  public init() {}

  public func withWindowMutationLock<T: Sendable>(
    timeout: Duration, operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await operation()
  }
}

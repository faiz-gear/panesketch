import AppKit
import ApplicationServices
import Foundation
import PaneSketchApplication
import PaneSketchDomain

public enum AccessibilityPermissionState: String, Sendable {
  case granted
  case notGranted
}

public enum MacAccessibilityError: Error, Sendable {
  case invalidWindowReference
  case attributeReadFailed(Int32)
  case attributeWriteFailed(Int32)
}

enum AccessibilityPointerRegionResolver {
  static func resolve(
    rolesFromHitElementToTargetWindow: [String], reachedTargetWindow: Bool
  ) -> WindowHitTestRegion {
    guard reachedTargetWindow else { return .unknown }
    return rolesFromHitElementToTargetWindow.contains("AXTitleBar") ? .titlebar : .content
  }
}

enum AccessibilityPointerWindowResolver {
  static func resolve<Element>(
    hitElement: Element, topLevelWindows: [Element],
    parent: (Element) throws -> Element?, role: (Element) throws -> String?,
    areEqual: (Element, Element) -> Bool
  ) throws -> (windowIndex: Int, region: WindowHitTestRegion)? {
    guard !topLevelWindows.isEmpty else { return nil }
    var current = hitElement
    var rolesFromHitElementToWindow: [String] = []
    for _ in 0..<24 {
      if let windowIndex = topLevelWindows.firstIndex(where: { areEqual(current, $0) }) {
        return (
          windowIndex,
          AccessibilityPointerRegionResolver.resolve(
            rolesFromHitElementToTargetWindow: rolesFromHitElementToWindow,
            reachedTargetWindow: true)
        )
      }
      if let currentRole = try role(current) { rolesFromHitElementToWindow.append(currentRole) }
      guard let next = try parent(current), !areEqual(next, current) else { return nil }
      current = next
    }
    return nil
  }
}

enum AccessibilityFrameWritePolicy {
  static func allows(_ current: WindowSnapshot?, to reference: PaneSketchDomain.WindowRef) -> Bool {
    guard let current else { return false }
    return current.reference == reference && current.isStandardWindow && current.isVisible
      && !current.isFullScreen && current.isMovable && current.isResizable
  }
}

enum AccessibilityWindowKindResolver {
  static func resolve(accessibilitySubrole: String?) -> WindowKind {
    accessibilitySubrole == kAXStandardWindowSubrole as String ? .standard : .auxiliary
  }
}

private struct RunningApplicationSnapshot: Sendable {
  var processIdentifier: Int32
  var bundleIdentifier: String
  var launchSession: String
  var isHidden: Bool
}

public actor MacAccessibilityWindowAccess: WindowAccessPort {
  private var elementCache: [PaneSketchDomain.WindowRef: AXUIElement] = [:]

  public init() {}

  public nonisolated static var permissionState: AccessibilityPermissionState {
    AXIsProcessTrusted() ? .granted : .notGranted
  }

  /// Call only after the user chooses the Accessibility permission action.
  @discardableResult
  public nonisolated static func promptForPermission() -> Bool {
    let options = ["AXTrustedCheckOptionPrompt" as NSString: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
  }

  public func listWindows(timeout: Duration) async throws -> [WindowSnapshot] {
    guard Self.permissionState == .granted else { throw WindowAccessPortError.permissionNotGranted }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    let applications = try await MainActorDeadline.run(until: deadline) {
      NSWorkspace.shared.runningApplications.compactMap(Self.snapshotApplication)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }
    let fullDisplayFrames = try await Self.fullDisplayFrames(until: deadline)
    let priorCache = elementCache
    var snapshots: [WindowSnapshot] = []
    var currentCache: [PaneSketchDomain.WindowRef: AXUIElement] = [:]

    for application in applications {
      try setMessageTimeout(on: nil, until: deadline)
      let appElement = AXUIElementCreateApplication(pid_t(application.processIdentifier))
      try setMessageTimeout(on: appElement, until: deadline)
      var value: CFTypeRef?
      let result = AXUIElementCopyAttributeValue(
        appElement, kAXWindowsAttribute as CFString, &value)
      guard result == .success, let windows = value as? [AXUIElement] else {
        if let error = AccessibilityResultMapper.windowAccessError(for: result) { throw error }
        continue
      }

      for element in windows {
        try setMessageTimeout(on: element, until: deadline)
        let oldReferences = priorCache.compactMap {
          reference, oldElement -> PaneSketchDomain.WindowRef? in
          guard reference.bundleIdentifier == application.bundleIdentifier,
            reference.processSession == application.launchSession,
            CFEqual(oldElement, element)
          else { return nil }
          return reference
        }
        guard oldReferences.count <= 1 else { continue }
        let reference =
          oldReferences.first
          ?? PaneSketchDomain.WindowRef(
            bundleIdentifier: application.bundleIdentifier,
            processSession: application.launchSession,
            windowToken: UUID().uuidString
          )
        guard currentCache[reference] == nil,
          let snapshot = try readSnapshot(
            element, application: application, reference: reference, deadline: deadline,
            fullDisplayFrames: fullDisplayFrames)
        else { continue }
        snapshots.append(snapshot)
        currentCache[reference] = element
      }
    }
    elementCache = currentCache
    return snapshots
  }

  public func readWindow(
    _ reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws -> WindowSnapshot? {
    try await readWindow(reference, until: ContinuousClock.now.advanced(by: timeout))
  }

  public func hitTestWindow(
    at position: Point2D, in processIdentifier: Int32, timeout: Duration
  ) async throws -> WindowHitTestResult? {
    guard Self.permissionState == .granted else { throw WindowAccessPortError.permissionNotGranted }
    guard position.x.isFinite, position.y.isFinite else {
      throw MacAccessibilityError.invalidWindowReference
    }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    guard
      let application = try await MainActorDeadline.run(
        until: deadline,
        operation: {
          NSWorkspace.shared.runningApplications
            .first(where: { $0.processIdentifier == pid_t(processIdentifier) })
            .flatMap(Self.snapshotApplication)
        }), application.processIdentifier == processIdentifier
    else { return nil }
    let appElement = AXUIElementCreateApplication(pid_t(processIdentifier))
    try setMessageTimeout(on: appElement, until: deadline)
    var topLevelWindowsValue: CFTypeRef?
    let windowsResult = AXUIElementCopyAttributeValue(
      appElement, kAXWindowsAttribute as CFString, &topLevelWindowsValue)
    if let error = AccessibilityResultMapper.windowAccessError(for: windowsResult) { throw error }
    guard windowsResult == .success, let windows = topLevelWindowsValue as? [AXUIElement] else {
      return nil
    }
    var hitElement: AXUIElement?
    let hitTestResult = AXUIElementCopyElementAtPosition(
      appElement, Float(position.x), Float(position.y), &hitElement)
    if let error = AccessibilityResultMapper.windowAccessError(for: hitTestResult) { throw error }
    guard hitTestResult == .success, let hitElement else { return nil }
    let resolution = try AccessibilityPointerWindowResolver.resolve(
      hitElement: hitElement, topLevelWindows: windows,
      parent: { element in
        try setMessageTimeout(on: element, until: deadline)
        guard
          let parentValue = try copyAttribute(
            kAXParentAttribute as CFString, from: element, until: deadline),
          CFGetTypeID(parentValue) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(parentValue, to: AXUIElement.self)
      },
      role: { element in
        try setMessageTimeout(on: element, until: deadline)
        return try copyAttribute(kAXRoleAttribute as CFString, from: element, until: deadline)
          as? String
      },
      areEqual: { CFEqual($0, $1) })
    guard let resolution, windows.indices.contains(resolution.windowIndex) else { return nil }
    let element = windows[resolution.windowIndex]
    let priorReferences: [PaneSketchDomain.WindowRef] = elementCache.compactMap { entry in
      let (reference, cachedElement) = entry
      guard reference.bundleIdentifier == application.bundleIdentifier,
        reference.processSession == application.launchSession, CFEqual(cachedElement, element)
      else { return nil }
      return reference
    }
    guard priorReferences.count <= 1 else { return nil }
    let reference =
      priorReferences.first
      ?? PaneSketchDomain.WindowRef(
        bundleIdentifier: application.bundleIdentifier,
        processSession: application.launchSession, windowToken: UUID().uuidString)
    let fullDisplayFrames = try await Self.fullDisplayFrames(until: deadline)
    guard
      let snapshot = try readSnapshot(
        element, application: application, reference: reference, deadline: deadline,
        fullDisplayFrames: fullDisplayFrames), snapshot.frame.contains(position),
      snapshot.isStandardWindow
    else { return nil }
    elementCache[reference] = element
    return WindowHitTestResult(
      window: snapshot, region: resolution.region)
  }

  private func readWindow(
    _ reference: PaneSketchDomain.WindowRef, until deadline: ContinuousClock.Instant
  ) async throws -> WindowSnapshot? {
    guard Self.permissionState == .granted else { throw WindowAccessPortError.permissionNotGranted }
    guard let application = try await applicationSnapshot(for: reference, until: deadline) else {
      return nil
    }
    let fullDisplayFrames = try await Self.fullDisplayFrames(until: deadline)
    try setMessageTimeout(on: nil, until: deadline)
    let appElement = AXUIElementCreateApplication(pid_t(application.processIdentifier))
    try setMessageTimeout(on: appElement, until: deadline)
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
    guard result == .success, let windows = value as? [AXUIElement] else {
      if let error = AccessibilityResultMapper.windowAccessError(for: result) { throw error }
      return nil
    }

    let cachedElement = elementCache[reference]
    let matches = windows.filter { element in
      guard let cachedElement else { return false }
      return CFEqual(cachedElement, element)
    }
    guard matches.count == 1, let element = matches.first else { return nil }
    try setMessageTimeout(on: element, until: deadline)
    guard
      let snapshot = try readSnapshot(
        element, application: application, reference: reference, deadline: deadline,
        fullDisplayFrames: fullDisplayFrames)
    else {
      return nil
    }
    elementCache[reference] = element
    return snapshot
  }

  public func writeFrame(
    _ frame: Rect2D, to reference: PaneSketchDomain.WindowRef, timeout: Duration
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    guard Self.permissionState == .granted else { throw WindowAccessPortError.permissionNotGranted }
    guard frame.isFiniteAndValid else { throw MacAccessibilityError.invalidWindowReference }
    let current = try await readWindow(reference, until: deadline)
    guard AccessibilityFrameWritePolicy.allows(current, to: reference),
      let element = elementCache[reference]
    else { throw MacAccessibilityError.invalidWindowReference }

    try setMessageTimeout(on: element, until: deadline)
    var position = CGPoint(x: frame.minX, y: frame.minY)
    var size = CGSize(width: frame.width, height: frame.height)
    guard let positionValue = AXValueCreate(.cgPoint, &position),
      let sizeValue = AXValueCreate(.cgSize, &size)
    else { throw MacAccessibilityError.attributeWriteFailed(AXError.illegalArgument.rawValue) }

    let positionResult = AXUIElementSetAttributeValue(
      element, kAXPositionAttribute as CFString, positionValue)
    if let error = AccessibilityResultMapper.windowAccessError(for: positionResult) { throw error }
    guard positionResult == .success else {
      throw MacAccessibilityError.attributeWriteFailed(Int32(positionResult.rawValue))
    }
    try setMessageTimeout(on: element, until: deadline)
    let sizeResult = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
    if let error = AccessibilityResultMapper.windowAccessError(for: sizeResult) { throw error }
    guard sizeResult == .success else {
      throw MacAccessibilityError.attributeWriteFailed(Int32(sizeResult.rawValue))
    }
  }

  private func readSnapshot(
    _ element: AXUIElement,
    application: RunningApplicationSnapshot,
    reference: PaneSketchDomain.WindowRef,
    deadline: ContinuousClock.Instant,
    fullDisplayFrames: [Rect2D]
  ) throws -> WindowSnapshot? {
    guard
      let positionValue = try copyAttribute(
        kAXPositionAttribute as CFString, from: element, until: deadline),
      let sizeValue = try copyAttribute(
        kAXSizeAttribute as CFString, from: element, until: deadline),
      CFGetTypeID(positionValue) == AXValueGetTypeID(),
      CFGetTypeID(sizeValue) == AXValueGetTypeID()
    else { return nil }

    let typedPosition = unsafeDowncast(positionValue, to: AXValue.self)
    let typedSize = unsafeDowncast(sizeValue, to: AXValue.self)
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(typedPosition, .cgPoint, &position),
      AXValueGetValue(typedSize, .cgSize, &size)
    else { return nil }
    let frame = Rect2D(x: position.x, y: position.y, width: size.width, height: size.height)
    guard frame.isFiniteAndValid else { return nil }

    let role =
      try copyAttribute(kAXRoleAttribute as CFString, from: element, until: deadline) as? String
    let accessibilitySubrole =
      try copyAttribute(kAXSubroleAttribute as CFString, from: element, until: deadline) as? String
    let kind = AccessibilityWindowKindResolver.resolve(accessibilitySubrole: accessibilitySubrole)
    let title =
      try copyAttribute(kAXTitleAttribute as CFString, from: element, until: deadline) as? String
    let minimized =
      try copyAttribute(kAXMinimizedAttribute as CFString, from: element, until: deadline) as? Bool
    let isVisible = !application.isHidden && minimized == false
    var positionSettable = DarwinBoolean(false)
    var sizeSettable = DarwinBoolean(false)
    do {
      try settableChecks(
        element, deadline: deadline, position: &positionSettable, size: &sizeSettable)
    } catch let error as WindowAccessPortError {
      throw error
    } catch {}
    let isFullScreen = fullDisplayFrames.contains {
      frame.approximatelyEquals($0, tolerance: 1)
    }
    return WindowSnapshot(
      reference: reference,
      frame: frame,
      role: role,
      kind: kind,
      title: title,
      isResizable: sizeSettable.boolValue,
      isMovable: positionSettable.boolValue,
      isVisible: isVisible,
      isFullScreen: isFullScreen,
      processIdentifier: Int32(application.processIdentifier)
    )
  }

  private func copyAttribute(
    _ attribute: CFString, from element: AXUIElement, until deadline: ContinuousClock.Instant
  ) throws -> CFTypeRef? {
    try setMessageTimeout(on: element, until: deadline)
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, attribute, &value)
    if let error = AccessibilityResultMapper.windowAccessError(for: result) { throw error }
    guard result == .success else { return nil }
    return value
  }

  private func checkSettable(
    _ attribute: CFString, element: AXUIElement, until deadline: ContinuousClock.Instant
  ) throws -> Bool {
    try setMessageTimeout(on: element, until: deadline)
    var settable = DarwinBoolean(false)
    let result = AXUIElementIsAttributeSettable(element, attribute, &settable)
    if let error = AccessibilityResultMapper.windowAccessError(for: result) { throw error }
    guard result == .success else {
      throw MacAccessibilityError.attributeReadFailed(Int32(result.rawValue))
    }
    return settable.boolValue
  }

  private func settableChecks(
    _ element: AXUIElement, deadline: ContinuousClock.Instant,
    position: inout DarwinBoolean, size: inout DarwinBoolean
  ) throws {
    position = DarwinBoolean(
      try checkSettable(kAXPositionAttribute as CFString, element: element, until: deadline))
    size = DarwinBoolean(
      try checkSettable(kAXSizeAttribute as CFString, element: element, until: deadline))
  }

  private func setMessageTimeout(on element: AXUIElement?, until deadline: ContinuousClock.Instant)
    throws
  {
    let remaining = ContinuousClock.now.duration(to: deadline)
    let parts = remaining.components
    let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    guard seconds > 0 else { throw WindowAccessPortError.timeout }
    guard let element else { return }
    let result = AXUIElementSetMessagingTimeout(element, Float(seconds))
    if let error = AccessibilityResultMapper.windowAccessError(for: result) { throw error }
    guard result == .success else {
      throw MacAccessibilityError.attributeReadFailed(Int32(result.rawValue))
    }
  }

  private func applicationSnapshot(
    for reference: PaneSketchDomain.WindowRef, until deadline: ContinuousClock.Instant
  ) async throws -> RunningApplicationSnapshot? {
    try await MainActorDeadline.run(until: deadline) {
      NSWorkspace.shared.runningApplications.compactMap(Self.snapshotApplication).first {
        application in
        application.bundleIdentifier == reference.bundleIdentifier
          && application.launchSession == reference.processSession
      }
    }
  }

  private nonisolated static func fullDisplayFrames(
    until deadline: ContinuousClock.Instant
  ) async throws -> [Rect2D] {
    try await MainActorDeadline.run(until: deadline) {
      let screens = NSScreen.screens
      guard
        let primary = screens.first(where: { screen in
          (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value == CGMainDisplayID()
        }) ?? screens.first
      else { return [] }
      let transform = AppKitToAccessibilityTransform(primaryCocoaTopY: primary.frame.maxY)
      return screens.compactMap { screen in
        let frame = Rect2D(
          x: screen.frame.origin.x, y: screen.frame.origin.y,
          width: screen.frame.size.width, height: screen.frame.size.height)
        return try? transform.toAccessibilityCoordinates(frame)
      }
    }
  }

  private nonisolated static func snapshotApplication(_ app: NSRunningApplication)
    -> RunningApplicationSnapshot?
  {
    guard let bundleIdentifier = app.bundleIdentifier, let launchDate = app.launchDate else {
      return nil
    }
    let launchTime = launchDate.timeIntervalSince1970
    return RunningApplicationSnapshot(
      processIdentifier: app.processIdentifier,
      bundleIdentifier: bundleIdentifier,
      launchSession: "\(app.processIdentifier)-\(launchTime.bitPattern)",
      isHidden: app.isHidden
    )
  }
}

extension MacAccessibilityWindowAccess: AccessibilityPermissionPort {
  public func currentState() async -> AccessibilityAuthorizationState {
    Self.permissionState == .granted ? .granted : .notGranted
  }

  public func requestAccess() async -> AccessibilityAuthorizationState {
    _ = Self.promptForPermission()
    return Self.permissionState == .granted ? .granted : .notGranted
  }
}

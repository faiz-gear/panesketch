import AppKit
import PaneSketchApplication
import PaneSketchDomain

enum AppKitDisplaySnapshotMappingError: Error, Equatable, Sendable {
  case missingPrimaryDisplay
  case invalidGeometry
  case invalidIdentifier
  case invalidScale
  case duplicateIdentifier
}

enum AppKitDisplaySnapshotMapper {
  static func primaryDisplayIndex(
    screenIDs: [String?], mainDisplayID: String
  ) throws -> Int {
    guard !mainDisplayID.isEmpty,
      let index = screenIDs.firstIndex(where: { $0 == mainDisplayID })
    else { throw AppKitDisplaySnapshotMappingError.missingPrimaryDisplay }
    return index
  }

  static func map(
    id: String, name: String, visibleFrame: Rect2D, fullFrame: Rect2D, scale: Double,
    transform: AppKitToAccessibilityTransform
  ) throws -> DisplaySnapshot {
    guard !id.isEmpty else { throw AppKitDisplaySnapshotMappingError.invalidIdentifier }
    guard scale.isFinite && scale > 0 else {
      throw AppKitDisplaySnapshotMappingError.invalidScale
    }
    let usableFrame = try transform.toAccessibilityCoordinates(visibleFrame)
    let mappedFullFrame = try transform.toAccessibilityCoordinates(fullFrame)
    return DisplaySnapshot(
      id: id, name: name,
      usableFrame: usableFrame,
      fullFrame: mappedFullFrame,
      scale: scale)
  }
}

public actor MacDisplayTopologyProvider: DisplayTopologyPort {
  private var topologyVersion: UInt64 = 0
  private var lastDisplays: [DisplaySnapshot] = []

  public init() {}

  public func currentTopology(timeout: Duration) async throws -> DisplayTopology {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    let snapshotResult: Result<[DisplaySnapshot], AppKitDisplaySnapshotMappingError> =
      try await MainActorDeadline.run(until: deadline) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return .success([]) }
        let screenIDs = screens.map { screen in
          (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .stringValue
        }
        let primaryIndex = try? AppKitDisplaySnapshotMapper.primaryDisplayIndex(
          screenIDs: screenIDs, mainDisplayID: String(CGMainDisplayID()))
        guard let primaryIndex else { return .failure(.missingPrimaryDisplay) }
        let primary = screens[primaryIndex]
        let transform = AppKitToAccessibilityTransform(primaryCocoaTopY: primary.frame.maxY)
        do {
          let displays = try screens.map { screen in
            guard
              let displayID =
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .stringValue, !displayID.isEmpty
            else {
              throw AppKitDisplaySnapshotMappingError.invalidIdentifier
            }
            let visible = Rect2D(
              x: screen.visibleFrame.origin.x,
              y: screen.visibleFrame.origin.y,
              width: screen.visibleFrame.size.width,
              height: screen.visibleFrame.size.height
            )
            let full = Rect2D(
              x: screen.frame.origin.x, y: screen.frame.origin.y,
              width: screen.frame.size.width, height: screen.frame.size.height)
            return try AppKitDisplaySnapshotMapper.map(
              id: displayID, name: screen.localizedName,
              visibleFrame: visible, fullFrame: full,
              scale: Double(screen.backingScaleFactor), transform: transform)
          }
          guard Set(displays.map(\.id)).count == displays.count else {
            return .failure(.duplicateIdentifier)
          }
          return .success(displays)
        } catch let error as AppKitDisplaySnapshotMappingError {
          return .failure(error)
        } catch {
          return .failure(.invalidGeometry)
        }
      }
    let current = try snapshotResult.get()
    if current != lastDisplays {
      topologyVersion &+= 1
      lastDisplays = current
    }
    return DisplayTopology(version: topologyVersion, displays: lastDisplays)
  }
}

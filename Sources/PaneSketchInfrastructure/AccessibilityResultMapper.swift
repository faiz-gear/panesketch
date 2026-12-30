import ApplicationServices
import PaneSketchApplication

enum AccessibilityResultMapper {
  static func windowAccessError(for result: AXError) -> WindowAccessPortError? {
    switch result {
    case .apiDisabled: .permissionNotGranted
    case .cannotComplete: .timeout
    default: nil
    }
  }
}

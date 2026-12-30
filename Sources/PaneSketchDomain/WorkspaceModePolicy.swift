import Foundation

/// Selects windows that a workspace mode is allowed to manage. It has no side effects and is
/// intentionally separate from AX writes so the policy can be previewed and audited first.
public enum WorkspaceModePolicy {
  public static func managedWindows(
    mode: WindowManagementMode, windows: [WindowSnapshot], bindings: [WindowBinding],
    exclusionRules: [WindowMatchRule] = []
  ) -> [WindowSnapshot] {
    let visibleStandard = windows.filter {
      $0.isStandardWindow && $0.isVisible
    }
    switch mode {
    case .floating:
      return []
    case .tiling:
      return visibleStandard.filter { window in
        !isExcluded(window, bindings: bindings, exclusionRules: exclusionRules)
      }
    case .hybrid:
      return visibleStandard.filter { window in
        guard !isExcluded(window, bindings: bindings, exclusionRules: exclusionRules) else {
          return false
        }
        return bindings.contains { !$0.rule.isExcluded && $0.rule.matches(window) }
      }
    }
  }

  private static func isExcluded(
    _ window: WindowSnapshot, bindings: [WindowBinding], exclusionRules: [WindowMatchRule]
  ) -> Bool {
    bindings.contains {
      $0.rule.isExcluded && $0.rule.matchesIgnoringExclusion(window)
    } || exclusionRules.contains { $0.matchesIgnoringExclusion(window) }
  }
}
